import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Collects macOS CPU, physical memory, swap, network throughput, root disk space,
/// and battery telemetry exclusively through native Mach/BSD/IOKit/Foundation APIs
/// with zero subprocess overhead.
public final class SystemMetricsCollector: @unchecked Sendable {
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
    private var previousCPUTicks: CPUTicks?
    private var previousInterfaces: [String: InterfaceCounters]?
    private var previousNetworkTimestampNanos: UInt64?
    private var fullChargeSinceDate: Date?

    public init() {}

    public func sample() -> SystemMetrics {
        self.lock.lock()
        defer { self.lock.unlock() }

        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }

        let cpu = self.sampleCPU(hostPort: hostPort)
        let memory = self.sampleMemory(hostPort: hostPort)
        let swap = self.sampleSwap()
        let network = self.sampleNetwork()
        let volumes = self.sampleLocalVolumes()
        let rootDisk = volumes.first(where: { $0.isSystemVolume }) ?? .zero
        let battery = self.sampleBattery()
        let uptimeSeconds = self.sampleUptimeSeconds()
        let thermalState = self.sampleThermalState()

        return SystemMetrics(
            cpuPercent: cpu.total,
            cpuUserPercent: cpu.user,
            cpuSystemPercent: cpu.system,
            memoryUsedGB: memory.usedGB,
            memoryTotalGB: memory.totalGB,
            swapUsedMB: swap.usedMB,
            swapTotalMB: swap.totalMB,
            uploadBytesPerSec: network.uploadBytesPerSec,
            downloadBytesPerSec: network.downloadBytesPerSec,
            rootDisk: rootDisk,
            volumes: volumes,
            battery: battery,
            uptimeSeconds: uptimeSeconds,
            thermalState: thermalState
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

    // MARK: - Local Volumes Disk Space (Foundation Volume Resource Values)

    private func sampleLocalVolumes() -> [DiskSpaceMetrics] {
        var result: [DiskSpaceMetrics] = []
        var seenPaths = Set<String>()

        let rootURL = URL(fileURLWithPath: "/")
        let rootMetric = self.sampleDiskVolume(url: rootURL, mountPath: "/", isSystemVolume: true)
        result.append(rootMetric)
        seenPaths.insert("/")

        let mountKeys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeIsLocalKey,
            .volumeIsReadOnlyKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeTotalCapacityKey
        ]
        let mountedURLs = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: mountKeys,
            options: [.skipHiddenVolumes]
        ) ?? []

        var externalVolumes: [DiskSpaceMetrics] = []
        for url in mountedURLs {
            let standardizedPath = url.standardizedFileURL.path
            let resolvedPath = url.resolvingSymlinksInPath().path
            if standardizedPath == "/" || resolvedPath == "/" {
                continue
            }
            guard standardizedPath.hasPrefix("/Volumes/"),
                  !url.lastPathComponent.hasPrefix("."),
                  seenPaths.insert(standardizedPath).inserted
            else {
                continue
            }
            guard let values = try? url.resourceValues(forKeys: Set(mountKeys)),
                  values.volumeIsLocal == true,
                  values.volumeIsReadOnly != true
            else {
                continue
            }
            let metric = self.sampleDiskVolume(
                url: url,
                mountPath: standardizedPath,
                isSystemVolume: false,
                preloadedValues: values
            )
            if metric.totalGB > 0 {
                externalVolumes.append(metric)
            }
        }

        externalVolumes.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        result.append(contentsOf: externalVolumes)
        return result
    }

    private func sampleDiskVolume(
        url: URL,
        mountPath: String,
        isSystemVolume: Bool,
        preloadedValues: URLResourceValues? = nil
    ) -> DiskSpaceMetrics {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeTotalCapacityKey
        ]

        guard let values = preloadedValues ?? (try? url.resourceValues(forKeys: keys)) else {
            return DiskSpaceMetrics(mountPath: mountPath, freeGB: 0, totalGB: 0, isSystemVolume: isSystemVolume)
        }

        let volumeName: String
        if let rawName = values.volumeName, !rawName.isEmpty {
            volumeName = rawName
        } else {
            volumeName = isSystemVolume ? "Macintosh HD" : url.lastPathComponent
        }

        // Decimal GB (1_000_000_000 bytes). Prefer volumeAvailableCapacityKey (real non-purgeable
        // space, matching `df -k` used by the background watchdog) so UI and daemon redlines align.
        let bytesPerDecimalGB = 1_000_000_000.0
        let totalBytes = values.volumeTotalCapacity.map(Int64.init) ?? 0
        let standardBytes = values.volumeAvailableCapacity.map(Int64.init)
        let importantBytes = values.volumeAvailableCapacityForImportantUsage

        let availableBytes: Int64
        if let standard = standardBytes, standard >= 0 {
            availableBytes = standard
        } else if let important = importantBytes, important >= 0 {
            availableBytes = important
        } else {
            availableBytes = 0
        }

        let totalGB = max(0, Double(totalBytes) / bytesPerDecimalGB)
        let rawFreeGB = max(0, Double(availableBytes) / bytesPerDecimalGB)
        let freeGB = totalGB > 0 ? min(totalGB, rawFreeGB) : rawFreeGB

        let importantFreeGB: Double?
        if let important = importantBytes, important >= 0 {
            let rawImportant = Double(important) / bytesPerDecimalGB
            importantFreeGB = totalGB > 0 ? min(totalGB, rawImportant) : rawImportant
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

    // MARK: - Uptime (sysctl kern.boottime) & Thermal Pressure

    private func sampleUptimeSeconds() -> TimeInterval {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.stride
        let status = sysctlbyname("kern.boottime", &boottime, &size, nil, 0)
        guard status == 0, boottime.tv_sec > 0 else {
            return 0
        }
        let now = Date().timeIntervalSince1970
        return max(0, now - Double(boottime.tv_sec))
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

    // MARK: - Battery Telemetry (IOKit PowerSources + AppleSmartBattery)

    private func sampleBattery() -> BatteryMetrics {
        guard let powerInfo = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let powerList = IOPSCopyPowerSourcesList(powerInfo)?.takeRetainedValue() as? [CFTypeRef],
              !powerList.isEmpty
        else {
            self.fullChargeSinceDate = nil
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
        let temperatureC = self.readBatteryTemperatureC()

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
        // 1. Classic AppleSmartBattery top-level "Temperature" or nested BatteryData["Temperature"]
        if let temp = self.readBatteryTemperature(fromServiceClass: "AppleSmartBattery") {
            return temp
        }
        // 2. macOS 26+ Apple Silicon exposes battery temperature under AppleSmartBatteryPack -> BatteryData["Temperature"]
        if let temp = self.readBatteryTemperature(fromServiceClass: "AppleSmartBatteryPack") {
            return temp
        }
        return nil
    }

    private func readBatteryTemperature(fromServiceClass serviceClass: String) -> Double? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching(serviceClass)
        )
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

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
