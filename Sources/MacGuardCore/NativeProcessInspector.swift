import Darwin
import Foundation
import IOKit

/// Serializable snapshot of watchdog-sampled target daemon metrics written atomically
/// by the root watchdog helper so non-root `MacGuard.app` and `macguard-cli` can read
/// fresh daemon telemetry with zero subprocess overhead.
public struct WatchdogDaemonStateSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let timestampEpoch: TimeInterval
    public let daemons: [DaemonMetric]

    public init(
        schemaVersion: Int = WatchdogDaemonStateSnapshot.currentSchemaVersion,
        timestampEpoch: TimeInterval = Date().timeIntervalSince1970,
        daemons: [DaemonMetric]
    ) {
        self.schemaVersion = schemaVersion
        self.timestampEpoch = timestampEpoch
        self.daemons = daemons
    }
}

/// Zero-dependency native Darwin (`libproc` / `IOKit` / `PropertyListSerialization`) process
/// and host-property inspector replacing slow `/usr/bin/top`, `/usr/bin/pgrep`,
/// `/usr/sbin/ioreg`, and `/usr/bin/defaults` subprocesses.
public enum NativeProcessInspector {
    public static let defaultStatePath = "/var/run/macguard-watchdog/state.json"
    public static let defaultMaxStateAgeSeconds: TimeInterval = 360.0

    private static let bytesPerMB = 1_048_576.0
    private static let maxStateFileBytes: Int64 = 262_144
    private static let maxFutureClockSkewSeconds: TimeInterval = 60.0

    private final class DataBox: @unchecked Sendable {
        var data = Data()
    }

    private struct SampledDaemonRow {
        let pid: Int
        let memoryMB: Int
        let compressedMB: Int
        let state: String
    }

    // MARK: - Native PID Lookup (libproc)

    /// Looks up exact-match PIDs for `processName` via Darwin `proc_listallpids` +
    /// `proc_pidinfo(PROC_PIDTBSDINFO)` (matching both `pbi_name` and `pbi_comm`).
    /// Typically completes in `< 1ms` with zero subprocesses.
    public static func lookupPIDs(processName: String) -> [Int] {
        guard !processName.isEmpty else { return [] }
        let grouped = Self.lookupPIDs(forProcessNames: [processName])
        return grouped[processName] ?? []
    }

    /// Single-pass lookup for multiple exact process names.
    /// Uses Darwin `KERN_PROC_ALL` (`< 1ms`, works for root daemons even when running non-root)
    /// paired with `proc_pidinfo(PROC_PIDTBSDINFO)` for exact 31-char `pbi_name` verification
    /// when a target name exceeds 15-byte `p_comm`, falling back to `proc_listallpids` +
    /// `PROC_PIDTBSDINFO`/`PROC_PIDT_SHORTBSDINFO` if `sysctl` is unavailable.
    public static func lookupPIDs(forProcessNames targetNames: Set<String>) -> [String: [Int]] {
        let filteredNames = targetNames.filter { !$0.isEmpty }
        guard !filteredNames.isEmpty else { return [:] }

        var result: [String: [Int]] = [:]
        for name in filteredNames {
            result[name] = []
        }

        // Fast path: single KERN_PROC_ALL sysctl returns all processes (including root daemons
        // when caller is non-root) in < 1ms.
        if let kprocs = Self.listAllKInfoProcs() {
            let maxCommBytes = Int(MAXCOMLEN) - 1 // 15 UTF-8 bytes in p_comm
            var longTargetsByCommPrefix: [String: [String]] = [:]
            for name in filteredNames where name.utf8.count > maxCommBytes {
                let prefix = String(decoding: name.utf8.prefix(maxCommBytes), as: UTF8.self)
                longTargetsByCommPrefix[prefix, default: []].append(name)
            }

            for entry in kprocs {
                let pid = entry.kp_proc.p_pid
                guard pid > 0 else { continue }
                let comm = Self.extractCString(from: entry.kp_proc.p_comm)
                guard !comm.isEmpty else { continue }

                if filteredNames.contains(comm) {
                    // Verify full pbi_name when readable so a 15-char target doesn't collide
                    // with a longer process name that merely shares the same 15-byte prefix.
                    if comm.utf8.count == maxCommBytes, let bsdInfo = Self.readBSDInfo(pid: pid) {
                        let fullName = Self.extractCString(from: bsdInfo.pbi_name)
                        if fullName.isEmpty || fullName == comm {
                            result[comm, default: []].append(Int(pid))
                        }
                    } else {
                        result[comm, default: []].append(Int(pid))
                    }
                }

                if let candidates = longTargetsByCommPrefix[comm] {
                    if let bsdInfo = Self.readBSDInfo(pid: pid) {
                        let fullName = Self.extractCString(from: bsdInfo.pbi_name)
                        for candidate in candidates where fullName == candidate {
                            result[candidate, default: []].append(Int(pid))
                        }
                    }
                }
            }
        } else {
            // Fallback path: proc_listallpids + PROC_PIDTBSDINFO (with PROC_PIDT_SHORTBSDINFO fallback).
            let allPIDs = Self.listAllPIDs()
            for pid in allPIDs where pid > 0 {
                if let bsdInfo = Self.readBSDInfo(pid: pid) {
                    let name = Self.extractCString(from: bsdInfo.pbi_name)
                    let comm = Self.extractCString(from: bsdInfo.pbi_comm)
                    if !name.isEmpty && filteredNames.contains(name) {
                        result[name, default: []].append(Int(pid))
                    } else if !comm.isEmpty && filteredNames.contains(comm) {
                        result[comm, default: []].append(Int(pid))
                    }
                } else if let shortInfo = Self.readShortBSDInfo(pid: pid) {
                    let comm = Self.extractCString(from: shortInfo.pbsi_comm)
                    if !comm.isEmpty && filteredNames.contains(comm) {
                        result[comm, default: []].append(Int(pid))
                    }
                }
            }
        }

        for name in filteredNames {
            if let pids = result[name], pids.count > 1 {
                result[name] = Array(Set(pids)).sorted()
            }
        }
        return result
    }

    // MARK: - Native Daemon Metric Sampling (libproc)

    /// Reads native memory footprint (`ri_phys_footprint`) and BSD process state for the given PIDs.
    /// Returns `nil` gracefully when `pids` is non-empty but none could be read via `proc_pid_rusage`
    /// (for example `EPERM` when non-root inspects root-owned daemons).
    public static func readDaemonMetricNative(
        name: String,
        pids: [Int],
        thresholdMB: Int
    ) -> DaemonMetric? {
        guard !pids.isEmpty else {
            return DaemonMetric(
                name: name,
                pid: nil,
                memoryMB: 0,
                compressedMB: 0,
                state: "stopped",
                thresholdMB: thresholdMB
            )
        }

        var rows: [SampledDaemonRow] = []
        rows.reserveCapacity(pids.count)

        for pid in pids {
            guard pid > 0, pid <= Int(Int32.max) else { continue }
            let pid32 = Int32(pid)
            guard let memoryMB = Self.readPhysFootprintMB(pid: pid32) else {
                continue
            }
            let state: String
            if let bsdInfo = Self.readBSDInfo(pid: pid32) {
                state = Self.mapBSDStatusToState(bsdInfo.pbi_status)
            } else {
                state = "unknown"
            }
            rows.append(SampledDaemonRow(
                pid: pid,
                memoryMB: memoryMB,
                compressedMB: 0,
                state: state
            ))
        }

        guard let best = rows.min(by: Self.isHigherPriorityRow) else {
            return nil
        }

        return DaemonMetric(
            name: name,
            pid: best.pid,
            memoryMB: best.memoryMB,
            compressedMB: best.compressedMB,
            state: best.state,
            thresholdMB: thresholdMB
        )
    }

    /// Samples the three watchdog target daemons (`fseventsd`, `mds`, `mds_stores`) natively
    /// via `libproc` with zero subprocesses (intended for the root watchdog helper; completes in `< 5ms`).
    public static func sampleTargetDaemonsNative(config: GuardConfig) -> [DaemonMetric] {
        let targets = Self.daemonTargets(config: config)
        let pidsByName = Self.lookupPIDs(forProcessNames: Set(targets.map(\.name)))

        return targets.map { target in
            let pids = pidsByName[target.name] ?? []
            guard !pids.isEmpty else {
                return DaemonMetric(
                    name: target.name,
                    pid: nil,
                    memoryMB: 0,
                    compressedMB: 0,
                    state: "stopped",
                    thresholdMB: target.thresholdMB
                )
            }
            if let metric = Self.readDaemonMetricNative(
                name: target.name,
                pids: pids,
                thresholdMB: target.thresholdMB
            ) {
                return metric
            }
            return DaemonMetric(
                name: target.name,
                pid: pids.first,
                memoryMB: 0,
                compressedMB: 0,
                state: "unknown",
                thresholdMB: target.thresholdMB
            )
        }
    }

    // MARK: - Watchdog Shared State Snapshot (Atomic Read / Write)

    /// Reads cached daemon metrics from `path` if the file is a regular non-symlink file,
    /// contains valid schema v1 JSON, and is no older than `maxAgeSeconds` (default `360s`).
    public static func readFreshDaemonState(
        path: String = defaultStatePath,
        maxAgeSeconds: TimeInterval = defaultMaxStateAgeSeconds,
        now: Date = Date()
    ) -> [DaemonMetric]? {
        guard !path.isEmpty, maxAgeSeconds >= 0 else { return nil }

        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard st.st_size > 0, Int64(st.st_size) <= Self.maxStateFileBytes else { return nil }

        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var openStat = stat()
        guard fstat(fd, &openStat) == 0,
              (openStat.st_mode & S_IFMT) == S_IFREG,
              openStat.st_size > 0,
              Int64(openStat.st_size) <= Self.maxStateFileBytes
        else {
            return nil
        }

        let expectedBytes = Int(openStat.st_size)
        var buffer = [UInt8](repeating: 0, count: expectedBytes)
        var totalRead = 0
        while totalRead < expectedBytes {
            let chunk = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return -1 }
                return read(fd, base.advanced(by: totalRead), expectedBytes - totalRead)
            }
            if chunk > 0 {
                totalRead += chunk
            } else if chunk == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }

        let data = Data(buffer.prefix(totalRead))
        guard let snapshot = try? JSONDecoder().decode(WatchdogDaemonStateSnapshot.self, from: data) else {
            return nil
        }
        guard snapshot.schemaVersion == WatchdogDaemonStateSnapshot.currentSchemaVersion,
              !snapshot.daemons.isEmpty,
              snapshot.timestampEpoch.isFinite
        else {
            return nil
        }

        let age = now.timeIntervalSince1970 - snapshot.timestampEpoch
        guard age >= -Self.maxFutureClockSkewSeconds, age <= maxAgeSeconds else {
            return nil
        }

        return snapshot.daemons
    }

    /// Atomically writes `snapshot` as JSON to `path` via a sibling temp file + `fchmod 0644` + `rename`.
    /// Refuses symlink parent directories or symlink target files.
    public static func writeDaemonStateAtomic(
        _ snapshot: WatchdogDaemonStateSnapshot,
        toPath path: String = defaultStatePath
    ) throws {
        guard !path.isEmpty else {
            throw GuardActionError.invalidInput("State path cannot be empty")
        }

        let fileURL = URL(fileURLWithPath: path)
        let dirURL = fileURL.deletingLastPathComponent()
        let dirPath = dirURL.path

        var dirStat = stat()
        if lstat(dirPath, &dirStat) == 0 {
            guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
                throw GuardActionError.invalidInput("Refusing to write daemon state into non-directory or symlink: \(dirPath)")
            }
        } else {
            try FileManager.default.createDirectory(
                at: dirURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o755]
            )
            _ = chmod(dirPath, 0o755)
        }

        var targetStat = stat()
        if lstat(path, &targetStat) == 0 {
            guard (targetStat.st_mode & S_IFMT) == S_IFREG else {
                throw GuardActionError.invalidInput("Refusing to overwrite symlink or non-regular state file: \(path)")
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(snapshot)

        let tmpPath = dirURL
            .appendingPathComponent(".macguard-state-\(UUID().uuidString).tmp")
            .path

        let fd = open(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var closed = false
        func cleanupOnFailure() {
            if !closed {
                close(fd)
                closed = true
            }
            unlink(tmpPath)
        }

        do {
            try payload.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var written = 0
                while written < rawBuffer.count {
                    let count = write(fd, base.advanced(by: written), rawBuffer.count - written)
                    if count > 0 {
                        written += count
                    } else if count < 0 && errno == EINTR {
                        continue
                    } else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
            }

            guard fchmod(fd, 0o644) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }

            close(fd)
            closed = true

            guard rename(tmpPath, path) == 0 else {
                let err = errno
                unlink(tmpPath)
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
        } catch {
            cleanupOnFailure()
            throw error
        }
    }

    /// Convenience overload wrapping `[DaemonMetric]` in a v1 `WatchdogDaemonStateSnapshot`.
    public static func writeDaemonStateAtomic(
        _ daemons: [DaemonMetric],
        toPath path: String = defaultStatePath,
        now: Date = Date()
    ) throws {
        let snapshot = WatchdogDaemonStateSnapshot(
            schemaVersion: WatchdogDaemonStateSnapshot.currentSchemaVersion,
            timestampEpoch: now.timeIntervalSince1970,
            daemons: daemons
        )
        try Self.writeDaemonStateAtomic(snapshot, toPath: path)
    }

    // MARK: - Native IOKit & SoftwareUpdate Plist Readers

    /// Reads `IOPMrootDomain`'s `SleepDisabled` boolean directly from IOKit (zero `/usr/sbin/ioreg` spawn).
    /// Returns `nil` only if `IOPMrootDomain` cannot be opened or the property has an unexpected type;
    /// returns `false` when `IOPMrootDomain` exists without `SleepDisabled` set.
    public static func readSleepDisabledViaIOKit() -> Bool? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("IOPMrootDomain")
        )
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        guard let rawProperty = IORegistryEntryCreateCFProperty(
            service,
            "SleepDisabled" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return false
        }

        if let boolVal = rawProperty as? Bool {
            return boolVal
        }
        if let number = rawProperty as? NSNumber {
            return number.boolValue
        }
        return nil
    }

    /// Reads `AutomaticallyInstallMacOSUpdates` directly from `/Library/Preferences/com.apple.SoftwareUpdate.plist`
    /// via `PropertyListSerialization` (zero `/usr/bin/defaults read` spawn).
    public static func readAutoOSUpdateRestartNative(
        plistPath: String = "/Library/Preferences/com.apple.SoftwareUpdate.plist"
    ) -> Bool? {
        guard !plistPath.isEmpty else { return nil }
        let url = URL(fileURLWithPath: plistPath)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return nil
        }
        guard let plist = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any] else {
            return nil
        }

        guard let rawValue = plist["AutomaticallyInstallMacOSUpdates"] else {
            return nil
        }
        if let boolVal = rawValue as? Bool {
            return boolVal
        }
        if let number = rawValue as? NSNumber {
            return number.boolValue
        }
        if let text = rawValue as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "1", "true", "yes": return true
            case "0", "false", "no": return false
            default: return nil
            }
        }
        return nil
    }

    // MARK: - Fast Single-`ps` Fallback for Non-Root Daemon Sampling

    /// Fast ~15–25ms single `/bin/ps` fallback for sampling `fseventsd`, `mds`, and `mds_stores`
    /// when running non-root without a fresh watchdog `state.json`, completely replacing the
    /// ~1,060ms `/usr/bin/top -l 1` scan.
    public static func sampleDaemonsViaSinglePS(
        config: GuardConfig,
        timeout: TimeInterval = 5.0
    ) -> [DaemonMetric] {
        let targets = Self.daemonTargets(config: config)
        let pidsByName = Self.lookupPIDs(forProcessNames: Set(targets.map(\.name)))
        let allPIDs = Array(Set(pidsByName.values.flatMap { $0 })).sorted()

        guard !allPIDs.isEmpty else {
            return targets.map { target in
                DaemonMetric(
                    name: target.name,
                    pid: nil,
                    memoryMB: 0,
                    compressedMB: 0,
                    state: "stopped",
                    thresholdMB: target.thresholdMB
                )
            }
        }

        let pidListArg = allPIDs.map(String.init).joined(separator: ",")
        let psOutput = Self.runPSForPIDs(pidListArg: pidListArg, timeout: timeout)
        return Self.buildDaemonMetricsFromPSOutput(
            psOutput,
            pidsByName: pidsByName,
            config: config
        )
    }

    internal static func buildDaemonMetricsFromPSOutput(
        _ output: String,
        pidsByName: [String: [Int]],
        config: GuardConfig
    ) -> [DaemonMetric] {
        var rowsByPID: [Int: SampledDaemonRow] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let tokens = rawLine.split(whereSeparator: \.isWhitespace)
            guard tokens.count >= 3,
                  let pid = Int(tokens[0]),
                  let rssKB = Int(tokens[1])
            else {
                continue
            }

            let rssMB = max(0, Int((Double(rssKB) / 1024.0).rounded()))
            let state = Self.mapPSStateToken(String(tokens[2]))
            rowsByPID[pid] = SampledDaemonRow(
                pid: pid,
                memoryMB: rssMB,
                compressedMB: 0,
                state: state
            )
        }

        let targets = Self.daemonTargets(config: config)
        return targets.map { target in
            let pids = pidsByName[target.name] ?? []
            guard !pids.isEmpty else {
                return DaemonMetric(
                    name: target.name,
                    pid: nil,
                    memoryMB: 0,
                    compressedMB: 0,
                    state: "stopped",
                    thresholdMB: target.thresholdMB
                )
            }

            let matchingRows = pids.compactMap { rowsByPID[$0] }
            guard let best = matchingRows.min(by: Self.isHigherPriorityRow) else {
                return DaemonMetric(
                    name: target.name,
                    pid: pids.first,
                    memoryMB: 0,
                    compressedMB: 0,
                    state: "unknown",
                    thresholdMB: target.thresholdMB
                )
            }

            return DaemonMetric(
                name: target.name,
                pid: best.pid,
                memoryMB: best.memoryMB,
                compressedMB: best.compressedMB,
                state: best.state,
                thresholdMB: target.thresholdMB
            )
        }
    }

    // MARK: - Private Darwin / libproc Helpers

    private static func daemonTargets(config: GuardConfig) -> [(name: String, thresholdMB: Int)] {
        [
            ("fseventsd", config.fseventsdMaxMB),
            ("mds", config.mdsMaxMB),
            ("mds_stores", config.mdsStoresMaxMB)
        ]
    }

    private static func listAllKInfoProcs() -> [kinfo_proc]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var byteSize: Int = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &byteSize, nil, 0) == 0, byteSize > 0 else {
            return nil
        }

        let stride = MemoryLayout<kinfo_proc>.stride
        let capacity = (byteSize / stride) + 32
        var buffer = Array<kinfo_proc>(repeating: kinfo_proc(), count: capacity)
        var actualBytes = capacity * stride
        guard sysctl(&mib, UInt32(mib.count), &buffer, &actualBytes, nil, 0) == 0, actualBytes > 0 else {
            return nil
        }

        let actualCount = min(actualBytes / stride, buffer.count)
        return Array(buffer.prefix(actualCount))
    }

    private static func listAllPIDs() -> [pid_t] {
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }

        let capacity = max(Int(estimatedCount) + 64, 256)
        var pids = [pid_t](repeating: 0, count: capacity)
        let bufferSize = Int32(capacity * MemoryLayout<pid_t>.stride)
        let actualCount = pids.withUnsafeMutableBytes { rawBuffer -> Int32 in
            guard let base = rawBuffer.baseAddress else { return 0 }
            return proc_listallpids(base, bufferSize)
        }
        guard actualCount > 0 else { return [] }
        return Array(pids.prefix(min(Int(actualCount), pids.count)))
    }

    private static func readBSDInfo(pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let actualSize = withUnsafeMutablePointer(to: &info) { pointer in
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, pointer, expectedSize)
        }
        guard actualSize == expectedSize else { return nil }
        return info
    }

    private static func readShortBSDInfo(pid: pid_t) -> proc_bsdshortinfo? {
        var info = proc_bsdshortinfo()
        let expectedSize = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        let actualSize = withUnsafeMutablePointer(to: &info) { pointer in
            proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, pointer, expectedSize)
        }
        guard actualSize == expectedSize else { return nil }
        return info
    }

    private static func readPhysFootprintMB(pid: Int32) -> Int? {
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

    private static func extractCString<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let length = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes.prefix(length), as: UTF8.self)
        }
    }

    internal static func mapBSDStatusToState(_ status: UInt32) -> String {
        switch Int32(bitPattern: status) {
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
            return "unknown"
        }
    }

    internal static func mapPSStateToken(_ rawToken: String) -> String {
        guard let first = rawToken.trimmingCharacters(in: .whitespacesAndNewlines).first else {
            return "unknown"
        }
        switch first {
        case "R":
            return "running"
        case "S", "I":
            return "sleeping"
        case "U":
            return "stuck"
        case "T":
            return "stopped"
        case "Z":
            return "zombie"
        default:
            return "unknown"
        }
    }

    private static func isHigherPriorityRow(_ lhs: SampledDaemonRow, _ rhs: SampledDaemonRow) -> Bool {
        let lhsStuck = lhs.state.lowercased() == "stuck"
        let rhsStuck = rhs.state.lowercased() == "stuck"
        if lhsStuck != rhsStuck {
            return lhsStuck
        }
        if lhs.memoryMB != rhs.memoryMB {
            return lhs.memoryMB > rhs.memoryMB
        }
        return lhs.pid < rhs.pid
    }

    private static func runPSForPIDs(pidListArg: String, timeout: TimeInterval) -> String {
        let process = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-p", pidListArg, "-o", "pid=,rss=,state="]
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

        guard !timedOut else { return "" }
        return String(decoding: stdoutBox.data, as: UTF8.self)
    }
}
