#!/bin/bash
set -euo pipefail

export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
export LC_ALL=C

CLAMSHELL_LABEL="io.github.macguard.clamshell"
CLAMSHELL_PLIST="/Library/LaunchDaemons/${CLAMSHELL_LABEL}.plist"
CONFIG_FILE="/usr/local/etc/macguard-watchdog.conf"
WEBHOOK_FILE="/usr/local/etc/macguard-watchdog.webhook"

ENABLE_NOTIFICATION=1
LANGUAGE="en"
LOG_FILE="/var/log/macguard-watchdog.log"
LOG_MAX_BYTES=2097152
MIN_DISCHARGING_BATTERY_PCT=15
MIN_THERMAL_CPU_LIMIT=50

WEBHOOK_PROVIDER=""
WEBHOOK_URL=""

TEST_EVAL=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --test-eval) TEST_EVAL=1 ;;
    -h|--help)
      cat <<'EOF'
Usage: macguard-clamshell.sh [--test-eval]
  Safety guard for MacGuard Closed-Display Mode (pmset disablesleep 1).
  Automatically restores `pmset -a disablesleep 0` and disarms itself on AC unplug,
  critical battery drain, or severe thermal throttling.
EOF
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
  shift
done

load_config_safely() {
  local cfg="$1"
  [ -f "$cfg" ] && [ ! -L "$cfg" ] && [ -r "$cfg" ] || return 0
  local raw_line line key val
  while IFS= read -r raw_line || [ -n "$raw_line" ]; do
    line="${raw_line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    [ -z "$line" ] && continue
    case "$line" in \#*) continue ;; esac
    case "$line" in *=*) ;; *) continue ;; esac

    key="${line%%=*}"
    val="${line#*=}"
    key="${key%"${key##*[![:space:]]}"}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    case "$val" in
      \"*\") val="${val#\"}"; val="${val%\"}" ;;
      \'*\') val="${val#\'}"; val="${val%\'}" ;;
    esac

    case "$key" in
      ENABLE_NOTIFICATION)
        if [ "$val" = "1" ] || [ "$val" = "true" ]; then ENABLE_NOTIFICATION=1
        elif [ "$val" = "0" ] || [ "$val" = "false" ]; then ENABLE_NOTIFICATION=0
        fi
        ;;
      LANGUAGE)
        case "$val" in
          zh|zh-Hans|zh_CN|ZH) LANGUAGE="zh" ;;
          en|EN) LANGUAGE="en" ;;
        esac
        ;;
      LOG_FILE)
        case "$val" in
          /*)
            if [[ "$val" != *$'\n'* ]] && [[ "$val" != *$'\r'* ]]; then
              LOG_FILE="$val"
            fi
            ;;
        esac
        ;;
      LOG_MAX_BYTES) [[ "$val" =~ ^[0-9]+$ ]] && LOG_MAX_BYTES="$val" ;;
    esac
  done < "$cfg"
}

load_webhook_safely() {
  [ "$(id -u)" -eq 0 ] || return 0
  local wh="$1"
  [ -f "$wh" ] && [ ! -L "$wh" ] && [ -r "$wh" ] || return 0
  [ "$(stat -f%u "$wh" 2>/dev/null || echo -1)" -eq 0 ] || return 0
  local perms
  perms="$(stat -f%Lp "$wh" 2>/dev/null || echo "")"
  case "$perms" in 600|400) ;; *) return 0 ;; esac

  local raw_line line key val parsed_provider="" parsed_url="" rest host
  while IFS= read -r raw_line || [ -n "$raw_line" ]; do
    line="${raw_line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    [ -z "$line" ] && continue
    case "$line" in \#*) continue ;; esac
    case "$line" in *=*) ;; *) continue ;; esac
    key="${line%%=*}"
    val="${line#*=}"
    key="${key%"${key##*[![:space:]]}"}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    case "$val" in
      \"*\") val="${val#\"}"; val="${val%\"}" ;;
      \'*\') val="${val#\'}"; val="${val%\'}" ;;
    esac
    case "$key" in
      WEBHOOK_PROVIDER)
        case "$val" in feishu|slack|discord|generic) parsed_provider="$val" ;; esac
        ;;
      WEBHOOK_URL)
        case "$val" in
          https://*)
            case "$val" in
              *[[:space:]]*|*[[:cntrl:]]*|*\"*|*\\*) ;;
              *)
                rest="${val#https://}"
                host="${rest%%/*}"
                [ -n "$host" ] && parsed_url="$val"
                ;;
            esac
            ;;
        esac
        ;;
    esac
  done < "$wh"

  if [ -n "$parsed_provider" ] && [ -n "$parsed_url" ]; then
    WEBHOOK_PROVIDER="$parsed_provider"
    WEBHOOK_URL="$parsed_url"
  fi
}

t() {
  if [ "$LANGUAGE" = "zh" ]; then
    printf '%s' "$2"
  else
    printf '%s' "$1"
  fi
}

# Evaluates battery & thermal outputs and echoes SAFE or DISARM:<reason>
evaluate_safety() {
  local batt_out="$1"
  local therm_out="$2"

  local first_line
  first_line="$(printf '%s\n' "$batt_out" | /usr/bin/head -n 1)"
  if ! printf '%s' "$first_line" | /usr/bin/grep -q "'AC Power'"; then
    echo "DISARM:unplugged"
    return 0
  fi

  local pct
  pct="$(printf '%s\n' "$batt_out" | /usr/bin/awk '
    match($0, /[0-9]+%/) {
      print substr($0, RSTART, RLENGTH - 1)
      exit
    }
  ')"
  if [[ "$pct" =~ ^[0-9]+$ ]] && [ "$pct" -le "$MIN_DISCHARGING_BATTERY_PCT" ]; then
    if printf '%s\n' "$batt_out" | /usr/bin/grep -qi "discharging"; then
      echo "DISARM:low_battery"
      return 0
    fi
  fi

  local cpu_limit
  cpu_limit="$(printf '%s\n' "$therm_out" | /usr/bin/awk '
    /CPU_Speed_Limit[[:space:]]*=/ {
      if (match($0, /[0-9]+/)) {
        print substr($0, RSTART, RLENGTH)
        exit
      }
    }
  ')"
  if [[ "$cpu_limit" =~ ^[0-9]+$ ]] && [ "$cpu_limit" -le "$MIN_THERMAL_CPU_LIMIT" ]; then
    echo "DISARM:overheated"
    return 0
  fi

  echo "SAFE"
}

if [ "$TEST_EVAL" -eq 1 ]; then
  evaluate_safety "${MACGUARD_CLAMSHELL_MOCK_BATT:-}" "${MACGUARD_CLAMSHELL_MOCK_THERM:-}"
  exit 0
fi

# Production execution requires root.
if [ "$(id -u)" -ne 0 ]; then
  echo "macguard-clamshell.sh must be run as root" >&2
  exit 1
fi

load_config_safely "$CONFIG_FILE"
load_webhook_safely "$WEBHOOK_FILE"

log_msg() {
  local ts line log_dir size
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  line="[$ts] $*"
  log_dir="$(dirname "$LOG_FILE")"
  if [ -w "$log_dir" ] || [ -w "$LOG_FILE" ]; then
    if [ -f "$LOG_FILE" ]; then
      size="$(stat -f%z "$LOG_FILE" 2>/dev/null || echo 0)"
      if [ "$size" -ge "$LOG_MAX_BYTES" ]; then
        mv -f "$LOG_FILE" "${LOG_FILE}.old" 2>/dev/null || true
      fi
    fi
    printf '%s\n' "$line" >> "$LOG_FILE"
    chmod 644 "$LOG_FILE" 2>/dev/null || true
  fi
}

send_notification() {
  local title="$1" subtitle="$2" body="$3"
  [ "$ENABLE_NOTIFICATION" -eq 1 ] || return 0
  local console_user console_uid
  console_user="$(stat -f%Su /dev/console 2>/dev/null || true)"
  if [ -z "$console_user" ] || [ "$console_user" = "root" ] || [ "$console_user" = "loginwindow" ] || [ "$console_user" = "_mbsetupuser" ]; then
    return 0
  fi
  console_uid="$(id -u "$console_user" 2>/dev/null || true)"
  [ -n "$console_uid" ] || return 0
  launchctl asuser "$console_uid" sudo -u "$console_user" /usr/bin/osascript \
    -e 'on run argv' \
    -e 'display notification (item 3 of argv) with title (item 1 of argv) subtitle (item 2 of argv)' \
    -e 'end run' \
    -- "$title" "$subtitle" "$body" >/dev/null 2>&1 || true
}

send_webhook() {
  local title="$1" body="$2"
  [ -n "$WEBHOOK_URL" ] && [ -n "$WEBHOOK_PROVIDER" ] || return 0
  local host_name ts
  host_name="$(/usr/sbin/scutil --get ComputerName 2>/dev/null || /bin/hostname -s 2>/dev/null || echo "Mac")"
  [ -z "$host_name" ] && host_name="Mac"
  ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  MG_PROVIDER="$WEBHOOK_PROVIDER" MG_HOST="$host_name" MG_TITLE="$title" MG_BODY="$body" MG_TS="$ts" \
    /usr/bin/awk '
      function json_escape(s) {
        gsub(/\\/, "\\\\", s)
        gsub(/"/, "\\\"", s)
        gsub(/\t/, "\\t", s)
        gsub(/\r/, "\\r", s)
        gsub(/\n/, "\\n", s)
        gsub(/\b/, "\\b", s)
        gsub(/\f/, "\\f", s)
        gsub(/[\001-\037]/, "", s)
        return s
      }
      BEGIN {
        p = ENVIRON["MG_PROVIDER"]; h = ENVIRON["MG_HOST"]
        t = ENVIRON["MG_TITLE"]; b = ENVIRON["MG_BODY"]; ts = ENVIRON["MG_TS"]
        if (p == "feishu") {
          txt = "[MacGuard · " h "] " t "\n" b
          printf "{\"msg_type\":\"text\",\"content\":{\"text\":\"%s\"}}", json_escape(txt)
        } else if (p == "slack") {
          txt = "*[MacGuard · " h "] " t "*\n" b
          printf "{\"text\":\"%s\"}", json_escape(txt)
        } else if (p == "discord") {
          txt = "**[MacGuard · " h "] " t "**\n" b
          printf "{\"content\":\"%s\"}", json_escape(txt)
        } else {
          printf "{\"source\":\"MacGuard\",\"host\":\"%s\",\"title\":\"%s\",\"message\":\"%s\",\"timestamp\":\"%s\"}", json_escape(h), json_escape(t), json_escape(b), json_escape(ts)
        }
      }
    ' | /usr/bin/curl --proto =https --proto-redir =https --globoff \
      --silent --fail --max-time 6 \
      -X POST -H 'Content-Type: application/json; charset=utf-8' \
      --data-binary @- \
      --config /dev/fd/3 3< <(printf 'url = "%s"\n' "$WEBHOOK_URL") >/dev/null 2>&1 || true
}

cleanup_self_daemon() {
  rm -f "$CLAMSHELL_PLIST" 2>/dev/null || true
  /bin/launchctl bootout "system/${CLAMSHELL_LABEL}" 2>/dev/null || true
}

# If SleepDisabled was already turned off externally, retire the safety guard cleanly.
if ! /usr/sbin/ioreg -r -c IOPMrootDomain -d 1 2>/dev/null | /usr/bin/grep -qi '"SleepDisabled"[[:space:]]*=[[:space:]]*Yes'; then
  cleanup_self_daemon
  exit 0
fi

BATT_OUT="$(/usr/bin/pmset -g batt 2>/dev/null || true)"
THERM_OUT="$(/usr/bin/pmset -g therm 2>/dev/null || true)"
VERDICT="$(evaluate_safety "$BATT_OUT" "$THERM_OUT")"

if [ "$VERDICT" = "SAFE" ]; then
  exit 0
fi

# Safety-first order: restore normal macOS sleep BEFORE logging, notifying, or unloading self.
/usr/bin/pmset -a disablesleep 0 || true

REASON="${VERDICT#DISARM:}"
case "$REASON" in
  unplugged)
    TITLE="$(t "Closed-Display Mode Auto-Disabled" "合盖防休眠已自动关闭")"
    SUBTITLE="$(t "AC power disconnected" "检测到已断开电源")"
    MSG="$(t "AC power was unplugged; restored normal sleep (disablesleep 0) to prevent overheating in a bag." "检测到电源已断开，已自动恢复正常休眠（disablesleep 0），避免装包过热。")"
    ;;
  low_battery)
    TITLE="$(t "Closed-Display Mode Auto-Disabled" "合盖防休眠已自动关闭")"
    SUBTITLE="$(t "Battery critically low" "电池电量过低")"
    MSG="$(t "Battery dropped to <= ${MIN_DISCHARGING_BATTERY_PCT}% while discharging; restored normal sleep (disablesleep 0)." "电池电量降至 ≤${MIN_DISCHARGING_BATTERY_PCT}% 且持续掉电，已自动恢复正常休眠（disablesleep 0）。")"
    ;;
  overheated)
    TITLE="$(t "Closed-Display Mode Auto-Disabled" "合盖防休眠已自动关闭")"
    SUBTITLE="$(t "Severe thermal throttling" "检测到严重过热降频")"
    MSG="$(t "Severe thermal throttling detected (CPU speed limit <= ${MIN_THERMAL_CPU_LIMIT}%); restored normal sleep (disablesleep 0)." "检测到严重过热降频（CPU 限频 ≤${MIN_THERMAL_CPU_LIMIT}%），已自动恢复正常休眠（disablesleep 0）。")"
    ;;
  *)
    TITLE="$(t "Closed-Display Mode Auto-Disabled" "合盖防休眠已自动关闭")"
    SUBTITLE="$(t "Safety guard triggered" "触发安全保护")"
    MSG="$(t "Restored normal sleep (disablesleep 0) due to safety trigger (${REASON})." "触发安全保护（${REASON}），已自动恢复正常休眠（disablesleep 0）。")"
    ;;
esac

log_msg "ACTION: ${TITLE} | ${MSG}"
send_notification "$TITLE" "$SUBTITLE" "$MSG"
send_webhook "$TITLE" "$MSG"
cleanup_self_daemon
