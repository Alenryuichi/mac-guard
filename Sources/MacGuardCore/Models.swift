import Foundation

public enum GuardHealth: String, Codable, Equatable, Sendable {
    case healthy
    case warning
    case critical
}

public enum ThermalPressure: String, Codable, Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical

    public var isElevated: Bool {
        self == .serious || self == .critical
    }
}

public enum SpotlightState: String, Codable, Equatable, Sendable {
    case enabled
    case disabled
    case transitioning
    case unknown
}

public enum KeepAwakeMode: String, Codable, Equatable, CaseIterable, Sendable {
    case off
    case acOnly
    case always
}

public enum WebhookProvider: String, Codable, Equatable, CaseIterable, Sendable {
    case feishu
    case slack
    case discord
    case generic

    public var displayName: String {
        switch self {
        case .feishu: return "Feishu / Lark"
        case .slack: return "Slack"
        case .discord: return "Discord"
        case .generic: return "Generic JSON"
        }
    }
}

public struct BatteryMetrics: Codable, Equatable, Sendable {
    public let hasBattery: Bool
    public let chargePercent: Int
    public let isPluggedIn: Bool
    public let isCharging: Bool
    public let temperatureC: Double?
    /// Continuous seconds spent plugged in at >= 98% charge (0 if not applicable).
    public let fullChargeDurationSeconds: Int

    public static let none = BatteryMetrics(
        hasBattery: false,
        chargePercent: 0,
        isPluggedIn: true,
        isCharging: false,
        temperatureC: nil,
        fullChargeDurationSeconds: 0
    )

    public var isOverheated: Bool {
        guard let temp = self.temperatureC else { return false }
        return temp >= 42.0
    }

    public var isProlongedFullCharge: Bool {
        self.hasBattery && self.isPluggedIn && self.chargePercent >= 98 && self.fullChargeDurationSeconds >= 86_400
    }

    public init(
        hasBattery: Bool,
        chargePercent: Int,
        isPluggedIn: Bool,
        isCharging: Bool,
        temperatureC: Double?,
        fullChargeDurationSeconds: Int
    ) {
        self.hasBattery = hasBattery
        self.chargePercent = chargePercent
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.temperatureC = temperatureC
        self.fullChargeDurationSeconds = fullChargeDurationSeconds
    }
}

public struct DiskSpaceMetrics: Identifiable, Codable, Equatable, Sendable {
    public var id: String { self.mountPath }
    public let name: String
    public let mountPath: String
    /// Real non-purgeable available space in decimal GB (aligned with `df -k` and daemon checks).
    public let freeGB: Double
    public let totalGB: Double
    /// Finder-style available space including APFS purgeable snapshots/caches (optional, for tooltip detail).
    public let importantFreeGB: Double?
    public let isSystemVolume: Bool

    public static let zero = DiskSpaceMetrics(
        name: "Macintosh HD",
        mountPath: "/",
        freeGB: 0,
        totalGB: 0,
        importantFreeGB: nil,
        isSystemVolume: true
    )

    public var purgeableGapGB: Double {
        guard let important = self.importantFreeGB else { return 0 }
        return max(0, important - self.freeGB)
    }

    public var usedPercent: Double {
        guard self.totalGB > 0 else { return 0 }
        return min(100, max(0, ((self.totalGB - self.freeGB) / self.totalGB) * 100))
    }

    public var freePercent: Double {
        guard self.totalGB > 0 else { return 0 }
        return min(100, max(0, (self.freeGB / self.totalGB) * 100))
    }

    public init(
        name: String = "",
        mountPath: String,
        freeGB: Double,
        totalGB: Double,
        importantFreeGB: Double? = nil,
        isSystemVolume: Bool? = nil
    ) {
        let resolvedSystem = isSystemVolume ?? (mountPath == "/")
        let resolvedName: String
        if !name.isEmpty {
            resolvedName = name
        } else if resolvedSystem {
            resolvedName = "Macintosh HD"
        } else {
            resolvedName = URL(fileURLWithPath: mountPath).lastPathComponent
        }
        self.name = resolvedName
        self.mountPath = mountPath
        self.freeGB = freeGB
        self.totalGB = totalGB
        self.importantFreeGB = importantFreeGB
        self.isSystemVolume = resolvedSystem
    }
}

public struct SystemMetrics: Codable, Equatable, Sendable {
    /// Total CPU usage percentage in 0...100.
    public let cpuPercent: Double
    public let cpuUserPercent: Double
    public let cpuSystemPercent: Double
    /// Physical RAM used / total in GB.
    public let memoryUsedGB: Double
    public let memoryTotalGB: Double
    /// Swap used / total in MB.
    public let swapUsedMB: Int
    public let swapTotalMB: Int
    /// Network throughput in bytes per second.
    public let uploadBytesPerSec: Double
    public let downloadBytesPerSec: Double
    /// Root disk free / total capacity.
    public let rootDisk: DiskSpaceMetrics
    /// All monitored local writable volumes (root `/` first, followed by external volumes).
    public let volumes: [DiskSpaceMetrics]
    /// Battery telemetry (hasBattery == false on desktop Macs).
    public let battery: BatteryMetrics
    /// System continuous uptime in seconds since last boot (`kern.boottime`).
    public let uptimeSeconds: TimeInterval
    /// Native macOS thermal pressure state (`ProcessInfo.thermalState`).
    public let thermalState: ThermalPressure

    public static let zero = SystemMetrics(
        cpuPercent: 0,
        cpuUserPercent: 0,
        cpuSystemPercent: 0,
        memoryUsedGB: 0,
        memoryTotalGB: 0,
        swapUsedMB: 0,
        swapTotalMB: 0,
        uploadBytesPerSec: 0,
        downloadBytesPerSec: 0,
        rootDisk: .zero,
        volumes: [],
        battery: .none,
        uptimeSeconds: 0,
        thermalState: .nominal
    )

    public var memoryPercent: Double {
        guard self.memoryTotalGB > 0 else { return 0 }
        return min(100, max(0, (self.memoryUsedGB / self.memoryTotalGB) * 100))
    }

    public init(
        cpuPercent: Double,
        cpuUserPercent: Double,
        cpuSystemPercent: Double,
        memoryUsedGB: Double,
        memoryTotalGB: Double,
        swapUsedMB: Int,
        swapTotalMB: Int,
        uploadBytesPerSec: Double,
        downloadBytesPerSec: Double,
        rootDisk: DiskSpaceMetrics = .zero,
        volumes: [DiskSpaceMetrics]? = nil,
        battery: BatteryMetrics = .none,
        uptimeSeconds: TimeInterval = 0,
        thermalState: ThermalPressure = .nominal
    ) {
        self.cpuPercent = cpuPercent
        self.cpuUserPercent = cpuUserPercent
        self.cpuSystemPercent = cpuSystemPercent
        self.memoryUsedGB = memoryUsedGB
        self.memoryTotalGB = memoryTotalGB
        self.swapUsedMB = swapUsedMB
        self.swapTotalMB = swapTotalMB
        self.uploadBytesPerSec = uploadBytesPerSec
        self.downloadBytesPerSec = downloadBytesPerSec
        self.rootDisk = rootDisk
        self.volumes = volumes ?? (rootDisk.totalGB > 0 ? [rootDisk] : [])
        self.battery = battery
        self.uptimeSeconds = max(0, uptimeSeconds)
        self.thermalState = thermalState
    }
}

public struct DaemonMetric: Identifiable, Codable, Equatable, Sendable {
    public var id: String { self.name }
    public let name: String
    public let pid: Int?
    public let memoryMB: Int
    public let compressedMB: Int
    public let state: String
    public let thresholdMB: Int

    public var isRunning: Bool { self.pid != nil }
    public var isStuck: Bool { self.state.lowercased() == "stuck" }
    public var isOverThreshold: Bool { self.thresholdMB > 0 && self.memoryMB >= self.thresholdMB }
    public var isNearThreshold: Bool {
        self.thresholdMB > 0 && self.memoryMB >= Int(Double(self.thresholdMB) * 0.75)
    }

    public var health: GuardHealth {
        if self.isStuck || self.isOverThreshold { return .critical }
        if self.isNearThreshold { return .warning }
        return .healthy
    }

    public var ratio: Double {
        guard self.thresholdMB > 0 else { return 0 }
        return min(1.0, max(0.0, Double(self.memoryMB) / Double(self.thresholdMB)))
    }

    public init(name: String, pid: Int?, memoryMB: Int, compressedMB: Int, state: String, thresholdMB: Int) {
        self.name = name
        self.pid = pid
        self.memoryMB = memoryMB
        self.compressedMB = compressedMB
        self.state = state
        self.thresholdMB = thresholdMB
    }
}

public enum RunawayReason: String, Codable, Equatable, Sendable {
    case sustainedHighCPU
    case stuckState
    case sustainedHighMemory
}

public struct RunawayProcess: Identifiable, Codable, Equatable, Sendable {
    public var id: Int { self.pid }
    public let pid: Int
    public let name: String
    public let cpuPercent: Double
    public let memoryMB: Int
    public let state: String
    public let isCurrentUser: Bool
    public let reason: RunawayReason

    public init(
        pid: Int,
        name: String,
        cpuPercent: Double,
        memoryMB: Int,
        state: String,
        isCurrentUser: Bool,
        reason: RunawayReason
    ) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
        self.state = state
        self.isCurrentUser = isCurrentUser
        self.reason = reason
    }
}

public struct SpotlightVolume: Identifiable, Codable, Equatable, Sendable {
    public var id: String { self.path }
    public let name: String
    public let path: String
    public let state: SpotlightState
    public let isSystemVolume: Bool

    public init(name: String, path: String, state: SpotlightState, isSystemVolume: Bool) {
        self.name = name
        self.path = path
        self.state = state
        self.isSystemVolume = isSystemVolume
    }
}

public struct GuardLogEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let timestamp: String
    public let level: String
    public let message: String

    public init(id: String? = nil, timestamp: String, level: String, message: String) {
        self.id = id ?? "\(timestamp)|\(level)|\(message)"
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }
}

public struct WebhookSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var provider: WebhookProvider
    public var url: String

    public static let disabled = WebhookSettings(enabled: false, provider: .feishu, url: "")

    public var isConfigured: Bool {
        self.enabled && !self.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(enabled: Bool, provider: WebhookProvider, url: String) {
        self.enabled = enabled
        self.provider = provider
        self.url = url
    }
}

public struct GuardConfig: Codable, Equatable, Sendable {
    public var fseventsdMaxMB: Int
    public var mdsMaxMB: Int
    public var mdsStoresMaxMB: Int
    public var recheckDelaySeconds: Int
    public var cooldownSeconds: Int
    public var swapWarnMB: Int
    public var swapWarnCooldownSeconds: Int
    public var diskWarnFreeGB: Int
    public var enableNotification: Bool
    public var notifyOnBoot: Bool
    public var language: String
    public var logFile: String
    public var logMaxBytes: Int

    public static let defaults = GuardConfig(
        fseventsdMaxMB: 4096,
        mdsMaxMB: 2048,
        mdsStoresMaxMB: 2048,
        recheckDelaySeconds: 15,
        cooldownSeconds: 1800,
        swapWarnMB: 24576,
        swapWarnCooldownSeconds: 7200,
        diskWarnFreeGB: 25,
        enableNotification: true,
        notifyOnBoot: true,
        language: "en",
        logFile: "/var/log/macguard-watchdog.log",
        logMaxBytes: 2097152
    )

    public init(
        fseventsdMaxMB: Int,
        mdsMaxMB: Int,
        mdsStoresMaxMB: Int,
        recheckDelaySeconds: Int,
        cooldownSeconds: Int,
        swapWarnMB: Int,
        swapWarnCooldownSeconds: Int,
        diskWarnFreeGB: Int = 25,
        enableNotification: Bool,
        notifyOnBoot: Bool = true,
        language: String = "en",
        logFile: String,
        logMaxBytes: Int
    ) {
        self.fseventsdMaxMB = fseventsdMaxMB
        self.mdsMaxMB = mdsMaxMB
        self.mdsStoresMaxMB = mdsStoresMaxMB
        self.recheckDelaySeconds = recheckDelaySeconds
        self.cooldownSeconds = cooldownSeconds
        self.swapWarnMB = swapWarnMB
        self.swapWarnCooldownSeconds = swapWarnCooldownSeconds
        self.diskWarnFreeGB = diskWarnFreeGB
        self.enableNotification = enableNotification
        self.notifyOnBoot = notifyOnBoot
        self.language = Self.sanitizedLanguage(language)
        self.logFile = logFile
        self.logMaxBytes = logMaxBytes
    }

    public static func sanitizedLanguage(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "zh", "zh-hans", "zh_cn":
            return "zh"
        default:
            return "en"
        }
    }

    public func hasSamePolicy(as other: GuardConfig) -> Bool {
        self.fseventsdMaxMB == other.fseventsdMaxMB
            && self.mdsMaxMB == other.mdsMaxMB
            && self.mdsStoresMaxMB == other.mdsStoresMaxMB
            && self.recheckDelaySeconds == other.recheckDelaySeconds
            && self.cooldownSeconds == other.cooldownSeconds
            && self.swapWarnMB == other.swapWarnMB
            && self.swapWarnCooldownSeconds == other.swapWarnCooldownSeconds
            && self.diskWarnFreeGB == other.diskWarnFreeGB
            && self.enableNotification == other.enableNotification
            && self.notifyOnBoot == other.notifyOnBoot
    }

    public static func sanitizedLogFilePath(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.hasPrefix("/") else {
            return GuardConfig.defaults.logFile
        }
        return cleaned
    }

    public func serialize() -> String {
        let safeLogPath = Self.sanitizedLogFilePath(self.logFile)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")
        let safeLanguage = Self.sanitizedLanguage(self.language)
        return """
        # MacGuard watchdog configuration
        # Managed by MacGuard; changes take effect on the next check cycle (within 5 min).

        FSEVENTSD_MAX_MB=\(max(0, self.fseventsdMaxMB))
        MDS_MAX_MB=\(max(0, self.mdsMaxMB))
        MDS_STORES_MAX_MB=\(max(0, self.mdsStoresMaxMB))
        RECHECK_DELAY_SECONDS=\(max(0, self.recheckDelaySeconds))
        COOLDOWN_SECONDS=\(max(0, self.cooldownSeconds))
        SWAP_WARN_MB=\(max(0, self.swapWarnMB))
        SWAP_WARN_COOLDOWN_SECONDS=\(max(0, self.swapWarnCooldownSeconds))
        DISK_WARN_FREE_GB=\(max(0, self.diskWarnFreeGB))
        ENABLE_NOTIFICATION=\(self.enableNotification ? 1 : 0)
        NOTIFY_ON_BOOT=\(self.notifyOnBoot ? 1 : 0)
        LANGUAGE=\(safeLanguage)
        LOG_FILE="\(safeLogPath)"
        LOG_MAX_BYTES=\(max(1024, self.logMaxBytes))
        """
    }
}

public struct HostPowerStatus: Codable, Equatable, Sendable {
    public let autoRestartOnPowerLoss: Bool?
    public let acSleepMinutes: Int?
    public let acDiskSleepMinutes: Int?
    public let acWakeOnNetwork: Bool?
    public let acPowerNap: Bool?
    public let fileVaultEnabled: Bool?
    public let autoOSUpdateRestart: Bool?
    /// Live `IOPMrootDomain` `SleepDisabled` flag (`pmset -a disablesleep 1`), allowing MacBooks to stay awake lid-shut without an external display.
    public let closedDisplaySleepDisabled: Bool
    /// Whether MacGuard's on-demand `io.github.macguard.clamshell` root safety guard LaunchDaemon is actively loaded.
    public let closedDisplayGuardLoaded: Bool
    /// Additional AC-only `pmset -c` hardening flags (`standby`, `autopoweroff`, `ttyskeepawake`, `tcpkeepalive`, `powernap`).
    public let acHardening: ACPowerHardeningStatus
    /// Strictly read-only `.info` audit of macOS Remote Login (SSH) and Screen Sharing (VNC).
    public let remoteAccess: RemoteAccessStatus

    public static let unknown = HostPowerStatus(autoRestartOnPowerLoss: nil)

    public var isACPowerOptimizedFor24x7: Bool {
        let sleepOK = (self.acSleepMinutes == 0)
        let diskOK = (self.acDiskSleepMinutes == 0)
        let wompOK = (self.acWakeOnNetwork == true)
        let restartOK = (self.autoRestartOnPowerLoss == nil) || (self.autoRestartOnPowerLoss == true)
        return sleepOK && diskOK && wompOK && restartOK && self.acHardening.isHardenedFor24x7
    }

    public init(
        autoRestartOnPowerLoss: Bool?,
        acSleepMinutes: Int? = nil,
        acDiskSleepMinutes: Int? = nil,
        acWakeOnNetwork: Bool? = nil,
        acPowerNap: Bool? = nil,
        fileVaultEnabled: Bool? = nil,
        autoOSUpdateRestart: Bool? = nil,
        closedDisplaySleepDisabled: Bool = false,
        closedDisplayGuardLoaded: Bool = false,
        acHardening: ACPowerHardeningStatus = .unknown,
        remoteAccess: RemoteAccessStatus = .unknown
    ) {
        self.autoRestartOnPowerLoss = autoRestartOnPowerLoss
        self.acSleepMinutes = acSleepMinutes
        self.acDiskSleepMinutes = acDiskSleepMinutes
        self.acWakeOnNetwork = acWakeOnNetwork
        self.acPowerNap = acPowerNap
        self.fileVaultEnabled = fileVaultEnabled
        self.autoOSUpdateRestart = autoOSUpdateRestart
        self.closedDisplaySleepDisabled = closedDisplaySleepDisabled
        self.closedDisplayGuardLoaded = closedDisplayGuardLoaded
        self.acHardening = acHardening
        self.remoteAccess = remoteAccess
    }
}

public struct GuardStatusSnapshot: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let daemonInstalled: Bool
    public let daemonLoaded: Bool
    public let daemonNeedsUpdate: Bool
    public let legacyDaemonDetected: Bool
    public let daemons: [DaemonMetric]
    public let runawayProcesses: [RunawayProcess]
    public let spotlightVolumes: [SpotlightVolume]
    public let recentLogs: [GuardLogEntry]
    public let config: GuardConfig
    public let hostPower: HostPowerStatus
    public let webhookConfiguredOnHost: Bool
    public let heartbeatConfiguredOnHost: Bool
    public let apfsLocalSnapshotCount: Int
    public let artifactAudit: HostArtifactAudit

    public static let empty = GuardStatusSnapshot(
        timestamp: Date(),
        daemonInstalled: false,
        daemonLoaded: false,
        daemonNeedsUpdate: false,
        legacyDaemonDetected: false,
        daemons: [],
        runawayProcesses: [],
        spotlightVolumes: [],
        recentLogs: [],
        config: .defaults,
        hostPower: .unknown,
        webhookConfiguredOnHost: false,
        heartbeatConfiguredOnHost: false,
        apfsLocalSnapshotCount: 0,
        artifactAudit: .notInstalled
    )

    public func overallHealth(
        swapUsedMB: Int,
        rootDiskFreeGB: Double? = nil,
        volumeFreeGBs: [Double] = []
    ) -> GuardHealth {
        if self.daemons.contains(where: { $0.health == .critical }) {
            return .critical
        }

        let effectiveFreeGB: Double? = {
            var candidates = volumeFreeGBs.filter { $0.isFinite && $0 >= 0 }
            if let root = rootDiskFreeGB, root.isFinite && root >= 0 {
                candidates.append(root)
            }
            return candidates.min()
        }()

        if let freeGB = effectiveFreeGB, self.config.diskWarnFreeGB > 0 {
            let criticalThreshold = min(Double(self.config.diskWarnFreeGB), Double(max(10, self.config.diskWarnFreeGB / 2)))
            if freeGB < criticalThreshold {
                return .critical
            }
        }
        if !self.daemonInstalled || !self.daemonLoaded {
            return .warning
        }
        if self.artifactAudit.hasPermissionAnomaly {
            return .warning
        }
        if self.config.swapWarnMB > 0 && swapUsedMB >= self.config.swapWarnMB {
            return .warning
        }
        if let freeGB = effectiveFreeGB, self.config.diskWarnFreeGB > 0, freeGB < Double(self.config.diskWarnFreeGB) {
            return .warning
        }
        if !self.runawayProcesses.isEmpty {
            return .warning
        }
        if self.daemons.contains(where: { $0.health == .warning }) {
            return .warning
        }
        return .healthy
    }

    public init(
        timestamp: Date,
        daemonInstalled: Bool,
        daemonLoaded: Bool,
        daemonNeedsUpdate: Bool = false,
        legacyDaemonDetected: Bool = false,
        daemons: [DaemonMetric],
        runawayProcesses: [RunawayProcess] = [],
        spotlightVolumes: [SpotlightVolume],
        recentLogs: [GuardLogEntry],
        config: GuardConfig,
        hostPower: HostPowerStatus = .unknown,
        webhookConfiguredOnHost: Bool = false,
        heartbeatConfiguredOnHost: Bool = false,
        apfsLocalSnapshotCount: Int = 0,
        artifactAudit: HostArtifactAudit = .notInstalled
    ) {
        self.timestamp = timestamp
        self.daemonInstalled = daemonInstalled
        self.daemonLoaded = daemonLoaded
        self.daemonNeedsUpdate = daemonNeedsUpdate
        self.legacyDaemonDetected = legacyDaemonDetected
        self.daemons = daemons
        self.runawayProcesses = runawayProcesses
        self.spotlightVolumes = spotlightVolumes
        self.recentLogs = recentLogs
        self.config = config
        self.hostPower = hostPower
        self.webhookConfiguredOnHost = webhookConfiguredOnHost
        self.heartbeatConfiguredOnHost = heartbeatConfiguredOnHost
        self.apfsLocalSnapshotCount = max(0, apfsLocalSnapshotCount)
        self.artifactAudit = artifactAudit
    }
}

public enum GuardActionError: LocalizedError, Equatable, Sendable {
    case cancelled
    case missingResource(String)
    case invalidInput(String)
    case executionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Authorization cancelled"
        case .missingResource(let name):
            return "Missing bundled resource: \(name)"
        case .invalidInput(let msg):
            return msg
        case .executionFailed(let msg):
            return msg.isEmpty ? "Operation failed" : msg
        }
    }
}

public enum ByteFormatting {
    public static func formatMB(_ mb: Int) -> String {
        if mb < 0 { return "--" }
        if mb >= 1024 {
            return String(format: "%.1f GB", Double(mb) / 1024.0)
        }
        return "\(mb) MB"
    }

    public static func formatGB(_ gb: Double) -> String {
        guard gb.isFinite && gb >= 0 else { return "--" }
        if gb >= 100 {
            return String(format: "%.0f GB", gb)
        }
        return String(format: "%.1f GB", gb)
    }

    public static func formatUptime(_ seconds: TimeInterval, isChinese: Bool) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "--" }
        let totalMinutes = Int(seconds / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return isChinese ? "\(days)天 \(hours)时" : "\(days)d \(hours)h"
        }
        if hours > 0 {
            return isChinese ? "\(hours)时 \(minutes)分" : "\(hours)h \(minutes)m"
        }
        return isChinese ? "\(max(1, minutes))分" : "\(max(1, minutes))m"
    }

    public static func formatSpeed(_ bytesPerSec: Double, compact: Bool = true) -> String {
        let value = max(0, bytesPerSec)
        if value < 1024 {
            return compact ? "\(Int(value))B" : "\(Int(value)) B/s"
        } else if value < 1024 * 1024 {
            let kb = value / 1024.0
            let num = kb >= 100 ? String(format: "%.0f", kb) : String(format: "%.1f", kb)
            return compact ? "\(num)K" : "\(num) KB/s"
        } else if value < 1024 * 1024 * 1024 {
            let mb = value / (1024.0 * 1024.0)
            let num = mb >= 100 ? String(format: "%.0f", mb) : String(format: "%.1f", mb)
            return compact ? "\(num)M" : "\(num) MB/s"
        } else {
            let gb = value / (1024.0 * 1024.0 * 1024.0)
            return compact ? String(format: "%.2fG", gb) : String(format: "%.2f GB/s", gb)
        }
    }

    public static func parseMemoryStringToMB(_ raw: String) -> Int {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
        guard !cleaned.isEmpty else { return 0 }

        let lastChar = cleaned.last!
        let numberPart: String
        let multiplier: Double

        switch lastChar {
        case "B", "b":
            numberPart = String(cleaned.dropLast())
            multiplier = 1.0 / (1024.0 * 1024.0)
        case "K", "k":
            numberPart = String(cleaned.dropLast())
            multiplier = 1.0 / 1024.0
        case "M", "m":
            numberPart = String(cleaned.dropLast())
            multiplier = 1.0
        case "G", "g":
            numberPart = String(cleaned.dropLast())
            multiplier = 1024.0
        case "T", "t":
            numberPart = String(cleaned.dropLast())
            multiplier = 1024.0 * 1024.0
        default:
            numberPart = cleaned
            multiplier = 1.0 / (1024.0 * 1024.0)
        }

        guard let value = Double(numberPart) else { return 0 }
        return Int((value * multiplier).rounded())
    }
}
