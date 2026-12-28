import Foundation
import XCTest
@testable import MacGuardCore

final class MacGuardCoreTests: XCTestCase {
    // MARK: - ByteFormatting

    func testParseMemoryStringToMB() {
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("72G"), 73_728)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("1.5G"), 1_536)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("2481M+"), 2_481)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("512M-"), 512)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("  256m  "), 256)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("1024K"), 1)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("2048K-"), 2)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("0B"), 0)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("1048576B"), 1)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("1T"), 1_048_576)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("2097152"), 2)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB(""), 0)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("invalid"), 0)
        XCTAssertEqual(ByteFormatting.parseMemoryStringToMB("+-"), 0)
    }

    func testFormatMB() {
        XCTAssertEqual(ByteFormatting.formatMB(-1), "--")
        XCTAssertEqual(ByteFormatting.formatMB(0), "0 MB")
        XCTAssertEqual(ByteFormatting.formatMB(512), "512 MB")
        XCTAssertEqual(ByteFormatting.formatMB(1023), "1023 MB")
        XCTAssertEqual(ByteFormatting.formatMB(1024), "1.0 GB")
        XCTAssertEqual(ByteFormatting.formatMB(1536), "1.5 GB")
        XCTAssertEqual(ByteFormatting.formatMB(4096), "4.0 GB")
    }

    func testFormatSpeed() {
        XCTAssertEqual(ByteFormatting.formatSpeed(-100), "0B")
        XCTAssertEqual(ByteFormatting.formatSpeed(-100, compact: false), "0 B/s")
        XCTAssertEqual(ByteFormatting.formatSpeed(512), "512B")
        XCTAssertEqual(ByteFormatting.formatSpeed(512, compact: false), "512 B/s")

        XCTAssertEqual(ByteFormatting.formatSpeed(1536), "1.5K")
        XCTAssertEqual(ByteFormatting.formatSpeed(1536, compact: false), "1.5 KB/s")
        XCTAssertEqual(ByteFormatting.formatSpeed(250 * 1024), "250K")
        XCTAssertEqual(ByteFormatting.formatSpeed(250 * 1024, compact: false), "250 KB/s")

        XCTAssertEqual(ByteFormatting.formatSpeed(5.2 * 1024 * 1024), "5.2M")
        XCTAssertEqual(ByteFormatting.formatSpeed(5.2 * 1024 * 1024, compact: false), "5.2 MB/s")
        XCTAssertEqual(ByteFormatting.formatSpeed(128 * 1024 * 1024), "128M")
        XCTAssertEqual(ByteFormatting.formatSpeed(128 * 1024 * 1024, compact: false), "128 MB/s")

        XCTAssertEqual(ByteFormatting.formatSpeed(1.25 * 1024 * 1024 * 1024), "1.25G")
        XCTAssertEqual(ByteFormatting.formatSpeed(1.25 * 1024 * 1024 * 1024, compact: false), "1.25 GB/s")
    }

    // MARK: - GuardConfig Round-Trip

    func testGuardConfigSerializeAndParseRoundTrip() {
        let defaultParsed = GuardService.parseConfig(content: GuardConfig.defaults.serialize())
        XCTAssertEqual(defaultParsed, GuardConfig.defaults)

        let custom = GuardConfig(
            fseventsdMaxMB: 6144,
            mdsMaxMB: 3072,
            mdsStoresMaxMB: 1536,
            recheckDelaySeconds: 0,
            cooldownSeconds: 900,
            swapWarnMB: 32768,
            swapWarnCooldownSeconds: 3600,
            diskWarnFreeGB: 40,
            enableNotification: false,
            notifyOnBoot: false,
            language: "zh",
            logFile: "/var/log/custom mac guard.log",
            logMaxBytes: 4_194_304
        )
        let serialized = custom.serialize()
        XCTAssertTrue(serialized.contains("DISK_WARN_FREE_GB=40"))
        XCTAssertTrue(serialized.contains("NOTIFY_ON_BOOT=0"))
        XCTAssertTrue(serialized.contains("LANGUAGE=zh"))
        let roundTripped = GuardService.parseConfig(content: serialized)
        XCTAssertEqual(roundTripped, custom)
        XCTAssertEqual(roundTripped.diskWarnFreeGB, 40)
        XCTAssertFalse(roundTripped.notifyOnBoot)
        XCTAssertEqual(roundTripped.language, "zh")

        var enCopy = custom
        enCopy.language = "en"
        XCTAssertTrue(custom.hasSamePolicy(as: enCopy))
        enCopy.fseventsdMaxMB = 8192
        XCTAssertFalse(custom.hasSamePolicy(as: enCopy))
    }

    func testParseConfigHandlesCommentsQuotesAndFallback() {
        let raw = """
        # Leading comment
        export FSEVENTSD_MAX_MB=8192 # inline comment
        MDS_MAX_MB=not_a_number
        MDS_STORES_MAX_MB=1024
        DISK_WARN_FREE_GB=60
        ENABLE_NOTIFICATION=false
        LANGUAGE=zh-Hans
        LOG_FILE='/var/log/single #quoted.log'
        UNKNOWN_KEY=ignored
        """
        let parsed = GuardService.parseConfig(content: raw)
        XCTAssertEqual(parsed.fseventsdMaxMB, 8192)
        XCTAssertEqual(parsed.mdsMaxMB, GuardConfig.defaults.mdsMaxMB)
        XCTAssertEqual(parsed.mdsStoresMaxMB, 1024)
        XCTAssertEqual(parsed.diskWarnFreeGB, 60)
        XCTAssertFalse(parsed.enableNotification)
        XCTAssertEqual(parsed.language, "zh")
        XCTAssertEqual(parsed.logFile, "/var/log/single #quoted.log")

        let invalidLang = GuardService.parseConfig(content: "LANGUAGE=fr\n")
        XCTAssertEqual(invalidLang.language, "en")

        let invalidDisk = GuardService.parseConfig(content: "DISK_WARN_FREE_GB=-5\n")
        XCTAssertEqual(invalidDisk.diskWarnFreeGB, GuardConfig.defaults.diskWarnFreeGB)
    }

    // MARK: - GuardService Static Parsers

    func testParseLogLine() {
        let actionLine = "[2026-04-10 14:22:01] ACTION: 重启 fseventsd (pid=123, MEM=5G)"
        let actionEntry = GuardService.parseLogLine(actionLine)
        XCTAssertEqual(actionEntry?.timestamp, "2026-04-10 14:22:01")
        XCTAssertEqual(actionEntry?.level, "ACTION")
        XCTAssertEqual(actionEntry?.message, "重启 fseventsd (pid=123, MEM=5G)")

        let dryRunLine = "[2026-04-10 14:22:05] DRY-RUN: fseventsd 正常: MEM=120M"
        let dryRunEntry = GuardService.parseLogLine(dryRunLine)
        XCTAssertEqual(dryRunEntry?.level, "DRY-RUN")
        XCTAssertEqual(dryRunEntry?.message, "fseventsd 正常: MEM=120M")

        let plainLine = "[2026-04-10 14:22:08] Swap: 10.0 GB -> 2.0 GB"
        let plainEntry = GuardService.parseLogLine(plainLine)
        XCTAssertEqual(plainEntry?.level, "INFO")
        XCTAssertEqual(plainEntry?.message, "Swap: 10.0 GB -> 2.0 GB")

        XCTAssertNil(GuardService.parseLogLine(""))
        XCTAssertNil(GuardService.parseLogLine("   \n"))
        XCTAssertNil(GuardService.parseLogLine("malformed line without timestamp"))
        XCTAssertNil(GuardService.parseLogLine("[2026-04-10 14:22:08]   "))
    }

    func testParseSpotlightState() {
        XCTAssertEqual(GuardService.parseSpotlightState(output: "/:\n\tIndexing enabled. "), .enabled)
        XCTAssertEqual(GuardService.parseSpotlightState(output: "/Volumes/Data:\n\tIndexing and searching enabled."), .enabled)
        XCTAssertEqual(GuardService.parseSpotlightState(output: "/Volumes/Work:\n\tIndexing disabled."), .disabled)
        XCTAssertEqual(GuardService.parseSpotlightState(output: "Indexing and searching disabled."), .disabled)
        XCTAssertEqual(GuardService.parseSpotlightState(output: "No index."), .disabled)
        XCTAssertEqual(GuardService.parseSpotlightState(output: "Indexing enabling..."), .transitioning)
        XCTAssertEqual(GuardService.parseSpotlightState(output: "Indexing disabling..."), .transitioning)
        XCTAssertEqual(GuardService.parseSpotlightState(output: "Error: unknown indexing state."), .unknown)
        XCTAssertEqual(GuardService.parseSpotlightState(output: ""), .unknown)
    }

    func testParseSwapUsageMB() {
        let typical = GuardService.parseSwapUsageMB(
            sysctlOutput: "total = 6144.00M  used = 5326.88M  free = 817.12M  (encrypted)"
        )
        XCTAssertEqual(typical.used, 5327)
        XCTAssertEqual(typical.total, 6144)

        let gigabytes = GuardService.parseSwapUsageMB(
            sysctlOutput: "vm.swapusage: total = 16.00G  used = 2.50G  free = 13.50G"
        )
        XCTAssertEqual(gigabytes.used, 2560)
        XCTAssertEqual(gigabytes.total, 16384)

        let zero = GuardService.parseSwapUsageMB(
            sysctlOutput: "total = 0.00M  used = 0.00M  free = 0.00M"
        )
        XCTAssertEqual(zero.used, 0)
        XCTAssertEqual(zero.total, 0)

        let invalid = GuardService.parseSwapUsageMB(sysctlOutput: "unexpected output")
        XCTAssertEqual(invalid.used, 0)
        XCTAssertEqual(invalid.total, 0)
    }

    // MARK: - Shell & AppleScript Escaping

    func testShellQuoteAndAppleScriptEscape() {
        XCTAssertEqual(GuardService.shellQuote(""), "''")
        XCTAssertEqual(GuardService.shellQuote("simple"), "'simple'")
        XCTAssertEqual(
            GuardService.shellQuote("/Volumes/My Drive/$HOME; rm -rf /"),
            "'/Volumes/My Drive/$HOME; rm -rf /'"
        )
        XCTAssertEqual(
            GuardService.shellQuote("it's `$(whoami)`"),
            "'it'\\''s `$(whoami)`'"
        )

        XCTAssertEqual(GuardService.appleScriptEscape(#"a\b"#), #"a\\b"#)
        XCTAssertEqual(GuardService.appleScriptEscape(#"say "hi""#), #"say \"hi\""#)
        // Backslashes must be escaped BEFORE quotes so \" becomes \\\".
        XCTAssertEqual(GuardService.appleScriptEscape(#"\""#), #"\\\""#)
        XCTAssertEqual(GuardService.appleScriptEscape("line1\nline2\r\tend"), #"line1\nline2\r\tend"#)

        let dangerousArg = #"O'Brien "quoted" $(id) \path"#
        let composed = GuardService.appleScriptEscape("/usr/bin/mdutil -i off \(GuardService.shellQuote(dangerousArg))")
        XCTAssertTrue(composed.contains(#"\\'"#))
        XCTAssertTrue(composed.contains(#"\"quoted\""#))
        XCTAssertTrue(composed.contains(#"\\path"#))
        XCTAssertFalse(composed.contains("\n"))
    }

    // MARK: - Health Status Calculation

    func testDaemonMetricHealth() {
        let healthy = DaemonMetric(
            name: "fseventsd",
            pid: 100,
            memoryMB: 1000,
            compressedMB: 200,
            state: "sleeping",
            thresholdMB: 4096
        )
        XCTAssertEqual(healthy.health, .healthy)
        XCTAssertTrue(healthy.isRunning)
        XCTAssertFalse(healthy.isStuck)

        let warning = DaemonMetric(
            name: "mds",
            pid: 101,
            memoryMB: 1536, // exactly 75% of 2048
            compressedMB: 500,
            state: "running",
            thresholdMB: 2048
        )
        XCTAssertEqual(warning.health, .warning)

        let overThreshold = DaemonMetric(
            name: "mds_stores",
            pid: 102,
            memoryMB: 2048,
            compressedMB: 800,
            state: "sleeping",
            thresholdMB: 2048
        )
        XCTAssertEqual(overThreshold.health, .critical)

        let stuckLowMemory = DaemonMetric(
            name: "fseventsd",
            pid: 103,
            memoryMB: 12,
            compressedMB: 0,
            state: "STUCK",
            thresholdMB: 4096
        )
        XCTAssertTrue(stuckLowMemory.isStuck)
        XCTAssertEqual(stuckLowMemory.health, .critical)
    }

    func testSnapshotOverallHealth() {
        let healthyDaemon = DaemonMetric(
            name: "fseventsd",
            pid: 10,
            memoryMB: 200,
            compressedMB: 50,
            state: "sleeping",
            thresholdMB: 4096
        )
        let warningDaemon = DaemonMetric(
            name: "mds",
            pid: 11,
            memoryMB: 1600,
            compressedMB: 100,
            state: "sleeping",
            thresholdMB: 2048
        )
        let criticalDaemon = DaemonMetric(
            name: "mds_stores",
            pid: 12,
            memoryMB: 3000,
            compressedMB: 1000,
            state: "sleeping",
            thresholdMB: 2048
        )

        let allHealthy = GuardStatusSnapshot(
            timestamp: Date(),
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [healthyDaemon],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults
        )
        XCTAssertEqual(allHealthy.overallHealth(swapUsedMB: 1024), .healthy)
        XCTAssertEqual(allHealthy.overallHealth(swapUsedMB: GuardConfig.defaults.swapWarnMB), .warning)

        let notInstalled = GuardStatusSnapshot(
            timestamp: Date(),
            daemonInstalled: false,
            daemonLoaded: false,
            daemons: [healthyDaemon],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults
        )
        XCTAssertEqual(notInstalled.overallHealth(swapUsedMB: 0), .warning)

        let daemonWarning = GuardStatusSnapshot(
            timestamp: Date(),
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [healthyDaemon, warningDaemon],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults
        )
        XCTAssertEqual(daemonWarning.overallHealth(swapUsedMB: 0), .warning)

        let daemonCriticalOverridesWarning = GuardStatusSnapshot(
            timestamp: Date(),
            daemonInstalled: false,
            daemonLoaded: false,
            daemons: [healthyDaemon, criticalDaemon],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults
        )
        XCTAssertEqual(daemonCriticalOverridesWarning.overallHealth(swapUsedMB: 0), .critical)
    }

    // MARK: - Live SystemMetricsCollector Smoke Test

    func testSystemMetricsCollectorSamplesSafely() {
        let collector = SystemMetricsCollector()
        let first = collector.sample()
        Thread.sleep(forTimeInterval: 0.05)
        let second = collector.sample()

        XCTAssertGreaterThan(first.memoryTotalGB, 0)
        XCTAssertGreaterThan(second.memoryTotalGB, 0)
        XCTAssertGreaterThanOrEqual(first.memoryUsedGB, 0)
        XCTAssertLessThanOrEqual(first.memoryUsedGB, first.memoryTotalGB)
        XCTAssertGreaterThanOrEqual(second.memoryUsedGB, 0)
        XCTAssertLessThanOrEqual(second.memoryUsedGB, second.memoryTotalGB)

        XCTAssertEqual(first.cpuPercent, 0)
        XCTAssertTrue((0.0...100.0).contains(second.cpuPercent))
        XCTAssertTrue((0.0...100.0).contains(second.cpuUserPercent))
        XCTAssertTrue((0.0...100.0).contains(second.cpuSystemPercent))

        XCTAssertGreaterThanOrEqual(second.swapUsedMB, 0)
        XCTAssertGreaterThanOrEqual(second.swapTotalMB, 0)
        XCTAssertTrue(second.downloadBytesPerSec.isFinite && second.downloadBytesPerSec >= 0)
        XCTAssertTrue(second.uploadBytesPerSec.isFinite && second.uploadBytesPerSec >= 0)

        XCTAssertEqual(first.rootDisk.mountPath, "/")
        XCTAssertGreaterThan(first.rootDisk.totalGB, 0)
        XCTAssertGreaterThanOrEqual(first.rootDisk.freeGB, 0)
        XCTAssertLessThanOrEqual(first.rootDisk.freeGB, first.rootDisk.totalGB)
        XCTAssertGreaterThan(second.rootDisk.totalGB, 0)
        XCTAssertGreaterThanOrEqual(second.rootDisk.freeGB, 0)
        XCTAssertFalse(second.volumes.isEmpty)
        XCTAssertGreaterThan(second.uptimeSeconds, 0)

        if second.battery.hasBattery {
            XCTAssertTrue((0...100).contains(second.battery.chargePercent))
            XCTAssertGreaterThanOrEqual(second.battery.fullChargeDurationSeconds, 0)
            if let temp = second.battery.temperatureC {
                XCTAssertTrue((0.0...90.0).contains(temp))
            }
        }
    }

    // MARK: - WebhookNotifier Tests

    func testWebhookValidateURL() throws {
        let valid = try WebhookNotifier.validateURL("https://open.feishu.cn/open-apis/bot/v2/hook/abc123")
        XCTAssertEqual(valid.scheme, "https")
        XCTAssertEqual(valid.host, "open.feishu.cn")

        let trimmedValid = try WebhookNotifier.validateURL("  https://open.feishu.cn/open-apis/bot/v2/hook/xyz  ")
        XCTAssertEqual(trimmedValid.absoluteString, "https://open.feishu.cn/open-apis/bot/v2/hook/xyz")

        let invalidInputs = [
            "",
            "   ",
            "http://open.feishu.cn/open-apis/bot/v2/hook/abc",
            "file:///etc/passwd",
            "https://open.feishu.cn/hook\nX-Injected: 1",
            "https://open.feishu.cn/hook\r\n",
            "https://open.feishu.cn/hook\0",
            "https://",
            "https:///no-host/path",
            "https://open.feishu.cn/hook with spaces"
        ]

        for candidate in invalidInputs {
            XCTAssertThrowsError(try WebhookNotifier.validateURL(candidate), "Expected rejection for: \(candidate)") { error in
                guard case GuardActionError.invalidInput = error else {
                    XCTFail("Expected GuardActionError.invalidInput for \(candidate), got \(error)")
                    return
                }
            }
        }
    }

    func testWebhookBuildPayloadForAllProviders() throws {
        let host = "Studio-Mac"
        let title = "清理完成 \"fseventsd\""
        let message = "Swap: 24.0 GB → 2.0 GB\nPath: /var/log\\test"

        let feishuData = try WebhookNotifier.buildPayload(
            provider: .feishu,
            title: title,
            message: message,
            hostName: host
        )
        let feishuJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: feishuData) as? [String: Any]
        )
        XCTAssertEqual(feishuJSON["msg_type"] as? String, "text")
        let feishuContent = try XCTUnwrap(feishuJSON["content"] as? [String: Any])
        XCTAssertEqual(feishuContent["text"] as? String, "[MacGuard · \(host)] \(title)\n\(message)")

        let slackData = try WebhookNotifier.buildPayload(
            provider: .slack,
            title: title,
            message: message,
            hostName: host
        )
        let slackJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: slackData) as? [String: Any]
        )
        XCTAssertEqual(slackJSON["text"] as? String, "*[MacGuard · \(host)] \(title)*\n\(message)")

        let discordData = try WebhookNotifier.buildPayload(
            provider: .discord,
            title: title,
            message: message,
            hostName: host
        )
        let discordJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: discordData) as? [String: Any]
        )
        XCTAssertEqual(discordJSON["content"] as? String, "**[MacGuard · \(host)] \(title)**\n\(message)")

        let genericData = try WebhookNotifier.buildPayload(
            provider: .generic,
            title: title,
            message: message,
            hostName: host
        )
        let genericJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: genericData) as? [String: Any]
        )
        XCTAssertEqual(genericJSON["source"] as? String, "MacGuard")
        XCTAssertEqual(genericJSON["host"] as? String, host)
        XCTAssertEqual(genericJSON["title"] as? String, title)
        XCTAssertEqual(genericJSON["message"] as? String, message)
        let timestamp = try XCTUnwrap(genericJSON["timestamp"] as? String)
        XCTAssertFalse(timestamp.isEmpty)
    }

    // MARK: - Power Auto-Restart Parser

    func testParseAutoRestartFromPmsetOutput() {
        let enabledOutput = """
        Battery Power:
         autorestart          0
         sleep                1
        AC Power:
         displaysleep         10
         autorestart          1
         sleep                0
        """
        XCTAssertEqual(GuardService.parseAutoRestart(pmsetOutput: enabledOutput), true)

        let disabledOutput = """
        Battery Power:
         autorestart          1
         sleep                1
        AC Power:
         displaysleep         10
         autorestart          0
         sleep                0
        """
        XCTAssertEqual(GuardService.parseAutoRestart(pmsetOutput: disabledOutput), false)

        let missingInACOutput = """
        Battery Power:
         autorestart          1
        AC Power:
         displaysleep         30
         sleep                1
        """
        XCTAssertNil(GuardService.parseAutoRestart(pmsetOutput: missingInACOutput))

        let desktopACOnly = """
        AC Power:
         autorestart          1
         womp                 1
        """
        XCTAssertEqual(GuardService.parseAutoRestart(pmsetOutput: desktopACOnly), true)

        XCTAssertNil(GuardService.parseAutoRestart(pmsetOutput: ""))
    }

    // MARK: - KeepAwakeController Tests

    func testKeepAwakeControllerApplyAndRelease() {
        let controller = KeepAwakeController()
        defer { controller.releaseAll() }

        let pluggedBattery = BatteryMetrics(
            hasBattery: true,
            chargePercent: 85,
            isPluggedIn: true,
            isCharging: true,
            temperatureC: 34.0,
            fullChargeDurationSeconds: 0
        )
        let lowUnpluggedBattery = BatteryMetrics(
            hasBattery: true,
            chargePercent: 15,
            isPluggedIn: false,
            isCharging: false,
            temperatureC: 31.0,
            fullChargeDurationSeconds: 0
        )
        let healthyUnpluggedBattery = BatteryMetrics(
            hasBattery: true,
            chargePercent: 60,
            isPluggedIn: false,
            isCharging: false,
            temperatureC: 32.0,
            fullChargeDurationSeconds: 0
        )

        // Mode .off never holds an assertion.
        XCTAssertFalse(controller.apply(
            mode: .off,
            allowDisplaySleep: true,
            stopBelowBatteryPercent: 20,
            battery: pluggedBattery
        ))

        // Low-battery protection: .always releases / refuses assertion below threshold when unplugged.
        XCTAssertFalse(controller.apply(
            mode: .always,
            allowDisplaySleep: true,
            stopBelowBatteryPercent: 20,
            battery: lowUnpluggedBattery
        ))

        // .acOnly refuses assertion on battery power.
        XCTAssertFalse(controller.apply(
            mode: .acOnly,
            allowDisplaySleep: true,
            stopBelowBatteryPercent: 20,
            battery: healthyUnpluggedBattery
        ))

        // Plugged-in acquires assertion cleanly and remains idempotent across repeated calls.
        XCTAssertTrue(controller.apply(
            mode: .acOnly,
            allowDisplaySleep: true,
            stopBelowBatteryPercent: 20,
            battery: pluggedBattery
        ))
        XCTAssertTrue(controller.apply(
            mode: .acOnly,
            allowDisplaySleep: true,
            stopBelowBatteryPercent: 20,
            battery: pluggedBattery
        ))

        // Switching assertion type (allowDisplaySleep: true -> false) succeeds cleanly.
        XCTAssertTrue(controller.apply(
            mode: .acOnly,
            allowDisplaySleep: false,
            stopBelowBatteryPercent: 20,
            battery: pluggedBattery
        ))

        // Releasing cleans up without error and transitions cleanly back to off.
        controller.releaseAll()
        XCTAssertFalse(controller.apply(
            mode: .off,
            allowDisplaySleep: true,
            stopBelowBatteryPercent: 20,
            battery: pluggedBattery
        ))
    }

    // MARK: - Security Hardening Tests

    func testConfigSerializeSanitizesLogFileInjection() {
        var malicious = GuardConfig.defaults
        malicious.logFile = "/var/log/test$(id)`whoami`\nrm -rf /"
        let serialized = malicious.serialize()
        XCTAssertFalse(serialized.contains("\nrm -rf"))
        XCTAssertTrue(serialized.contains(#"\$(id)"#))
        XCTAssertTrue(serialized.contains(#"\`whoami\`"#))

        var relative = GuardConfig.defaults
        relative.logFile = "relative/path.log"
        XCTAssertEqual(GuardConfig.sanitizedLogFilePath(relative.logFile), GuardConfig.defaults.logFile)
    }

    func testValidateVolumePath() throws {
        XCTAssertEqual(try GuardService.validateVolumePath("/"), "/")
        XCTAssertEqual(try GuardService.validateVolumePath("/Volumes/ExternalData"), "/Volumes/ExternalData")
        XCTAssertThrowsError(try GuardService.validateVolumePath("-a"))
        XCTAssertThrowsError(try GuardService.validateVolumePath("/etc/passwd"))
        XCTAssertThrowsError(try GuardService.validateVolumePath("/Volumes/../etc"))
        XCTAssertThrowsError(try GuardService.validateVolumePath("/Volumes/ExternalData\n-a"))
    }

    func testFullDiskZeroGBIsCritical() {
        let healthyDaemon = DaemonMetric(
            name: "fseventsd",
            pid: 10,
            memoryMB: 10,
            compressedMB: 0,
            state: "sleeping",
            thresholdMB: 4096
        )
        let snapshot = GuardStatusSnapshot(
            timestamp: Date(),
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [healthyDaemon],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults
        )
        XCTAssertEqual(snapshot.overallHealth(swapUsedMB: 0, rootDiskFreeGB: 0.0), .critical)
        XCTAssertEqual(snapshot.overallHealth(swapUsedMB: 0, rootDiskFreeGB: nil), .healthy)
    }

    func testZeroThresholdsDisableChecksCleanly() {
        var disabledConfig = GuardConfig.defaults
        disabledConfig.fseventsdMaxMB = 0
        disabledConfig.swapWarnMB = 0
        disabledConfig.diskWarnFreeGB = 0

        let daemon = DaemonMetric(
            name: "fseventsd",
            pid: 10,
            memoryMB: 8192,
            compressedMB: 0,
            state: "sleeping",
            thresholdMB: 0
        )
        XCTAssertFalse(daemon.isOverThreshold)
        XCTAssertEqual(daemon.health, .healthy)

        let snapshot = GuardStatusSnapshot(
            timestamp: Date(),
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [daemon],
            spotlightVolumes: [],
            recentLogs: [],
            config: disabledConfig
        )
        XCTAssertEqual(snapshot.overallHealth(swapUsedMB: 65536, rootDiskFreeGB: 2.0), .healthy)
    }

    func testRunawayProcessRequiresSustainedDuration() {
        let service = GuardService()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let hot = GuardService.RunawaySample(
            pid: 4242,
            uid: 501,
            cpuPercent: 185.0,
            memoryMB: 900,
            state: "R",
            name: "node"
        )
        let stuck = GuardService.RunawaySample(
            pid: 4343,
            uid: 501,
            cpuPercent: 0.0,
            memoryMB: 250,
            state: "U",
            name: "clang"
        )

        // First sample: never flagged immediately.
        XCTAssertTrue(service.evaluateRunawaySamples([hot, stuck], now: t0, currentUID: 501, minSustainedSeconds: 30).isEmpty)

        // Rapid second sample (2 seconds later, e.g. double refresh): still NOT flagged.
        let t2 = t0.addingTimeInterval(2)
        XCTAssertTrue(service.evaluateRunawaySamples([hot, stuck], now: t2, currentUID: 501, minSustainedSeconds: 30).isEmpty)

        // Sustained after >= 30 seconds: BOTH are flagged cleanly.
        let t31 = t0.addingTimeInterval(31)
        let flagged = service.evaluateRunawaySamples([hot, stuck], now: t31, currentUID: 501, minSustainedSeconds: 30)
        XCTAssertEqual(flagged.count, 2)
        XCTAssertEqual(flagged.first(where: { $0.pid == 4242 })?.reason, .sustainedHighCPU)
        XCTAssertEqual(flagged.first(where: { $0.pid == 4343 })?.reason, .stuckState)

        // Recovery clears tracker; a later brief spike does NOT immediately re-flag.
        let t40 = t0.addingTimeInterval(40)
        XCTAssertTrue(service.evaluateRunawaySamples([], now: t40, currentUID: 501, minSustainedSeconds: 30).isEmpty)
        let t45 = t0.addingTimeInterval(45)
        XCTAssertTrue(service.evaluateRunawaySamples([hot], now: t45, currentUID: 501, minSustainedSeconds: 30).isEmpty)
    }

    func testLogLineIDPrefixPreventsSameSecondCollisions() {
        let sameLine = "[2026-04-10 14:22:01] INFO: Duplicate check message"
        let first = GuardService.parseLogLine(sameLine, idPrefix: "10")
        let second = GuardService.parseLogLine(sameLine, idPrefix: "11")
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertNotEqual(first?.id, second?.id)
    }

    func testParseHostPowerAndReadinessAudit() {
        let laptopPmset = """
        Battery Power:
         sleep                1
         disksleep            10
         womp                 0
        AC Power:
         sleep                1
         disksleep            10
         womp                 1
         powernap             1
        """
        let laptopStatus = GuardService.parseHostPower(
            pmsetOutput: laptopPmset,
            fileVaultOutput: "FileVault is On.\n",
            autoOSUpdateOutput: "1\n"
        )
        XCTAssertNil(laptopStatus.autoRestartOnPowerLoss)
        XCTAssertEqual(laptopStatus.acSleepMinutes, 1)
        XCTAssertEqual(laptopStatus.acDiskSleepMinutes, 10)
        XCTAssertEqual(laptopStatus.acWakeOnNetwork, true)
        XCTAssertEqual(laptopStatus.acPowerNap, true)
        XCTAssertEqual(laptopStatus.fileVaultEnabled, true)
        XCTAssertEqual(laptopStatus.autoOSUpdateRestart, true)
        XCTAssertFalse(laptopStatus.isACPowerOptimizedFor24x7)

        let readyDesktopPmset = """
        AC Power:
         sleep                0
         disksleep            0
         womp                 1
         autorestart          1
        """
        let desktopStatus = GuardService.parseHostPower(
            pmsetOutput: readyDesktopPmset,
            fileVaultOutput: "FileVault is Off.\n",
            autoOSUpdateOutput: "0\n"
        )
        XCTAssertEqual(desktopStatus.autoRestartOnPowerLoss, true)
        XCTAssertEqual(desktopStatus.fileVaultEnabled, false)
        XCTAssertEqual(desktopStatus.autoOSUpdateRestart, false)
        XCTAssertTrue(desktopStatus.isACPowerOptimizedFor24x7)
    }

    func testParseAPFSSnapshotCount() {
        XCTAssertEqual(GuardService.parseAPFSSnapshotCount("Snapshots for disk /:\n"), 0)
        let sample = """
        Snapshots for disk /:
        com.apple.TimeMachine.2026-12-24-080000.local
        com.apple.TimeMachine.2026-12-24-120000.local
        com.apple.os.update-ABC123
        """
        XCTAssertEqual(GuardService.parseAPFSSnapshotCount(sample), 3)
    }

    func testFormatUptime() {
        XCTAssertEqual(ByteFormatting.formatUptime(120, isChinese: false), "2m")
        XCTAssertEqual(ByteFormatting.formatUptime(120, isChinese: true), "2分")
        XCTAssertEqual(ByteFormatting.formatUptime(3 * 3600 + 15 * 60, isChinese: false), "3h 15m")
        XCTAssertEqual(ByteFormatting.formatUptime(3 * 3600 + 15 * 60, isChinese: true), "3时 15分")
        XCTAssertEqual(ByteFormatting.formatUptime(29 * 86400 + 3 * 3600, isChinese: false), "29d 3h")
        XCTAssertEqual(ByteFormatting.formatUptime(29 * 86400 + 3 * 3600, isChinese: true), "29天 3时")
    }

    func testOverallHealthReflectsLowExternalVolume() {
        let healthyDaemon = DaemonMetric(
            name: "fseventsd",
            pid: 10,
            memoryMB: 10,
            compressedMB: 0,
            state: "sleeping",
            thresholdMB: 4096
        )
        let snapshot = GuardStatusSnapshot(
            timestamp: Date(),
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [healthyDaemon],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults
        )
        // Root has 200 GB free, external drive dropped to 18 GB (< 25 GB warn) -> warning.
        XCTAssertEqual(snapshot.overallHealth(swapUsedMB: 0, rootDiskFreeGB: 200, volumeFreeGBs: [200, 18]), .warning)
        // External drive dropped to 8 GB (< 12 GB critical) -> critical.
        XCTAssertEqual(snapshot.overallHealth(swapUsedMB: 0, rootDiskFreeGB: 200, volumeFreeGBs: [200, 8]), .critical)
    }

    // MARK: - Privileged Directory Permission Regression Tests

    func testPrivilegedScriptsCreateTraversableDirectoriesBeforeTighteningUmask() throws {
        let installScript = GuardService.buildInstallDaemonScript(
            scriptSourcePath: "/Applications/MacGuard.app/Contents/Resources/macguard-watchdog.sh",
            plistSourcePath: "/Applications/MacGuard.app/Contents/Resources/io.github.macguard.watchdog.plist",
            defaultConfigContent: GuardConfig.defaults.serialize() + "\n",
            overwriteExistingConfig: true,
            targetLogPath: GuardService.defaultLogPath,
            runNow: true,
            language: "zh"
        )
        let saveConfigScript = GuardService.buildSaveConfigScript(
            serializedConfig: GuardConfig.defaults.serialize() + "\n"
        )
        let saveWebhookScript = GuardService.buildSaveWebhookScript(
            stagingFilePath: "/tmp/staging-webhook.conf"
        )

        for (label, script) in [
            ("install", installScript),
            ("saveConfig", saveConfigScript),
            ("saveWebhook", saveWebhookScript)
        ] {
            let umask022Range = try XCTUnwrap(script.range(of: "umask 022"), "\(label) missing umask 022")
            let mkdirRange = try XCTUnwrap(script.range(of: "mkdir -p "), "\(label) missing mkdir -p")
            let chmodRange = try XCTUnwrap(script.range(of: "chmod a+rX "), "\(label) missing chmod a+rX")
            let umask077Range = try XCTUnwrap(script.range(of: "umask 077"), "\(label) missing umask 077")
            let mktempRange = try XCTUnwrap(script.range(of: "mktemp "), "\(label) missing mktemp")

            XCTAssertLessThan(umask022Range.lowerBound, mkdirRange.lowerBound, "\(label): umask 022 must precede mkdir -p")
            XCTAssertLessThan(mkdirRange.lowerBound, chmodRange.lowerBound, "\(label): mkdir -p must precede chmod a+rX")
            XCTAssertLessThan(chmodRange.lowerBound, umask077Range.lowerBound, "\(label): chmod a+rX must precede umask 077")
            XCTAssertLessThan(umask077Range.lowerBound, mktempRange.lowerBound, "\(label): umask 077 must precede mktemp")

            // Verify generated script passes bash syntax check.
            let syntaxCheck = Process()
            syntaxCheck.executableURL = URL(fileURLWithPath: "/bin/bash")
            syntaxCheck.arguments = ["-n"]
            let inPipe = Pipe()
            syntaxCheck.standardInput = inPipe
            try syntaxCheck.run()
            inPipe.fileHandleForWriting.write(Data(script.utf8))
            inPipe.fileHandleForWriting.closeFile()
            syntaxCheck.waitUntilExit()
            XCTAssertEqual(syntaxCheck.terminationStatus, 0, "\(label) failed bash -n")
        }
    }

    func testEnsureTraversableDirectoriesHeals0700AndPreservesUmask077ForFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("macguard-dir-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let parent = root.appendingPathComponent("usr/local", isDirectory: true)
        let brokenLibexec = parent.appendingPathComponent("libexec", isDirectory: true)
        let freshEtc = parent.appendingPathComponent("etc", isDirectory: true)
        let homebrewDir = parent.appendingPathComponent("hb", isDirectory: true)

        // Simulate a host previously damaged by v1.0.0 (`umask 077` + `mkdir -p`):
        // brokenLibexec is 0700, freshEtc does not exist yet, homebrewDir is 0775.
        try fm.createDirectory(at: brokenLibexec, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brokenLibexec.path)
        try fm.createDirectory(at: homebrewDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o775])
        try fm.setAttributes([.posixPermissions: 0o775], ofItemAtPath: homebrewDir.path)

        let secretFile = freshEtc.appendingPathComponent("secret.tmp")
        var scriptLines = ["set -e"]
        scriptLines.append(contentsOf: GuardService.buildEnsureTraversableDirectoriesLines(
            directories: [brokenLibexec.path, freshEtc.path, homebrewDir.path],
            symlinkGuardDirectories: [brokenLibexec.path, freshEtc.path],
            repairDirectories: [parent.path, brokenLibexec.path, freshEtc.path, homebrewDir.path]
        ))
        scriptLines.append("printf 'secret' > \(GuardService.shellQuote(secretFile.path))")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", scriptLines.joined(separator: "\n")]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        func posixMode(at path: String) throws -> Int {
            let attrs = try fm.attributesOfItem(atPath: path)
            return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
        }

        // Pre-existing 0700 directory must be self-healed to 0755.
        XCTAssertEqual(try posixMode(at: brokenLibexec.path), 0o755)
        // Newly created directory must be 0755 (not 0700).
        XCTAssertEqual(try posixMode(at: freshEtc.path), 0o755)
        // Pre-existing 0775 directory must retain group-write bit.
        XCTAssertEqual(try posixMode(at: homebrewDir.path), 0o775)
        // Files created after the umask 077 transition must remain 0600.
        XCTAssertEqual(try posixMode(at: secretFile.path), 0o600)
    }

    func testBuildSetAutoOSUpdateRestartScriptSyntaxAndBehavior() throws {
        let disableScript = GuardService.buildSetAutoOSUpdateRestartScript(enabled: false)
        XCTAssertTrue(disableScript.contains("AutomaticallyInstallMacOSUpdates -bool false"))
        XCTAssertTrue(disableScript.contains("Managed Preferences/com.apple.SoftwareUpdate"))
        XCTAssertTrue(disableScript.contains("0|false|FALSE|no|NO"))

        let enableScript = GuardService.buildSetAutoOSUpdateRestartScript(enabled: true)
        XCTAssertTrue(enableScript.contains("AutomaticallyInstallMacOSUpdates -bool true"))
        XCTAssertTrue(enableScript.contains("1|true|TRUE|yes|YES"))

        for (label, script) in [("disable", disableScript), ("enable", enableScript)] {
            let syntaxCheck = Process()
            syntaxCheck.executableURL = URL(fileURLWithPath: "/bin/bash")
            syntaxCheck.arguments = ["-n"]
            let inPipe = Pipe()
            syntaxCheck.standardInput = inPipe
            try syntaxCheck.run()
            inPipe.fileHandleForWriting.write(Data(script.utf8))
            inPipe.fileHandleForWriting.closeFile()
            syntaxCheck.waitUntilExit()
            XCTAssertEqual(syntaxCheck.terminationStatus, 0, "\(label) auto-update script failed bash -n")
        }
    }

    func testBuildApplyAllHost24x7ScriptCombinesAllPrivilegedStepsCleanly() throws {
        let fullScript = GuardService.buildApplyAllHost24x7Script(
            applyACPower: true,
            includeAutoRestart: true,
            hardenStandby: true,
            hardenAutoPowerOff: true,
            hardenTTYs: true,
            hardenTCPKeepAlive: true,
            installDaemon: true,
            scriptSourcePath: "/Applications/MacGuard.app/Contents/Resources/macguard-watchdog.sh",
            plistSourcePath: "/Applications/MacGuard.app/Contents/Resources/io.github.macguard.watchdog.plist",
            defaultConfigContent: GuardConfig.defaults.serialize() + "\n",
            overwriteExistingConfig: true,
            targetLogPath: GuardService.defaultLogPath,
            language: "zh",
            disableAutoUpdate: true,
            enableClosedDisplay: true,
            clamshellScriptSourcePath: "/Applications/MacGuard.app/Contents/Resources/macguard-clamshell.sh",
            clamshellPlistSourcePath: "/Applications/MacGuard.app/Contents/Resources/io.github.macguard.clamshell.plist",
            resyncInstalledDaemons: true,
            resyncWatchdog: true,
            resyncClamshell: true,
            repairPermissionsOnly: true
        )

        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c sleep 0 disksleep 0 womp 1"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c autorestart 1"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c standby 0"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c autopoweroff 0"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c ttyskeepawake 1"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c tcpkeepalive 1"))
        XCTAssertTrue(fullScript.contains("MACGUARD_PMSET_EXTRA=OK"))
        XCTAssertTrue(fullScript.contains("MACGUARD_PMSET_EXTRA=FALLBACK"))
        XCTAssertTrue(fullScript.contains("MACGUARD_DAEMON_SYNC=OK"))
        XCTAssertFalse(fullScript.contains("pmset -b"))
        XCTAssertTrue(fullScript.contains("umask 022"))
        XCTAssertTrue(fullScript.contains("chmod a+rX "))
        XCTAssertTrue(fullScript.contains("/bin/launchctl bootstrap system"))
        XCTAssertTrue(fullScript.contains("AutomaticallyInstallMacOSUpdates -bool false"))
        XCTAssertTrue(fullScript.contains("MACGUARD_AUTO_UPDATE=OK"))
        XCTAssertTrue(fullScript.contains("MACGUARD_AUTO_UPDATE=FALLBACK"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -a disablesleep 1"))
        XCTAssertTrue(fullScript.contains("system/io.github.macguard.clamshell"))
        XCTAssertTrue(fullScript.contains("MACGUARD_CLOSED_DISPLAY=OK"))
        XCTAssertTrue(fullScript.contains("MACGUARD_CLOSED_DISPLAY=NEEDS_AC"))

        let syntaxCheck = Process()
        syntaxCheck.executableURL = URL(fileURLWithPath: "/bin/bash")
        syntaxCheck.arguments = ["-n"]
        let inPipe = Pipe()
        syntaxCheck.standardInput = inPipe
        try syntaxCheck.run()
        inPipe.fileHandleForWriting.write(Data(fullScript.utf8))
        inPipe.fileHandleForWriting.closeFile()
        syntaxCheck.waitUntilExit()
        XCTAssertEqual(syntaxCheck.terminationStatus, 0, "apply-all script failed bash -n")
    }

    func testBuildUninstallDaemonScriptCleansHeartbeatAndAppSymlinkSafely() throws {
        let script = GuardService.buildUninstallDaemonScript()
        XCTAssertTrue(script.contains("/usr/bin/pmset -a disablesleep 0"))
        XCTAssertTrue(script.contains(GuardService.installedWebhookPath))
        XCTAssertTrue(script.contains(GuardService.installedHeartbeatPath))
        XCTAssertTrue(script.contains("if [ -L '/usr/local/bin/macguard' ]; then"))
        XCTAssertTrue(script.contains("/Applications/MacGuard.app/*) rm -f '/usr/local/bin/macguard'"))

        let syntaxCheck = Process()
        syntaxCheck.executableURL = URL(fileURLWithPath: "/bin/bash")
        syntaxCheck.arguments = ["-n"]
        let inPipe = Pipe()
        syntaxCheck.standardInput = inPipe
        try syntaxCheck.run()
        inPipe.fileHandleForWriting.write(Data(script.utf8))
        inPipe.fileHandleForWriting.closeFile()
        syntaxCheck.waitUntilExit()
        XCTAssertEqual(syntaxCheck.terminationStatus, 0, "uninstall script failed bash -n")
    }

    func testMergeRunawayProcessesCombinesCPUStuckAndMemoryAlertsSafely() {
        let cpuProc = RunawayProcess(
            pid: 200,
            name: "swiftc",
            cpuPercent: 180.0,
            memoryMB: 1200,
            state: "R",
            isCurrentUser: true,
            reason: .sustainedHighCPU
        )
        let memAlertSamePID = MemoryLeakAlert(
            pid: 200,
            name: "swiftc",
            cpuPercent: 180.0,
            memoryMB: 5200,
            usedPhysFootprint: true,
            state: "R",
            isCurrentUser: true,
            thresholdMB: 2048,
            isExtremeLeak: false,
            pressureLevel: .warn,
            sustainedSeconds: 45
        )
        let windowServerAlert = MemoryLeakAlert(
            pid: 88,
            name: "WindowServer",
            cpuPercent: 15.0,
            memoryMB: 7200,
            usedPhysFootprint: false,
            state: "S",
            isCurrentUser: false,
            thresholdMB: 6144,
            isExtremeLeak: true,
            pressureLevel: .warn,
            sustainedSeconds: 60
        )
        let userLeakAlert = MemoryLeakAlert(
            pid: 300,
            name: "node",
            cpuPercent: 12.0,
            memoryMB: 4800,
            usedPhysFootprint: true,
            state: "S",
            isCurrentUser: true,
            thresholdMB: 2048,
            isExtremeLeak: false,
            pressureLevel: .warn,
            sustainedSeconds: 35
        )

        let merged = GuardService.mergeRunawayProcesses(
            cpuStuck: [cpuProc],
            memoryAlerts: [memAlertSamePID, windowServerAlert, userLeakAlert]
        )
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged[0].pid, 200)
        XCTAssertEqual(merged[0].reason, .sustainedHighCPU)
        XCTAssertEqual(merged[0].memoryMB, 5200)

        let ws = merged.first(where: { $0.pid == 88 })
        XCTAssertEqual(ws?.reason, .sustainedHighMemory)
        XCTAssertEqual(ws?.isCurrentUser, false)

        let node = merged.first(where: { $0.pid == 300 })
        XCTAssertEqual(node?.reason, .sustainedHighMemory)
        XCTAssertEqual(node?.isCurrentUser, true)
    }

    func testHostPowerAndSnapshotReflectACHardeningAndArtifactAudit() {
        let pmsetWithStandby = """
        AC Power:
         sleep                0
         disksleep            0
         womp                 1
         autorestart          1
         standby              1
         ttyskeepawake        0
        """
        let remote = RemoteAccessStatus(sshRemoteLoginEnabled: true, screenSharingEnabled: false)
        let status = GuardService.parseHostPower(pmsetOutput: pmsetWithStandby, remoteAccess: remote)
        XCTAssertFalse(status.isACPowerOptimizedFor24x7)
        XCTAssertTrue(status.acHardening.needsStandbyHardening)
        XCTAssertTrue(status.acHardening.needsTTYsKeepAwakeHardening)
        XCTAssertEqual(status.remoteAccess.sshRemoteLoginEnabled, true)
        XCTAssertEqual(status.remoteAccess.screenSharingEnabled, false)

        let anomalyAudit = HostArtifactAudit(
            state: .permissionAnomaly,
            watchdogInstalled: true,
            clamshellInstalled: false,
            watchdogNeedsSync: false,
            clamshellNeedsSync: false,
            driftedArtifacts: [],
            permissionAnomalies: [
                HostArtifactAnomaly(
                    kind: .libexecDirectory,
                    path: "/usr/local/libexec",
                    anomaly: .directoryNotTraversable,
                    detail: "mode 0700"
                )
            ]
        )
        let snapshotWithAnomaly = GuardStatusSnapshot(
            timestamp: Date(),
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults,
            heartbeatConfiguredOnHost: true,
            artifactAudit: anomalyAudit
        )
        XCTAssertTrue(snapshotWithAnomaly.heartbeatConfiguredOnHost)
        XCTAssertEqual(snapshotWithAnomaly.overallHealth(swapUsedMB: 0), .warning)
    }

    // MARK: - Closed-Display Mode & Safety Guard Tests

    func testParseSleepDisabledFromIORegAndPmset() {
        XCTAssertTrue(GuardService.parseSleepDisabled(#"  |   "SleepDisabled" = Yes"#))
        XCTAssertFalse(GuardService.parseSleepDisabled(#"  |   "SleepDisabled" = No"#))
        XCTAssertTrue(GuardService.parseSleepDisabled(" SleepDisabled\t\t1\n"))
        XCTAssertFalse(GuardService.parseSleepDisabled(" SleepDisabled\t\t0\n"))
        XCTAssertFalse(GuardService.parseSleepDisabled(""))
    }

    func testBuildSetClosedDisplayModeScriptsPassSyntaxAndVerifyGuards() throws {
        let enableScript = GuardService.buildSetClosedDisplayModeScript(
            enabled: true,
            scriptSourcePath: "/Applications/MacGuard.app/Contents/Resources/macguard-clamshell.sh",
            plistSourcePath: "/Applications/MacGuard.app/Contents/Resources/io.github.macguard.clamshell.plist",
            targetLogPath: GuardService.defaultLogPath
        )
        XCTAssertTrue(enableScript.contains("'AC Power'"))
        XCTAssertTrue(enableScript.contains("umask 022"))
        XCTAssertTrue(enableScript.contains("chmod a+rX "))
        XCTAssertTrue(enableScript.contains("umask 077"))
        XCTAssertTrue(enableScript.contains("/usr/bin/pmset -a disablesleep 1"))
        XCTAssertTrue(enableScript.contains("system/io.github.macguard.clamshell"))

        let disableScript = GuardService.buildSetClosedDisplayModeScript(
            enabled: false,
            scriptSourcePath: nil,
            plistSourcePath: nil,
            targetLogPath: GuardService.defaultLogPath
        )
        XCTAssertTrue(disableScript.contains("/usr/bin/pmset -a disablesleep 0"))
        XCTAssertTrue(disableScript.contains("launchctl bootout"))

        for (label, script) in [("enable", enableScript), ("disable", disableScript)] {
            let syntaxCheck = Process()
            syntaxCheck.executableURL = URL(fileURLWithPath: "/bin/bash")
            syntaxCheck.arguments = ["-n"]
            let inPipe = Pipe()
            syntaxCheck.standardInput = inPipe
            try syntaxCheck.run()
            inPipe.fileHandleForWriting.write(Data(script.utf8))
            inPipe.fileHandleForWriting.closeFile()
            syntaxCheck.waitUntilExit()
            XCTAssertEqual(syntaxCheck.terminationStatus, 0, "clamshell \(label) script failed bash -n")
        }
    }

    func testClamshellGuardScriptSafetyEvaluatorScenarios() throws {
        let scriptURL = try XCTUnwrap(
            Bundle.module.url(forResource: "macguard-clamshell", withExtension: "sh", subdirectory: "Resources")
                ?? Bundle.module.url(forResource: "macguard-clamshell", withExtension: "sh"),
            "Missing bundled macguard-clamshell.sh"
        )

        func runEval(batt: String, therm: String) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [scriptURL.path, "--test-eval"]
            var env = ProcessInfo.processInfo.environment
            env["MACGUARD_CLAMSHELL_MOCK_BATT"] = batt
            env["MACGUARD_CLAMSHELL_MOCK_THERM"] = therm
            process.environment = env
            let outPipe = Pipe()
            process.standardOutput = outPipe
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let normalTherm = "Note: No thermal warning level has been recorded\n"

        // 1. Newly plugged in at 7% charging -> MUST remain SAFE (do not disarm while actively charging).
        XCTAssertEqual(
            try runEval(
                batt: "Now drawing from 'AC Power'\n -InternalBattery-0\t7%; charging; 10:00 remaining present: true\n",
                therm: normalTherm
            ),
            "SAFE"
        )

        // 2. Plugged in at 100% charged -> SAFE.
        XCTAssertEqual(
            try runEval(
                batt: "Now drawing from 'AC Power'\n -InternalBattery-0\t100%; charged; 0:00 remaining present: true\n",
                therm: normalTherm
            ),
            "SAFE"
        )

        // 3. Unplugged from AC power (even at 95%) -> DISARM:unplugged immediately.
        XCTAssertEqual(
            try runEval(
                batt: "Now drawing from 'Battery Power'\n -InternalBattery-0\t95%; discharging; 8:10 remaining present: true\n",
                therm: normalTherm
            ),
            "DISARM:unplugged"
        )

        // 4. Plugged into weak charger and discharging at <= 15% -> DISARM:low_battery.
        XCTAssertEqual(
            try runEval(
                batt: "Now drawing from 'AC Power'\n -InternalBattery-0\t12%; discharging; 0:25 remaining present: true\n",
                therm: normalTherm
            ),
            "DISARM:low_battery"
        )

        // 5. Severe thermal throttling (CPU_Speed_Limit <= 50) -> DISARM:overheated.
        XCTAssertEqual(
            try runEval(
                batt: "Now drawing from 'AC Power'\n -InternalBattery-0\t88%; charged; 0:00 remaining present: true\n",
                therm: "CPU_Scheduler_Limit = 100\nCPU_Available_CPUs = 10\nCPU_Speed_Limit = 45\n"
            ),
            "DISARM:overheated"
        )
    }
}
