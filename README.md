<div align="center">
  <img src="assets/AppIconPreview.png" width="120" height="120" alt="MacGuard App Icon" />

  <h1>MacGuard</h1>

  <p>
    <strong>Keep your 24/7 Mac &amp; AI agent host alive, fast, and self-healing.</strong><br />
    A minimalist, zero-dependency native SwiftUI menu bar guardian for macOS 13+.
  </p>

  <p>
    <a href="https://github.com/Alenryuichi/mac-guard/actions/workflows/ci.yml"><img src="https://github.com/Alenryuichi/mac-guard/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
    <a href="https://github.com/Alenryuichi/mac-guard/releases/latest"><img src="https://img.shields.io/github/v/release/Alenryuichi/mac-guard?label=Release&color=0969DA" alt="Latest Release" /></a>
    <a href="https://www.apple.com/macos/"><img src="https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white" alt="macOS 13+" /></a>
    <a href="https://swift.org/"><img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white" alt="Swift 5.9+" /></a>
    <a href="#architecture--security"><img src="https://img.shields.io/badge/dependencies-0-2EA043" alt="Zero Dependencies" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-0969DA" alt="MIT License" /></a>
  </p>

  <p>
    <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
  </p>
</div>

<p align="center">
  <img src="assets/screenshot-hero.png" width="100%" alt="MacGuard UI: Light Overview, Dark Overview, and 24x7 Host Readiness" />
</p>

---

MacGuard lives quietly in your macOS menu bar (`LSUIElement`), built for developers, creators, and always-on Mac mini / Mac Studio / plugged-in MacBook hosts. Written in pure Swift with zero third-party packages.

## Why MacGuard?

Always-on Macs running builds, Docker, Git worktrees, or 24/7 AI coding agents fail in predictable ways that generic system monitors only show *after* your machine freezes:

- **Filesystem & Spotlight daemon storms**: High-churn builds and agent workspaces drive `fseventsd`, `mds`, and `mds_stores` into multi-gigabyte memory leaks or `stuck` kernel waits that lock up the entire UI. MacGuard watches them every 5 minutes, verifies sustained anomalies, and cleanly restarts only the offending system daemon.
- **Silent sleep & midnight reboots**: Plugged-in Macs fall asleep, drop SSH/agent sessions, or reboot overnight for macOS updates. MacGuard combines rootless Keep Awake (`IOPMAssertion`), a 24×7 Host readiness audit (`pmset`, FileVault, auto-update reboots), and automatic post-reboot Webhook alerts (`NOTIFY_ON_BOOT=1`).
- **Invisible disk & APFS traps**: Local Time Machine APFS snapshots and external build-drive Spotlight indexes silently consume SSD space. MacGuard tracks real non-purgeable free space across every mounted volume, thins snapshots safely in one click, and lets you toggle or purge Spotlight per drive.

## Feature Matrix

| Capability | What It Does | Privileges |
| --- | --- | --- |
| **Restrained Menu Bar Telemetry** | Pure AppKit `NSStatusItem` + cached `@2x` Braun `24` badge with live health LED + deduplicated monospaced `CPU%`, optional `RAM%`, and live `↑↓` network speed. Truly lazy `NSPopover` (zero SwiftUI view tree in RAM when closed), screen-sleep/lock pause, no Dock icon. | Standard user |
| **System, Thermal, Uptime & Battery** | Ultra-light Mach/`sysctl`/`statfs(2)`/IOKit sampling (zero CacheDelete XPC on fast ticks, cached `kern.boottime` & `AppleSmartBattery` handle, timer coalescing tolerance) for CPU (User/Sys), RAM, Swap, uptime, thermal throttling badge, and MacBook battery health/temperature alerts. | Standard user |
| **Rootless Keep Awake & Closed-Display Mode** | Instant 3-way toggle (`Off` / `AC` / `Always`) via native `IOPMAssertion` + event-driven `IOPSNotificationCreateRunLoopSource`, optional display sleep, battery floor protection (15% / 20% / 30%), plus optional MacBook **Closed-Display Mode** (`pmset -a disablesleep 1`) backed by a zero-polling `<10ms` event-driven root safety guard (`/usr/local/libexec/macguard-helper clamshell-guard`) that auto-restores sleep immediately on AC unplug, critical battery drain, or severe overheating. | User / Admin for Closed-Display |
| **24×7 Host Readiness & One-Click Apply All** | Dedicated **24×7 Host** tab auditing AC-only `pmset -c` hardening (`sleep`/`disksleep`/`womp`/`standby`/`autopoweroff`/`ttyskeepawake`/`tcpkeepalive`), watchdog & login item, installed daemon SHA-256 sync & POSIX audit, automatic macOS update reboots, MacBook Closed-Display Mode, FileVault, and read-only SSH/Screen Sharing status — with **Apply All 24×7 Settings** completing all pending actionable items in a single admin prompt (never alters FileVault or remote sharing services). | Admin on apply |
| **Daemon Watchdog, Reboot Alerts & Heartbeat** | Runs silently every 5 minutes to clean overgrown or `stuck` `fseventsd`, `mds`, and `mds_stores` (with recheck + cooldown), sends post-reboot alerts (`NOTIFY_ON_BOOT=1`), and optionally pings an external dead-man's-switch Heartbeat (Healthchecks.io / Uptime Kuma / Custom HTTPS, `0600` secret). | Admin on install/save |
| **All-Volume Disk & APFS Snapshots** | Monitors real non-purgeable free space across `/` and all mounted writable external volumes, detects APFS local snapshots (`tmutil`), and offers safe one-click snapshot thinning without touching user files. | Admin on thin |
| **Runaway CPU, Stuck & High-Memory Alerts** | Surfaces sustained high-CPU, `stuck`, or Darwin `phys_footprint` high-memory leak processes only when detected (zero UI noise normally; `WindowServer` strictly read-only), offering a safe one-click **End** action for current-user processes and sanitized top-3 Swap attribution (no `argv`). | Standard user |
| **Per-Volume Spotlight Control** | Toggle Spotlight indexing on every local/external drive, erase/rebuild index caches (`mdutil -E`), and protect `/` with inline confirmation guards. | Admin on change |
| **Remote Webhook Alerts** | Sends structured alerts to **Feishu / Lark**, **Slack**, **Discord**, or **Generic JSON** webhooks over HTTPS, with one-click clipboard paste and connectivity tests (including saved `0600` host webhooks). | Admin on save |
| **Bundled Read-Only Companion CLI** | Headless Agent-ready `macguard-cli` bundled inside `MacGuard.app/Contents/MacOS/macguard-cli` (`status`, `doctor`, `version`, offline `schema`), defaulting to compact single-line JSON in JSON mode (`--json` / `MACGUARD_OUTPUT=json`), with `--pretty`, `--human`, `--fields` projection, `--exit-zero`, structured stderr JSON errors, IPI sanitization, and deterministic exit codes (`0`/`10`/`11`/`2`/`1`). | Standard user |
| **Bilingual UI & Watchdog** | Native English and Simplified Chinese (`Follow System` / `English` / `简体中文`) with live hot-switching and synced daemon notification/webhook language (`LANGUAGE=en\|zh`). | Standard user |

## Architecture & Security

MacGuard is structured as a pure Swift Package (`MacGuardCore` library + `MacGuard` SwiftUI app) with **zero external dependencies**:

```text
mac-guard/
├── Package.swift
├── Makefile
├── AGENTS.md
├── SKILL.md
├── LICENSE
├── SECURITY.md
├── CHANGELOG.md
├── CONTRIBUTING.md
├── README.md
├── README.zh-CN.md
├── .github/
│   ├── workflows/
│   │   ├── ci.yml                           # macOS CI: bash -n, swift test, Universal package
│   │   └── release.yml                      # Tag release: Universal zip + SHA256SUMS + GitHub Release
│   └── ISSUE_TEMPLATE/                      # Structured bug report & feature request forms
├── assets/
│   ├── AppIconSource.png                    # Master 1024x1024 icon artwork (Braun 24/7 split-flap motif)
│   ├── AppIconPreview.png                   # Rendered macOS HIG squircle icon preview
│   ├── screenshot-hero.png                  # Light/Dark Overview & 24x7 Host UI showcase (EN)
│   └── screenshot-hero-zh.png               # Light/Dark Overview & 24x7 Host UI showcase (ZH)
├── scripts/
│   ├── generate-icon.swift                  # Applies macOS HIG squircle mask & builds multi-size AppIcon.icns
│   └── package-app.sh                       # Release build, icon generation, Info.plist, xattr clean & codesign
├── Sources/
│   ├── MacGuardCore/                        # Pure core: telemetry, libproc/IOKit inspectors, KeepAwake, Webhook, Heartbeat, event-driven clamshell guard
│   │   ├── Models.swift
│   │   ├── SystemMetricsCollector.swift
│   │   ├── NativeProcessInspector.swift
│   │   ├── ClamshellEventGuard.swift
│   │   ├── KeepAwakeController.swift
│   │   ├── WebhookNotifier.swift
│   │   ├── HeartbeatSupport.swift
│   │   ├── HostHardeningAndSync.swift
│   │   ├── MemoryPressureMonitor.swift
│   │   ├── HostDiagnostics.swift
│   │   ├── GuardService.swift
│   │   └── Resources/
│   │       ├── macguard-watchdog.sh
│   │       ├── macguard-watchdog.conf
│   │       ├── io.github.macguard.watchdog.plist
│   │       └── io.github.macguard.clamshell.plist
│   ├── MacGuardCLI/                         # Headless companion CLI (`macguard-cli`) & root helper (`macguard-helper`)
│   │   └── MacGuardCLIMain.swift
│   └── MacGuard/                            # Native macOS 13+ AppKit NSStatusItem + lazy SwiftUI NSPopover UI
│       ├── MacGuardApp.swift
│       ├── StatusBarController.swift
│       ├── L10n.swift
│       ├── GuardViewModel.swift
│       ├── MenuBarLabelView.swift
│       ├── PopoverContentView.swift
│       └── SettingsSubView.swift
└── Tests/
    └── MacGuardTests/                       # Unit tests for MacGuardCore
```

### Security & Reliability Principles

- **Never kills user apps automatically**: Swap pressure, low disk space, and runaway user processes trigger warnings only; user processes are terminated only when you explicitly click **End**.
- **Strict privilege separation**: Telemetry, Keep Awake (`IOPMAssertion`), and UI run unprivileged. Native macOS administrator authorization is requested only for LaunchDaemon installation, policy writes, Spotlight changes, APFS snapshot thinning, Webhook storage, and AC 24×7 `pmset` power settings (`sleep`/`disksleep`/`womp`, plus `autorestart` on desktop Macs).
- **Hardened secret handling**: Webhook URLs must use `https://`, are **never** written to `UserDefaults`, and are saved exclusively to a root-owned `0600` host file. The UI clears the input field immediately after saving.
- **Anti-flap daemon restarts**: Before restarting an oversized `fseventsd` / `mds` / `mds_stores` process, the watchdog re-samples after a recheck delay and enforces a configurable per-daemon cooldown window.
- **Clean sleep assertion release**: `KeepAwakeController` releases all power assertions cleanly when switching modes, falling below battery floor, or quitting MacGuard.

See [SECURITY.md](SECURITY.md) for the complete privilege boundary table, host file inventory, and standalone CLI uninstall steps.

## Requirements

- **macOS 13.0 (Ventura)** or later (Apple Silicon & Intel Universal)
- For building from source: **Swift 5.9+** (Xcode 15+ or matching Command Line Tools)

## Quick Start: Install

### Option 1: Download Prebuilt Universal App (Recommended)

1. Download **`MacGuard-v*-universal.zip`** from the [Latest Release](https://github.com/Alenryuichi/mac-guard/releases/latest) (supports both Apple Silicon and Intel Macs).
2. Unzip and move `MacGuard.app` into `/Applications`.
3. **First launch (ad-hoc signed)**: Prebuilt releases are ad-hoc signed rather than Apple-notarized. Clear the download quarantine flag before launching so macOS Gatekeeper does not warn that the app is damaged:

```bash
xattr -cr /Applications/MacGuard.app && open /Applications/MacGuard.app
```

4. *(Optional)* Verify the download checksum with `SHA256SUMS.txt` from the release page:

```bash
shasum -a 256 -c SHA256SUMS.txt
```

### Option 2: Build from Source

```bash
git clone https://github.com/Alenryuichi/mac-guard.git
cd mac-guard

# Package and install directly to /Applications/MacGuard.app
make install && open /Applications/MacGuard.app
```

Other build targets:

```bash
make test           # Run unit tests
make build          # Debug build
make app            # Build release binary and package signed build/MacGuard.app
make app-universal  # Build Universal (arm64 + x86_64) build/MacGuard.app
make run            # Build and launch build/MacGuard.app
make clean          # Clean build artifacts
```

### Customizing Bundle ID, Version & Signing Identity

`scripts/package-app.sh` supports environment variable overrides for forks, enterprise distribution, or Developer ID notarization:

```bash
BUNDLE_ID="com.example.macguard" \
APP_VERSION="1.0.0" \
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
./scripts/package-app.sh
```

By default, `BUNDLE_ID` is `io.github.macguard.app` and `SIGN_IDENTITY` is `-` (ad-hoc local signing).

> **Note on Launch at Login**: `SMAppService.mainApp` requires MacGuard to be packaged and installed in `/Applications/MacGuard.app` (via `make install`).

## Watchdog Deployment Paths

When you click **Install Watchdog** inside MacGuard (prompting for macOS administrator authorization), the background daemon assets are installed to standard system locations:

| Purpose | Path |
| --- | --- |
| Watchdog script | `/usr/local/libexec/macguard-watchdog.sh` |
| Root native helper (`0755 root:wheel`) | `/usr/local/libexec/macguard-helper` |
| Watchdog policy config | `/usr/local/etc/macguard-watchdog.conf` |
| Webhook secret config (`0600`) | `/usr/local/etc/macguard-watchdog.webhook` |
| Heartbeat secret config (`0600`) | `/usr/local/etc/macguard-watchdog.heartbeat` |
| LaunchDaemon plist | `/Library/LaunchDaemons/io.github.macguard.watchdog.plist` |
| Runtime daemon metrics snapshot (`0644`) | `/var/run/macguard-watchdog/state.json` |
| Runtime log | `/var/log/macguard-watchdog.log` |
| Bundled companion CLI | `/Applications/MacGuard.app/Contents/MacOS/macguard-cli` |

To expose the companion CLI on your `PATH` (optional):

```bash
ln -sf /Applications/MacGuard.app/Contents/MacOS/macguard-cli /usr/local/bin/macguard

# Single-line compact JSON (or set MACGUARD_OUTPUT=json; use --pretty for indented JSON, --human for prose)
macguard status --json
macguard doctor --json
macguard version --json

# Offline self-describing contract (<5ms, zero network)
macguard schema
macguard schema doctor

# Narrow --fields projection + --exit-zero for strict agent harnesses
macguard status --json --fields overallHealth,exitCode,memoryPressure,warnings --exit-zero
macguard doctor --json --fields overallHealth,readinessSummary,warnings,artifactAudit --exit-zero
```

Exit codes: `0` (healthy, or any completed probe with `--exit-zero`), `10` (warning — stdout still emits valid JSON), `11` (critical — stdout still emits valid JSON), `2` (usage error / unknown `--fields` key, single-line JSON error on `stderr`), `1` (internal error). See [SKILL.md](SKILL.md) for the AI-agent quickstart contract.

To remove everything cleanly, open **Preferences → Daemon Service** and click **Uninstall**.

## Remote Webhook Alerts

MacGuard supports pushing background watchdog alerts to:

- **Feishu / Lark** (`feishu`)
- **Slack** (`slack`)
- **Discord** (`discord`)
- **Generic JSON** (`generic` — posts JSON payload containing `title`, `message`, and timestamp metadata)

### Setup

1. Open MacGuard → **Preferences** (gear icon) → **Webhook Alerts**.
2. Choose your **Provider**.
3. Paste your `https://` Webhook URL into the secure input field (or click **Paste**).
4. Click **Send Test** to verify delivery directly.
5. Click **Save Webhook** (prompts for admin approval to write the root-only `0600` file; the URL input is cleared on success and status switches to **Configured (0600)**).

Click **Clear** at any time to remove the host webhook configuration.

## Contributing & License

Contributions are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) and [CHANGELOG.md](CHANGELOG.md).

Released under the [MIT License](LICENSE). Copyright © 2026 MacGuard Contributors.
