# Changelog

All notable changes to **MacGuard** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.0] - 2026-12-28

### Added
- **MacBook Closed-Display Mode & 15s Root Bag-Safety Guard**: Keeps plugged-in MacBooks awake lid-shut without an external display (`pmset -a disablesleep 1`) paired with an on-demand `io.github.macguard.clamshell` root LaunchDaemon that automatically restores normal sleep (`disablesleep 0`) within 15s on AC unplug, critical discharging battery (`<= 15%`), or severe thermal throttling (`CPU_Speed_Limit <= 50%`), integrated into **Apply All 24×7 Settings** and `uninstallDaemon()`.
- **Daemon Script Version Sync & POSIX Permission Audit**: Compares bundled watchdog and clamshell scripts/plists against installed host paths using CryptoKit SHA-256 and runs a read-only `lstat` POSIX audit (symlink refusal, `root:wheel` ownership, traversable `0755` directories, and metadata-only `0600` checks on `.webhook`/`.heartbeat`). Surfaces a sync/repair row on the **24×7 Host** tab only when installed & drift/anomaly is detected, and integrates atomic resync into **Apply All 24×7 Settings**.
- **24×7 AC `pmset -c` Hardening & Read-Only Remote Access Audit**: Extends AC-only power readiness with supported `standby 0`, `autopoweroff 0`, `ttyskeepawake 1`, and `tcpkeepalive 1` hardening (graceful per-flag fallback, never touching battery `-b` or `displaysleep`), plus a read-only `.info` audit of Remote Login (SSH) and Screen Sharing (VNC) via `launchctl print`.
- **Optional Dead-Man's Switch External Heartbeat**: Adds Healthchecks.io, Uptime Kuma, and Custom HTTPS heartbeat pings at the end of every watchdog cycle (`--test-heartbeat` supported), stored strictly in root-only `0600` `/usr/local/etc/macguard-watchdog.heartbeat` and delivered via FD 3 (`--config /dev/fd/3`) with zero `ps` argv exposure.
- **Darwin `phys_footprint` High-Memory Leak Detection & Swap Attribution**: Detects sustained high-memory processes using `proc_pid_rusage` (`RUSAGE_INFO_V4`) + `kern.memorystatus_vm_pressure_level` (gracefully falling back to RSS on `EPERM` for `WindowServer`), surfaced with a `High Mem` / `高内存` badge (alert-only; never auto-kills user apps or `WindowServer`) and sanitized basename-only top-3 Swap attribution.
- **Bundled Read-Only Companion CLI (`macguard-cli`)**: Headless Universal (`arm64` + `x86_64`) Agent-Only CLI packaged inside `MacGuard.app/Contents/MacOS/macguard-cli` offering `status`, `doctor`, `version` (`1.1.0`), and offline `schema` with compact single-line JSON by default in JSON mode (`--json` / `MACGUARD_OUTPUT=json`), `--pretty`, `--human`, strict `--fields` top-level projection, `--exit-zero` harness compatibility alongside deterministic exit codes (`0`/`10`/`11`/`2`/`1`), telemetry float rounding, structured `stderr` JSON error envelopes with Damerau-Levenshtein closest-match suggestions, `CLIReadinessCheck.hint` + top-level `warnings[]`, untrusted OS string sanitization (ANSI CSI/OSC, C0/C1, BiDi, Unicode Tags), OS security posture checks, metadata-only artifact inspection, and a Tier-1 `SKILL.md`.

## [1.0.1] - 2026-12-28

### Fixed
- **Fresh Mac Watchdog Directory Permissions**: Create and self-heal `/usr/local/libexec` and `/usr/local/etc` under `umask 022` + `chmod a+rX` before tightening to `umask 077` for staging files and `0600` webhook secrets, preventing `Permission denied` (`0700`) status misdetection by the non-root menu bar app on Macs without pre-existing `/usr/local/libexec`.

### Added
- **One-Click "Apply All 24×7 Settings"**: Combines pending AC power policy (`pmset`), watchdog install/update, disabling automatic macOS update reboots, and Login Item registration (`SMAppService`) into a single action and single administrator authorization prompt while leaving FileVault encryption untouched.
- **24×7 Host Inline Quick Actions & Guided Fallback**: Added inline **Install** / **Enable** actions for Watchdog & Login Item and one-click **Disable** for Auto macOS Update Reboots (`AutomaticallyInstallMacOSUpdates = false`) with readback verification and automatic Software Update Settings guidance when restricted by macOS/MDM.

## [1.0.0] - 2026-12-25

### Added
- **Native macOS 13+ SwiftUI Menu Bar Guardian (`LSUIElement`)** with zero external dependencies and Braun-inspired `24|7` visual design.
- **Restrained Menu Bar Telemetry**: Dynamic `24` status badge with live health LED, monospaced `CPU%`, optional `RAM%`, and live `↑↓` network speed.
- **System, Thermal, Uptime & Battery Telemetry**: 2-second Mach/sysctl/IOKit sampling for CPU (User/Sys), RAM, Swap, system uptime (`kern.boottime`), thermal throttling badge (`ProcessInfo.thermalState`), and MacBook battery health/temperature alerts.
- **Rootless Keep Awake**: Instant `Off` / `AC` / `Always` toggle via `IOPMAssertion`, optional display sleep, and configurable battery floor protection.
- **24×7 Host Readiness Tab**: Audits AC `pmset` policy, FileVault pre-boot lock awareness, automatic macOS update reboots, watchdog/login readiness, all-volume disk space, APFS local snapshots (`tmutil thinlocalsnapshots`), and per-volume Spotlight indexing (`mdutil`), with one-click AC 24×7 power optimization.
- **Automated LaunchDaemon Watchdog (`io.github.macguard.watchdog`)**: Single-pass 5-minute inspection for overgrown or `stuck` `fseventsd`, `mds`, and `mds_stores` with recheck delay, per-daemon cooldown, and post-reboot notification (`NOTIFY_ON_BOOT=1`).
- **Runaway Process Alerts**: Surfaces sustained high-CPU or `stuck` processes only when detected, with safe one-click **End** for current-user processes.
- **Secure Remote Webhook Alerts**: Supports Feishu / Lark, Slack, Discord, and Generic JSON over HTTPS, stored exclusively in root-only `0600` host config.
- **Full Bilingual Support**: Live English and Simplified Chinese hot-switching synced between UI and watchdog notifications (`LANGUAGE=en|zh`).
- **Universal macOS Release Packaging**: Supports Universal (`arm64` + `x86_64`) builds, `SHA256SUMS.txt`, and GitHub Actions CI & Release automation.
