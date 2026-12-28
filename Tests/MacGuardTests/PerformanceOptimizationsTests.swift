import Darwin
import Foundation
import XCTest
@testable import MacGuardCore

final class PerformanceOptimizationsTests: XCTestCase {
    // MARK: - SystemMetricsCollector Fast / Slow / Full Presets

    func testSampleOptionsPresetsAndEquality() {
        let full = SystemMetricsCollector.SampleOptions.full
        XCTAssertTrue(full.includeCPU)
        XCTAssertTrue(full.includeMemory)
        XCTAssertTrue(full.includeNetwork)
        XCTAssertTrue(full.includeDisk)
        XCTAssertTrue(full.includePurgeableDisk)
        XCTAssertTrue(full.includeBattery)
        XCTAssertTrue(full.includeBatteryTemperature)
        XCTAssertTrue(full.includeThermal)

        let fast = SystemMetricsCollector.SampleOptions.menuBarFast(
            showCPU: true,
            showMemory: false,
            showNetwork: true
        )
        XCTAssertTrue(fast.includeCPU)
        XCTAssertFalse(fast.includeMemory)
        XCTAssertTrue(fast.includeNetwork)
        XCTAssertFalse(fast.includeDisk)
        XCTAssertFalse(fast.includePurgeableDisk)
        XCTAssertFalse(fast.includeBattery)
        XCTAssertFalse(fast.includeBatteryTemperature)

        let slow = SystemMetricsCollector.SampleOptions.slowBackground
        XCTAssertFalse(slow.includeCPU)
        XCTAssertFalse(slow.includeMemory)
        XCTAssertFalse(slow.includeNetwork)
        XCTAssertTrue(slow.includeDisk)
        XCTAssertFalse(slow.includePurgeableDisk)
        XCTAssertTrue(slow.includeBattery)
        XCTAssertFalse(slow.includeBatteryTemperature)
    }

    func testSystemMetricsCollectorMenuBarFastPreservesCachedSlowValuesAndIsSub10ms() {
        let collector = SystemMetricsCollector()

        // Seed slow cache with a full sample.
        let full = collector.sample(options: .full)
        XCTAssertEqual(full.rootDisk.mountPath, "/")
        XCTAssertGreaterThan(full.rootDisk.totalGB, 0)
        XCTAssertGreaterThanOrEqual(full.rootDisk.freeGB, 0)
        XCTAssertLessThanOrEqual(full.rootDisk.freeGB, full.rootDisk.totalGB)
        XCTAssertFalse(full.volumes.isEmpty)
        XCTAssertGreaterThan(full.uptimeSeconds, 0)

        // Warm up CPU/network deltas, then benchmark menuBarFast.
        let fastOptions = SystemMetricsCollector.SampleOptions.menuBarFast(
            showCPU: true,
            showMemory: true,
            showNetwork: true
        )
        _ = collector.sample(options: fastOptions)

        let startNanos = DispatchTime.now().uptimeNanoseconds
        let fast = collector.sample(options: fastOptions)
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000.0

        XCTAssertLessThan(elapsedMs, 10.0, "menuBarFast tick should complete in < 10ms, took \(elapsedMs)ms")

        // Cached slow values (disk, volumes, importantFreeGB, battery) must remain coherent.
        XCTAssertEqual(fast.rootDisk, full.rootDisk)
        XCTAssertEqual(fast.volumes, full.volumes)
        XCTAssertEqual(fast.battery, full.battery)
        XCTAssertGreaterThan(fast.memoryTotalGB, 0)
        XCTAssertGreaterThanOrEqual(fast.uptimeSeconds, full.uptimeSeconds)
        XCTAssertTrue((0.0...100.0).contains(fast.cpuPercent))

        // slowBackground refreshes statfs disk + battery without wiping cached importantFreeGB or fast CPU/memory.
        let slow = collector.sample(options: .slowBackground)
        XCTAssertEqual(slow.rootDisk.mountPath, "/")
        XCTAssertGreaterThan(slow.rootDisk.totalGB, 0)
        XCTAssertEqual(slow.rootDisk.importantFreeGB, full.rootDisk.importantFreeGB)
        XCTAssertEqual(slow.memoryUsedGB, fast.memoryUsedGB)
        XCTAssertEqual(slow.swapUsedMB, fast.swapUsedMB)
        XCTAssertEqual(slow.battery.hasBattery, full.battery.hasBattery)
        if full.battery.hasBattery {
            XCTAssertEqual(slow.battery.temperatureC, full.battery.temperatureC)
        }
    }

    func testSystemMetricsCollectorDefaultSampleBackwardCompat() {
        let collector = SystemMetricsCollector()
        let first = collector.sample()
        Thread.sleep(forTimeInterval: 0.03)
        let second = collector.sample()

        XCTAssertEqual(first.cpuPercent, 0)
        XCTAssertTrue((0.0...100.0).contains(second.cpuPercent))
        XCTAssertGreaterThan(second.memoryTotalGB, 0)
        XCTAssertGreaterThan(second.rootDisk.totalGB, 0)
        XCTAssertGreaterThan(second.uptimeSeconds, 0)
        XCTAssertGreaterThanOrEqual(second.uptimeSeconds, first.uptimeSeconds)
    }

    // MARK: - NativeProcessInspector (libproc, IOKit, Plist, PS Fallback)

    func testLookupPIDsFindsLaunchdAndCurrentProcess() {
        let launchdPIDs = NativeProcessInspector.lookupPIDs(processName: "launchd")
        XCTAssertTrue(launchdPIDs.contains(1), "Expected PID 1 for launchd, got \(launchdPIDs)")

        let selfPID = Int(getpid())
        let selfName = ProcessInfo.processInfo.processName
        let selfMatches = NativeProcessInspector.lookupPIDs(processName: selfName)
        XCTAssertTrue(
            selfMatches.contains(selfPID),
            "Expected current process \(selfName) (\(selfPID)) in \(selfMatches)"
        )

        let nonexistent = NativeProcessInspector.lookupPIDs(processName: "macguard_nonexistent_proc_xyz_99999")
        XCTAssertTrue(nonexistent.isEmpty)
        XCTAssertTrue(NativeProcessInspector.lookupPIDs(processName: "").isEmpty)
    }

    func testReadDaemonMetricNativeCurrentProcessAndEPERMHandling() {
        let selfPID = Int(getpid())
        let selfMetric = NativeProcessInspector.readDaemonMetricNative(
            name: "self-test",
            pids: [selfPID],
            thresholdMB: 4096
        )
        XCTAssertNotNil(selfMetric)
        XCTAssertEqual(selfMetric?.pid, selfPID)
        XCTAssertGreaterThan(selfMetric?.memoryMB ?? 0, 0)
        XCTAssertTrue(["running", "sleeping", "idle", "stopped", "zombie"].contains(selfMetric?.state ?? ""))

        let stoppedMetric = NativeProcessInspector.readDaemonMetricNative(
            name: "fseventsd",
            pids: [],
            thresholdMB: 4096
        )
        XCTAssertEqual(stoppedMetric?.pid, nil)
        XCTAssertEqual(stoppedMetric?.state, "stopped")

        // When non-root inspects root-owned launchd (PID 1), proc_pid_rusage returns EPERM -> nil gracefully.
        if geteuid() != 0 {
            let rootMetric = NativeProcessInspector.readDaemonMetricNative(
                name: "launchd",
                pids: [1],
                thresholdMB: 4096
            )
            XCTAssertNil(rootMetric)
        }
    }

    func testSampleTargetDaemonsNativeReturnsAllThreeTargets() {
        let metrics = NativeProcessInspector.sampleTargetDaemonsNative(config: .defaults)
        XCTAssertEqual(metrics.map(\.name), ["fseventsd", "mds", "mds_stores"])
        XCTAssertEqual(metrics[0].thresholdMB, GuardConfig.defaults.fseventsdMaxMB)
        XCTAssertEqual(metrics[1].thresholdMB, GuardConfig.defaults.mdsMaxMB)
        XCTAssertEqual(metrics[2].thresholdMB, GuardConfig.defaults.mdsStoresMaxMB)
    }

    func testReadSleepDisabledViaIOKitLiveSmoke() {
        let value = NativeProcessInspector.readSleepDisabledViaIOKit()
        XCTAssertNotNil(value, "IOPMrootDomain should be readable via IOKit on macOS")
    }

    func testReadAutoOSUpdateRestartNativePlistParsing() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macguard-plist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func writePlist(_ dict: [String: Any], filename: String) throws -> String {
            let url = tempDir.appendingPathComponent(filename)
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
            try data.write(to: url)
            return url.path
        }

        let truePath = try writePlist(["AutomaticallyInstallMacOSUpdates": true], filename: "true.plist")
        XCTAssertEqual(NativeProcessInspector.readAutoOSUpdateRestartNative(plistPath: truePath), true)

        let falsePath = try writePlist(["AutomaticallyInstallMacOSUpdates": 0], filename: "false.plist")
        XCTAssertEqual(NativeProcessInspector.readAutoOSUpdateRestartNative(plistPath: falsePath), false)

        let absentPath = try writePlist(["OtherKey": true], filename: "absent.plist")
        XCTAssertNil(NativeProcessInspector.readAutoOSUpdateRestartNative(plistPath: absentPath))

        let badPath = tempDir.appendingPathComponent("corrupt.plist")
        try Data("not a valid plist".utf8).write(to: badPath)
        XCTAssertNil(NativeProcessInspector.readAutoOSUpdateRestartNative(plistPath: badPath.path))

        XCTAssertNil(NativeProcessInspector.readAutoOSUpdateRestartNative(
            plistPath: tempDir.appendingPathComponent("missing.plist").path
        ))
    }

    // MARK: - WatchdogDaemonStateSnapshot Atomic Write/Read, Freshness & Symlink Guards

    func testWatchdogDaemonStateSnapshotAtomicWriteReadExpiryAndSymlinkRefusal() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macguard-state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let statePath = tempDir.appendingPathComponent("state.json").path
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let daemons = [
            DaemonMetric(name: "fseventsd", pid: 101, memoryMB: 128, compressedMB: 0, state: "sleeping", thresholdMB: 4096),
            DaemonMetric(name: "mds", pid: 102, memoryMB: 96, compressedMB: 0, state: "running", thresholdMB: 2048),
            DaemonMetric(name: "mds_stores", pid: 103, memoryMB: 512, compressedMB: 0, state: "sleeping", thresholdMB: 2048)
        ]

        let snapshot = WatchdogDaemonStateSnapshot(
            schemaVersion: 1,
            timestampEpoch: now.timeIntervalSince1970,
            daemons: daemons
        )
        try NativeProcessInspector.writeDaemonStateAtomic(snapshot, toPath: statePath)

        // Verify mode is world-readable 0644.
        var st = stat()
        XCTAssertEqual(lstat(statePath, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o644)

        // Fresh read succeeds within maxAgeSeconds (360s default).
        let fresh = NativeProcessInspector.readFreshDaemonState(
            path: statePath,
            maxAgeSeconds: 360,
            now: now.addingTimeInterval(120)
        )
        XCTAssertEqual(fresh, daemons)

        // Stale read expires cleanly beyond maxAgeSeconds.
        let stale = NativeProcessInspector.readFreshDaemonState(
            path: statePath,
            maxAgeSeconds: 360,
            now: now.addingTimeInterval(361)
        )
        XCTAssertNil(stale)

        // Symlink target MUST be refused for both read and write.
        let symlinkPath = tempDir.appendingPathComponent("state-link.json").path
        try FileManager.default.createSymbolicLink(atPath: symlinkPath, withDestinationPath: statePath)
        XCTAssertNil(NativeProcessInspector.readFreshDaemonState(
            path: symlinkPath,
            maxAgeSeconds: 360,
            now: now
        ))
        XCTAssertThrowsError(
            try NativeProcessInspector.writeDaemonStateAtomic(snapshot, toPath: symlinkPath)
        )

        // Symlink parent directory MUST be refused for write.
        let realSubdir = tempDir.appendingPathComponent("real-dir")
        try FileManager.default.createDirectory(at: realSubdir, withIntermediateDirectories: true)
        let linkSubdir = tempDir.appendingPathComponent("link-dir").path
        try FileManager.default.createSymbolicLink(atPath: linkSubdir, withDestinationPath: realSubdir.path)
        XCTAssertThrowsError(
            try NativeProcessInspector.writeDaemonStateAtomic(
                snapshot,
                toPath: "\(linkSubdir)/state.json"
            )
        )
    }

    // MARK: - Single-`ps` Daemon Sampling Fallback

    func testBuildDaemonMetricsFromPSOutputPriorityAndStateMapping() {
        let psOutput = """
          101  131072 Ss
          201   65536 R
          301  524288 S
          302  102400 U+
        """
        let pidsByName: [String: [Int]] = [
            "fseventsd": [101],
            "mds": [201],
            "mds_stores": [301, 302]
        ]

        let metrics = NativeProcessInspector.buildDaemonMetricsFromPSOutput(
            psOutput,
            pidsByName: pidsByName,
            config: .defaults
        )

        XCTAssertEqual(metrics.count, 3)
        XCTAssertEqual(metrics[0].name, "fseventsd")
        XCTAssertEqual(metrics[0].pid, 101)
        XCTAssertEqual(metrics[0].memoryMB, 128)
        XCTAssertEqual(metrics[0].state, "sleeping")

        XCTAssertEqual(metrics[1].name, "mds")
        XCTAssertEqual(metrics[1].pid, 201)
        XCTAssertEqual(metrics[1].memoryMB, 64)
        XCTAssertEqual(metrics[1].state, "running")

        // Stuck PID 302 takes priority over higher-memory sleeping PID 301.
        XCTAssertEqual(metrics[2].name, "mds_stores")
        XCTAssertEqual(metrics[2].pid, 302)
        XCTAssertEqual(metrics[2].memoryMB, 100)
        XCTAssertEqual(metrics[2].state, "stuck")
        XCTAssertTrue(metrics[2].isStuck)
    }

    func testSampleDaemonsViaSinglePSLiveSmokeAndLatency() {
        let startNanos = DispatchTime.now().uptimeNanoseconds
        let metrics = NativeProcessInspector.sampleDaemonsViaSinglePS(config: .defaults)
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000.0

        XCTAssertEqual(metrics.map(\.name), ["fseventsd", "mds", "mds_stores"])
        // Single `ps` must be far faster than the old 1,060ms `/usr/bin/top -l 1`.
        XCTAssertLessThan(elapsedMs, 500.0, "sampleDaemonsViaSinglePS took \(elapsedMs)ms")

        // On a live macOS host, fseventsd is always running and must report a valid PID & state.
        if let fseventsd = metrics.first(where: { $0.name == "fseventsd" }), fseventsd.isRunning {
            XCTAssertGreaterThan(fseventsd.pid ?? 0, 0)
            XCTAssertGreaterThan(fseventsd.memoryMB, 0)
            XCTAssertNotEqual(fseventsd.state, "unknown")
        }
    }

    // MARK: - MemoryPressureMonitor Cross-UID EPERM Elimination

    func testMemoryPressureMonitorSkipsCrossUIDPhysFootprintWhenNonRoot() {
        let psOutput = """
            1     0   0.1   16384 Ss   /sbin/launchd
           88     0   0.2   65536 Ss   /System/Library/Frameworks/CoreServices.framework/fseventsd
          312    88   4.2 5242880 R    /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
         4201   501  12.4 1048576 S    /Applications/Google Chrome.app/Contents/MacOS/Google Chrome Helper (Renderer)
         4202   502   1.0  524288 S    /usr/bin/python3
        """

        // Non-root caller (UID 501): MUST only invoke physFootprintReader for UID 501 (PID 4201).
        var nonRootProbedPIDs: [Int32] = []
        let nonRootSamples = MemoryPressureMonitor.parsePSMemoryOutput(
            psOutput,
            excludingPID: nil,
            currentUID: 501
        ) { pid in
            nonRootProbedPIDs.append(pid)
            return 3500
        }

        XCTAssertEqual(nonRootProbedPIDs, [4201], "Cross-UID PIDs must skip proc_pid_rusage when non-root")

        let ws = nonRootSamples.first(where: { $0.pid == 312 })
        XCTAssertEqual(ws?.name, "WindowServer")
        XCTAssertNil(ws?.physFootprintMB)
        XCTAssertEqual(ws?.rssMB, 5120)
        XCTAssertEqual(ws?.effectiveMemoryMB, 5120)
        XCTAssertEqual(ws?.usedPhysFootprint, false)

        let chrome = nonRootSamples.first(where: { $0.pid == 4201 })
        XCTAssertEqual(chrome?.physFootprintMB, 3500)
        XCTAssertEqual(chrome?.effectiveMemoryMB, 3500)
        XCTAssertEqual(chrome?.usedPhysFootprint, true)

        // Root caller (UID 0): permitted to probe all non-PID-1 processes.
        var rootProbedPIDs: [Int32] = []
        let rootSamples = MemoryPressureMonitor.parsePSMemoryOutput(
            psOutput,
            excludingPID: nil,
            currentUID: 0
        ) { pid in
            rootProbedPIDs.append(pid)
            return 2048
        }
        XCTAssertEqual(Set(rootProbedPIDs), Set([88, 312, 4201, 4202]))
        XCTAssertEqual(rootSamples.count, 4)
        XCTAssertTrue(rootSamples.allSatisfy { $0.usedPhysFootprint })
    }
}
