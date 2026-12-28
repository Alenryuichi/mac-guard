import Darwin
import Foundation
import XCTest
@testable import MacGuardCore

final class ClamshellEventGuardTests: XCTestCase {

    // MARK: - 6 Core Safety Evaluation Scenarios

    func testSafetyEvaluatorAllowsChargingAt7PercentOnAC() {
        let input = ClamshellSafetyInput(
            isOnACPower: true,
            batteryPercent: 7,
            isDischarging: false,
            thermalPressureLevel: 0,
            cpuSpeedLimitPercent: 100
        )
        XCTAssertEqual(ClamshellEventGuard.evaluateSafety(input), .safe)
    }

    func testSafetyEvaluatorAllowsCharged100PercentOnAC() {
        let input = ClamshellSafetyInput(
            isOnACPower: true,
            batteryPercent: 100,
            isDischarging: false,
            thermalPressureLevel: 0,
            cpuSpeedLimitPercent: 100
        )
        XCTAssertEqual(ClamshellEventGuard.evaluateSafety(input), .safe)
    }

    func testSafetyEvaluatorDisarmsWhenUnpluggedAt95Percent() {
        let input = ClamshellSafetyInput(
            isOnACPower: false,
            batteryPercent: 95,
            isDischarging: true,
            thermalPressureLevel: 0,
            cpuSpeedLimitPercent: 100
        )
        XCTAssertEqual(ClamshellEventGuard.evaluateSafety(input), .disarm(.unplugged))
    }

    func testSafetyEvaluatorDisarmsOnWeakACChargerDischargingAt12Percent() {
        let input = ClamshellSafetyInput(
            isOnACPower: true,
            batteryPercent: 12,
            isDischarging: true,
            thermalPressureLevel: 0,
            cpuSpeedLimitPercent: 100
        )
        XCTAssertEqual(ClamshellEventGuard.evaluateSafety(input), .disarm(.lowBattery))
    }

    func testSafetyEvaluatorDisarmsOnCriticalThermalPressureLevel3() {
        let input = ClamshellSafetyInput(
            isOnACPower: true,
            batteryPercent: 100,
            isDischarging: false,
            thermalPressureLevel: 3,
            cpuSpeedLimitPercent: nil
        )
        XCTAssertEqual(ClamshellEventGuard.evaluateSafety(input), .disarm(.overheated))
    }

    func testSafetyEvaluatorDisarmsOnCPUSpeedLimit45Percent() {
        let input = ClamshellSafetyInput(
            isOnACPower: true,
            batteryPercent: 100,
            isDischarging: false,
            thermalPressureLevel: 1,
            cpuSpeedLimitPercent: 45
        )
        XCTAssertEqual(ClamshellEventGuard.evaluateSafety(input), .disarm(.overheated))
    }

    func testSafetyEvaluatorBoundaryConditions() {
        // Thermal level 2 (heavy) alone is not critical; level 4 (trapping/sleeping) is.
        XCTAssertEqual(
            ClamshellEventGuard.evaluateSafety(
                ClamshellSafetyInput(
                    isOnACPower: true,
                    batteryPercent: 80,
                    isDischarging: false,
                    thermalPressureLevel: 2,
                    cpuSpeedLimitPercent: 60
                )
            ),
            .safe
        )
        XCTAssertEqual(
            ClamshellEventGuard.evaluateSafety(
                ClamshellSafetyInput(
                    isOnACPower: true,
                    batteryPercent: 80,
                    isDischarging: false,
                    thermalPressureLevel: 4,
                    cpuSpeedLimitPercent: nil
                )
            ),
            .disarm(.overheated)
        )

        // Exact threshold boundaries: 15% discharging -> disarm, 16% -> safe.
        XCTAssertEqual(
            ClamshellEventGuard.evaluateSafety(
                ClamshellSafetyInput(
                    isOnACPower: true,
                    batteryPercent: 15,
                    isDischarging: true,
                    thermalPressureLevel: 0
                )
            ),
            .disarm(.lowBattery)
        )
        XCTAssertEqual(
            ClamshellEventGuard.evaluateSafety(
                ClamshellSafetyInput(
                    isOnACPower: true,
                    batteryPercent: 16,
                    isDischarging: true,
                    thermalPressureLevel: 0
                )
            ),
            .safe
        )

        // Exact CPU speed limit boundary: 50% -> disarm, 51% -> safe.
        XCTAssertEqual(
            ClamshellEventGuard.evaluateSafety(
                ClamshellSafetyInput(
                    isOnACPower: true,
                    batteryPercent: 90,
                    isDischarging: false,
                    thermalPressureLevel: 0,
                    cpuSpeedLimitPercent: 50
                )
            ),
            .disarm(.overheated)
        )
        XCTAssertEqual(
            ClamshellEventGuard.evaluateSafety(
                ClamshellSafetyInput(
                    isOnACPower: true,
                    batteryPercent: 90,
                    isDischarging: false,
                    thermalPressureLevel: 0,
                    cpuSpeedLimitPercent: 51
                )
            ),
            .safe
        )

        // Desktop Mac (AC power, no battery).
        XCTAssertEqual(
            ClamshellEventGuard.evaluateSafety(
                ClamshellSafetyInput(
                    isOnACPower: true,
                    batteryPercent: nil,
                    isDischarging: false,
                    thermalPressureLevel: 0
                )
            ),
            .safe
        )
    }

    // MARK: - Root Enforcement

    func testRootOnlyEntrypointsRefuseNonRootWithExit4() {
        guard geteuid() != 0 else {
            return
        }
        XCTAssertEqual(ClamshellEventGuard.runEventDrivenDaemon(), 4)
        XCTAssertEqual(ClamshellEventGuard.runSampleDaemonsCommand(writeStatePath: nil), 4)
    }

    // MARK: - LaunchDaemon Plist Validation

    func testClamshellLaunchDaemonPlistIsZeroPollingEventDriven() throws {
        let plistURL = try XCTUnwrap(
            Bundle.module.url(forResource: "io.github.macguard.clamshell", withExtension: "plist", subdirectory: "Resources")
                ?? Bundle.module.url(forResource: "io.github.macguard.clamshell", withExtension: "plist"),
            "Missing bundled io.github.macguard.clamshell.plist"
        )
        let data = try Data(contentsOf: plistURL)
        let rawObject = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let dict = try XCTUnwrap(rawObject as? [String: Any], "Plist root must be a dictionary")

        XCTAssertEqual(dict["Label"] as? String, "io.github.macguard.clamshell")
        XCTAssertEqual(
            dict["ProgramArguments"] as? [String],
            ["/usr/local/libexec/macguard-helper", "clamshell-guard"]
        )
        XCTAssertEqual(dict["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(dict["ThrottleInterval"] as? Int, 10)
        XCTAssertNil(dict["StartInterval"], "StartInterval must be removed for zero-polling event-driven daemon")

        let keepAlive = try XCTUnwrap(dict["KeepAlive"] as? [String: Any], "KeepAlive must be a dictionary")
        XCTAssertEqual(keepAlive["SuccessfulExit"] as? Bool, false)
    }

    // MARK: - Watchdog Script Syntax & Native Helper Fast-Path Validation

    func testWatchdogScriptPassesBashSyntaxAndUsesNativeHelperFastPath() throws {
        let scriptURL = try XCTUnwrap(
            Bundle.module.url(forResource: "macguard-watchdog", withExtension: "sh", subdirectory: "Resources")
                ?? Bundle.module.url(forResource: "macguard-watchdog", withExtension: "sh"),
            "Missing bundled macguard-watchdog.sh"
        )

        let syntaxCheck = Process()
        syntaxCheck.executableURL = URL(fileURLWithPath: "/bin/bash")
        syntaxCheck.arguments = ["-n", scriptURL.path]
        try syntaxCheck.run()
        syntaxCheck.waitUntilExit()
        XCTAssertEqual(syntaxCheck.terminationStatus, 0, "macguard-watchdog.sh failed bash -n")

        let content = try String(contentsOf: scriptURL, encoding: .utf8)
        XCTAssertTrue(content.contains("HELPER_BIN=\"/usr/local/libexec/macguard-helper\""))
        XCTAssertTrue(content.contains("can_use_native_helper"))
        XCTAssertTrue(content.contains("[ ! -L \"$HELPER_BIN\" ]"))
        XCTAssertTrue(content.contains("sample-daemons --write-state \"${STATE_DIR}/state.json\""))
        XCTAssertTrue(content.contains("\"$HELPER_BIN\" sample-daemons"))
        XCTAssertTrue(content.contains("install -d -m 755 -o root -g wheel \"$STATE_DIR\""))
        // Automatic fallback to `top` when non-root (--dry-run) or helper unavailable.
        XCTAssertTrue(content.contains("/usr/bin/top -l 1 -stats pid,mem,cmprs,state"))
    }

    // MARK: - Atomic State Snapshot, TSV Formatting, Webhook & Log Helpers

    func testWriteStateSnapshotAtomicCreates0644JSONAndRefusesSymlinks() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macguard-clamshell-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let stateURL = tmpDir.appendingPathComponent("state.json")
        let payload = ClamshellDaemonStatePayload(
            schemaVersion: 1,
            timestampEpoch: 1_700_000_000,
            daemons: [
                DaemonMetric(name: "fseventsd", pid: 108, memoryMB: 32, compressedMB: 0, state: "sleeping", thresholdMB: 4096),
                DaemonMetric(name: "mds", pid: 135, memoryMB: 64, compressedMB: 0, state: "running", thresholdMB: 2048),
                DaemonMetric(name: "mds_stores", pid: nil, memoryMB: 0, compressedMB: 0, state: "stopped", thresholdMB: 2048)
            ]
        )

        try ClamshellEventGuard.writeStateSnapshotAtomic(
            payload,
            toPath: stateURL.path,
            requireRootParent: false
        )

        var st = stat()
        XCTAssertEqual(lstat(stateURL.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o644)

        let decoded = try JSONDecoder().decode(
            ClamshellDaemonStatePayload.self,
            from: Data(contentsOf: stateURL)
        )
        XCTAssertEqual(decoded, payload)

        // Symlink target must be refused.
        let symlinkTarget = tmpDir.appendingPathComponent("symlink-state.json")
        try FileManager.default.createSymbolicLink(at: symlinkTarget, withDestinationURL: stateURL)
        XCTAssertThrowsError(
            try ClamshellEventGuard.writeStateSnapshotAtomic(
                payload,
                toPath: symlinkTarget.path,
                requireRootParent: false
            )
        )

        // Symlink parent directory must be refused.
        let symlinkDir = tmpDir.appendingPathComponent("symlink-dir")
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: tmpDir)
        XCTAssertThrowsError(
            try ClamshellEventGuard.writeStateSnapshotAtomic(
                payload,
                toPath: symlinkDir.appendingPathComponent("out.json").path,
                requireRootParent: false
            )
        )
    }

    func testFormatSampleDaemonsTSVProducesThreeTabSeparatedLines() {
        let metrics = [
            DaemonMetric(name: "fseventsd", pid: 108, memoryMB: 42, compressedMB: 0, state: "sleeping", thresholdMB: 4096),
            DaemonMetric(name: "mds", pid: 201, memoryMB: 99, compressedMB: 0, state: "stuck", thresholdMB: 2048),
            DaemonMetric(name: "mds_stores", pid: nil, memoryMB: 0, compressedMB: 0, state: "stopped", thresholdMB: 2048)
        ]
        let tsv = ClamshellEventGuard.formatSampleDaemonsTSV(metrics)
        let lines = tsv.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0], "fseventsd\t108\t42\t0\tsleeping")
        XCTAssertEqual(lines[1], "mds\t201\t99\t0\tstuck")
        XCTAssertEqual(lines[2], "mds_stores\t0\t0\t0\tstopped")
    }

    func testWebhookConfigParsingAndFilePermissionGuard() throws {
        let valid = """
        # secret webhook
        WEBHOOK_PROVIDER="feishu"
        WEBHOOK_URL="https://open.feishu.cn/open-apis/bot/v2/hook/abc-123"
        """
        let parsed = ClamshellEventGuard.parseWebhookConfig(content: valid)
        XCTAssertEqual(parsed?.provider, .feishu)
        XCTAssertEqual(parsed?.url, "https://open.feishu.cn/open-apis/bot/v2/hook/abc-123")

        // Reject HTTP URL.
        let insecure = """
        WEBHOOK_PROVIDER="slack"
        WEBHOOK_URL="http://hooks.slack.com/services/T00/B00/XXX"
        """
        XCTAssertNil(ClamshellEventGuard.parseWebhookConfig(content: insecure))

        // File permission check: 0644 refused, 0600 accepted (with requireRootOwner: false for unit test).
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macguard-wh-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let whFile = tmpDir.appendingPathComponent("webhook")
        try valid.write(to: whFile, atomically: true, encoding: .utf8)
        chmod(whFile.path, 0o644)
        XCTAssertNil(ClamshellEventGuard.readWebhookSafely(path: whFile.path, requireRootOwner: false))

        chmod(whFile.path, 0o600)
        XCTAssertEqual(
            ClamshellEventGuard.readWebhookSafely(path: whFile.path, requireRootOwner: false)?.provider,
            .feishu
        )

        // Symlink webhook refused even when target is 0600.
        let whLink = tmpDir.appendingPathComponent("webhook-link")
        try FileManager.default.createSymbolicLink(at: whLink, withDestinationURL: whFile)
        XCTAssertNil(ClamshellEventGuard.readWebhookSafely(path: whLink.path, requireRootOwner: false))
    }

    func testDisarmBilingualCopyAndLogRotation() throws {
        for reason in [ClamshellDisarmReason.unplugged, .lowBattery, .overheated] {
            let en = ClamshellEventGuard.disarmCopy(for: reason, language: "en")
            let zh = ClamshellEventGuard.disarmCopy(for: reason, language: "zh")
            XCTAssertFalse(en.title.isEmpty)
            XCTAssertFalse(en.subtitle.isEmpty)
            XCTAssertTrue(en.message.contains("disablesleep 0"))
            XCTAssertFalse(zh.title.isEmpty)
            XCTAssertFalse(zh.subtitle.isEmpty)
            XCTAssertTrue(zh.message.contains("disablesleep 0"))
        }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macguard-log-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let logPath = tmpDir.appendingPathComponent("watchdog.log").path
        ClamshellEventGuard.appendLogLine("ACTION: first", logPath: logPath, maxBytes: 16)
        ClamshellEventGuard.appendLogLine("ACTION: second", logPath: logPath, maxBytes: 16)

        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(logPath).old"))
        let currentLog = try String(contentsOfFile: logPath, encoding: .utf8)
        XCTAssertTrue(currentLog.contains("ACTION: second"))
        var st = stat()
        XCTAssertEqual(lstat(logPath, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o644)
    }
}
