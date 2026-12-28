import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Collects macOS CPU, physical memory, swap, network throughput, root disk space,
/// and battery telemetry exclusively through native Mach/BSD/IOKit/Foundation APIs
/// with zero subprocess overhead.
public final class SystemMetricsCollector: @unchecked Sendable {
    /// Controls which telemetry channels are actively sampled on a given tick.
    /// Channels disabled in `SampleOptions` reuse the collector's last-sampled cached
    /// values so fast menu-bar ticks avoid CacheDelete XPC and IOKit churn.
    public struct SampleOptions: Equatable, Sendable {
        public var includeCPU: Bool
        public var includeMemory: Bool
        public var includeNetwork: Bool
        public var includeDisk: Bool
        public var includePurgeableDisk: Bool
        public var includeBattery: Bool
        public var includeBatteryTemperature: Bool
        public var includeThermal: Bool

        public init(
            includeCPU: Bool = true,
            includeMemory: Bool = true,
            includeNetwork: Bool = true,
            includeDisk: Bool = true,
            includePurgeableDisk: Bool = true,
            includeBattery: Bool = true,
            includeBatteryTemperature: Bool = true,
            includeThermal: Bool = true
        ) {
            self.includeCPU = includeCPU
            self.includeMemory = includeMemory
            self.includeNetwork = includeNetwork
            self.includeDisk = includeDisk
            self.includePurgeableDisk = includePurgeableDisk
            self.includeBattery = includeBattery
            self.includeBatteryTemperature = includeBatteryTemperature
            self.includeThermal = includeThermal
        }

        /// Full telemetry sample including APFS purgeable disk accounting and battery temperature.
        public static let full = SampleOptions(
            includeCPU: true,
            includeMemory: true,
            includeNetwork: true,
            includeDisk: true,
            includePurgeableDisk: true,
            includeBattery: true,
            includeBatteryTemperature: true,
            includeThermal: true
        )

        /// Ultra-fast menu-bar tick: samples ONLY enabled Mach/sysctl/getifaddrs counters
        /// plus cached slow values — zero CacheDelete XPC, zero IOKit battery dictionary,
        /// zero `mountedVolumeURLs`.
        public static func menuBarFast(
            showCPU: Bool,
            showMemory: Bool,
            showNetwork: Bool
        ) -> SampleOptions {
            SampleOptions(
                includeCPU: showCPU,
                includeMemory: showMemory,
                includeNetwork: showNetwork,
                includeDisk: false,
                includePurgeableDisk: false,
                includeBattery: false,
                includeBatteryTemperature: false,
                includeThermal: true
            )
        }

        /// Lightweight background refresh for slow-changing disk (`statfs(2)`) and battery
        /// (`IOPSCopyPowerSourcesInfo`) telemetry without triggering CacheDelete XPC.
        public static let slowBackground = SampleOptions(
            includeCPU: false,
            includeMemory: false,
            includeNetwork: false,
            includeDisk: true,
            includePurgeableDisk: false,
            includeBattery: true,
            includeBatteryTemperature: false,
            includeThermal: true
        )
    }

    private struct CPUTicks {
        let user: UInt32
        let system: UInt32
        let idle: UInt32
        let nice: UInt32
    }

    private struct InterfaceCounters {
        let ibytes: UInt32
        let obytes: UInt32
    }

    private static let excludedInterfacePrefixes: [String] = [
        "lo",
        "utun",
        "awdl",
        "llw",
        "bridge",
        "anpi",
        "gif",
        "stf",
        "ap",
        "ipsec",
        "ppp",
        "vmnet",
        "vmenet",
        "feth",
        "pktap",
        "iptap"
    ]

    private let lock = NSLock()
    private let cachedBootEpoch: TimeInterval?

    private var previousCPUTicks: CPUTicks?
    private var previousInterfaces: [String: InterfaceCounters]?
    private var previousNetworkTimestampNanos: UInt64?
    private var fullChargeSinceDate: Date?

    private var cachedCPU: (total: Double, user: Double, system: Double) = (0, 0, 0)
    private var cachedMemory: (usedGB: Double, totalGB: Double)
    private var cachedSwap: (usedMB: Int, totalMB: Int) = (0, 0)
    private var cachedNetwork: (downloadBytesPerSec: Double, uploadBytesPerSec: Double) = (0, 0)
    private var cachedVolumes: [DiskSpaceMetrics] = []
    private var cachedRootDisk: DiskSpaceMetrics = .zero
    private var cachedImportantFreeGBByPath: [String: Double] = [:]
    private var cachedVolumeNamesByPath: [String: String] = [:]
    private var cachedBattery: BatteryMetrics = .none
    private var cachedBatteryTemperatureC: Double?
    private var cachedBatteryService: io_service_t = 0
    private var cachedThermalState: ThermalPressure = .nominal

    public init() {
        self.cachedBootEpoch = Self.readBootEpoch()
        let totalGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        self.cachedMemory = (usedGB: 0, totalGB: totalGB)
    }

    deinit {
        if self.cachedBatteryService != 0 {
            IOObjectRelease(self.cachedBatteryService)
            self.cachedBatteryService = 0
        }
    }

    public func sample() -> SystemMetrics {
        self.sample(options: .full)
    }

    public func sample(options: SampleOptions) -> SystemMetrics {
        self.lock.lock()
        defer { self.lock.unlock() }

        let needsHostPort = options.includeCPU || options.includeMemory
        let hostPort: mach_port_t = needsHostPort ? mach_host_self() : 0
        defer {
            if needsHostPort && hostPort != 0 {
                mach_port_deallocate(mach_task_self_, hostPort)
            }
        }

        if options.includeCPU {
            self.cachedCPU = self.sampleCPU(hostPort: hostPort)
        }
        if options.includeMemory {
            self.cachedMemory = self.sampleMemory(hostPort: hostPort)
            self.cachedSwap = self.sampleSwap()
        }
        if options.includeNetwork {
            self.cachedNetwork = self.sampleNetwork()
        }
        if options.includeDisk || options.includePurgeableDisk {
            let volumes = self.sampleLocalVolumes(includePurgeableDisk: options.includePurgeableDisk)
            self.cachedVolumes = volumes
            self.cachedRootDisk = volumes.first(where: { $0.isSystemVolume }) ?? .zero
        }
        if options.includeBattery {
            self.cachedBattery = self.sampleBattery(includeTemperature: options.includeBatteryTemperature)
        } else if options.includeBatteryTemperature && self.cachedBattery.hasBattery {
            let temperatureC = self.readBatteryTemperatureC()
            self.cachedBatteryTemperatureC = temperatureC
            self.cachedBattery = BatteryMetrics(
                hasBattery: self.cachedBattery.hasBattery,
                chargePercent: self.cachedBattery.chargePercent,
                isPluggedIn: self.cachedBattery.isPluggedIn,
                isCharging: self.cachedBattery.isCharging,
                temperatureC: temperatureC,
                fullChargeDurationSeconds: self.cachedBattery.fullChargeDurationSeconds
            )
        }
        if options.includeThermal {
            self.cachedThermalState = self.sampleThermalState()
        }

        let uptimeSeconds = self.sampleUptimeSeconds()

        return SystemMetrics(
            cpuPercent: self.cachedCPU.total,
            cpuUserPercent: self.cachedCPU.user,
            cpuSystemPercent: self.cachedCPU.system,
            memoryUsedGB: self.cachedMemory.usedGB,
            memoryTotalGB: self.cachedMemory.totalGB,
            swapUsedMB: self.cachedSwap.usedMB,
            swapTotalMB: self.cachedSwap.totalMB,
            uploadBytesPerSec: self.cachedNetwork.uploadBytesPerSec,
            downloadBytesPerSec: self.cachedNetwork.downloadBytesPerSec,
            rootDisk: self.cachedRootDisk,
            volumes: self.cachedVolumes,
            battery: self.cachedBattery,
            uptimeSeconds: uptimeSeconds,
            thermalState: self.cachedThermalState
        )
    }

    // MARK: - CPU (HOST_CPU_LOAD_INFO)

    private func sampleCPU(hostPort: mach_port_t) -> (total: Double, user: Double, system: Double) {
        var cpuInfo = host_cpu_load_info_data_t()
        let infoCount = MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(infoCount)

        let status = withUnsafeMutablePointer(to: &cpuInfo) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: infoCount) { intPointer in
                host_statistics(hostPort, HOST_CPU_LOAD_INFO, intPointer, &count)
            }
        }

        guard status == KERN_SUCCESS else {
            return (0, 0, 0)
        }

        let current = CPUTicks(
            user: cpuInfo.cpu_ticks.0,
            system: cpuInfo.cpu_ticks.1,
            idle: cpuInfo.cpu_ticks.2,
            nice: cpuInfo.cpu_ticks.3
        )

        defer {
            self.previousCPUTicks = current
        }

        guard let previous = self.previousCPUTicks else {
            return (0, 0, 0)
        }

        // Unsigned wrapping subtraction handles UInt32 tick wraparound safely.
        let userDelta = UInt64(current.user &- previous.user)
        let niceDelta = UInt64(current.nice &- previous.nice)
        let systemDelta = UInt64(current.system &- previous.system)
        let idleDelta = UInt64(current.idle &- previous.idle)
        let totalDelta = userDelta + niceDelta + systemDelta + idleDelta

        guard totalDelta > 0 else {
            return (0, 0, 0)
        }

        let totalDouble = Double(totalDelta)
        let userPercent = Self.clampPercent(Double(userDelta + niceDelta) / totalDouble * 100.0)
        let systemPercent = Self.clampPercent(Double(systemDelta) / totalDouble * 100.0)
        let totalPercent = Self.clampPercent(Double(userDelta + niceDelta + systemDelta) / totalDouble * 100.0)

        return (total: totalPercent, user: userPercent, system: systemPercent)
    }

    // MARK: - Physical Memory (HOST_VM_INFO64)

    private func sampleMemory(hostPort: mach_port_t) -> (usedGB: Double, totalGB: Double) {
        let bytesPerGB = 1024.0 * 1024.0 * 1024.0
        let totalBytes = ProcessInfo.processInfo.physicalMemory
        let totalGB = Double(totalBytes) / bytesPerGB

        var vmStats = vm_statistics64_data_t()
        let infoCount = MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(infoCount)

        let status = withUnsafeMutablePointer(to: &vmStats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: infoCount) { intPointer in
                host_statistics64(hostPort, HOST_VM_INFO64, intPointer, &count)
            }
        }

        guard status == KERN_SUCCESS else {
            return (usedGB: 0, totalGB: totalGB)
        }

        // Matches macOS Activity Monitor "Memory Used": App + Wired + Compressed.
        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
        let wiredPages = UInt64(vmStats.wire_count)
        let compressedPages = UInt64(vmStats.compressor_page_count)
        let usedPages = appPages + wiredPages + compressedPages

        let pageSize = UInt64(vm_kernel_page_size)
        let usedBytes = Double(usedPages) * Double(pageSize)
        let usedGB = min(totalGB, max(0, usedBytes / bytesPerGB))

        return (usedGB: usedGB, totalGB: totalGB)
    }

    // MARK: - Swap (sysctlbyname vm.swapusage)

    private func sampleSwap() -> (usedMB: Int, totalMB: Int) {
        var xsw = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let status = sysctlbyname("vm.swapusage", &xsw, &size, nil, 0)

        guard status == 0 else {
            return (0, 0)
        }

        let bytesPerMB = 1024.0 * 1024.0
        let usedMB = max(0, Int((Double(xsw.xsu_used) / bytesPerMB).rounded()))
        let totalMB = max(0, Int((Double(xsw.xsu_total) / bytesPerMB).rounded()))
        return (usedMB: usedMB, totalMB: totalMB)
    }

    // MARK: - Network Throughput (getifaddrs AF_LINK / if_data)

    private func sampleNetwork() -> (downloadBytesPerSec: Double, uploadBytesPerSec: Double) {
        let nowNanos = DispatchTime.now().uptimeNanoseconds

        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return (0, 0)
        }
        defer { freeifaddrs(firstAddr) }

        var primaryInterfaces: [String: InterfaceCounters] = [:]
        var fallbackInterfaces: [String: InterfaceCounters] = [:]

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            let interface = current.pointee
            cursor = interface.ifa_next

            guard let addr = interface.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_LINK),
                  let rawData = interface.ifa_data,
                  let namePointer = interface.ifa_name
            else {
                continue
            }

            let flags = Int32(bitPattern: interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, isRunning, !isLoopback else {
                continue
            }

            let name = String(cString: namePointer)
            guard !Self.isExcludedVirtualInterface(name) else {
                continue
            }

            let data = rawData.assumingMemoryBound(to: if_data.self).pointee
            let counters = InterfaceCounters(ibytes: data.ifi_ibytes, obytes: data.ifi_obytes)

            if Self.isPrimaryInterface(name) {
                primaryInterfaces[name] = counters
            }
            fallbackInterfaces[name] = counters
        }

        let selectedInterfaces = primaryInterfaces.isEmpty ? fallbackInterfaces : primaryInterfaces

        defer {
            self.previousInterfaces = selectedInterfaces
            self.previousNetworkTimestampNanos = nowNanos
        }

        guard let previousInterfaces = self.previousInterfaces,
              let previousNanos = self.previousNetworkTimestampNanos,
              nowNanos > previousNanos
        else {
            return (0, 0)
        }

        let elapsedSeconds = Double(nowNanos - previousNanos) / 1_000_000_000.0
        guard elapsedSeconds > 0 else {
            return (0, 0)
        }

        var deltaInBytes: UInt64 = 0
        var deltaOutBytes: UInt64 = 0

        for (name, currentCounters) in selectedInterfaces {
            guard let previousCounters = previousInterfaces[name] else {
                continue
            }
            // Per-interface wrapping subtraction accurately handles UInt32 counter wraparound
            // without falsely spiking when interfaces attach or detach.
            deltaInBytes += UInt64(currentCounters.ibytes &- previousCounters.ibytes)
            deltaOutBytes += UInt64(currentCounters.obytes &- previousCounters.obytes)
        }

        let downloadRate = max(0, Double(deltaInBytes) / elapsedSeconds)
        let uploadRate = max(0, Double(deltaOutBytes) / elapsedSeconds)
        return (downloadBytesPerSec: downloadRate, uploadBytesPerSec: uploadRate)
    }

    // MARK: - Local Volumes Disk Space (POSIX statfs(2) / getfsstat + Opt-In Purgeable Query)

    private func sampleLocalVolumes(includePurgeableDisk: Bool) -> [DiskSpaceMetrics] {
        var result: [DiskSpaceMetrics] = []
        var seenPaths = Set<String>()

        let rootMetric = self.sampleRootVolumeViaStatFS(includePurgeableDisk: includePurgeableDisk)
        result.append(rootMetric)
        seenPaths.insert("/")

        var externalVolumes: [DiskSpaceMetrics] = []
        let mounts = Self.listMountedStatFS()

        let localFlag = UInt32(bitPattern: MNT_LOCAL)
        let readOnlyFlag = UInt32(bitPattern: MNT_RDONLY)
        let dontBrowseFlag = UInt32(bitPattern: MNT_DONTBROWSE)

        for entry in mounts {
            let flags = entry.f_flags
            guard (flags & localFlag) != 0,
                  (flags & readOnlyFlag) == 0,
                  (flags & dontBrowseFlag) == 0
            else {
                continue
            }

            let rawPath = Self.extractMountPath(from: entry.f_mntonname)
            guard !rawPath.isEmpty, rawPath != "/" else { continue }

            let url = URL(fileURLWithPath: rawPath)
            let standardizedPath = url.standardizedFileURL.path
            guard standardizedPath != "/",
                  standardizedPath.hasPrefix("/Volumes/"),
                  !url.lastPathComponent.hasPrefix("."),
                  seenPaths.insert(standardizedPath).inserted
            else {
                continue
            }

            let metric = self.buildDiskMetric(
                from: entry,
                url: url,
                mountPath: standardizedPath,
                isSystemVolume: false,
                includePurgeableDisk: includePurgeableDisk
            )
            if metric.totalGB > 0 {
                externalVolumes.append(metric)
            }
        }

        // Prune caches for volumes that are no longer mounted so 24×7 runs never grow unbounded.
        self.cachedImportantFreeGBByPath = self.cachedImportantFreeGBByPath.filter { seenPaths.contains($0.key) }
        self.cachedVolumeNamesByPath = self.cachedVolumeNamesByPath.filter { seenPaths.contains($0.key) }

        externalVolumes.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        result.append(contentsOf: externalVolumes)
        return result
    }

    private func sampleRootVolumeViaStatFS(includePurgeableDisk: Bool) -> DiskSpaceMetrics {
        var st = statfs()
        guard statfs("/", &st) == 0 else {
            return DiskSpaceMetrics(mountPath: "/", freeGB: 0, totalGB: 0, isSystemVolume: true)
        }
        return self.buildDiskMetric(
            from: st,
            url: URL(fileURLWithPath: "/"),
            mountPath: "/",
            isSystemVolume: true,
            includePurgeableDisk: includePurgeableDisk
        )
    }

    private func buildDiskMetric(
        from st: statfs,
        url: URL,
        mountPath: String,
        isSystemVolume: Bool,
        includePurgeableDisk: Bool
    ) -> DiskSpaceMetrics {
        let volumeName = self.resolveVolumeName(url: url, mountPath: mountPath, isSystemVolume: isSystemVolume)

        // Decimal GB (1_000_000_000 bytes) via POSIX statfs(2): f_bavail * f_bsize matches
        // `df -k` real non-purgeable available space in < 0.02ms with zero CacheDelete XPC.
        let bytesPerDecimalGB = 1_000_000_000.0
        let blockSize = Double(st.f_bsize)
        let totalBytes = Double(st.f_blocks) * blockSize
        let availableBytes = Double(st.f_bavail) * blockSize

        let totalGB = max(0, totalBytes / bytesPerDecimalGB)
        let rawFreeGB = max(0, availableBytes / bytesPerDecimalGB)
        let freeGB = totalGB > 0 ? min(totalGB, rawFreeGB) : rawFreeGB

        let importantFreeGB: Double?
        if includePurgeableDisk {
            // Query .volumeAvailableCapacityForImportantUsageKey ONCE per volume only when
            // explicitly requested (never via mountedVolumeURLs prefetching).
            if let importantBytes = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage,
               importantBytes >= 0
            {
                let rawImportant = Double(importantBytes) / bytesPerDecimalGB
                let clamped = totalGB > 0 ? min(totalGB, rawImportant) : rawImportant
                self.cachedImportantFreeGBByPath[mountPath] = clamped
                importantFreeGB = clamped
            } else {
                self.cachedImportantFreeGBByPath.removeValue(forKey: mountPath)
                importantFreeGB = nil
            }
        } else if let cachedImportant = self.cachedImportantFreeGBByPath[mountPath] {
            importantFreeGB = totalGB > 0 ? min(totalGB, cachedImportant) : cachedImportant
        } else {
            importantFreeGB = nil
        }

        return DiskSpaceMetrics(
            name: volumeName,
            mountPath: mountPath,
            freeGB: freeGB,
            totalGB: totalGB,
            importantFreeGB: importantFreeGB,
            isSystemVolume: isSystemVolume
        )
    }

    private func resolveVolumeName(url: URL, mountPath: String, isSystemVolume: Bool) -> String {
        if let cached = self.cachedVolumeNamesByPath[mountPath], !cached.isEmpty {
            return cached
        }
        // Only request .volumeNameKey (never capacity keys) so this never triggers CacheDelete XPC.
        let resolved: String
        if let rawName = (try? url.resourceValues(forKeys: [.volumeNameKey]))?.volumeName,
           !rawName.isEmpty
        {
            resolved = rawName
        } else {
            resolved = isSystemVolume ? "Macintosh HD" : url.lastPathComponent
        }
        self.cachedVolumeNamesByPath[mountPath] = resolved
        return resolved
    }

    private static func listMountedStatFS() -> [statfs] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }

        let capacity = Int(count) + 4
        var buffer = Array<Darwin.statfs>(repeating: Darwin.statfs(), count: capacity)
        let bufferSize = Int32(capacity * MemoryLayout<Darwin.statfs>.stride)
        let actualCount = getfsstat(&buffer, bufferSize, MNT_NOWAIT)
        guard actualCount > 0 else { return [] }

        return Array(buffer.prefix(min(Int(actualCount), buffer.count)))
    }

    private static func extractMountPath<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let length = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes.prefix(length), as: UTF8.self)
        }
    }

    // MARK: - Uptime (Cached kern.boottime) & Thermal Pressure

    private static func readBootEpoch() -> TimeInterval? {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.stride
        let status = sysctlbyname("kern.boottime", &boottime, &size, nil, 0)
        guard status == 0, boottime.tv_sec > 0 else {
            return nil
        }
        return Double(boottime.tv_sec)
    }

    private func sampleUptimeSeconds() -> TimeInterval {
        guard let bootEpoch = self.cachedBootEpoch else {
            return 0
        }
        return max(0, Date().timeIntervalSince1970 - bootEpoch)
    }

    private func sampleThermalState() -> ThermalPressure {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
    }

    // MARK: - Battery Telemetry (IOKit PowerSources + Cached AppleSmartBattery Handle)

    private func sampleBattery(includeTemperature: Bool) -> BatteryMetrics {
        guard let powerInfo = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let powerList = IOPSCopyPowerSourcesList(powerInfo)?.takeRetainedValue() as? [CFTypeRef],
              !powerList.isEmpty
        else {
            self.fullChargeSinceDate = nil
            self.cachedBatteryTemperatureC = nil
            return .none
        }

        var batteryDescription: [String: Any]?
        for source in powerList {
            guard let description = IOPSGetPowerSourceDescription(powerInfo, source)?
                .takeUnretainedValue() as? [String: Any]
            else {
                continue
            }
            guard let type = description[kIOPSTypeKey] as? String,
                  type == kIOPSInternalBatteryType
            else {
                continue
            }
            if let isPresent = description[kIOPSIsPresentKey] as? Bool, !isPresent {
                continue
            }
            batteryDescription = description
            break
        }

        guard let desc = batteryDescription else {
            self.fullChargeSinceDate = nil
            self.cachedBatteryTemperatureC = nil
            return .none
        }

        let currentCapacity = Self.intValue(from: desc[kIOPSCurrentCapacityKey]) ?? 0
        let maxCapacity = Self.intValue(from: desc[kIOPSMaxCapacityKey]) ?? 100
        let chargePercent: Int
        if maxCapacity > 0 {
            chargePercent = min(100, max(0, Int((Double(currentCapacity) * 100.0 / Double(maxCapacity)).rounded())))
        } else {
            chargePercent = min(100, max(0, currentCapacity))
        }

        let powerState = desc[kIOPSPowerSourceStateKey] as? String
        let isPluggedIn = (powerState == kIOPSACPowerValue)
        let isCharging = Self.boolValue(from: desc[kIOPSIsChargingKey]) ?? false

        let temperatureC: Double?
        if includeTemperature {
            temperatureC = self.readBatteryTemperatureC()
            self.cachedBatteryTemperatureC = temperatureC
        } else {
            temperatureC = self.cachedBatteryTemperatureC
        }

        let fullChargeDurationSeconds: Int
        if isPluggedIn && chargePercent >= 98 {
            let now = Date()
            if let since = self.fullChargeSinceDate, now >= since {
                fullChargeDurationSeconds = Int(now.timeIntervalSince(since))
            } else {
                self.fullChargeSinceDate = now
                fullChargeDurationSeconds = 0
            }
        } else {
            self.fullChargeSinceDate = nil
            fullChargeDurationSeconds = 0
        }

        return BatteryMetrics(
            hasBattery: true,
            chargePercent: chargePercent,
            isPluggedIn: isPluggedIn,
            isCharging: isCharging,
            temperatureC: temperatureC,
            fullChargeDurationSeconds: fullChargeDurationSeconds
        )
    }

    private func readBatteryTemperatureC() -> Double? {
        if self.cachedBatteryService != 0 {
            if let temp = Self.readBatteryTemperature(from: self.cachedBatteryService) {
                return temp
            }
            // Cached handle became invalid or stopped reporting temperature; release and re-lookup.
            IOObjectRelease(self.cachedBatteryService)
            self.cachedBatteryService = 0
        }

        // 1. Classic AppleSmartBattery top-level "Temperature" or nested BatteryData["Temperature"]
        // 2. macOS 26+ Apple Silicon exposes battery temperature under AppleSmartBatteryPack -> BatteryData["Temperature"]
        for serviceClass in ["AppleSmartBattery", "AppleSmartBatteryPack"] {
            let service = IOServiceGetMatchingService(
                kIOMainPortDefault,
                IOServiceMatching(serviceClass)
            )
            guard service != 0 else { continue }
            if let temp = Self.readBatteryTemperature(from: service) {
                self.cachedBatteryService = service
                return temp
            }
            IOObjectRelease(service)
        }
        return nil
    }

    private static func readBatteryTemperature(from service: io_service_t) -> Double? {
        if let rawTop = IORegistryEntryCreateCFProperty(
            service,
            "Temperature" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue(),
           let celsius = Self.normalizeBatteryTempCelsius(rawTop)
        {
            return celsius
        }

        if let rawDict = IORegistryEntryCreateCFProperty(
            service,
            "BatteryData" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? [String: Any],
           let nestedTemp = rawDict["Temperature"],
           let celsius = Self.normalizeBatteryTempCelsius(nestedTemp)
        {
            return celsius
        }

        return nil
    }

    private static func normalizeBatteryTempCelsius(_ rawProperty: Any) -> Double? {
        guard let rawValue = Self.doubleValue(from: rawProperty),
              rawValue.isFinite,
              rawValue > 0
        else {
            return nil
        }

        // Apple Silicon reports centi-Celsius (e.g. 2800...4500 => 28.0...45.0°C);
        // older Intel models report centi-Kelvin (> 20000 => subtract 27315 then divide by 100).
        let celsius = rawValue > 20_000.0
            ? (rawValue - 27_315.0) / 100.0
            : rawValue / 100.0

        guard (0.0...90.0).contains(celsius) else {
            return nil
        }
        return celsius
    }

    private static func intValue(from raw: Any?) -> Int? {
        if let value = raw as? Int {
            return value
        }
        if let number = raw as? NSNumber {
            return number.intValue
        }
        return nil
    }

    private static func doubleValue(from raw: Any?) -> Double? {
        if let value = raw as? Double {
            return value
        }
        if let value = raw as? Int {
            return Double(value)
        }
        if let number = raw as? NSNumber {
            return number.doubleValue
        }
        return nil
    }

    private static func boolValue(from raw: Any?) -> Bool? {
        if let value = raw as? Bool {
            return value
        }
        if let number = raw as? NSNumber {
            return number.boolValue
        }
        return nil
    }

    private static func isPrimaryInterface(_ name: String) -> Bool {
        return name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }

    private static func isExcludedVirtualInterface(_ name: String) -> Bool {
        return self.excludedInterfacePrefixes.contains { name.hasPrefix($0) }
    }

    private static func clampPercent(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(100.0, max(0.0, value))
    }
}
