#!/bin/bash
set -euo pipefail

export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
export LC_ALL=C

# Default configuration (overridden by /usr/local/etc/macguard-watchdog.conf)
FSEVENTSD_MAX_MB=4096
MDS_MAX_MB=2048
MDS_STORES_MAX_MB=2048
RECHECK_DELAY_SECONDS=15
COOLDOWN_SECONDS=1800
SWAP_WARN_MB=24576
SWAP_WARN_COOLDOWN_SECONDS=7200
DISK_WARN_FREE_GB=25
DISK_WARN_COOLDOWN_SECONDS=7200
ENABLE_NOTIFICATION=1
NOTIFY_ON_BOOT=1
LANGUAGE="en"
LOG_FILE="/var/log/macguard-watchdog.log"
LOG_MAX_BYTES=2097152

CONFIG_FILE="/usr/local/etc/macguard-watchdog.conf"
HELPER_BIN="/usr/local/libexec/macguard-helper"
WEBHOOK_FILE="/usr/local/etc/macguard-watchdog.webhook"
WEBHOOK_PROVIDER=""
WEBHOOK_URL=""
HEARTBEAT_FILE="/usr/local/etc/macguard-watchdog.heartbeat"
HEARTBEAT_PROVIDER=""
HEARTBEAT_URL=""
if [ "$(id -u)" -ne 0 ] && [ -n "${MACGUARD_WATCHDOG_CONF:-}" ]; then
  CONFIG_FILE="$MACGUARD_WATCHDOG_CONF"
fi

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
      FSEVENTSD_MAX_MB) [[ "$val" =~ ^[0-9]+$ ]] && FSEVENTSD_MAX_MB="$val" ;;
      MDS_MAX_MB) [[ "$val" =~ ^[0-9]+$ ]] && MDS_MAX_MB="$val" ;;
      MDS_STORES_MAX_MB) [[ "$val" =~ ^[0-9]+$ ]] && MDS_STORES_MAX_MB="$val" ;;
      RECHECK_DELAY_SECONDS) [[ "$val" =~ ^[0-9]+$ ]] && RECHECK_DELAY_SECONDS="$val" ;;
      COOLDOWN_SECONDS) [[ "$val" =~ ^[0-9]+$ ]] && COOLDOWN_SECONDS="$val" ;;
      SWAP_WARN_MB) [[ "$val" =~ ^[0-9]+$ ]] && SWAP_WARN_MB="$val" ;;
      SWAP_WARN_COOLDOWN_SECONDS) [[ "$val" =~ ^[0-9]+$ ]] && SWAP_WARN_COOLDOWN_SECONDS="$val" ;;
      DISK_WARN_FREE_GB) [[ "$val" =~ ^[0-9]+$ ]] && DISK_WARN_FREE_GB="$val" ;;
      ENABLE_NOTIFICATION)
        if [ "$val" = "1" ] || [ "$val" = "true" ]; then
          ENABLE_NOTIFICATION=1
        elif [ "$val" = "0" ] || [ "$val" = "false" ]; then
          ENABLE_NOTIFICATION=0
        fi
        ;;
      NOTIFY_ON_BOOT)
        if [ "$val" = "1" ] || [ "$val" = "true" ]; then
          NOTIFY_ON_BOOT=1
        elif [ "$val" = "0" ] || [ "$val" = "false" ]; then
          NOTIFY_ON_BOOT=0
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

load_config_safely "$CONFIG_FILE"

load_webhook_safely() {
  # Only read root-owned 0600/0400 webhook secret file when running as root; refuse symlinks.
  [ "$(id -u)" -eq 0 ] || return 0
  local wh="$1"
  [ -f "$wh" ] && [ ! -L "$wh" ] && [ -r "$wh" ] || return 0
  [ "$(stat -f%u "$wh" 2>/dev/null || echo -1)" -eq 0 ] || return 0
  local perms
  perms="$(stat -f%Lp "$wh" 2>/dev/null || echo "")"
  case "$perms" in
    600|400) ;;
    *) return 0 ;;
  esac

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
        case "$val" in
          feishu|slack|discord|generic) parsed_provider="$val" ;;
        esac
        ;;
      WEBHOOK_URL)
        case "$val" in
          https://*)
            case "$val" in
              *[[:space:]]*|*[[:cntrl:]]*|*\"*|*\\*) ;;
              *)
                rest="${val#https://}"
                host="${rest%%/*}"
                if [ -n "$host" ]; then
                  parsed_url="$val"
                fi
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

load_webhook_safely "$WEBHOOK_FILE"

load_heartbeat_safely() {
  # Only read root-owned 0600/0400 heartbeat secret file when running as root; refuse symlinks.
  [ "$(id -u)" -eq 0 ] || return 0
  local hb="$1"
  [ -f "$hb" ] && [ ! -L "$hb" ] && [ -r "$hb" ] || return 0
  [ "$(stat -f%u "$hb" 2>/dev/null || echo -1)" -eq 0 ] || return 0
  local perms
  perms="$(stat -f%Lp "$hb" 2>/dev/null || echo "")"
  case "$perms" in
    600|400) ;;
    *) return 0 ;;
  esac

  local raw_line line key val parsed_provider="" saw_provider=0 parsed_url="" rest host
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
      HEARTBEAT_PROVIDER)
        saw_provider=1
        case "$val" in
          healthchecks|uptime_kuma|custom) parsed_provider="$val" ;;
          uptimeKuma|uptimekuma) parsed_provider="uptime_kuma" ;;
          *) parsed_provider="" ;;
        esac
        ;;
      HEARTBEAT_URL)
        case "$val" in
          https://*)
            case "$val" in
              *[[:space:]]*|*[[:cntrl:]]*|*\"*|*\'*|*\\*) ;;
              *)
                rest="${val#https://}"
                host="${rest%%/*}"
                host="${host%%\?*}"
                host="${host%%\#*}"
                host="${host#*@}"
                host="${host%%:*}"
                if [ -n "$host" ]; then
                  parsed_url="$val"
                fi
                ;;
            esac
            ;;
        esac
        ;;
    esac
  done < "$hb"

  if [ "$saw_provider" -eq 0 ]; then
    parsed_provider="custom"
  fi

  if [ -n "$parsed_provider" ] && [ -n "$parsed_url" ]; then
    HEARTBEAT_PROVIDER="$parsed_provider"
    HEARTBEAT_URL="$parsed_url"
  fi
}

load_heartbeat_safely "$HEARTBEAT_FILE"

DRY_RUN=0
FORCE_NOW=0
TEST_NOTIFY=0
TEST_WEBHOOK=0
TEST_HEARTBEAT=0

while [ "$#" -gt 0 ]; do
  arg="$1"
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --now) FORCE_NOW=1 ;;
    --test-notify) TEST_NOTIFY=1 ;;
    --test-webhook) TEST_WEBHOOK=1 ;;
    --test-heartbeat) TEST_HEARTBEAT=1 ;;
    --lang)
      shift
      if [ "$#" -eq 0 ]; then
        echo "Missing value for --lang (expected en or zh)" >&2
        exit 2
      fi
      case "$1" in
        zh|zh-Hans|zh_CN) LANGUAGE="zh" ;;
        en) LANGUAGE="en" ;;
        *)
          echo "Invalid --lang value: $1 (expected en or zh)" >&2
          exit 2
          ;;
      esac
      ;;
    --lang=*)
      lang_val="${arg#--lang=}"
      case "$lang_val" in
        zh|zh-Hans|zh_CN) LANGUAGE="zh" ;;
        en) LANGUAGE="en" ;;
        *)
          echo "Invalid --lang value: $lang_val (expected en or zh)" >&2
          exit 2
          ;;
      esac
      ;;
    -h|--help)
      cat <<'EOF'
Usage: macguard-watchdog.sh [--dry-run] [--now] [--test-notify] [--test-webhook] [--test-heartbeat] [--lang en|zh]
  --dry-run         Inspect target daemon memory & thresholds without restarting or notifying
  --now             Bypass recheck delay & cooldown; immediately clean overgrown daemons and report summary
  --test-notify     Send a test macOS desktop notification and exit
  --test-webhook    Send a test alert using the root-only 0600 webhook config and exit
  --test-heartbeat  Send a test ping using the root-only 0600 heartbeat config and exit
  --lang en|zh      Override output and notification language (default: LANGUAGE from config or en)
EOF
      exit 0
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 2
      ;;
  esac
  shift
done

t() {
  if [ "$LANGUAGE" = "zh" ]; then
    printf '%s' "$2"
  else
    printf '%s' "$1"
  fi
}

if [ "$DRY_RUN" -eq 1 ] || [ "$(id -u)" -ne 0 ]; then
  STATE_DIR="/tmp/macguard-watchdog-user-${UID}"
  mkdir -p "$STATE_DIR"
  chmod 700 "$STATE_DIR" 2>/dev/null || true
else
  STATE_DIR="/var/run/macguard-watchdog"
  if [ -L "$STATE_DIR" ]; then
    echo "Refusing symlink state dir: $STATE_DIR" >&2
    exit 1
  fi
  install -d -m 755 -o root -g wheel "$STATE_DIR"
  if [ "$(stat -f%u "$STATE_DIR" 2>/dev/null || echo -1)" -ne 0 ]; then
    echo "Refusing non-root state dir: $STATE_DIR" >&2
    exit 1
  fi
  chmod 755 "$STATE_DIR" 2>/dev/null || true
fi
LOCK_DIR="${STATE_DIR}/run.lock"

log_msg() {
  local ts line
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  line="[$ts] $*"
  if [ "$DRY_RUN" -eq 1 ] || [ "$TEST_NOTIFY" -eq 1 ]; then
    printf '%s\n' "$line"
  fi
  if [ "$DRY_RUN" -eq 0 ] && [ "$TEST_WEBHOOK" -eq 0 ] && [ "$TEST_HEARTBEAT" -eq 0 ]; then
    local log_dir
    log_dir="$(dirname "$LOG_FILE")"
    if [ -w "$log_dir" ] || [ -w "$LOG_FILE" ]; then
      if [ -f "$LOG_FILE" ]; then
        local size
        size="$(stat -f%z "$LOG_FILE" 2>/dev/null || echo 0)"
        if [ "$size" -ge "$LOG_MAX_BYTES" ]; then
          mv -f "$LOG_FILE" "${LOG_FILE}.old" 2>/dev/null || true
        fi
      fi
      printf '%s\n' "$line" >> "$LOG_FILE"
      chmod 644 "$LOG_FILE" 2>/dev/null || true
    fi
  fi
}

send_notification() {
  local title="$1"
  local subtitle="$2"
  local body="$3"

  if [ "$ENABLE_NOTIFICATION" -ne 1 ]; then
    return 0
  fi

  local console_user console_uid
  console_user="$(stat -f%Su /dev/console 2>/dev/null || true)"
  if [ -z "$console_user" ] || [ "$console_user" = "root" ] || [ "$console_user" = "loginwindow" ] || [ "$console_user" = "_mbsetupuser" ]; then
    log_msg "INFO: $(t "No active desktop user (console_user=${console_user:-none}); skipping desktop notification" "无活跃桌面用户（console_user=${console_user:-none}），跳过桌面通知")"
    return 0
  fi

  console_uid="$(id -u "$console_user" 2>/dev/null || true)"
  if [ -z "$console_uid" ]; then
    return 0
  fi

  if [ "$(id -u)" -eq 0 ]; then
    launchctl asuser "$console_uid" sudo -u "$console_user" /usr/bin/osascript \
      -e 'on run argv' \
      -e 'display notification (item 3 of argv) with title (item 1 of argv) subtitle (item 2 of argv)' \
      -e 'end run' \
      -- "$title" "$subtitle" "$body" >/dev/null 2>&1 || \
      log_msg "WARN: $(t "Failed to deliver desktop notification (user=$console_user uid=$console_uid)" "桌面通知发送失败（user=$console_user uid=$console_uid）")"
  else
    /usr/bin/osascript \
      -e 'on run argv' \
      -e 'display notification (item 3 of argv) with title (item 1 of argv) subtitle (item 2 of argv)' \
      -e 'end run' \
      -- "$title" "$subtitle" "$body" >/dev/null 2>&1 || \
      log_msg "WARN: $(t "Failed to deliver desktop notification" "桌面通知发送失败")"
  fi
}

build_webhook_payload() {
  local provider="$1"
  local host="$2"
  local title="$3"
  local body="$4"
  local ts
  ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"

  MG_PROVIDER="$provider" MG_HOST="$host" MG_TITLE="$title" MG_BODY="$body" MG_TS="$ts" \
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
        p = ENVIRON["MG_PROVIDER"]
        h = ENVIRON["MG_HOST"]
        t = ENVIRON["MG_TITLE"]
        b = ENVIRON["MG_BODY"]
        ts = ENVIRON["MG_TS"]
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
    '
}

post_webhook_request() {
  local title="$1"
  local body="$2"
  local host_name
  host_name="$(/usr/sbin/scutil --get ComputerName 2>/dev/null || /bin/hostname -s 2>/dev/null || echo "Mac")"
  [ -z "$host_name" ] && host_name="Mac"

  # Pass URL via FD 3 curl config so bearer tokens never appear in `ps` argv.
  build_webhook_payload "$WEBHOOK_PROVIDER" "$host_name" "$title" "$body" | \
    /usr/bin/curl --proto =https --proto-redir =https --globoff \
      --silent --show-error --fail --max-time 8 \
      -X POST \
      -H 'Content-Type: application/json; charset=utf-8' \
      --data-binary @- \
      --config /dev/fd/3 3< <(printf 'url = "%s"\n' "$WEBHOOK_URL") >/dev/null
}

send_webhook() {
  local title="$1"
  local body="$2"

  if [ "$DRY_RUN" -eq 1 ] || [ -z "$WEBHOOK_URL" ] || [ -z "$WEBHOOK_PROVIDER" ]; then
    return 0
  fi

  if ! post_webhook_request "$title" "$body" 2>/dev/null; then
    log_msg "WARN: $(t "Webhook delivery failed (provider=$WEBHOOK_PROVIDER)" "Webhook 推送失败（provider=$WEBHOOK_PROVIDER）")"
  fi
}

ping_heartbeat_request() {
  # Pass URL via FD 3 curl config so heartbeat tokens never appear in `ps` argv.
  # Strictly ping the exact validated URL without provider-specific failure suffixes.
  /usr/bin/curl --proto =https --proto-redir =https --globoff \
    --silent --show-error --fail --connect-timeout 3 --max-time 5 \
    --config /dev/fd/3 3< <(printf 'url = "%s"\n' "$HEARTBEAT_URL") >/dev/null
}

send_heartbeat() {
  if [ "$DRY_RUN" -eq 1 ] || [ -z "$HEARTBEAT_URL" ]; then
    return 0
  fi

  if ! ping_heartbeat_request 2>/dev/null; then
    log_msg "WARN: $(t "Heartbeat ping failed (provider=${HEARTBEAT_PROVIDER:-custom})" "心跳上报失败（provider=${HEARTBEAT_PROVIDER:-custom}）")"
  fi
  return 0
}

if [ "$TEST_NOTIFY" -eq 1 ]; then
  send_notification \
    "$(t "MacGuard Watchdog" "MacGuard 自动守护")" \
    "$(t "Notifications Active" "通知通道正常")" \
    "$(t "MacGuard will notify you here after automatic cleanup or host alerts." "后台自动清理完成或触发系统预警时，会在这里提醒你。")"
  log_msg "INFO: $(t "Test notification sent" "测试通知已发送")"
  exit 0
fi

if [ "$TEST_WEBHOOK" -eq 1 ]; then
  if [ "$(id -u)" -ne 0 ]; then
    echo "$(t "Administrator privileges are required to test the saved host webhook." "测试已保存的宿主机 Webhook 需要管理员权限。")" >&2
    exit 1
  fi
  if [ -z "$WEBHOOK_URL" ] || [ -z "$WEBHOOK_PROVIDER" ]; then
    echo "$(t "No valid host webhook is configured at $WEBHOOK_FILE." "宿主机未配置有效的 Webhook（$WEBHOOK_FILE）。")" >&2
    exit 1
  fi
  test_title="$(t "MacGuard Test Alert" "MacGuard 测试告警")"
  test_body="$(t "Connectivity test sent from the saved host webhook configuration." "这是一条来自宿主机已保存 Webhook 配置的连通性测试消息。")"
  if err_out="$(post_webhook_request "$test_title" "$test_body" 2>&1)"; then
    printf '%s\n' "$(t "Test webhook delivered successfully ($WEBHOOK_PROVIDER)" "测试 Webhook 发送成功（$WEBHOOK_PROVIDER）")"
    exit 0
  else
    echo "${err_out:-$(t "Failed to deliver test webhook" "测试 Webhook 发送失败")}" >&2
    exit 1
  fi
fi

if [ "$TEST_HEARTBEAT" -eq 1 ]; then
  if [ "$(id -u)" -ne 0 ]; then
    echo "$(t "Administrator privileges are required to test the saved host heartbeat." "测试已保存的宿主机心跳需要管理员权限。")" >&2
    exit 1
  fi
  if [ -z "$HEARTBEAT_URL" ]; then
    echo "$(t "No valid host heartbeat is configured at $HEARTBEAT_FILE." "宿主机未配置有效的心跳地址（$HEARTBEAT_FILE）。")" >&2
    exit 1
  fi
  hb_provider="${HEARTBEAT_PROVIDER:-custom}"
  if err_out="$(ping_heartbeat_request 2>&1)"; then
    printf '%s\n' "$(t "Test heartbeat ping delivered successfully ($hb_provider)" "测试心跳发送成功（$hb_provider）")"
    exit 0
  else
    safe_err="$(MG_SECRET="$HEARTBEAT_URL" MG_ERR="$err_out" /usr/bin/awk 'BEGIN { s = ENVIRON["MG_SECRET"]; e = ENVIRON["MG_ERR"]; if (length(s) > 0) { while ((idx = index(e, s)) > 0) { e = substr(e, 1, idx - 1) "<redacted-url>" substr(e, idx + length(s)) } } print e }')"
    echo "${safe_err:-$(t "Failed to deliver test heartbeat ping" "测试心跳发送失败")}" >&2
    exit 1
  fi
fi

# Single-instance lock (with stale PID lock recovery)
acquire_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" > "${LOCK_DIR}/pid"
    return 0
  fi
  if [ -f "${LOCK_DIR}/pid" ] && [ ! -L "${LOCK_DIR}/pid" ]; then
    local old_pid
    old_pid="$(cat "${LOCK_DIR}/pid" 2>/dev/null || true)"
    if [[ "$old_pid" =~ ^[0-9]+$ ]] && [ "$old_pid" -gt 1 ] && kill -0 "$old_pid" 2>/dev/null; then
      log_msg "INFO: $(t "Another instance is already running (pid=$old_pid); skipping" "已有实例运行中 (pid=$old_pid)，跳过本次执行")"
      exit 0
    fi
  fi
  rm -rf "$LOCK_DIR"
  mkdir "$LOCK_DIR" 2>/dev/null || exit 0
  printf '%s\n' "$$" > "${LOCK_DIR}/pid"
}

cleanup_lock() {
  rm -rf "$LOCK_DIR" 2>/dev/null || true
}

acquire_lock
trap cleanup_lock EXIT

# Convert `top` memory token (e.g. 72G, 2481M+, 512K-, 0B, 1.5G) to integer MB; returns -1 if invalid
parse_to_mb() {
  awk -v raw="$1" '
    BEGIN {
      gsub(/[+-]$/, "", raw)
      if (raw ~ /^[0-9]+(\.[0-9]+)?[BKMGTP]?$/) {
        unit = substr(raw, length(raw), 1)
        if (unit ~ /[0-9]/) {
          val = raw + 0
          printf "%d\n", int(val / 1048576 + 0.5)
        } else {
          val = substr(raw, 1, length(raw) - 1) + 0
          if (unit == "B")      printf "%d\n", int(val / 1048576)
          else if (unit == "K") printf "%d\n", int(val / 1024 + 0.5)
          else if (unit == "M") printf "%d\n", int(val + 0.5)
          else if (unit == "G") printf "%d\n", int(val * 1024 + 0.5)
          else if (unit == "T") printf "%d\n", int(val * 1048576 + 0.5)
          else if (unit == "P") printf "%d\n", int(val * 1073741824 + 0.5)
          else print -1
        }
      } else {
        print -1
      }
    }
  '
}

format_mb_human() {
  awk -v mb="$1" '
    BEGIN {
      if (mb < 0) { print "unknown"; exit }
      if (mb >= 1024) printf "%.1f GB\n", mb / 1024.0
      else printf "%d MB\n", mb
    }
  '
}

# Read current Swap usage in MB
get_swap_used_mb() {
  local raw
  raw="$(sysctl -n vm.swapusage 2>/dev/null || true)"
  awk -v s="$raw" '
    BEGIN {
      if (match(s, /used = [0-9]+(\.[0-9]+)?[KMGT]/)) {
        token = substr(s, RSTART + 7, RLENGTH - 7)
        unit = substr(token, length(token), 1)
        val = substr(token, 1, length(token) - 1) + 0
        if (unit == "K")      printf "%d\n", int(val / 1024 + 0.5)
        else if (unit == "M") printf "%d\n", int(val + 0.5)
        else if (unit == "G") printf "%d\n", int(val * 1024 + 0.5)
        else if (unit == "T") printf "%d\n", int(val * 1048576 + 0.5)
        else print -1
      } else {
        print -1
      }
    }
  '
}

# Read real non-purgeable free space for a given mount path in decimal GB; -1 on error
get_volume_free_gb() {
  local mount_path="$1"
  local raw
  raw="$(/bin/df -k -- "$mount_path" 2>/dev/null || true)"
  printf '%s\n' "$raw" | /usr/bin/awk '
    NR == 2 && NF >= 4 && $4 ~ /^[0-9]+$/ {
      printf "%d\n", int(($4 * 1024) / 1000000000)
      found = 1
      exit
    }
    END {
      if (!found) print -1
    }
  '
}

# List writable local volume mount paths: always "/", plus local non-read-only /Volumes/* mounts
list_local_volume_paths() {
  printf '/\n'
  /sbin/mount 2>/dev/null | /usr/bin/awk '
    /^\/dev\/disk[^ ]+ on \/Volumes\// {
      line = $0
      sub(/^\/dev\/disk[^ ]+ on /, "", line)
      if (match(line, / \([^)]+\)$/)) {
        opts = substr(line, RSTART, RLENGTH)
        path = substr(line, 1, RSTART - 1)
        if (index(opts, "read-only") == 0 && index(opts, "nobrowse") == 0 && path != "/") {
          print path
        }
      }
    }
  ' | /usr/bin/sort -u
}

# Read system boot epoch seconds from kern.boottime; returns 0 on error
get_boot_epoch() {
  local raw
  raw="$(/usr/sbin/sysctl -n kern.boottime 2>/dev/null || true)"
  printf '%s\n' "$raw" | /usr/bin/awk '
    {
      if (match($0, /sec = [0-9]+/)) {
        print substr($0, RSTART + 6, RLENGTH - 6)
        found = 1
        exit
      }
    }
    END {
      if (!found) print 0
    }
  '
}

# Notify once after a real system reboot/boot (within 15 min of boot).
# Retries on the next 5-minute tick if a webhook is configured and Wi-Fi is still connecting.
check_boot_notification() {
  [ "$DRY_RUN" -eq 0 ] && [ "$(id -u)" -eq 0 ] || return 0
  local marker="${STATE_DIR}/boot_notified"
  [ -f "$marker" ] && [ ! -L "$marker" ] && return 0

  local boot_sec now_sec uptime_sec
  boot_sec="$(get_boot_epoch)"
  now_sec="$(date +%s)"
  if ! [[ "$boot_sec" =~ ^[0-9]+$ ]] || [ "$boot_sec" -le 0 ]; then
    printf '%s\n' "$now_sec" > "$marker"
    return 0
  fi

  uptime_sec=$((now_sec - boot_sec))
  if [ "$NOTIFY_ON_BOOT" -ne 1 ] || [ "$uptime_sec" -gt 900 ]; then
    # Already up for > 15 min (e.g. fresh install/upgrade) or disabled; seed marker silently.
    printf '%s\n' "$boot_sec" > "$marker"
    return 0
  fi

  local boot_time_str boot_title boot_subtitle boot_msg
  boot_time_str="$(date -r "$boot_sec" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date '+%Y-%m-%d %H:%M:%S')"
  boot_title="$(t "MacGuard Boot / Reboot Detected" "MacGuard 检测到系统重启上线")"
  boot_subtitle="$(t "Verify your 24/7 services and agents" "请确认 7×24 后台服务与 Agent 已恢复")"
  boot_msg="$(t "System booted at ${boot_time_str} (uptime ${uptime_sec}s). Watchdog is active." "系统于 ${boot_time_str} 启动上线（已运行 ${uptime_sec} 秒），后台守护已就绪。")"

  log_msg "NOTIFY: $boot_title | $boot_msg"
  send_notification "$boot_title" "$boot_subtitle" "$boot_msg"

  if [ -n "$WEBHOOK_URL" ] && [ -n "$WEBHOOK_PROVIDER" ]; then
    if post_webhook_request "$boot_title" "$boot_msg" 2>/dev/null; then
      printf '%s\n' "$boot_sec" > "$marker"
    else
      log_msg "WARN: $(t "Boot webhook delivery deferred (network may still be connecting)" "开机 Webhook 推送暂未成功（网络可能尚未就绪），将在下次巡检重试")"
    fi
  else
    printf '%s\n' "$boot_sec" > "$marker"
  fi
}

# Native `<5ms` libproc helper fast-path (when root & root-owned non-symlink helper exists),
# falling back automatically to a single-pass `top` snapshot when non-root or unavailable.
HELPER_SNAPSHOT=""
TOP_SNAPSHOT=""

can_use_native_helper() {
  [ "$(id -u)" -eq 0 ] || return 1
  [ -f "$HELPER_BIN" ] && [ ! -L "$HELPER_BIN" ] && [ -x "$HELPER_BIN" ] || return 1
  [ "$(stat -f%u "$HELPER_BIN" 2>/dev/null || echo -1)" -eq 0 ] || return 1
  return 0
}

refresh_top_snapshot() {
  HELPER_SNAPSHOT=""
  TOP_SNAPSHOT=""
  if can_use_native_helper; then
    local helper_out=""
    if [ "$DRY_RUN" -eq 0 ]; then
      helper_out="$("$HELPER_BIN" sample-daemons --write-state "${STATE_DIR}/state.json" 2>/dev/null || true)"
    else
      helper_out="$("$HELPER_BIN" sample-daemons 2>/dev/null || true)"
    fi
    if [ -n "$helper_out" ]; then
      HELPER_SNAPSHOT="$helper_out"
      return 0
    fi
  fi
  TOP_SNAPSHOT="$(/usr/bin/top -l 1 -stats pid,mem,cmprs,state 2>/dev/null || true)"
}

# Sample the highest-memory (or stuck) instance of a daemon: pid mem_raw mem_mb cmprs_raw state
# Pass "fresh" as $2 during recheck to force a new snapshot.
sample_proc() {
  local name="$1"
  local mode="${2:-cached}"

  if [ "$mode" = "fresh" ] || { [ -z "$HELPER_SNAPSHOT" ] && [ -z "$TOP_SNAPSHOT" ]; }; then
    refresh_top_snapshot
  fi

  if [ -n "$HELPER_SNAPSHOT" ]; then
    local hline h_pid h_mem_mb h_cmprs_mb h_state
    hline="$(printf '%s\n' "$HELPER_SNAPSHOT" | /usr/bin/awk -F '\t' -v target="$name" '
      $1 == target && NF >= 5 {
        print $2, $3, $4, $5
        exit
      }
    ')"
    if [ -z "$hline" ]; then
      return 1
    fi
    read -r h_pid h_mem_mb h_cmprs_mb h_state <<< "$hline"
    if ! [[ "$h_pid" =~ ^[0-9]+$ ]] || [ "$h_pid" -le 0 ]; then
      return 1
    fi
    if ! [[ "$h_mem_mb" =~ ^[0-9]+$ ]]; then
      return 1
    fi
    if ! [[ "$h_cmprs_mb" =~ ^[0-9]+$ ]]; then
      h_cmprs_mb=0
    fi
    printf '%s %sM %s %sM %s\n' "$h_pid" "$h_mem_mb" "$h_mem_mb" "$h_cmprs_mb" "$h_state"
    return 0
  fi

  local pids pid line mem_raw cmprs_raw state mem_mb
  pids="$(pgrep -x "$name" 2>/dev/null || true)"
  if [ -z "$pids" ]; then
    return 1
  fi

  if [ -z "$TOP_SNAPSHOT" ]; then
    TOP_SNAPSHOT="$(/usr/bin/top -l 1 -stats pid,mem,cmprs,state 2>/dev/null || true)"
  fi

  local best_pid="" best_raw="" best_mb=-1 best_cmprs="" best_state=""
  for pid in $pids; do
    line="$(printf '%s\n' "$TOP_SNAPSHOT" | awk -v p="$pid" '
      /^PID[[:space:]]+MEM/ { started=1; next }
      started {
        pid_tok = $1
        gsub(/[*+-]/, "", pid_tok)
        if (pid_tok == p && NF >= 4) {
          print pid_tok, $2, $3, $4
          exit
        }
      }
    ')"
    [ -z "$line" ] && continue
    read -r _ mem_raw cmprs_raw state <<< "$line"
    mem_mb="$(parse_to_mb "$mem_raw")"
    if [ -z "$best_pid" ] \
      || { [ "$state" = "stuck" ] && [ "$best_state" != "stuck" ]; } \
      || { { [ "$best_state" != "stuck" ] || [ "$state" = "stuck" ]; } && [ "$mem_mb" -gt "$best_mb" ]; }; then
      best_pid="$pid"
      best_raw="$mem_raw"
      best_mb="$mem_mb"
      best_cmprs="$cmprs_raw"
      best_state="$state"
    fi
  done

  if [ -z "$best_pid" ]; then
    return 1
  fi
  printf '%s %s %s %s %s\n' "$best_pid" "$best_raw" "$best_mb" "$best_cmprs" "$best_state"
}

should_trigger() {
  local mem_mb="$1"
  local max_mb="$2"
  local state="$3"
  local allow_stuck="$4"

  # Threshold 0 disables memory-based restart (consistent with Swift DaemonMetric.isOverThreshold).
  if [ "$max_mb" -gt 0 ] && [ "$mem_mb" -ge "$max_mb" ] && [ "$mem_mb" -ge 0 ]; then
    echo "mem_exceeded"
    return 0
  fi
  if [ "$allow_stuck" -eq 1 ] && [ "$state" = "stuck" ]; then
    echo "stuck"
    return 0
  fi
  return 1
}

in_cooldown() {
  local key="$1"
  local cooldown="$2"
  local stamp_file="${STATE_DIR}/last_${key}"
  if [ "$FORCE_NOW" -eq 1 ]; then
    return 1
  fi
  if [ ! -f "$stamp_file" ] || [ -L "$stamp_file" ]; then
    return 1
  fi
  local last now diff
  last="$(cat "$stamp_file" 2>/dev/null || echo 0)"
  if ! [[ "$last" =~ ^[0-9]+$ ]]; then
    last=0
  fi
  now="$(date +%s)"
  diff=$((now - last))
  if [ "$diff" -lt "$cooldown" ]; then
    return 0
  fi
  return 1
}

mark_cooldown() {
  local key="$1"
  local stamp_file="${STATE_DIR}/last_${key}"
  rm -f "$stamp_file"
  date +%s > "$stamp_file"
}

restart_daemon() {
  local name="$1"
  local pid="$2"

  kill -TERM "$pid" 2>/dev/null || true
  local waited=0
  while [ "$waited" -lt 5 ]; do
    if ! kill -0 "$pid" 2>/dev/null; then
      break
    fi
    sleep 1
    waited=$((waited + 1))
  done

  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null || true
  fi

  # Wait briefly for launchd to respawn the managed system daemon
  sleep 3
  local new_pid
  new_pid="$(pgrep -x "$name" 2>/dev/null | head -n 1 || true)"
  echo "${new_pid:-restarting}"
}

get_top_mem_summary() {
  # Uses `top` short executable name only (never `argv`), excluding kernel_task and stripping control chars/paths.
  /usr/bin/top -l 1 -o mem -n 6 -stats pid,mem,command 2>/dev/null | /usr/bin/awk '
    /^PID[[:space:]]+MEM/ { started=1; next }
    started && NF >= 3 {
      mem = $2
      cmd = $3
      for (i = 4; i <= NF; i++) cmd = cmd " " $i
      gsub(/[\001-\037\177]/, "", cmd)
      sub(/^[[:space:]]+/, "", cmd)
      sub(/[[:space:]]+$/, "", cmd)
      sub(/^.*\//, "", cmd)
      if (cmd == "" || cmd == "kernel_task") next
      items[++n] = cmd "(" mem ")"
      if (n >= 3) exit
    }
    END {
      for (i = 1; i <= n; i++) {
        printf "%s%s", (i > 1 ? ", " : ""), items[i]
      }
    }
  '
}

swap_before_mb="$(get_swap_used_mb)"
swap_before_human="$(format_mb_human "$swap_before_mb")"
cleaned_summary=""
checked_summary=""
cleaned_count=0

append_checked_summary() {
  local entry="$1"
  if [ -n "$checked_summary" ]; then
    checked_summary="${checked_summary}, ${entry}"
  else
    checked_summary="$entry"
  fi
}

check_target() {
  local name="$1"
  local max_mb="$2"
  local allow_stuck="$3"

  local sample1 pid1 mem_raw1 mem_mb1 cmprs1 state1 reason1
  if ! sample1="$(sample_proc "$name")"; then
    [ "$DRY_RUN" -eq 1 ] && log_msg "DRY-RUN: $(t "$name is not running; skipped" "$name 未运行，跳过")"
    append_checked_summary "${name}: $(t "idle" "未运行")"
    return 0
  fi
  read -r pid1 mem_raw1 mem_mb1 cmprs1 state1 <<< "$sample1"
  local mem_human1
  mem_human1="$(format_mb_human "$mem_mb1")"
  append_checked_summary "${name} ${mem_human1}"

  if ! reason1="$(should_trigger "$mem_mb1" "$max_mb" "$state1" "$allow_stuck")"; then
    if [ "$DRY_RUN" -eq 1 ]; then
      if [ "$max_mb" -gt 0 ]; then
        log_msg "DRY-RUN: $(t "$name (pid=$pid1) OK: MEM=$mem_raw1 (${mem_mb1}MB < ${max_mb}MB), CMPRS=$cmprs1, STATE=$state1" "$name (pid=$pid1) 正常: MEM=$mem_raw1 (${mem_mb1}MB < ${max_mb}MB), CMPRS=$cmprs1, STATE=$state1")"
      else
        log_msg "DRY-RUN: $(t "$name (pid=$pid1) OK: MEM=$mem_raw1 (limit disabled), CMPRS=$cmprs1, STATE=$state1" "$name (pid=$pid1) 正常: MEM=$mem_raw1（内存阈值已关闭）, CMPRS=$cmprs1, STATE=$state1")"
      fi
    fi
    return 0
  fi

  if in_cooldown "clean_${name}" "$COOLDOWN_SECONDS"; then
    log_msg "INFO: $(t "$name (pid=$pid1) exceeded limit ($reason1: MEM=$mem_raw1 STATE=$state1), in cooldown; skipping restart" "$name (pid=$pid1) 超标 ($reason1: MEM=$mem_raw1 STATE=$state1)，处于冷却期内，暂不重复重启")"
    return 0
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    log_msg "DRY-RUN: $(t "[WOULD CLEAN] $name (pid=$pid1) reason=$reason1 MEM=$mem_raw1 (${mem_mb1}MB >= ${max_mb}MB), CMPRS=$cmprs1, STATE=$state1" "[将触发清理] $name (pid=$pid1) 原因=$reason1 MEM=$mem_raw1 (${mem_mb1}MB >= ${max_mb}MB), CMPRS=$cmprs1, STATE=$state1")"
    return 0
  fi

  # Recheck after delay to prevent transient spike false positives
  if [ "$FORCE_NOW" -eq 0 ] && [ "$RECHECK_DELAY_SECONDS" -gt 0 ]; then
    log_msg "INFO: $(t "$name (pid=$pid1) flagged ($reason1: MEM=$mem_raw1 STATE=$state1); rechecking in ${RECHECK_DELAY_SECONDS}s" "$name (pid=$pid1) 首次检测到异常 ($reason1: MEM=$mem_raw1 STATE=$state1)，${RECHECK_DELAY_SECONDS}s 后复检")"
    sleep "$RECHECK_DELAY_SECONDS"
    local sample2 pid2 mem_raw2 mem_mb2 cmprs2 state2 reason2
    if ! sample2="$(sample_proc "$name" fresh)"; then
      log_msg "INFO: $(t "$name exited/restarted before recheck; skipped" "$name 在复检前已退出/重启，跳过")"
      return 0
    fi
    read -r pid2 mem_raw2 mem_mb2 cmprs2 state2 <<< "$sample2"
    if [ "$pid2" != "$pid1" ]; then
      log_msg "INFO: $(t "$name PID changed ($pid1 -> $pid2); skipped" "$name PID 已变化 ($pid1 -> $pid2)，跳过")"
      return 0
    fi
    if ! reason2="$(should_trigger "$mem_mb2" "$max_mb" "$state2" "$allow_stuck")"; then
      log_msg "INFO: $(t "$name recovered on recheck (MEM=$mem_raw2 STATE=$state2); restart cancelled" "$name 复检已回落 (MEM=$mem_raw2 STATE=$state2)，取消重启")"
      return 0
    fi
    mem_raw1="$mem_raw2"
    mem_mb1="$mem_mb2"
    cmprs1="$cmprs2"
    state1="$state2"
    reason1="$reason2"
  fi

  if [ "$(id -u)" -ne 0 ]; then
    log_msg "ERROR: $(t "Root privileges required to restart $name (pid=$pid1)" "当前非 root 权限，无法重启 $name (pid=$pid1)")"
    return 1
  fi

  log_msg "ACTION: $(t "Restarting $name (pid=$pid1, reason=$reason1, MEM=$mem_raw1, CMPRS=$cmprs1, STATE=$state1, Swap=$swap_before_human)" "重启 $name (pid=$pid1, reason=$reason1, MEM=$mem_raw1, CMPRS=$cmprs1, STATE=$state1, Swap=$swap_before_human)")"
  local new_pid
  new_pid="$(restart_daemon "$name" "$pid1")"
  mark_cooldown "clean_${name}"

  local mem_human item
  mem_human="$(format_mb_human "$mem_mb1")"
  if [ "$reason1" = "stuck" ]; then
    item="$(t "${name} (stuck/${mem_human})" "${name}(卡死/${mem_human})")"
  else
    item="$(t "${name} (${mem_human})" "${name}(原${mem_human})")"
  fi

  if [ -n "$cleaned_summary" ]; then
    cleaned_summary="${cleaned_summary}$(t ", " "、")${item}"
  else
    cleaned_summary="$item"
  fi
  cleaned_count=$((cleaned_count + 1))
  log_msg "DONE: $(t "$name restarted (old_pid=$pid1 -> new_pid=$new_pid)" "$name 已重启 (old_pid=$pid1 -> new_pid=$new_pid)")"
}

check_boot_notification

# Take one shared `top` snapshot for all three targets (~1s total).
refresh_top_snapshot
check_target "fseventsd" "$FSEVENTSD_MAX_MB" 1
check_target "mds" "$MDS_MAX_MB" 1
check_target "mds_stores" "$MDS_STORES_MAX_MB" 1

if [ "$DRY_RUN" -eq 1 ]; then
  log_msg "DRY-RUN: $(t "Swap used: $swap_before_human (${swap_before_mb}MB, warn >= ${SWAP_WARN_MB}MB)" "当前 Swap 已用 $swap_before_human (${swap_before_mb}MB，预警阈值 ${SWAP_WARN_MB}MB)")"
  while IFS= read -r vol_path; do
    [ -z "$vol_path" ] && continue
    disk_free_gb="$(get_volume_free_gb "$vol_path")"
    log_msg "DRY-RUN: $(t "Volume (${vol_path}) free: ${disk_free_gb} GB (warn < ${DISK_WARN_FREE_GB} GB)" "磁盘卷 (${vol_path}) 可用 ${disk_free_gb} GB（预警阈值 ${DISK_WARN_FREE_GB} GB）")"
  done < <(list_local_volume_paths)
  exit 0
fi

if [ "$cleaned_count" -gt 0 ]; then
  # Allow compressor & Swap a moment to settle before sampling post-cleanup Swap
  sleep 3
  swap_after_mb="$(get_swap_used_mb)"
  swap_after_human="$(format_mb_human "$swap_after_mb")"
  clean_title="$(t "MacGuard Cleanup Completed" "MacGuard 自动清理完成")"
  clean_subtitle="$(t "System daemons restarted to reclaim memory" "后台守护已自动释放内存")"
  msg="$(t "Restarted ${cleaned_summary}; Swap: ${swap_before_human} -> ${swap_after_human}" "已重启 ${cleaned_summary}；Swap: ${swap_before_human} → ${swap_after_human}")"
  log_msg "NOTIFY: $clean_title | $msg"
  send_notification "$clean_title" "$clean_subtitle" "$msg"
  send_webhook "$clean_title" "$msg"
  if [ "$FORCE_NOW" -eq 1 ]; then
    printf '%s\n' "$msg"
  fi
else
  if [ "$FORCE_NOW" -eq 1 ]; then
    ok_msg="$(t "All daemons healthy (${checked_summary}) — no restart needed" "巡检完成：所有守护进程均正常（${checked_summary}），无需重启")"
    log_msg "INFO: $ok_msg"
    printf '%s\n' "$ok_msg"
  fi

  # If daemons are healthy but system Swap remains elevated, warn only (never kill user apps)
  if [ "$SWAP_WARN_MB" -gt 0 ] && [ "$swap_before_mb" -ge "$SWAP_WARN_MB" ] && [ "$swap_before_mb" -ge 0 ]; then
    if ! in_cooldown "warn_swap" "$SWAP_WARN_COOLDOWN_SECONDS"; then
      top_procs="$(get_top_mem_summary)"
      warn_title="$(t "MacGuard High Memory / Swap Alert" "MacGuard 内存/Swap 偏高提醒")"
      warn_subtitle="$(t "Caused by user workloads (not system daemons)" "非系统守护进程导致")"
      warn_msg="$(t "Swap used: ${swap_before_human}. Top processes: ${top_procs:-unknown} (user apps were not terminated)" "Swap 已用 ${swap_before_human}，占用最高: ${top_procs:-未知}（未自动强杀用户应用）")"
      log_msg "WARN: $warn_msg"
      send_notification "$warn_title" "$warn_subtitle" "$warn_msg"
      send_webhook "$warn_title" "$warn_msg"
      mark_cooldown "warn_swap"
    fi
  fi
fi

# Independent disk free-space redline check across all writable local volumes (2-hour cooldown per volume)
if [ "$DISK_WARN_FREE_GB" -gt 0 ]; then
  while IFS= read -r vol_path; do
    [ -z "$vol_path" ] && continue
    disk_free_gb="$(get_volume_free_gb "$vol_path")"
    if [ "$disk_free_gb" -ge 0 ] && [ "$disk_free_gb" -lt "$DISK_WARN_FREE_GB" ]; then
      vol_key="$(printf '%s' "$vol_path" | /usr/bin/cksum | /usr/bin/awk '{print $1}')"
      if ! in_cooldown "warn_disk_${vol_key}" "$DISK_WARN_COOLDOWN_SECONDS"; then
        disk_title="$(t "MacGuard Low Disk Space Alert" "MacGuard 磁盘空间不足提醒")"
        disk_subtitle="$(t "Volume (${vol_path}) free space is low" "磁盘卷 (${vol_path}) 可用空间偏低")"
        disk_msg="$(t "Volume (${vol_path}) has only ${disk_free_gb} GB free (below ${DISK_WARN_FREE_GB} GB limit). Free up space or thin APFS snapshots to avoid build failures or stalls." "磁盘卷 (${vol_path}) 可用空间仅剩 ${disk_free_gb} GB（低于阈值 ${DISK_WARN_FREE_GB} GB），请及时清理磁盘或瘦身 APFS 快照，避免构建失败或系统卡顿。")"
        log_msg "WARN: $disk_msg"
        send_notification "$disk_title" "$disk_subtitle" "$disk_msg"
        send_webhook "$disk_title" "$disk_msg"
        mark_cooldown "warn_disk_${vol_key}"
      fi
    fi
  done < <(list_local_volume_paths)
fi

# Optional external dead-man's-switch heartbeat ping (non-fatal on timeout/network failure)
send_heartbeat
