# MacGuard (`AGENTS.md`)

Zero-dependency SwiftUI menu bar guardian (Swift 5.9+, macOS 13+) for 24×7 Macs.

## Commands & Verification
- **Tests & build**: `swift test` (`make test`; single test: `swift test --filter <TestName>`) compiles only `MacGuardCore` + `MacGuardTests` — also run `swift build` (`make build`) after `Sources/MacGuardCore/` or `Sources/MacGuard/` edits to typecheck the `MacGuard` executable. Put privileged shell logic in pure `internal static` builders on `GuardService` with `bash -n` + invariant tests in `Tests/MacGuardTests/MacGuardCoreTests.swift`.
- **Shell lint**: `bash -n scripts/package-app.sh Sources/MacGuardCore/Resources/*.sh` after any `.sh` edit.
- **Packaging**: Run `./scripts/package-app.sh` (`make app`; release build, icon, sign, `codesign --verify --deep --strict`) only for `Package.swift`, `Sources/MacGuard/`, `scripts/`, `assets/`, or `Sources/MacGuardCore/Resources/` edits; use `UNIVERSAL=1 ./scripts/package-app.sh` (`make app-universal`) to mirror CI (`arm64 + x86_64`).
- **Discipline**: Keep diffs minimal (no unrequested refactors/docs/tests); run targeted tests once and full suite once at finish; trust live code over stale docs and note drift; never run `git commit`, `git push`, `sudo`, `make install` (kills `MacGuard` & overwrites `/Applications/MacGuard.app`), or LaunchDaemon scripts without explicit user authorization.

## Domain & Product Invariants
- **Zero deps & macOS 13+**: Keep `Package.swift` free of external packages (Apple frameworks only); guard macOS 14+ APIs (e.g., `NSBezierPath.cgPath`) with `#available`.
- **Never auto-kill user apps**: Auto-restarts apply only to `fseventsd`, `mds`, and `mds_stores` (recheck delay + cooldown); user processes end only on explicit **End** click (`GuardService.terminateUserProcess`).
- **Compact bilingual UI**: Preserve `LSUIElement`, pure AppKit `NSStatusItem` + lazy `NSPopover` (`StatusBarController`, `contentViewController = nil` when closed), and fixed `340×540` popover (zero width jitter); update both EN and ZH-Hans in `Sources/MacGuard/L10n.swift` for every UI copy change.
- **24×7 Host Readiness & "Apply All"**: Every new actionable readiness item MUST wire all four layers:
  1. Live read in `GuardService.readHostPowerStatus()` / `collectSnapshot()` → `HostPowerStatus` / `GuardStatusSnapshot`.
  2. Inline row action + `needsAnyHostAction` gate in `PopoverContentView.hostReadinessCard`, plus count in `GuardViewModel.hostReadinessProgress`.
  3. Single-admin-prompt path via `GuardViewModel.applyAllHost24x7Settings()` → `GuardService.applyAllHost24x7Readiness(...)` / `buildApplyAllHost24x7Script(...)`; isolate MDM/hardware-restricted steps with `MACGUARD_*=OK|FALLBACK|NEEDS_AC` markers so one restricted step never blocks siblings.
  4. **Security boundary**: Security-degrading controls (e.g., FileVault) stay informational (`.info`, never `.warning`) — excluded from `passed/total` and `Apply All`.

## Privilege & Safety Redlines
- **Traversable dirs before `umask 077`**: Never `mkdir -p` shared dirs (`/usr/local`, `/usr/local/libexec`, `/usr/local/etc`, log dirs) under `umask 077` (creates `0700 root:wheel`, breaking non-root `MacGuard.app`). Always call `GuardService.buildEnsureTraversableDirectoriesLines(...)` (`umask 022` → symlink guard → `mkdir -p` → `chmod a+rX` → `umask 077`) before `mktemp` or `0600` secrets.
- **Bag-safe power overrides**: Any persistent sleep override (e.g., `pmset -a disablesleep 1`) MUST pair with root LaunchDaemon `io.github.macguard.clamshell` invoking `/usr/local/libexec/macguard-helper clamshell-guard` (`0755 root:wheel`, zero-polling `IOPSNotificationCreateRunLoopSource` + Darwin thermal `notify_register_dispatch`, `KeepAlive = { SuccessfulExit = false }`, no `StartInterval`) restoring `disablesleep 0` in `<10ms` on AC unplug, critical discharging battery, or severe thermal throttling without UI (thresholds in `Sources/MacGuardCore/ClamshellEventGuard.swift` + `io.github.macguard.clamshell.plist`).
- **Clean reversibility**: Revert/remove every root LaunchDaemon, helper binary (`/usr/local/libexec/macguard-helper`), helper/legacy script (`macguard-clamshell.sh`), state file (`/var/run/macguard-watchdog/state.json`), log, secret (`.webhook`, `.heartbeat`), `/usr/local/bin/macguard` app symlink, or `pmset` override in `GuardService.uninstallDaemon()` and mirror in `SECURITY.md`.
- **Secret hygiene**: Never put Webhook or Heartbeat URLs in `UserDefaults` or secrets/privileged scripts in `argv` (`ps`-visible). Install secrets `0600 root:wheel` (`/usr/local/etc/macguard-watchdog.webhook`, `/usr/local/etc/macguard-watchdog.heartbeat`), pass URLs to `curl` via FD 3 (`--config /dev/fd/3`), pipe AppleScript via `osascript -` stdin, and enforce `https://`-only + no redirects (`WebhookNotifier`, `HeartbeatNotifier`).
- **Companion CLI APFS naming & signing**: Keep the SwiftPM CLI product/binary named `macguard-cli` (`Sources/MacGuardCLI`) — never `macguard` — so it does not collide with `MacGuard` on case-insensitive macOS APFS inside `.build/` or `MacGuard.app/Contents/MacOS/`. Always codesign nested `Contents/MacOS/macguard-cli` BEFORE signing `MacGuard.app`, and verify `lipo` slices for both binaries in `scripts/package-app.sh`, `ci.yml`, and `release.yml`.
- **Bundled resource sync**: `GuardService.locateBundledResource` checks `Bundle.main` before `Bundle.module` for `.app` bundles; adding/renaming files in `Sources/MacGuardCore/Resources/` MUST sync `scripts/package-app.sh` (copy list + `chmod +x` for `.sh`) and `bash -n` lines in `.github/workflows/ci.yml` and `.github/workflows/release.yml`.

## Progressive Disclosure Map
- `SECURITY.md`: privilege matrix, host file inventory, manual CLI uninstall — update on root file, LaunchDaemon, `pmset`, or secret path changes.
- `CONTRIBUTING.md`: dev commands & PR checklist — update when build/test gates change.
- `README.md` & `README.zh-CN.md`: feature matrix, file tree, install guide — update on user-visible feature or bundled file changes.
- `CHANGELOG.md`: release history — update when cutting a release.
