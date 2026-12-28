import Darwin
import Dispatch
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import notify

// MARK: - Models

/// Reason why the Closed-Display Mode safety guard automatically restored normal macOS sleep.
public enum ClamshellDisarmReason: String, Codable, Equatable, Sendable {
    case unplugged
    case lowBattery = "low_battery"
    case overheated
}

/// Result of evaluating live AC power, battery, and thermal safety conditions.
public enum ClamshellSafetyVerdict: Equatable, Sendable {
    case safe
    case disarm(ClamshellDisarmReason)
}

/// Pure input snapshot for `ClamshellEventGuard.evaluateSafety`.
public struct ClamshellSafetyInput: Equatable, Sendable {
    public let isOnACPower: Bool
    public let batteryPercent: Int?
    public let isDischarging: Bool
    public let thermalPressureLevel: Int
    public let cpuSpeedLimitPercent: Int?

    public init(
        isOnACPower: Bool,
        batteryPercent: Int?,
        isDischarging: Bool,
        thermalPressureLevel: Int,
        cpuSpeedLimitPercent: Int? = nil
    ) {
        self.isOnACPower = isOnACPower
        self.batteryPercent = batteryPercent
        self.isDischarging = isDischarging
        self.thermalPressureLevel = thermalPressureLevel
        self.cpuSpeedLimitPercent = cpuSpeedLimitPercent
    }
}

/// JSON state snapshot written atomically by `macguard-helper sample-daemons --write-state <path>`.
/// Matches `WatchdogDaemonStateSnapshot` so non-root `MacGuard.app` and `macguard-cli` can read it
/// with zero subprocesses.
internal struct ClamshellDaemonStatePayload: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let timestampEpoch: TimeInterval
    let daemons: [DaemonMetric]
}

// MARK: - Zero-Polling Event-Driven Clamshell Safety Guard & Root Daemon Sampler

/// Native Swift root helper backing:
/// 1. `macguard-helper clamshell-guard`: zero-polling `<10ms` event-driven Closed-Display Mode
///    safety daemon using `IOPSNotificationCreateRunLoopSource` + Darwin `notify_register_dispatch`.
/// 2. `macguard-helper sample-daemons [--write-state <path>]`: `<5ms` `libproc` daemon sampler
///    replacing `/usr/bin/top -l 1` and `/usr/bin/pgrep` inside `macguard-watchdog.sh`.
public enum ClamshellEventGuard {
    public static let clamshellLabel = "io.github.macguard.clamshell"
    public static let clamshellPlistPath = "/Library/LaunchDaemons/io.github.macguard.clamshell.plist"
    public static let defaultConfigPath = "/usr/local/etc/macguard-watchdog.conf"
    public static let defaultWebhookPath = "/usr/local/etc/macguard-watchdog.webhook"
    public static let defaultMinDischargingBatteryPercent = 15
    public static let defaultMinThermalCPULimit = 50
    public static let criticalThermalPressureLevel = 3
    public static let thermalPressureNotificationName = "com.apple.system.thermalpressurelevel"

    private static let bytesPerMB = 1_048_576.0
    private static let nonRootExitCode: Int32 = 4

    // MARK: - Pure Safety Evaluator

    /// Evaluates whether Closed-Display Mode (`pmset disablesleep 1`) remains safe.
    ///
    /// Rules:
    /// - Not on AC power -> `.disarm(.unplugged)`
    /// - Discharging with battery <= `minDischargingBatteryPercent` -> `.disarm(.lowBattery)`
    ///   (charging on AC at e.g. 7% remains `.safe`)
    /// - `thermalPressureLevel >= 3` (Apple `OSThermalPressureLevel` critical/trapping) OR
    ///   `cpuSpeedLimitPercent <= minThermalCPULimit` -> `.disarm(.overheated)`
    public static func evaluateSafety(
        _ input: ClamshellSafetyInput,
        minDischargingBatteryPercent: Int = 15,
        minThermalCPULimit: Int = 50
    ) -> ClamshellSafetyVerdict {
        if !input.isOnACPower {
            return .disarm(.unplugged)
        }

        if input.isDischarging,
           let percent = input.batteryPercent,
           percent <= minDischargingBatteryPercent
        {
            return .disarm(.lowBattery)
        }

        if input.thermalPressureLevel >= Self.criticalThermalPressureLevel {
            return .disarm(.overheated)
        }

        if let cpuLimit = input.cpuSpeedLimitPercent,
           cpuLimit <= minThermalCPULimit
        {
            return .disarm(.overheated)
        }

        return .safe
    }

    // MARK: - Event-Driven Root Daemon (`clamshell-guard`)

    /// Runs the zero-polling event-driven Closed-Display Mode safety guard until a safety
    /// condition trips, `SleepDisabled` is externally cleared, or `SIGTERM`/`SIGINT` arrives.
    /// Refuses non-root execution immediately with exit code `4`.
    public static func runEventDrivenDaemon() -> Int32 {
        guard geteuid() == 0 else {
            Self.writeStderr("macguard-helper clamshell-guard must be run as root\n")
            return Self.nonRootExitCode
        }

        // If SleepDisabled was already turned off externally, retire cleanly without disarming.
        if Self.readSleepDisabledViaIOKit() != true {
            Self.cleanupSelfDaemon()
            return 0
        }

        guard let mainRunLoop = CFRunLoopGetCurrent() ?? CFRunLoopGetMain() else {
            Self.writeStderr("Failed to acquire CFRunLoop; disarming for safety\n")
            Self.restoreNormalSleep()
            Self.cleanupSelfDaemon()
            return 1
        }
        let eventQueue = DispatchQueue(label: "io.github.macguard.clamshell.events", qos: .userInitiated)
        let runtime = DaemonRuntime(mainRunLoop: mainRunLoop, eventQueue: eventQueue)

        // Register thermal notification token first so initial evaluation can read live state.
        var thermalToken: Int32 = 0
        let notifyStatus = notify_register_dispatch(
            Self.thermalPressureNotificationName,
            &thermalToken,
            eventQueue
        ) { token in
            var rawLevel: UInt64 = 0
            notify_get_state(token, &rawLevel)
            runtime.handleEventCheck(thermalLevelOverride: Int(rawLevel))
        }
        defer {
            if notifyStatus == NOTIFY_STATUS_OK {
                notify_cancel(thermalToken)
            }
        }

        let initialThermal: Int = {
            guard notifyStatus == NOTIFY_STATUS_OK else {
                return Self.readThermalPressureLevelOnce()
            }
            var rawLevel: UInt64 = 0
            if notify_get_state(thermalToken, &rawLevel) == NOTIFY_STATUS_OK {
                return Int(rawLevel)
            }
            return 0
        }()

        // Immediate initial safety evaluation before entering the run loop.
        let initialInput = Self.sampleCurrentSafetyInput(thermalLevelOverride: initialThermal)
        if case .disarm(let reason) = Self.evaluateSafety(initialInput) {
            runtime.disarmOnce(reason: reason)
            return 0
        }

        // Register zero-polling IOKit power source run-loop source (<10ms wakeup on AC/battery changes).
        let contextPtr = Unmanaged.passUnretained(runtime).toOpaque()
        guard let powerSource = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let context else { return }
                let rt = Unmanaged<DaemonRuntime>.fromOpaque(context).takeUnretainedValue()
                rt.scheduleEventCheck()
            },
            contextPtr
        )?.takeRetainedValue() else {
            Self.writeStderr("Failed to create IOPSNotificationCreateRunLoopSource; disarming for safety\n")
            runtime.disarmOnce(reason: .unplugged)
            return 1
        }
        CFRunLoopAddSource(mainRunLoop, powerSource, .defaultMode)
        defer {
            CFRunLoopRemoveSource(mainRunLoop, powerSource, .defaultMode)
        }

        // Clean SIGTERM / SIGINT handling so external `launchctl bootout` exits 0 without false disarm.
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: eventQueue)
        sigTermSource.setEventHandler {
            runtime.handleExternalStop()
        }
        sigTermSource.resume()

        let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: eventQueue)
        sigIntSource.setEventHandler {
            runtime.handleExternalStop()
        }
        sigIntSource.resume()

        defer {
            sigTermSource.cancel()
            sigIntSource.cancel()
        }

        CFRunLoopRun()
        return 0
    }

    // MARK: - Root Watchdog Sampler (`sample-daemons`)

    /// Samples `fseventsd`, `mds`, and `mds_stores` natively via Darwin `libproc` (`<5ms`, zero subprocesses),
    /// optionally writes a `0644` atomic JSON snapshot to `writeStatePath` (refusing symlinks on parent/target),
    /// and prints 3 tab-separated lines `<name>\t<pid>\t<mem_mb>\t<cmprs_mb>\t<state>` to stdout.
    /// Refuses non-root execution immediately with exit code `4`.
    public static func runSampleDaemonsCommand(writeStatePath: String?) -> Int32 {
        guard geteuid() == 0 else {
            Self.writeStderr("macguard-helper sample-daemons must be run as root\n")
            return Self.nonRootExitCode
        }

        let config = GuardService.shared.readConfig()
        let metrics = Self.sampleTargetDaemonsNative(config: config)

        if let targetPath = writeStatePath, !targetPath.isEmpty {
            let payload = ClamshellDaemonStatePayload(
                schemaVersion: 1,
                timestampEpoch: Date().timeIntervalSince1970,
                daemons: metrics
            )
            do {
                try Self.writeStateSnapshotAtomic(payload, toPath: targetPath, requireRootParent: true)
            } catch {
                Self.writeStderr("Failed to write daemon state snapshot: \(error.localizedDescription)\n")
                return 1
            }
        }

        let tsv = Self.formatSampleDaemonsTSV(metrics)
        Self.writeStdout(tsv)
        return 0
    }

    // MARK: - Daemon Runtime State Machine

    private final class DaemonRuntime: @unchecked Sendable {
        private let lock = NSLock()
        private let mainRunLoop: CFRunLoop
        private let eventQueue: DispatchQueue
        private var didFinish = false

        init(mainRunLoop: CFRunLoop, eventQueue: DispatchQueue) {
            self.mainRunLoop = mainRunLoop
            self.eventQueue = eventQueue
        }

        func scheduleEventCheck() {
            self.eventQueue.async {
                self.handleEventCheck(thermalLevelOverride: nil)
            }
        }

        func handleEventCheck(thermalLevelOverride: Int?) {
            self.lock.lock()
            let alreadyFinished = self.didFinish
            self.lock.unlock()
            guard !alreadyFinished else { return }

            // If SleepDisabled was turned off externally while we were running, retire cleanly.
            if ClamshellEventGuard.readSleepDisabledViaIOKit() != true {
                self.retireWithoutDisarming()
                return
            }

            let input = ClamshellEventGuard.sampleCurrentSafetyInput(thermalLevelOverride: thermalLevelOverride)
            if case .disarm(let reason) = ClamshellEventGuard.evaluateSafety(input) {
                self.disarmOnce(reason: reason)
            }
        }

        func handleExternalStop() {
            self.lock.lock()
            if self.didFinish {
                self.lock.unlock()
                return
            }
            self.didFinish = true
            self.lock.unlock()
            CFRunLoopStop(self.mainRunLoop)
        }

        func disarmOnce(reason: ClamshellDisarmReason) {
            self.lock.lock()
            if self.didFinish {
                self.lock.unlock()
                return
            }
            self.didFinish = true
            self.lock.unlock()

            // 1. Safety-first: IMMEDIATELY restore normal macOS sleep before any logging/notification.
            ClamshellEventGuard.restoreNormalSleep()

            // 2. Load config & root-only 0600/0400 webhook secret safely.
            let config = ClamshellEventGuard.readConfigSafely(path: ClamshellEventGuard.defaultConfigPath)
            let webhook = ClamshellEventGuard.readWebhookSafely(path: ClamshellEventGuard.defaultWebhookPath)

            // 3. Log, desktop notification, and best-effort 4s-capped HTTPS webhook.
            let copy = ClamshellEventGuard.disarmCopy(for: reason, language: config.language)
            let logPath = GuardConfig.sanitizedLogFilePath(config.logFile)
            ClamshellEventGuard.appendLogLine(
                "ACTION: \(copy.title) | \(copy.message)",
                logPath: logPath,
                maxBytes: config.logMaxBytes
            )

            if config.enableNotification {
                ClamshellEventGuard.sendDesktopNotification(
                    title: copy.title,
                    subtitle: copy.subtitle,
                    body: copy.message
                )
            }

            if let webhook {
                ClamshellEventGuard.sendWebhookBestEffort(
                    settings: webhook,
                    title: copy.title,
                    message: copy.message,
                    timeoutSeconds: 4.0
                )
            }

            // 4. Cleanly unlink plist, bootout LaunchDaemon, and stop main CFRunLoop.
            ClamshellEventGuard.cleanupSelfDaemon()
            CFRunLoopStop(self.mainRunLoop)
        }

        private func retireWithoutDisarming() {
            self.lock.lock()
            if self.didFinish {
                self.lock.unlock()
                return
            }
            self.didFinish = true
            self.lock.unlock()

            ClamshellEventGuard.cleanupSelfDaemon()
            CFRunLoopStop(self.mainRunLoop)
        }
    }

    // MARK: - Live Native Telemetry Readers (IOKit + notify)

    internal static func readSleepDisabledViaIOKit() -> Bool? {
        let matching = IOServiceMatching("IOPMrootDomain")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else {
            return nil
        }
        defer { IOObjectRelease(service) }

        guard let prop = IORegistryEntryCreateCFProperty(
            service,
            "SleepDisabled" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return false
        }

        if let boolValue = prop as? Bool {
            return boolValue
        }
        if let numberValue = prop as? NSNumber {
            return numberValue.boolValue
        }
        return nil
    }

    internal static func readThermalPressureLevelOnce() -> Int {
        var token: Int32 = 0
        guard notify_register_check(Self.thermalPressureNotificationName, &token) == NOTIFY_STATUS_OK else {
            return 0
        }
        defer { notify_cancel(token) }

        var state: UInt64 = 0
        guard notify_get_state(token, &state) == NOTIFY_STATUS_OK else {
            return 0
        }
        return Int(state)
    }

    internal static func readCPUSpeedLimitPercentViaIOKit() -> Int? {
        var rawDict: Unmanaged<CFDictionary>?
        let status = IOPMCopyCPUPowerStatus(&rawDict)
        guard status == kIOReturnSuccess,
              let dict = rawDict?.takeRetainedValue() as? [String: Any]
        else {
            return nil
        }
        if let value = dict[kIOPMCPUPowerLimitProcessorSpeedKey as String] as? Int {
            return value
        }
        if let number = dict[kIOPMCPUPowerLimitProcessorSpeedKey as String] as? NSNumber {
            return number.intValue
        }
        return nil
    }

    internal static func sampleCurrentSafetyInput(thermalLevelOverride: Int? = nil) -> ClamshellSafetyInput {
        let power = Self.readPowerSourceSafetyState()
        let thermal = thermalLevelOverride ?? Self.readThermalPressureLevelOnce()
        let cpuLimit = Self.readCPUSpeedLimitPercentViaIOKit()
        return ClamshellSafetyInput(
            isOnACPower: power.isOnACPower,
            batteryPercent: power.batteryPercent,
            isDischarging: power.isDischarging,
            thermalPressureLevel: thermal,
            cpuSpeedLimitPercent: cpuLimit
        )
    }

    private static func readPowerSourceSafetyState() -> (isOnACPower: Bool, batteryPercent: Int?, isDischarging: Bool) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            // Fail-safe: if power source info cannot be read, treat as unplugged.
            return (isOnACPower: false, batteryPercent: nil, isDischarging: true)
        }

        let providingType = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
        let sources = (IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]) ?? []

        var batteryDesc: [String: Any]?
        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if let sourceType = desc[kIOPSTypeKey as String] as? String,
               sourceType == (kIOPSInternalBatteryType as String)
            {
                batteryDesc = desc
                break
            }
            if batteryDesc == nil, desc[kIOPSCurrentCapacityKey as String] != nil {
                batteryDesc = desc
            }
        }

        let isOnAC: Bool
        if let providingType {
            isOnAC = (providingType == (kIOPMACPowerKey as String))
        } else if let desc = batteryDesc,
                  let state = desc[kIOPSPowerSourceStateKey as String] as? String
        {
            isOnAC = (state == (kIOPSACPowerValue as String))
        } else {
            isOnAC = sources.isEmpty
        }

        guard let desc = batteryDesc else {
            // Desktop Mac without an internal battery.
            return (isOnACPower: isOnAC, batteryPercent: nil, isDischarging: !isOnAC)
        }

        let currentCap = (desc[kIOPSCurrentCapacityKey as String] as? Int)
            ?? (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.intValue
        let maxCap = (desc[kIOPSMaxCapacityKey as String] as? Int)
            ?? (desc[kIOPSMaxCapacityKey as String] as? NSNumber)?.intValue

        let batteryPercent: Int?
        if let cur = currentCap {
            if let maxVal = maxCap, maxVal > 0, maxVal != 100 {
                let computed = Int((Double(cur) / Double(maxVal) * 100.0).rounded())
                batteryPercent = min(100, max(0, computed))
            } else {
                batteryPercent = min(100, max(0, cur))
            }
        } else {
            batteryPercent = nil
        }

        let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
        let isCharged = (desc[kIOPSIsChargedKey as String] as? Bool) ?? false
        let isFinishing = (desc[kIOPSIsFinishingChargeKey as String] as? Bool) ?? false
        let timeToEmpty = (desc[kIOPSTimeToEmptyKey as String] as? Int) ?? -1
        let currentMA = (desc[kIOPSCurrentKey as String] as? Int)

        let isDischarging: Bool
        if !isOnAC {
            isDischarging = true
        } else if isCharging || isCharged || isFinishing {
            isDischarging = false
        } else if let currentMA, currentMA < 0 {
            isDischarging = true
        } else if timeToEmpty > 0 {
            isDischarging = true
        } else {
            // On AC, neither charging nor charged (e.g. weak USB-C adapter under heavy load).
            isDischarging = true
        }

        return (isOnACPower: isOnAC, batteryPercent: batteryPercent, isDischarging: isDischarging)
    }

    // MARK: - Self-Contained Native `libproc` Daemon Sampling

    internal static func sampleTargetDaemonsNative(config: GuardConfig) -> [DaemonMetric] {
        let targets: [(name: String, thresholdMB: Int)] = [
            ("fseventsd", config.fseventsdMaxMB),
            ("mds", config.mdsMaxMB),
            ("mds_stores", config.mdsStoresMaxMB)
        ]
        let targetSet = Set(targets.map(\.name))

        var matchedPIDsByName: [String: [pid_t]] = [:]
        var fallbackStateByPID: [pid_t: String] = [:]

        for pid in Self.listAllPIDs() {
            var bsdInfo = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize)
            guard ret == bsdSize else { continue }

            let pbiName = Self.extractCString(from: bsdInfo.pbi_name)
            let pbiComm = Self.extractCString(from: bsdInfo.pbi_comm)

            let matchedName: String?
            if targetSet.contains(pbiName) {
                matchedName = pbiName
            } else if targetSet.contains(pbiComm) {
                matchedName = pbiComm
            } else {
                matchedName = nil
            }

            if let matchedName {
                matchedPIDsByName[matchedName, default: []].append(pid)
                fallbackStateByPID[pid] = Self.mapBSDStatus(bsdInfo.pbi_status)
            }
        }

        return targets.map { target in
            let pids = matchedPIDsByName[target.name] ?? []
            var bestPID: Int?
            var bestMemMB = -1
            var bestState = "stopped"

            for pid in pids {
                guard let memMB = Self.readPhysFootprintMB(pid: pid) else { continue }
                let state = Self.readProcessThreadState(pid: pid) ?? fallbackStateByPID[pid] ?? "sleeping"
                let isBetter: Bool
                if bestPID == nil {
                    isBetter = true
                } else if state == "stuck" && bestState != "stuck" {
                    isBetter = true
                } else if (bestState != "stuck" || state == "stuck") && memMB > bestMemMB {
                    isBetter = true
                } else {
                    isBetter = false
                }

                if isBetter {
                    bestPID = Int(pid)
                    bestMemMB = memMB
                    bestState = state
                }
            }

            if let bestPID {
                return DaemonMetric(
                    name: target.name,
                    pid: bestPID,
                    memoryMB: max(0, bestMemMB),
                    compressedMB: 0,
                    state: bestState,
                    thresholdMB: target.thresholdMB
                )
            }
            return DaemonMetric(
                name: target.name,
                pid: nil,
                memoryMB: 0,
                compressedMB: 0,
                state: "stopped",
                thresholdMB: target.thresholdMB
            )
        }
    }

    internal static func formatSampleDaemonsTSV(_ metrics: [DaemonMetric]) -> String {
        metrics.map { metric in
            let pidField = metric.pid ?? 0
            return "\(metric.name)\t\(pidField)\t\(metric.memoryMB)\t\(metric.compressedMB)\t\(metric.state)"
        }.joined(separator: "\n") + "\n"
    }

    private static func listAllPIDs() -> [pid_t] {
        let initialCount = proc_listallpids(nil, 0)
        guard initialCount > 0 else { return [] }

        let capacity = max(Int(initialCount) * 2, 1024)
        var buffer = [pid_t](repeating: 0, count: capacity)
        let bufferBytes = Int32(capacity * MemoryLayout<pid_t>.stride)
        let actualCount = buffer.withUnsafeMutableBytes { rawBuf -> Int32 in
            proc_listallpids(rawBuf.baseAddress, bufferBytes)
        }
        guard actualCount > 0 else { return [] }

        let count = min(Int(actualCount), capacity)
        return buffer.prefix(count).filter { $0 > 0 }
    }

    private static func readPhysFootprintMB(pid: pid_t) -> Int? {
        guard pid > 0 else { return nil }
        var info = rusage_info_v4()
        let status: Int32 = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePointer in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rusagePointer)
            }
        }
        guard status == 0 else { return nil }
        return max(0, Int((Double(info.ri_phys_footprint) / Self.bytesPerMB).rounded()))
    }

    private static func readProcessThreadState(pid: pid_t) -> String? {
        var taskInfo = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, taskSize) == taskSize else {
            return nil
        }

        let threadCount = max(Int(taskInfo.pti_threadnum), 1)
        let capacity = min(max(threadCount * 2, 16), 256)
        var threadIDs = [UInt64](repeating: 0, count: capacity)
        let bytesReturned = threadIDs.withUnsafeMutableBytes { rawBuf -> Int32 in
            proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, rawBuf.baseAddress, Int32(rawBuf.count))
        }
        guard bytesReturned > 0 else { return nil }

        let actualThreads = min(Int(bytesReturned) / MemoryLayout<UInt64>.stride, capacity)
        var hasRunning = false
        var hasStuck = false
        var hasWaiting = false
        var hasStopped = false

        for idx in 0..<actualThreads {
            var threadInfo = proc_threadinfo()
            let threadSize = Int32(MemoryLayout<proc_threadinfo>.size)
            let ret = proc_pidinfo(pid, PROC_PIDTHREADINFO, threadIDs[idx], &threadInfo, threadSize)
            guard ret == threadSize else { continue }
            switch threadInfo.pth_run_state {
            case TH_STATE_RUNNING:
                hasRunning = true
            case TH_STATE_UNINTERRUPTIBLE:
                hasStuck = true
            case TH_STATE_WAITING:
                hasWaiting = true
            case TH_STATE_STOPPED, TH_STATE_HALTED:
                hasStopped = true
            default:
                break
            }
        }

        if hasRunning { return "running" }
        if hasStuck { return "stuck" }
        if hasWaiting { return "sleeping" }
        if hasStopped { return "stopped" }
        return nil
    }

    private static func mapBSDStatus(_ status: UInt32) -> String {
        switch Int32(status) {
        case SRUN:
            return "running"
        case SSLEEP:
            return "sleeping"
        case SSTOP:
            return "stopped"
        case SZOMB:
            return "zombie"
        case SIDL:
            return "idle"
        default:
            return "sleeping"
        }
    }

    private static func extractCString<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let length = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes.prefix(length), as: UTF8.self)
        }
    }

    // MARK: - Atomic 0644 JSON State Writer (Symlink-Safe)

    internal static func writeStateSnapshotAtomic(
        _ payload: ClamshellDaemonStatePayload,
        toPath targetPath: String,
        requireRootParent: Bool = true
    ) throws {
        guard targetPath.hasPrefix("/"),
              !targetPath.contains("\0"),
              !targetPath.contains("\n"),
              !targetPath.contains("\r")
        else {
            throw GuardActionError.invalidInput("Invalid state file path")
        }

        let targetURL = URL(fileURLWithPath: targetPath)
        let parentPath = targetURL.deletingLastPathComponent().path
        guard !parentPath.isEmpty else {
            throw GuardActionError.invalidInput("Missing parent directory for state path")
        }

        // Refuse symlink or non-directory parent.
        var parentStat = stat()
        guard lstat(parentPath, &parentStat) == 0 else {
            throw GuardActionError.executionFailed("State parent directory does not exist: \(parentPath)")
        }
        let parentType = parentStat.st_mode & S_IFMT
        guard parentType == S_IFDIR else {
            throw GuardActionError.executionFailed("Refusing symlink or non-directory parent: \(parentPath)")
        }
        if requireRootParent && parentStat.st_uid != 0 {
            throw GuardActionError.executionFailed("Refusing non-root parent directory: \(parentPath)")
        }

        // Refuse symlink or non-regular target if it already exists.
        var targetStat = stat()
        if lstat(targetPath, &targetStat) == 0 {
            let targetType = targetStat.st_mode & S_IFMT
            guard targetType == S_IFREG else {
                throw GuardActionError.executionFailed("Refusing symlink or non-regular state file: \(targetPath)")
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(payload)

        let tmpName = ".macguard-state.\(getpid()).\(UInt64.random(in: 0...UInt64.max)).tmp"
        let tmpPath = (parentPath as NSString).appendingPathComponent(tmpName)

        let fd = open(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard fd >= 0 else {
            throw GuardActionError.executionFailed("Failed to create temp state file (errno \(errno))")
        }

        var succeeded = false
        defer {
            close(fd)
            if !succeeded {
                unlink(tmpPath)
            }
        }

        // Enforce 0644 regardless of process umask so non-root MacGuard.app can read state.json.
        guard fchmod(fd, 0o644) == 0 else {
            throw GuardActionError.executionFailed("Failed to chmod temp state file (errno \(errno))")
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var remaining = rawBuffer.count
            var offset = 0
            while remaining > 0 {
                let written = write(fd, base.advanced(by: offset), remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw GuardActionError.executionFailed("Failed writing temp state file (errno \(errno))")
                }
                remaining -= written
                offset += written
            }
        }

        _ = fsync(fd)

        guard rename(tmpPath, targetPath) == 0 else {
            throw GuardActionError.executionFailed("Failed atomic rename to \(targetPath) (errno \(errno))")
        }
        succeeded = true
    }

    // MARK: - Config, Webhook, Logging, Notification & Disarm Side Effects

    internal static func readConfigSafely(path: String) -> GuardConfig {
        var st = stat()
        guard lstat(path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              let content = try? String(contentsOfFile: path, encoding: .utf8)
        else {
            return .defaults
        }
        return GuardService.parseConfig(content: content)
    }

    internal static func readWebhookSafely(path: String, requireRootOwner: Bool = true) -> WebhookSettings? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        if requireRootOwner && st.st_uid != 0 { return nil }
        let perms = st.st_mode & 0o777
        guard perms == 0o600 || perms == 0o400 else { return nil }

        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        return Self.parseWebhookConfig(content: content)
    }

    internal static func parseWebhookConfig(content: String) -> WebhookSettings? {
        var parsedProvider: WebhookProvider?
        var parsedURL: String?

        for rawLine in content.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                  let eqIdx = trimmed.firstIndex(of: "=")
            else {
                continue
            }

            let key = trimmed[..<eqIdx].trimmingCharacters(in: .whitespaces)
            var val = trimmed[trimmed.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
            if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                if val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
            }

            switch key {
            case "WEBHOOK_PROVIDER":
                parsedProvider = WebhookProvider(rawValue: val)
            case "WEBHOOK_URL":
                if let validURL = try? WebhookNotifier.validateURL(val) {
                    parsedURL = validURL.absoluteString
                }
            default:
                break
            }
        }

        guard let provider = parsedProvider, let url = parsedURL else {
            return nil
        }
        return WebhookSettings(enabled: true, provider: provider, url: url)
    }

    internal static func disarmCopy(
        for reason: ClamshellDisarmReason,
        language: String
    ) -> (title: String, subtitle: String, message: String) {
        let isChinese = GuardConfig.sanitizedLanguage(language) == "zh"
        let title = isChinese ? "合盖防休眠已自动关闭" : "Closed-Display Mode Auto-Disabled"

        switch reason {
        case .unplugged:
            return (
                title: title,
                subtitle: isChinese ? "检测到已断开电源" : "AC power disconnected",
                message: isChinese
                    ? "检测到电源已断开，已自动恢复正常休眠（disablesleep 0），避免装包过热。"
                    : "AC power was unplugged; restored normal sleep (disablesleep 0) to prevent overheating in a bag."
            )
        case .lowBattery:
            return (
                title: title,
                subtitle: isChinese ? "电池电量过低" : "Battery critically low",
                message: isChinese
                    ? "电池电量降至 ≤\(Self.defaultMinDischargingBatteryPercent)% 且持续掉电，已自动恢复正常休眠（disablesleep 0）。"
                    : "Battery dropped to <= \(Self.defaultMinDischargingBatteryPercent)% while discharging; restored normal sleep (disablesleep 0)."
            )
        case .overheated:
            return (
                title: title,
                subtitle: isChinese ? "检测到严重过热降频" : "Severe thermal throttling",
                message: isChinese
                    ? "检测到严重过热或降频（热压等级 ≥\(Self.criticalThermalPressureLevel) 或 CPU 限频 ≤\(Self.defaultMinThermalCPULimit)%），已自动恢复正常休眠（disablesleep 0）。"
                    : "Severe thermal pressure or throttling detected (pressure >= \(Self.criticalThermalPressureLevel) or CPU speed limit <= \(Self.defaultMinThermalCPULimit)%); restored normal sleep (disablesleep 0)."
            )
        }
    }

    internal static func appendLogLine(_ message: String, logPath: String, maxBytes: Int) {
        guard logPath.hasPrefix("/") else { return }

        var st = stat()
        if lstat(logPath, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG else { return }
            if maxBytes > 0 && Int(st.st_size) >= maxBytes {
                _ = rename(logPath, "\(logPath).old")
            }
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)\n"

        let fd = open(logPath, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }

        _ = fchmod(fd, 0o644)
        let bytes = Array(line.utf8)
        bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            _ = write(fd, base, rawBuf.count)
        }
    }

    private static func restoreNormalSleep() {
        Self.runSimpleProcess(
            executable: "/usr/bin/pmset",
            arguments: ["-a", "disablesleep", "0"],
            timeoutSeconds: 5.0
        )
    }

    private static func sendDesktopNotification(title: String, subtitle: String, body: String) {
        var consoleStat = stat()
        guard stat("/dev/console", &consoleStat) == 0 else { return }
        let uid = consoleStat.st_uid
        guard uid != 0, let pw = getpwuid(uid), let namePtr = pw.pointee.pw_name else {
            return
        }
        let consoleUser = String(cString: namePtr)
        guard !consoleUser.isEmpty,
              consoleUser != "root",
              consoleUser != "loginwindow",
              consoleUser != "_mbsetupuser"
        else {
            return
        }

        Self.runSimpleProcess(
            executable: "/bin/launchctl",
            arguments: [
                "asuser", String(uid),
                "/usr/bin/sudo", "-u", consoleUser,
                "/usr/bin/osascript",
                "-e", "on run argv",
                "-e", "display notification (item 3 of argv) with title (item 1 of argv) subtitle (item 2 of argv)",
                "-e", "end run",
                "--", title, subtitle, body
            ],
            timeoutSeconds: 3.0
        )
    }

    private static func sendWebhookBestEffort(
        settings: WebhookSettings,
        title: String,
        message: String,
        timeoutSeconds: TimeInterval
    ) {
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .utility) {
            try? await WebhookNotifier.send(settings: settings, title: title, message: message)
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeoutSeconds)
    }

    private static func cleanupSelfDaemon() {
        _ = unlink(Self.clamshellPlistPath)
        // Spawn `launchctl bootout` asynchronously so we never deadlock waiting on
        // launchd's own SIGTERM delivery while exiting cleanly with status 0.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "system/\(Self.clamshellLabel)"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        usleep(50_000)
    }

    private static func runSimpleProcess(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            done.signal()
        }

        do {
            try process.run()
        } catch {
            return
        }

        if done.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
        }
    }

    private static func writeStdout(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        FileHandle.standardOutput.write(data)
    }

    private static func writeStderr(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        FileHandle.standardError.write(data)
    }
}
