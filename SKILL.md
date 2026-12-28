---
name: macguard-cli
description: Read-only macOS host health, telemetry, and 24x7 readiness diagnostics via `macguard` (`macguard-cli`). Use when inspecting CPU, RAM/Swap pressure, disk space, runaway processes, watchdog/clamshell LaunchDaemon sync, or OS security posture on a Mac host. Do not use for privileged writes or changing `pmset`/LaunchDaemons (use MacGuard.app).
---

# MacGuard CLI (`macguard` / `macguard-cli`)

Bundled binary: `/Applications/MacGuard.app/Contents/MacOS/macguard-cli` (optional symlink `/usr/local/bin/macguard`).

## Core Contract

- **100% read-only**: Never modifies `pmset`, LaunchDaemons, Spotlight, or user processes, and never reads `.webhook` / `.heartbeat` secret contents (metadata-only `lstat`).
- **Offline self-discovery**: Do not guess flags or output keys. Run `macguard schema <cmd>` (`status`, `doctor`, `version`, `schema`) for the authoritative offline JSON contract (`<5ms`, zero network).
- **Compact JSON by default in JSON mode**: Pass `--json` or set `MACGUARD_OUTPUT=json` for single-line compact UTF-8 JSON on `stdout` (zero ANSI). Use `--pretty` only for human debugging and `--human` to force prose when `MACGUARD_OUTPUT=json` is set.
- **Structured errors**: In JSON mode, usage/internal errors write a single-line JSON error envelope to `stderr` (`stdout` is strictly 0 bytes) with `code`, `hint`, and `nextCommand`.

## Exit Codes & Harness Compatibility

| Exit | Meaning | Notes |
| --- | --- | --- |
| `0` | Healthy (or any completed probe with `--exit-zero`) | Valid JSON on `stdout` |
| `10` | Warning (attention recommended) | **Still emits complete valid JSON on `stdout`** |
| `11` | Critical (immediate attention required) | **Still emits complete valid JSON on `stdout`** |
| `2` | CLI usage error or unknown `--fields` key | Single-line JSON error on `stderr`, 0 bytes `stdout` |
| `1` | Internal CLI error | Single-line JSON error on `stderr`, 0 bytes `stdout` |

If your tool harness treats non-zero exit codes as execution failure, append **`--exit-zero`**: the process exits `0` while JSON `overallHealth`, `exitCode`, and `warnings[]` remain accurate.

## Recommended Narrow `--fields` Workflows

Always project only the top-level fields you need to save context tokens (unknown field names fail fast with Exit `2` and closest-match hints):

```bash
# Quick health + warnings triage
macguard status --json --fields overallHealth,exitCode,memoryPressure,warnings --exit-zero

# Memory & runaway process check
macguard status --json --fields memoryPressure,topMemoryConsumers,runawayProcesses --exit-zero

# 24x7 readiness + daemon SHA-256/POSIX audit
macguard doctor --json --fields overallHealth,readinessSummary,warnings,artifactAudit --exit-zero

# Inspect exact options and valid --fields offline
macguard schema status
macguard schema doctor
```
