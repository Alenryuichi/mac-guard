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
| **Standard User (No Admin)** | CPU/RAM/Swap/Network/Disk/Battery telemetry, Uptime, Thermal state, Keep Awake (`IOPMAssertion`), Runaway process detection, ending current-user processes, reading logs, UI preferences | Native Mach / `sysctl` / `IOKit` / `Foundation` APIs |
| **Explicit Administrator Approval** | Installing/updating/uninstalling LaunchDaemon, saving watchdog policy or Webhook config, toggling/erasing Spotlight (`mdutil`), thinning APFS local snapshots (`tmutil`), applying AC 24×7 `pmset` power settings | Native macOS authorization prompt per user-initiated action |

### Key Safety Guarantees

- **No silent termination of user apps**: Watchdog only restarts the three explicitly configured macOS system daemons (`fseventsd`, `mds`, `mds_stores`) after a recheck delay and per-daemon cooldown. User processes are only signaled when you click **End**.
- **Protected Webhook secrets**:
  - Webhook URLs must start with `https://`.
  - Webhook URLs are **never** stored in `UserDefaults`.
  - Saved webhooks are written exclusively to `/usr/local/etc/macguard-watchdog.webhook` owned by `root:wheel` with mode `0600`.
  - Background curl delivery passes the URL via a private file descriptor rather than command-line arguments so it is not exposed in `ps`.
- **Zero third-party dependencies**: No external Swift packages, analytics SDKs, crash reporters, or background update telemetry.

## System Files Created or Modified

When you install the optional background LaunchDaemon, MacGuard manages only these files:

- `/Library/LaunchDaemons/io.github.macguard.watchdog.plist`
- `/usr/local/libexec/macguard-watchdog.sh`
- `/usr/local/etc/macguard-watchdog.conf`
- `/usr/local/etc/macguard-watchdog.webhook` (`0600`, only if Webhook alerts are configured)
- `/var/log/macguard-watchdog.log`
- `/var/run/macguard-watchdog/` (ephemeral runtime state: cooldown timestamps and boot notification marker)

User UI preferences are stored in standard macOS `UserDefaults` under the bundle identifier `io.github.macguard.app`.

## Complete Manual Uninstall (CLI)

If you uninstalled `MacGuard.app` directly (without first clicking **Preferences → Daemon Service → Uninstall**), you can remove every host artifact cleanly in one step:

```bash
sudo launchctl bootout system/io.github.macguard.watchdog 2>/dev/null || true
sudo rm -f \
  /Library/LaunchDaemons/io.github.macguard.watchdog.plist \
  /usr/local/libexec/macguard-watchdog.sh \
  /usr/local/etc/macguard-watchdog.conf \
  /usr/local/etc/macguard-watchdog.webhook \
  /var/log/macguard-watchdog.log
sudo rm -rf /var/run/macguard-watchdog /Applications/MacGuard.app
defaults delete io.github.macguard.app 2>/dev/null || true
```
