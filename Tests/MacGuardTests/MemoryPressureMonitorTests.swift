import Darwin
import Foundation
import XCTest
@testable import MacGuardCore

final class MemoryPressureMonitorTests: XCTestCase {
    // MARK: - Kernel Pressure Mapping & Live Smoke Tests

    func testMemoryPressureLevelFromKernelValue() {
        XCTAssertEqual(MemoryPressureLevel.fromKernelValue(0), .normal)
        XCTAssertEqual(MemoryPressureLevel.fromKernelValue(1), .normal)
        XCTAssertEqual(MemoryPressureLevel.fromKernelValue(2), .warn)
        XCTAssertEqual(MemoryPressureLevel.fromKernelValue(3), .warn)
        XCTAssertEqual(MemoryPressureLevel.fromKernelValue(4), .critical)
        XCTAssertEqual(MemoryPressureLevel.fromKernelValue(8), .critical)

        XCTAssertFalse(MemoryPressureLevel.normal.isElevated)
        XCTAssertTrue(MemoryPressureLevel.warn.isElevated)
        XCTAssertTrue(MemoryPressureLevel.critical.isElevated)
    }

    func testReadKernelMemoryPressureLevelLiveSmoke() {
        let level = MemoryPressureMonitor.readKernelMemoryPressureLevel()
        XCTAssertTrue([MemoryPressureLevel.normal, .warn, .critical].contains(level))
    }

    func testReadPhysFootprintMBLiveCurrentProcessAndRestrictedPIDs() {
        // Current test process is owned by the current user, so proc_pid_rusage MUST succeed.
        let selfFootprint = MemoryPressureMonitor.readPhysFootprintMB(pid: getpid())
        XCTAssertNotNil(selfFootprint)
        if let mb = selfFootprint {
            XCTAssertGreaterThan(mb, 0)
            XCTAssertLessThan(mb, 65_536)
        }

        // Invalid PIDs return nil gracefully.
        XCTAssertNil(MemoryPressureMonitor.readPhysFootprintMB(pid: 0))
        XCTAssertNil(MemoryPressureMonitor.readPhysFootprintMB(pid: -1))
        XCTAssertNil(MemoryPressureMonitor.readPhysFootprintMB(pid: Int32.max))

        // PID 1 (launchd, owned by root) returns nil on EPERM when running as non-root.
        if geteuid() != 0 {
            XCTAssertNil(MemoryPressureMonitor.readPhysFootprintMB(pid: 1))
        }
    }

    // MARK: - Name Sanitization & PS Parsing (Zero Argv Leakage)

    func testSanitizeProcessNameStripsPathsFlagsAndSecrets() {
        XCTAssertEqual(
            MemoryPressureMonitor.sanitizeProcessName("/usr/libexec/mds_stores"),
            "mds_stores"
        )
        XCTAssertEqual(
            MemoryPressureMonitor.sanitizeProcessName(
                "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome Helper (Renderer)"
            ),
            "Google Chrome Helper (Renderer)"
        )
        XCTAssertEqual(
            MemoryPressureMonitor.sanitizeProcessName(
                "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Support/WindowServer"
            ),
            "WindowServer"
        )
        // Defense-in-depth: even if CLI args or secrets are mistakenly passed, strip them before basename extraction.
        XCTAssertEqual(
            MemoryPressureMonitor.sanitizeProcessName(
                "/usr/local/bin/python3 --api-key=sk-super-secret-12345"
            ),
            "python3"
        )
        XCTAssertEqual(
            MemoryPressureMonitor.sanitizeProcessName(
                "curl -H Authorization:Bearer-Secret https://example.com"
            ),
            "curl"
        )
        XCTAssertEqual(
            MemoryPressureMonitor.sanitizeProcessName(
                "/opt/homebrew/bin/node TOKEN=topsecret server.js"
            ),
            "node"
        )
        // Control characters are stripped cleanly.
        XCTAssertEqual(
            MemoryPressureMonitor.sanitizeProcessName("  my-worker\n\r\0\t  "),
            "my-worker"
        )
        XCTAssertEqual(MemoryPressureMonitor.sanitizeProcessName("   \n\t "), "")
    }

    func testParsePSMemoryLineUsesPhysFootprintWithRSSFallback() {
        let chromeLine = "  4201   501  12.4 1048576 S    /Applications/Google Chrome.app/Contents/MacOS/Google Chrome Helper (Renderer)"
        let withFootprint = MemoryPressureMonitor.parsePSMemoryLine(chromeLine) { pid in
            XCTAssertEqual(pid, 4201)
            return 3500
        }
        XCTAssertEqual(withFootprint?.pid, 4201)
        XCTAssertEqual(withFootprint?.uid, 501)
        XCTAssertEqual(withFootprint?.physFootprintMB, 3500)
        XCTAssertEqual(withFootprint?.rssMB, 1024)
        XCTAssertEqual(withFootprint?.effectiveMemoryMB, 3500)
        XCTAssertEqual(withFootprint?.usedPhysFootprint, true)
        XCTAssertEqual(withFootprint?.name, "Google Chrome Helper (Renderer)")
        XCTAssertEqual(withFootprint?.state, "S")

        // When proc_pid_rusage returns nil (e.g. EPERM on WindowServer), fall back to RSS cleanly.
        let wsLine = "   312    88   4.2 5242880 R    /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"
        let withFallback = MemoryPressureMonitor.parsePSMemoryLine(wsLine) { _ in nil }
        XCTAssertEqual(withFallback?.pid, 312)
        XCTAssertEqual(withFallback?.uid, 88)
        XCTAssertNil(withFallback?.physFootprintMB)
        XCTAssertEqual(withFallback?.rssMB, 5120)
        XCTAssertEqual(withFallback?.effectiveMemoryMB, 5120)
        XCTAssertEqual(withFallback?.usedPhysFootprint, false)
        XCTAssertEqual(withFallback?.name, "WindowServer")

        // Malformed lines return nil.
        XCTAssertNil(MemoryPressureMonitor.parsePSMemoryLine(""))
        XCTAssertNil(MemoryPressureMonitor.parsePSMemoryLine("not-a-pid 501 0.0 100 S foo"))
        XCTAssertNil(MemoryPressureMonitor.parsePSMemoryLine("123 501 0.0 100"))
    }

    // MARK: - Thresholds & Pressure Gate

    func testDynamicThresholdsAcrossRAMCapacities() {
        // 8 GB Mac -> floors apply (2048 MB elevated, 6144 MB extreme).
        let t8 = MemoryLeakDetector.thresholds(forMemoryTotalGB: 8)
        XCTAssertEqual(t8.elevatedMB, 2048)
        XCTAssertEqual(t8.extremeMB, 6144)

        // 16 GB Mac (16384 MB) -> 15% = 2458 MB, 35% = 5734 -> extreme floor 6144 MB.
        let t16 = MemoryLeakDetector.thresholds(forMemoryTotalGB: 16)
        XCTAssertEqual(t16.elevatedMB, 2458)
        XCTAssertEqual(t16.extremeMB, 6144)

        // 32 GB Mac (32768 MB) -> 15% = 4915 MB, 35% = 11469 MB.
        let t32 = MemoryLeakDetector.thresholds(forMemoryTotalGB: 32)
        XCTAssertEqual(t32.elevatedMB, 4915)
        XCTAssertEqual(t32.extremeMB, 11469)

        // 64 GB Mac (65536 MB) -> 15% = 9830 MB, 35% = 22938 MB.
        let t64 = MemoryLeakDetector.thresholds(forMemoryTotalGB: 64)
        XCTAssertEqual(t64.elevatedMB, 9830)
        XCTAssertEqual(t64.extremeMB, 22938)

        // Invalid / zero RAM falls back safely to floors.
        let tZero = MemoryLeakDetector.thresholds(forMemoryTotalGB: 0)
        XCTAssertEqual(tZero.elevatedMB, 2048)
        XCTAssertEqual(tZero.extremeMB, 6144)
    }

    func testIsSystemUnderPressureLogic() {
        XCTAssertFalse(MemoryLeakDetector.isSystemUnderPressure(pressureLevel: .normal, swapUsedMB: 0, swapWarnMB: 24576))
        XCTAssertFalse(MemoryLeakDetector.isSystemUnderPressure(pressureLevel: .normal, swapUsedMB: 12287, swapWarnMB: 24576))
        XCTAssertTrue(MemoryLeakDetector.isSystemUnderPressure(pressureLevel: .normal, swapUsedMB: 12288, swapWarnMB: 24576))
        XCTAssertTrue(MemoryLeakDetector.isSystemUnderPressure(pressureLevel: .warn, swapUsedMB: 0, swapWarnMB: 24576))
        XCTAssertTrue(MemoryLeakDetector.isSystemUnderPressure(pressureLevel: .critical, swapUsedMB: 0, swapWarnMB: 0))
        XCTAssertFalse(MemoryLeakDetector.isSystemUnderPressure(pressureLevel: .normal, swapUsedMB: 30000, swapWarnMB: 0))
    }

    // MARK: - Sustained Detection, Recovery & Exclusion Rules

    func testSustainedHighMemoryRequiresConsecutiveHitsAndDurationUnderPressure() {
        let detector = MemoryLeakDetector()
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        // On a 32 GB Mac: elevated threshold = 4915 MB, extreme threshold = 11469 MB.
        let leaky = MemoryProcessSample(
            pid: 5100,
            uid: 501,
            physFootprintMB: 5500,
            rssMB: 3200,
            name: "/Applications/Code.app/Contents/MacOS/Electron",
            cpuPercent: 18.0,
            state: "S"
        )

        // Normal pressure + low swap: 5500 MB (< 11469 MB extreme) must NOT trigger even after 60s.
        XCTAssertTrue(detector.evaluate(
            samples: [leaky],
            pressureLevel: .normal,
            swapUsedMB: 2048,
            swapWarnMB: 24576,
            memoryTotalGB: 32,
            now: t0,
            currentUID: 501,
            minSustainedSeconds: 30
        ).isEmpty)
        XCTAssertTrue(detector.evaluate(
            samples: [leaky],
            pressureLevel: .normal,
            swapUsedMB: 2048,
            swapWarnMB: 24576,
            memoryTotalGB: 32,
            now: t0.addingTimeInterval(60),
            currentUID: 501,
            minSustainedSeconds: 30
        ).isEmpty)

        // Under .warn pressure: hit 1 at t1 -> not yet flagged.
        let t1 = t0.addingTimeInterval(100)
        XCTAssertTrue(detector.evaluate(
            samples: [leaky],
            pressureLevel: .warn,
            swapUsedMB: 2048,
            swapWarnMB: 24576,
            memoryTotalGB: 32,
            now: t1,
            currentUID: 501,
            minSustainedSeconds: 30
        ).isEmpty)

        // Hit 2 after only 10s (< 30s) -> rapid manual refresh must NOT false-positive.
        XCTAssertTrue(detector.evaluate(
            samples: [leaky],
            pressureLevel: .warn,
            swapUsedMB: 2048,
            swapWarnMB: 24576,
            memoryTotalGB: 32,
            now: t1.addingTimeInterval(10),
            currentUID: 501,
            minSustainedSeconds: 30
        ).isEmpty)

        // Hit 3 at +31s -> now triggers alert with phys_footprint value and isCurrentUser = true.
        let alerts = detector.evaluate(
            samples: [leaky],
            pressureLevel: .warn,
            swapUsedMB: 2048,
            swapWarnMB: 24576,
            memoryTotalGB: 32,
            now: t1.addingTimeInterval(31),
            currentUID: 501,
            minSustainedSeconds: 30
        )
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.pid, 5100)
        XCTAssertEqual(alerts.first?.name, "Electron")
        XCTAssertEqual(alerts.first?.memoryMB, 5500)
        XCTAssertEqual(alerts.first?.usedPhysFootprint, true)
        XCTAssertEqual(alerts.first?.isCurrentUser, true)
        XCTAssertEqual(alerts.first?.isExtremeLeak, false)
        XCTAssertEqual(alerts.first?.thresholdMB, 4915)
        XCTAssertEqual(alerts.first?.pressureLevel, .warn)

        // Recovery clears tracker; a subsequent single spike does not immediately re-flag.
        XCTAssertTrue(detector.evaluate(
            samples: [],
            pressureLevel: .normal,
            swapUsedMB: 0,
            swapWarnMB: 24576,
            memoryTotalGB: 32,
            now: t1.addingTimeInterval(40),
            currentUID: 501,
            minSustainedSeconds: 30
        ).isEmpty)
        XCTAssertTrue(detector.evaluate(
            samples: [leaky],
            pressureLevel: .warn,
            swapUsedMB: 2048,
            swapWarnMB: 24576,
            memoryTotalGB: 32,
            now: t1.addingTimeInterval(45),
            currentUID: 501,
            minSustainedSeconds: 30
        ).isEmpty)
    }

    func testSwapPressureHalfWarnTriggersElevatedDetection() {
        let detector = MemoryLeakDetector()
        let t0 = Date(timeIntervalSince1970: 3_000_000)
        // 16 GB Mac -> elevated threshold = 2458 MB. swapWarnMB = 24576 -> half = 12288 MB.
        let sample = MemoryProcessSample(
            pid: 6200,
            uid: 501,
            physFootprintMB: 3000,
            rssMB: 2800,
            name: "swift-frontend"
        )

        XCTAssertTrue(detector.evaluate(
            samples: [sample],
            pressureLevel: .normal,
            swapUsedMB: 12288,
            swapWarnMB: 24576,
            memoryTotalGB: 16,
            now: t0,
            currentUID: 501,
            minSustainedSeconds: 30
        ).isEmpty)

        let alerts = detector.evaluate(
            samples: [sample],
            pressureLevel: .normal,
            swapUsedMB: 14000,
            swapWarnMB: 24576,
            memoryTotalGB: 16,
            now: t0.addingTimeInterval(35),
            currentUID: 501,
            minSustainedSeconds: 30
        )
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.name, "swift-frontend")
        XCTAssertEqual(alerts.first?.isCurrentUser, true)
    }

    func testExtremeSingleProcessLeakTriggersEvenUnderNormalPressure() {
        let detector = MemoryLeakDetector()
        let t0 = Date(timeIntervalSince1970: 4_000_000)
        // 32 GB Mac -> extreme threshold = 11469 MB.
        let runaway = MemoryProcessSample(
            pid: 7001,
            uid: 501,
            physFootprintMB: 12_500,
            rssMB: 9_000,
            name: "python3"
        )

        XCTAssertTrue(detector.evaluate(
            samples: [runaway],
            pressureLevel: .normal,
            swapUsedMB: 512,
            swapWarnMB: 24576,
            memoryTotalGB: 32,
            now: t0,
            currentUID: 501,
            minSustainedSeconds: 30
        ).isEmpty)

        let alerts = detector.evaluate(
            samples: [runaway],
            pressureLevel: .normal,
            swapUsedMB: 512,
            swapWarnMB: 24576,
            memoryTotalGB: 32,
            now: t0.addingTimeInterval(30),
            currentUID: 501,
            minSustainedSeconds: 30
        )
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.isExtremeLeak, true)
        XCTAssertEqual(alerts.first?.thresholdMB, 11469)
        XCTAssertEqual(alerts.first?.memoryMB, 12_500)
    }

    func testExclusionsAndWindowServerReadOnlyAlert() {
        let detector = MemoryLeakDetector()
        let t0 = Date(timeIntervalSince1970: 5_000_000)
        let samples = [
            MemoryProcessSample(pid: 0, uid: 0, physFootprintMB: 20_000, rssMB: 20_000, name: "kernel_task"),
            MemoryProcessSample(pid: 1, uid: 0, physFootprintMB: 20_000, rssMB: 20_000, name: "launchd"),
            MemoryProcessSample(pid: 50, uid: 0, physFootprintMB: 15_000, rssMB: 15_000, name: "fseventsd"),
            MemoryProcessSample(pid: 51, uid: 0, physFootprintMB: 15_000, rssMB: 15_000, name: "mds"),
            MemoryProcessSample(pid: 52, uid: 0, physFootprintMB: 15_000, rssMB: 15_000, name: "mds_stores"),
            // WindowServer typically returns EPERM for phys_footprint (nil) and falls back to RSS.
            MemoryProcessSample(pid: 180, uid: 88, physFootprintMB: nil, rssMB: 7_200, name: "WindowServer"),
            // Even if WindowServer hypothetically matched currentUID, it MUST remain non-terminable.
            MemoryProcessSample(pid: 181, uid: 501, physFootprintMB: 7_100, rssMB: 7_100, name: "WindowServer"),
            // Another user's process is also read-only (isCurrentUser = false).
            MemoryProcessSample(pid: 900, uid: 502, physFootprintMB: 6_500, rssMB: 6_500, name: "OtherUserApp")
        ]

        _ = detector.evaluate(
            samples: samples,
            pressureLevel: .critical,
            swapUsedMB: 20_000,
            swapWarnMB: 24576,
            memoryTotalGB: 16,
            now: t0,
            currentUID: 501,
            minSustainedSeconds: 30
        )

        let alerts = detector.evaluate(
            samples: samples,
            pressureLevel: .critical,
            swapUsedMB: 20_000,
            swapWarnMB: 24576,
            memoryTotalGB: 16,
            now: t0.addingTimeInterval(35),
            currentUID: 501,
            minSustainedSeconds: 30
        )

        let names = Set(alerts.map(\.name))
        XCTAssertFalse(names.contains("kernel_task"))
        XCTAssertFalse(names.contains("launchd"))
        XCTAssertFalse(names.contains("fseventsd"))
        XCTAssertFalse(names.contains("mds"))
        XCTAssertFalse(names.contains("mds_stores"))
        XCTAssertTrue(names.contains("WindowServer"))
        XCTAssertTrue(names.contains("OtherUserApp"))

        // WindowServer alerts MUST ALWAYS have isCurrentUser == false and RSS fallback works cleanly.
        let wsAlerts = alerts.filter { $0.name == "WindowServer" }
        XCTAssertEqual(wsAlerts.count, 2)
        for ws in wsAlerts {
            XCTAssertFalse(ws.isCurrentUser, "WindowServer must NEVER be marked terminable")
        }
        XCTAssertEqual(wsAlerts.first(where: { $0.pid == 180 })?.usedPhysFootprint, false)
        XCTAssertEqual(wsAlerts.first(where: { $0.pid == 180 })?.memoryMB, 7_200)

        let otherAlert = alerts.first(where: { $0.pid == 900 })
        XCTAssertEqual(otherAlert?.isCurrentUser, false)
    }

    func testPIDReuseResetsSustainedTracker() {
        let detector = MemoryLeakDetector()
        let t0 = Date(timeIntervalSince1970: 6_000_000)

        let oldProc = MemoryProcessSample(pid: 8888, uid: 501, physFootprintMB: 8000, rssMB: 8000, name: "OldApp")
        let reusedProc = MemoryProcessSample(pid: 8888, uid: 501, physFootprintMB: 8000, rssMB: 8000, name: "NewApp")

        _ = detector.evaluate(
            samples: [oldProc],
            pressureLevel: .warn,
            swapUsedMB: 0,
            swapWarnMB: 24576,
            memoryTotalGB: 16,
            now: t0,
            currentUID: 501,
            minSustainedSeconds: 30
        )

        // Same PID reused by a different executable at +40s must reset timer and NOT immediately alert.
        let afterReuse = detector.evaluate(
            samples: [reusedProc],
            pressureLevel: .warn,
            swapUsedMB: 0,
            swapWarnMB: 24576,
            memoryTotalGB: 16,
            now: t0.addingTimeInterval(40),
            currentUID: 501,
            minSustainedSeconds: 30
        )
        XCTAssertTrue(afterReuse.isEmpty)

        // Sustained for another 30s as NewApp -> now alerts.
        let afterSustained = detector.evaluate(
            samples: [reusedProc],
            pressureLevel: .warn,
            swapUsedMB: 0,
            swapWarnMB: 24576,
            memoryTotalGB: 16,
            now: t0.addingTimeInterval(71),
            currentUID: 501,
            minSustainedSeconds: 30
        )
        XCTAssertEqual(afterSustained.count, 1)
        XCTAssertEqual(afterSustained.first?.name, "NewApp")
    }

    // MARK: - Top Memory Consumers Attribution

    func testTopMemoryConsumersAttributionAndFormatting() {
        let samples = [
            MemoryProcessSample(pid: 0, uid: 0, physFootprintMB: 50_000, rssMB: 50_000, name: "kernel_task"),
            MemoryProcessSample(pid: 1, uid: 0, physFootprintMB: 10_000, rssMB: 10_000, name: "launchd"),
            MemoryProcessSample(
                pid: 201,
                uid: 501,
                physFootprintMB: 8_704, // 8.5 GB
                rssMB: 4_096,
                name: "/Applications/VSCode.app/Contents/MacOS/Electron --secret=abc"
            ),
            MemoryProcessSample(
                pid: 202,
                uid: 88,
                physFootprintMB: nil,
                rssMB: 4_301, // 4.2 GB
                name: "/System/Library/.../WindowServer"
            ),
            MemoryProcessSample(
                pid: 203,
                uid: 501,
                physFootprintMB: 2_150, // 2.1 GB
                rssMB: 1_500,
                name: "/usr/bin/python3 --token=xyz"
            ),
            MemoryProcessSample(
                pid: 204,
                uid: 501,
                physFootprintMB: 1_024, // 1.0 GB (4th place, trimmed by limit=3)
                rssMB: 1_024,
                name: "Safari"
            )
        ]

        let entries = MemoryPressureMonitor.topMemoryConsumers(samples: samples, limit: 3, currentUID: 501)
        XCTAssertEqual(entries.count, 3)

        XCTAssertEqual(entries[0].pid, 201)
        XCTAssertEqual(entries[0].name, "Electron")
        XCTAssertEqual(entries[0].memoryMB, 8_704)
        XCTAssertTrue(entries[0].isCurrentUser)
        XCTAssertEqual(entries[0].formattedLabel, "Electron(8.5 GB)")

        XCTAssertEqual(entries[1].pid, 202)
        XCTAssertEqual(entries[1].name, "WindowServer")
        XCTAssertEqual(entries[1].memoryMB, 4_301)
        XCTAssertFalse(entries[1].isCurrentUser)
        XCTAssertEqual(entries[1].formattedLabel, "WindowServer(4.2 GB)")

        XCTAssertEqual(entries[2].pid, 203)
        XCTAssertEqual(entries[2].name, "python3")
        XCTAssertEqual(entries[2].memoryMB, 2_150)
        XCTAssertTrue(entries[2].isCurrentUser)
        XCTAssertEqual(entries[2].formattedLabel, "python3(2.1 GB)")

        let summary = MemoryPressureMonitor.topMemoryConsumersSummary(samples: samples, limit: 3, currentUID: 501)
        XCTAssertEqual(summary, "Electron(8.5 GB), WindowServer(4.2 GB), python3(2.1 GB)")
        XCTAssertFalse(summary.contains("secret"))
        XCTAssertFalse(summary.contains("token"))
        XCTAssertFalse(summary.contains("Safari"))
        XCTAssertFalse(summary.contains("kernel_task"))
    }

    func testReadProcessSamplesLiveSmoke() {
        let samples = MemoryPressureMonitor.readProcessSamples()
        XCTAssertFalse(samples.isEmpty)
        let selfPID = Int(getpid())
        XCTAssertFalse(samples.contains(where: { $0.pid == selfPID }))
        XCTAssertFalse(samples.contains(where: { $0.pid <= 1 }))
        XCTAssertTrue(samples.allSatisfy { !$0.name.isEmpty && !$0.name.contains("/") })

        let summary = MemoryPressureMonitor.topMemoryConsumersSummary(samples: samples, limit: 3)
        XCTAssertFalse(summary.isEmpty)
        XCTAssertTrue(summary.contains(" GB)"))
    }
}
