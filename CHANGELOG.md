# Changelog

All notable changes to **MacGuard** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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
