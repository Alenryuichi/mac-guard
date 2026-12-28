# Contributing to MacGuard

Thanks for your interest in contributing to **MacGuard**!

## Design Principles

Before opening a pull request, please keep MacGuard's core invariants in mind:

1. **Zero external dependencies**: Keep `Package.swift` free of third-party Swift packages. Prefer native Apple frameworks (`Foundation`, `SwiftUI`, `AppKit`, `IOKit`, `ServiceManagement`).
2. **Never auto-kill user apps**: Automated remediation is strictly limited to configured macOS system daemons (`fseventsd`, `mds`, `mds_stores`) with recheck + cooldown safeguards.
3. **Strict privilege separation**: Daily telemetry, Keep Awake (`IOPMAssertion`), and UI must run unprivileged. Only explicit host-changing actions should request macOS administrator approval.
4. **High-ROI 24×7 focus**: Keep the UI calm, compact (`340×540`), and free of clutter. Every indicator should help keep an always-on Mac healthy and recoverable.
5. **macOS 13+ compatibility**: Avoid macOS 14+-only APIs (such as `NSBezierPath.cgPath`) without availability checks.
6. **"Apply All" completeness**: Every new actionable 24×7 Host readiness feature must be wired into both its inline row action and the unified **Apply All 24×7 Settings** single-prompt flow (see [AGENTS.md](AGENTS.md)).

## Local Development

```bash
# Run unit tests
make test

# Validate shell scripts
bash -n scripts/package-app.sh Sources/MacGuardCore/Resources/macguard-watchdog.sh Sources/MacGuardCore/Resources/macguard-clamshell.sh

# Build and launch locally
make run

# Package a Universal (arm64 + x86_64) build
make app-universal
```

## Pull Request Checklist

- [ ] `make test` passes with zero failures (add unit tests in `Tests/MacGuardTests/` for core logic changes).
- [ ] `bash -n` passes on all `.sh` scripts.
- [ ] `make app` builds and passes `codesign --verify --deep --strict`.
- [ ] Any new actionable 24×7 host readiness check is integrated into **Apply All 24×7 Settings**, `uninstallDaemon()` cleanup, and [SECURITY.md](SECURITY.md).
- [ ] Both English and Simplified Chinese strings in `Sources/MacGuard/L10n.swift` are updated for any UI copy change.
- [ ] No hardcoded personal paths, hostnames, volume names, or secrets in code, tests, or screenshots.
