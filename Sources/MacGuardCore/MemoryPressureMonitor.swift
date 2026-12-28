import Darwin
import Foundation

// MARK: - Models

/// Kernel VM memory pressure level reported by `kern.memorystatus_vm_pressure_level`.
public enum MemoryPressureLevel: String, Codable, Equatable, Sendable {
    case normal
    case warn
    case critical

    public var isElevated: Bool {
        self != .normal
    }

    /// Maps Darwin `kern.memorystatus_vm_pressure_level` values (`1` = normal, `2` = warn, `4` = critical).
    public static func fromKernelValue(_ rawValue: Int32) -> MemoryPressureLevel {
        if rawValue >= 4 {
            return .critical
        }
        if rawValue >= 2 {
            return .warn
        }
        return .normal
    }
}

/// Snapshot of a single process's memory consumption using Darwin `phys_footprint` when permitted,
/// with automatic fallback to `ps` RSS metadata for other-user or restricted processes (e.g. `WindowServer`).
public struct MemoryProcessSample: Equatable, Codable, Sendable {
    public let pid: Int
    public let uid: Int
    /// True Darwin `ri_phys_footprint` in MB when readable via `proc_pid_rusage`, or `nil` on `EPERM`/`ESRCH`.
    public let physFootprintMB: Int?
    /// Fallback resident set size in MB from `ps -o rss=`.
    public let rssMB: Int
    /// Sanitized executable basename (never includes CLI `argv`).
    public let name: String
    /// Optional CPU percentage from `ps` (0 when unavailable).
    public let cpuPercent: Double
    /// Optional process state token from `ps` (empty when unavailable).
    public let state: String

    /// Effective memory footprint in MB: prefers `physFootprintMB`, falling back to `rssMB`.
    public var effectiveMemoryMB: Int {
        if let phys = self.physFootprintMB {
            return max(0, phys)
        }
        return max(0, self.rssMB)
    }

    /// Whether `effectiveMemoryMB` came from Darwin `phys_footprint` rather than RSS fallback.
    public var usedPhysFootprint: Bool {
        self.physFootprintMB != nil
    }

    public init(
        pid: Int,
        uid: Int,
        physFootprintMB: Int?,
        rssMB: Int,
        name: String,
        cpuPercent: Double = 0,
        state: String = ""
    ) {
        self.pid = pid
        self.uid = uid
        self.physFootprintMB = physFootprintMB.map { max(0, $0) }
        self.rssMB = max(0, rssMB)
        self.name = MemoryPressureMonitor.sanitizeProcessName(name)
        self.cpuPercent = cpuPercent.isFinite ? max(0, cpuPercent) : 0
        self.state = state.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Sanitized top memory consumer entry for Swap pressure attribution in logs, CLI, and UI.
public struct MemoryAttributionEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: Int { self.pid }
    public let pid: Int
    public let name: String
    public let memoryMB: Int
    public let isCurrentUser: Bool

    /// Compact attribution label in `"name(X.X GB)"` format (POSIX decimal separator).
    public var formattedLabel: String {
        let gb = Double(max(0, self.memoryMB)) / 1024.0
        let formattedGB = String(format: "%.1f GB", locale: Locale(identifier: "en_US_POSIX"), gb)
        return "\(self.name)(\(formattedGB))"
    }

    public init(pid: Int, name: String, memoryMB: Int, isCurrentUser: Bool) {
        self.pid = pid
        self.name = MemoryPressureMonitor.sanitizeProcessName(name)
        self.memoryMB = max(0, memoryMB)
        self.isCurrentUser = isCurrentUser
    }
}

/// Sustained high-memory alert produced by `MemoryLeakDetector`.
/// Strictly alert-only: callers MUST NEVER auto-terminate user apps or `WindowServer`;
/// manual **End** is permitted only when `isCurrentUser == true`.
public struct MemoryLeakAlert: Identifiable, Codable, Equatable, Sendable {
    public var id: Int { self.pid }
    public let pid: Int
    public let name: String
    public let cpuPercent: Double
    public let memoryMB: Int
    public let usedPhysFootprint: Bool
    public let state: String
    /// `true` only when owned by the current user and NOT a protected system UI daemon (e.g. `WindowServer`).
    public let isCurrentUser: Bool
    public let thresholdMB: Int
    public let isExtremeLeak: Bool
    public let pressureLevel: MemoryPressureLevel
    public let sustainedSeconds: TimeInterval

    public init(
        pid: Int,
        name: String,
        cpuPercent: Double,
        memoryMB: Int,
        usedPhysFootprint: Bool,
        state: String,
        isCurrentUser: Bool,
        thresholdMB: Int,
        isExtremeLeak: Bool,
        pressureLevel: MemoryPressureLevel,
        sustainedSeconds: TimeInterval
    ) {
        self.pid = pid
        self.name = MemoryPressureMonitor.sanitizeProcessName(name)
        self.cpuPercent = cpuPercent.isFinite ? max(0, cpuPercent) : 0
        self.memoryMB = max(0, memoryMB)
        self.usedPhysFootprint = usedPhysFootprint
        self.state = state
        self.isCurrentUser = isCurrentUser
        self.thresholdMB = max(0, thresholdMB)
        self.isExtremeLeak = isExtremeLeak
        self.pressureLevel = pressureLevel
        self.sustainedSeconds = max(0, sustainedSeconds)
    }
}

// MARK: - Native Darwin Telemetry & Attribution

/// Read-only Darwin memory pressure, `phys_footprint` sampling, and Swap attribution helpers.
/// Uses zero third-party dependencies, never inspects `argv` or hardened-binary `cwd`,
/// and never uses `ppid == 1` orphan heuristics.
public enum MemoryPressureMonitor {
    private static let bytesPerMB = 1_048_576.0
    private static let maxProcessNameLength = 128

    private final class DataBox: @unchecked Sendable {
        var data = Data()
    }

    /// Reads true physical memory footprint (`ri_phys_footprint`) in MB via Darwin `proc_pid_rusage`.
    /// Gracefully returns `nil` on `EPERM` (e.g. `WindowServer` or root/other-user processes) or `ESRCH`
    /// so callers fall back to `ps` RSS/basename metadata without failing.
    public static func readPhysFootprintMB(pid: Int32) -> Int? {
        guard pid > 0 else { return nil }

        var info = rusage_info_v4()
        let status: Int32 = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePointer in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rusagePointer)
            }
        }

        guard status == 0 else {
            return nil
        }

        let mb = Int((Double(info.ri_phys_footprint) / Self.bytesPerMB).rounded())
        return max(0, mb)
    }

    /// Reads the macOS kernel VM memory pressure level via `sysctlbyname("kern.memorystatus_vm_pressure_level")`.
    /// Kernel values: `1` = normal, `2` = warn, `4` = critical.
    public static func readKernelMemoryPressureLevel() -> MemoryPressureLevel {
        var rawLevel: Int32 = 1
        var size = MemoryLayout<Int32>.size
        let status = sysctlbyname("kern.memorystatus_vm_pressure_level", &rawLevel, &size, nil, 0)
        guard status == 0, size == MemoryLayout<Int32>.size else {
            return .normal
        }
        return MemoryPressureLevel.fromKernelValue(rawLevel)
    }

    /// Sanitizes an executable `comm` string into a safe basename without CLI arguments or control characters.
    /// Defense-in-depth: strips control characters, drops any trailing flag/assignment tokens if an `argv`-like
    /// string is mistakenly passed, and extracts the executable basename so secrets in CLI args never leak.
    public static func sanitizeProcessName(_ rawComm: String) -> String {
        let strippedControls = rawComm.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F
        }
        var cleaned = String(String.UnicodeScalarView(strippedControls))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }

        // Strip trailing CLI flags (whitespace followed by "-") or env-style assignments (whitespace + KEY=VAL)
        // while keeping legitimate macOS app names with spaces like "Google Chrome Helper (Renderer)".
        cleaned = Self.stripAccidentalArguments(cleaned)
        guard !cleaned.isEmpty else { return "" }

        let basename: String
        if cleaned.contains("/") {
            let candidate = URL(fileURLWithPath: cleaned).lastPathComponent
            basename = candidate.isEmpty ? cleaned : candidate
        } else {
            basename = cleaned
        }

        let finalName = basename.trimmingCharacters(in: .whitespacesAndNewlines)
        if finalName.count > Self.maxProcessNameLength {
            return String(finalName.prefix(Self.maxProcessNameLength))
        }
        return finalName
    }

    /// Parses a single line from `/bin/ps -A -o pid=,uid=,%cpu=,rss=,state=,comm=` into a `MemoryProcessSample`.
    /// Never reads or parses `argv`; only consumes the executable `comm` column.
    /// When `currentUID` is non-nil and non-zero, `physFootprintReader` is skipped for rows whose
    /// `uid != currentUID` to avoid guaranteed `EPERM` syscalls while preserving RSS fallback.
    public static func parsePSMemoryLine(
        _ line: String,
        physFootprintReader: ((Int32) -> Int?)? = nil,
        currentUID: Int? = nil
    ) -> MemoryProcessSample? {
        var index = line.startIndex
        let end = line.endIndex

        func nextToken() -> Substring? {
            while index < end && line[index].isWhitespace {
                index = line.index(after: index)
            }
            guard index < end else { return nil }
            let start = index
            while index < end && !line[index].isWhitespace {
                index = line.index(after: index)
            }
            return line[start..<index]
        }

        guard let pidTok = nextToken(),
              let uidTok = nextToken(),
              let cpuTok = nextToken(),
              let rssTok = nextToken(),
              let stateTok = nextToken()
        else {
            return nil
        }

        while index < end && line[index].isWhitespace {
            index = line.index(after: index)
        }
        guard index < end else { return nil }

        guard let pid = Int(pidTok),
              let uid = Int(uidTok),
              let cpuPercent = Double(cpuTok),
              let rssKB = Int(rssTok),
              cpuPercent.isFinite
        else {
            return nil
        }

        let rawComm = String(line[index..<end])
        let sanitizedName = Self.sanitizeProcessName(rawComm)
        guard !sanitizedName.isEmpty else { return nil }

        let rssMB = max(0, Int((Double(rssKB) / 1024.0).rounded()))
        let shouldProbeFootprint: Bool
        if let callerUID = currentUID, callerUID != 0, uid != callerUID {
            shouldProbeFootprint = false
        } else {
            shouldProbeFootprint = true
        }

        let physFootprintMB: Int?
        if shouldProbeFootprint, let reader = physFootprintReader, pid > 1, pid <= Int(Int32.max) {
            physFootprintMB = reader(Int32(pid))
        } else {
            physFootprintMB = nil
        }

        return MemoryProcessSample(
            pid: pid,
            uid: uid,
            physFootprintMB: physFootprintMB,
            rssMB: rssMB,
            name: sanitizedName,
            cpuPercent: max(0, cpuPercent),
            state: String(stateTok)
        )
    }

    /// Parses full `/bin/ps` output into `MemoryProcessSample` entries, skipping cross-UID
    /// `proc_pid_rusage` probes when running as non-root (`currentUID != 0 && row.uid != currentUID`).
    public static func parsePSMemoryOutput(
        _ output: String,
        excludingPID: Int? = nil,
        currentUID: Int = Int(geteuid()),
        physFootprintReader: ((Int32) -> Int?)? = nil
    ) -> [MemoryProcessSample] {
        guard !output.isEmpty else { return [] }

        var samples: [MemoryProcessSample] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            guard let sample = Self.parsePSMemoryLine(
                String(rawLine),
                physFootprintReader: physFootprintReader,
                currentUID: currentUID
            ) else {
                continue
            }
            if sample.pid <= 1 {
                continue
            }
            if let excludingPID, sample.pid == excludingPID {
                continue
            }
            samples.append(sample)
        }
        return samples
    }

    /// Samples live processes via read-only `ps -o comm=` (never `args=`) and enriches same-user
    /// (or all, when running as root) processes with Darwin `phys_footprint` via `proc_pid_rusage`,
    /// skipping guaranteed-`EPERM` cross-UID syscalls and gracefully falling back to RSS.
    public static func readProcessSamples(
        excludingPID: Int? = Int(getpid()),
        timeout: TimeInterval = 5.0
    ) -> [MemoryProcessSample] {
        let output = Self.runPSCommand(timeout: timeout)
        guard !output.isEmpty else { return [] }

        return Self.parsePSMemoryOutput(
            output,
            excludingPID: excludingPID,
            currentUID: Int(geteuid()),
            physFootprintReader: Self.readPhysFootprintMB(pid:)
        )
    }

    /// Returns the top memory consumers as structured attribution entries, ranked by effective memory
    /// (`phys_footprint` when available, otherwise RSS), with sanitized executable basenames only.
    public static func topMemoryConsumers(
        samples: [MemoryProcessSample],
        limit: Int = 3,
        currentUID: Int = Int(getuid())
    ) -> [MemoryAttributionEntry] {
        guard limit > 0 else { return [] }

        var deduplicated: [Int: MemoryProcessSample] = [:]
        for sample in samples {
            guard sample.pid > 1,
                  !sample.name.isEmpty,
                  sample.name != "kernel_task",
                  sample.effectiveMemoryMB > 0
            else {
                continue
            }
            if let existing = deduplicated[sample.pid] {
                if sample.effectiveMemoryMB > existing.effectiveMemoryMB {
                    deduplicated[sample.pid] = sample
                }
            } else {
                deduplicated[sample.pid] = sample
            }
        }

        let sorted = deduplicated.values.sorted { lhs, rhs in
            if lhs.effectiveMemoryMB != rhs.effectiveMemoryMB {
                return lhs.effectiveMemoryMB > rhs.effectiveMemoryMB
            }
            if lhs.name != rhs.name {
                return lhs.name < rhs.name
            }
            return lhs.pid < rhs.pid
        }

        return sorted.prefix(limit).map { sample in
            let isCurrentUser = sample.uid == currentUID
                && !MemoryLeakDetector.nonTerminableProcessNames.contains(sample.name)
            return MemoryAttributionEntry(
                pid: sample.pid,
                name: sample.name,
                memoryMB: sample.effectiveMemoryMB,
                isCurrentUser: isCurrentUser
            )
        }
    }

    /// Formats structured attribution entries as `"name(X.X GB), name(Y.Y GB)"` for Swap warnings, CLI, and UI.
    public static func formatAttributionSummary(_ entries: [MemoryAttributionEntry]) -> String {
        entries.map(\.formattedLabel).joined(separator: ", ")
    }

    /// Returns a sanitized top-N `"name(X.X GB)"` attribution summary string directly from process samples.
    public static func topMemoryConsumersSummary(
        samples: [MemoryProcessSample],
        limit: Int = 3,
        currentUID: Int = Int(getuid())
    ) -> String {
        let entries = Self.topMemoryConsumers(samples: samples, limit: limit, currentUID: currentUID)
        return Self.formatAttributionSummary(entries)
    }

    // MARK: - Private Helpers

    private static func stripAccidentalArguments(_ text: String) -> String {
        var idx = text.startIndex
        let end = text.endIndex
        while idx < end {
            if text[idx].isWhitespace {
                var next = text.index(after: idx)
                while next < end && text[next].isWhitespace {
                    next = text.index(after: next)
                }
                guard next < end else { break }

                // Token starting with "-" (e.g. " --token=...", " -u ...") indicates CLI flags.
                if text[next] == "-" {
                    return String(text[..<idx]).trimmingCharacters(in: .whitespaces)
                }

                // Token containing "=" (e.g. " API_KEY=secret") indicates key=value argument.
                var tokEnd = next
                var hasEquals = false
                while tokEnd < end && !text[tokEnd].isWhitespace {
                    if text[tokEnd] == "=" {
                        hasEquals = true
                    }
                    tokEnd = text.index(after: tokEnd)
                }
                if hasEquals {
                    return String(text[..<idx]).trimmingCharacters(in: .whitespaces)
                }

                idx = next
            } else {
                idx = text.index(after: idx)
            }
        }
        return text
    }

    private static func runPSCommand(timeout: TimeInterval) -> String {
        let process = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-A", "-o", "pid=,uid=,%cpu=,rss=,state=,comm="]
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
            return ""
        }

        let group = DispatchGroup()
        let stdoutBox = DataBox()
        let readQueue = DispatchQueue.global(qos: .userInitiated)

        group.enter()
        readQueue.async {
            stdoutBox.data = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            group.leave()
        }

        group.enter()
        readQueue.async {
            _ = try? errPipe.fileHandleForReading.readToEnd()
            group.leave()
        }

        var timedOut = false
        if exitSemaphore.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            if process.isRunning {
                process.terminate()
            }
            if exitSemaphore.wait(timeout: .now() + 1.0) == .timedOut && process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = exitSemaphore.wait(timeout: .now() + 1.0)
            }
        }

        if timedOut {
            _ = group.wait(timeout: .now() + 1.0)
        } else {
            group.wait()
        }

        try? outPipe.fileHandleForReading.close()
        try? errPipe.fileHandleForReading.close()

        guard !timedOut, process.terminationStatus == 0 else {
            return ""
        }
        return String(decoding: stdoutBox.data, as: UTF8.self)
    }
}

// MARK: - Sustained High-Memory Leak Detector

/// Thread-safe sustained high-memory leak detector.
///
/// Detection contract:
/// - Alert-only: never terminates processes automatically.
/// - Excludes `kernel_task` and watchdog-managed daemons (`fseventsd`, `mds`, `mds_stores`).
/// - Allows `WindowServer` strictly as a read-only (`isCurrentUser == false`) alert.
/// - Explicitly uses NO `ppid == 1` orphan heuristic and NO `cwd` inspection.
/// - Requires BOTH `>= 2` consecutive hits AND `>= minSustainedSeconds` (default `30s`) while:
///   (a) exceeding `max(2048 MB, 15% of total RAM)` under elevated memory/swap pressure, OR
///   (b) exceeding the extreme single-process threshold `max(6144 MB, 35% of total RAM)`.
public final class MemoryLeakDetector: @unchecked Sendable {
    public static let excludedProcessNames: Set<String> = [
        "kernel_task",
        "fseventsd",
        "mds",
        "mds_stores"
    ]

    /// Processes that may be surfaced as read-only memory leak alerts (`WindowServer`)
    /// but MUST NEVER be marked `isCurrentUser == true` or eligible for manual End.
    public static let nonTerminableProcessNames: Set<String> = [
        "WindowServer",
        "loginwindow",
        "launchd"
    ]

    public static let minimumElevatedThresholdMB = 2048
    public static let minimumExtremeThresholdMB = 6144
    public static let elevatedRAMFraction = 0.15
    public static let extremeRAMFraction = 0.35

    private struct TrackEntry {
        let firstSeen: Date
        let hits: Int
        let name: String
    }

    private let lock = NSLock()
    private var tracker: [Int: TrackEntry] = [:]

    public init() {}

    /// Computes dynamic memory alert thresholds from physical RAM size:
    /// - `elevatedMB`: `max(2048 MB, 15% of total RAM)` (used under elevated pressure/swap)
    /// - `extremeMB`: `max(6144 MB, 35% of total RAM)` (single-process leak even at normal pressure)
    public static func thresholds(forMemoryTotalGB memoryTotalGB: Double) -> (elevatedMB: Int, extremeMB: Int) {
        let totalRAMMB: Double
        if memoryTotalGB.isFinite && memoryTotalGB > 0 {
            totalRAMMB = memoryTotalGB * 1024.0
        } else {
            totalRAMMB = 0
        }

        let elevatedMB = max(
            Self.minimumElevatedThresholdMB,
            Int((totalRAMMB * Self.elevatedRAMFraction).rounded())
        )
        let extremeMB = max(
            Self.minimumExtremeThresholdMB,
            Int((totalRAMMB * Self.extremeRAMFraction).rounded())
        )
        return (elevatedMB: elevatedMB, extremeMB: extremeMB)
    }

    /// Returns `true` when kernel VM memory pressure is elevated (`.warn` / `.critical`)
    /// or swap usage has reached at least half of `swapWarnMB` (when `swapWarnMB > 0`).
    public static func isSystemUnderPressure(
        pressureLevel: MemoryPressureLevel,
        swapUsedMB: Int,
        swapWarnMB: Int
    ) -> Bool {
        if pressureLevel != .normal {
            return true
        }
        if swapWarnMB > 0 {
            let halfWarn = max(1, swapWarnMB / 2)
            return swapUsedMB >= halfWarn
        }
        return false
    }

    /// Clears all consecutive-hit tracking state.
    public func reset() {
        self.lock.lock()
        self.tracker.removeAll()
        self.lock.unlock()
    }

    /// Evaluates sampled processes against sustained high-memory leak criteria.
    /// Pure & deterministic given its arguments; safe for concurrent callers via internal `NSLock`.
    public func evaluate(
        samples: [MemoryProcessSample],
        pressureLevel: MemoryPressureLevel,
        swapUsedMB: Int,
        swapWarnMB: Int,
        memoryTotalGB: Double,
        now: Date = Date(),
        currentUID: Int = Int(getuid()),
        minSustainedSeconds: TimeInterval = 30.0,
        maxResults: Int = 5
    ) -> [MemoryLeakAlert] {
        let limits = Self.thresholds(forMemoryTotalGB: memoryTotalGB)
        let underPressure = Self.isSystemUnderPressure(
            pressureLevel: pressureLevel,
            swapUsedMB: swapUsedMB,
            swapWarnMB: swapWarnMB
        )
        let requiredDuration = max(0, minSustainedSeconds)

        // Deduplicate by PID (keeping highest memory sample if duplicate PIDs appear).
        var uniqueSamples: [Int: MemoryProcessSample] = [:]
        for sample in samples {
            guard sample.pid > 1,
                  !sample.name.isEmpty,
                  !Self.excludedProcessNames.contains(sample.name)
            else {
                continue
            }
            if let existing = uniqueSamples[sample.pid] {
                if sample.effectiveMemoryMB > existing.effectiveMemoryMB {
                    uniqueSamples[sample.pid] = sample
                }
            } else {
                uniqueSamples[sample.pid] = sample
            }
        }

        self.lock.lock()
        let previous = self.tracker
        var next: [Int: TrackEntry] = [:]
        var alerts: [MemoryLeakAlert] = []

        for sample in uniqueSamples.values {
            let memoryMB = sample.effectiveMemoryMB
            let breachedExtreme = memoryMB >= limits.extremeMB
            let breachedUnderPressure = underPressure && memoryMB >= limits.elevatedMB
            guard breachedExtreme || breachedUnderPressure else {
                continue
            }

            let firstSeen: Date
            let hits: Int
            if let prev = previous[sample.pid], prev.name == sample.name, now >= prev.firstSeen {
                firstSeen = prev.firstSeen
                hits = prev.hits + 1
            } else {
                firstSeen = now
                hits = 1
            }

            next[sample.pid] = TrackEntry(firstSeen: firstSeen, hits: hits, name: sample.name)

            let elapsed = now.timeIntervalSince(firstSeen)
            if hits >= 2 && elapsed >= requiredDuration {
                let isCurrentUser = sample.uid == currentUID
                    && !Self.nonTerminableProcessNames.contains(sample.name)
                let appliedThreshold = breachedUnderPressure ? limits.elevatedMB : limits.extremeMB

                alerts.append(MemoryLeakAlert(
                    pid: sample.pid,
                    name: sample.name,
                    cpuPercent: sample.cpuPercent,
                    memoryMB: memoryMB,
                    usedPhysFootprint: sample.usedPhysFootprint,
                    state: sample.state,
                    isCurrentUser: isCurrentUser,
                    thresholdMB: appliedThreshold,
                    isExtremeLeak: breachedExtreme,
                    pressureLevel: pressureLevel,
                    sustainedSeconds: elapsed
                ))
            }
        }

        self.tracker = next
        self.lock.unlock()

        alerts.sort { lhs, rhs in
            if lhs.memoryMB != rhs.memoryMB {
                return lhs.memoryMB > rhs.memoryMB
            }
            if lhs.cpuPercent != rhs.cpuPercent {
                return lhs.cpuPercent > rhs.cpuPercent
            }
            return lhs.pid < rhs.pid
        }

        guard maxResults > 0 else { return [] }
        return Array(alerts.prefix(maxResults))
    }
}
