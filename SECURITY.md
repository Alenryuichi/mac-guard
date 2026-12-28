# Security Policy

MacGuard interacts with macOS system daemons, power policies, and Spotlight indexing. Transparency, minimal privileges, and clean reversibility are core design requirements.

## Reporting a Vulnerability

If you discover a security issue (for example, shell injection, privilege escalation, or credential leakage):

- Please use [GitHub Private Vulnerability Reporting](https://github.com/Alenryuichi/mac-guard/security/advisories/new) on this repository rather than opening a public issue.
- Include steps to reproduce, affected macOS version, and impact.

## Privilege Separation Model

MacGuard never runs its UI as `root`. Operations are split strictly into two tiers:

| Tier | Operations | Mechanism |
| --- | --- | --- |
| **Standard User (No Admin)** | CPU/RAM/Swap/Network/Disk/Battery telemetry (`statfs(2)` / Mach / IOKit), Uptime, Thermal state, Keep Awake (`IOPMAssertion` + `IOPSNotificationCreateRunLoopSource`), Runaway CPU/stuck/`phys_footprint` high-memory detection, ending current-user processes, read-only POSIX/SHA-256 artifact audit, read-only SSH/Screen Sharing & OS security posture audit, bundled `macguard-cli` (`status` / `doctor`), reading `/var/run/macguard-watchdog/state.json` & logs, UI preferences | Native Mach / Darwin `libproc` / `statfs(2)` / `sysctl` / `IOKit` / `lstat` / `Foundation` APIs |
| **Explicit Administrator Approval** | Installing/updating/resyncing/uninstalling LaunchDaemons and root-owned `/usr/local/libexec/macguard-helper` (`0755 root:wheel`), saving watchdog policy or Webhook/Heartbeat `0600` secrets, toggling/erasing Spotlight (`mdutil`), thinning APFS local snapshots (`tmutil`), applying AC-only 24×7 `pmset -c` power hardening, enabling Closed-Display Mode | Native macOS authorization prompt per user-initiated action |

### Key Safety Guarantees

- **No silent termination of user apps**: Watchdog only restarts the three explicitly configured macOS system daemons (`fseventsd`, `mds`, `mds_stores`) after a recheck delay and per-daemon cooldown. Sustained high-memory (`phys_footprint`) alerts and runaway user processes are strictly alert-only (`WindowServer` is always read-only); user processes are only signaled when you click **End**.
- **No CLI `argv` or secret leakage**: Process memory attribution uses executable basenames only (never `argv`), and read-only audits (`lstat` + CLI `doctor`) never open or read `.webhook` or `.heartbeat` secret files.
- **Protected Webhook & Heartbeat secrets**:
  - Webhook and Heartbeat URLs must start with `https://` (no HTTP, no redirects in Swift clients).
  - Webhook and Heartbeat URLs are **never** stored in `UserDefaults`.
  - Saved credentials are written exclusively to `/usr/local/etc/macguard-watchdog.webhook` and `/usr/local/etc/macguard-watchdog.heartbeat` owned by `root:wheel` with mode `0600`.
  - Background curl delivery passes secret URLs via a private file descriptor (`/dev/fd/3`) rather than command-line arguments so tokens are never exposed in `ps`.
- **Read-only remote reachability & security posture audits**: MacGuard inspects Remote Login (SSH), Screen Sharing (VNC), SIP, Gatekeeper, and Application Firewall strictly via local macOS system tools (`launchctl print`, `csrutil`, `spctl`, `socketfilterfw`) without probing network ports or mutating sharing/security settings.
- **Root helper isolation (zero local privilege escalation)**: Root LaunchDaemons never execute binaries inside `/Applications/MacGuard.app`. Instead, MacGuard atomically installs an immutable copy of the headless binary to `/usr/local/libexec/macguard-helper` (`0755 root:wheel`, symlink-refused) and audits its SHA-256 hash. Its internal root subcommands (`clamshell-guard`, `sample-daemons`) enforce `geteuid() == 0` immediately and refuse non-root execution with exit code `4`.
- **Zero third-party dependencies**: No external Swift packages, analytics SDKs, crash reporters, or background update telemetry.

## System Files Created or Modified

When you install the optional background LaunchDaemon or enable Closed-Display Mode, MacGuard manages only these files:

- `/Library/LaunchDaemons/io.github.macguard.watchdog.plist`
- `/usr/local/libexec/macguard-watchdog.sh`
- `/usr/local/libexec/macguard-helper` (`0755 root:wheel`, headless native `libproc`/IOKit helper backing `sample-daemons` and event-driven `clamshell-guard`)
- `/usr/local/etc/macguard-watchdog.conf`
- `/usr/local/etc/macguard-watchdog.webhook` (`0600`, only if Webhook alerts are configured)
- `/usr/local/etc/macguard-watchdog.heartbeat` (`0600`, only if Dead-Man's Switch Heartbeat is configured)
- `/var/log/macguard-watchdog.log`
- `/var/run/macguard-watchdog/` (ephemeral runtime state: `0644` atomic `state.json` daemon metrics snapshot, cooldown timestamps, and boot notification marker)
- `/Library/LaunchDaemons/io.github.macguard.clamshell.plist` (zero-polling event-driven safety guard invoking `/usr/local/libexec/macguard-helper clamshell-guard`, only present while Closed-Display Mode is enabled)
- `/usr/local/libexec/macguard-clamshell.sh` (legacy pre-v1.2 polling script, automatically removed on upgrade, Closed-Display toggle, or uninstall)
- `/usr/local/bin/macguard` (optional user-created symlink to `/Applications/MacGuard.app/Contents/MacOS/macguard-cli`; removed during uninstall only if it points into `/Applications/MacGuard.app/`)

User UI preferences are stored in standard macOS `UserDefaults` under the bundle identifier `io.github.macguard.app`.

## Complete Manual Uninstall (CLI)

If you uninstalled `MacGuard.app` directly (without first clicking **Preferences → Daemon Service → Uninstall**), you can remove every host artifact and restore normal sleep cleanly in one step:

```bash
sudo pmset -a disablesleep 0 2>/dev/null || true
sudo launchctl bootout system/io.github.macguard.clamshell 2>/dev/null || true
sudo launchctl bootout system/io.github.macguard.watchdog 2>/dev/null || true
sudo rm -f \
  /Library/LaunchDaemons/io.github.macguard.clamshell.plist \
  /usr/local/libexec/macguard-clamshell.sh \
  /usr/local/libexec/macguard-helper \
  /Library/LaunchDaemons/io.github.macguard.watchdog.plist \
  /usr/local/libexec/macguard-watchdog.sh \
  /usr/local/etc/macguard-watchdog.conf \
  /usr/local/etc/macguard-watchdog.webhook \
  /usr/local/etc/macguard-watchdog.heartbeat \
  /var/run/macguard-watchdog/state.json \
  /var/log/macguard-watchdog.log \
  /var/log/macguard-clamshell.stdout.log \
  /var/log/macguard-clamshell.stderr.log
if [ -L /usr/local/bin/macguard ]; then
  case "$(readlink /usr/local/bin/macguard)" in
    /Applications/MacGuard.app/*) sudo rm -f /usr/local/bin/macguard ;;
  esac
fi
sudo rm -rf /var/run/macguard-watchdog /Applications/MacGuard.app
defaults delete io.github.macguard.app 2>/dev/null || true
```
