import Darwin
import Foundation
import SystemConfiguration

// MARK: - CLI Exit Codes, Output Options & Command Parsing

public enum CLIExitCode: Int32, Codable, Equatable, Sendable {
    case healthy = 0
    case internalError = 1
    case usageError = 2
    case warning = 10
    case critical = 11
}

public struct CLIOutputOptions: Equatable, Sendable {
    public let json: Bool
    public let pretty: Bool
    public let fields: [String]?
    public let exitZero: Bool

    public init(
        json: Bool = false,
        pretty: Bool = false,
        fields: [String]? = nil,
        exitZero: Bool = false
    ) {
        self.json = json || pretty || (fields != nil)
        self.pretty = pretty
        self.fields = fields
        self.exitZero = exitZero
    }
}

public enum CLICommand: Equatable, Sendable {
    case status(CLIOutputOptions)
    case doctor(CLIOutputOptions)
    case version(CLIOutputOptions)
    case schema(target: String?, pretty: Bool)
    case help
}

public enum CLIParseError: LocalizedError, Equatable, Sendable {
    case missingCommand
    case unknownCommand(String)
    case unknownOption(String, command: String? = nil)
    case unexpectedArgument(String, command: String? = nil)
    case unknownSchemaTarget(String)
    case missingOptionValue(String, command: String? = nil)
    case unknownField(String, command: String, validFields: [String])
    case conflictingOptions(String, String, command: String? = nil)

    public var errorCode: String {
        switch self {
        case .missingCommand:
            return "ERR_MISSING_COMMAND"
        case .unknownCommand:
            return "ERR_UNKNOWN_COMMAND"
        case .unknownOption:
            return "ERR_UNKNOWN_OPTION"
        case .unexpectedArgument:
            return "ERR_UNEXPECTED_ARGUMENT"
        case .unknownSchemaTarget:
            return "ERR_UNKNOWN_SCHEMA_TARGET"
        case .missingOptionValue:
            return "ERR_MISSING_VALUE"
        case .unknownField:
            return "ERR_UNKNOWN_FIELD"
        case .conflictingOptions:
            return "ERR_CONFLICTING_OPTIONS"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .missingCommand:
            return "Missing subcommand. Expected 'status', 'doctor', 'version', 'schema', or 'help'."
        case .unknownCommand(let command):
            let safe = HostDiagnostics.sanitizeUntrustedString(command, maxLength: 64)
            return "Unknown subcommand '\(safe)'. Expected 'status', 'doctor', 'version', 'schema', or 'help'."
        case .unknownOption(let option, let command):
            let safe = HostDiagnostics.sanitizeUntrustedString(option, maxLength: 64)
            if let command {
                return "Unknown option '\(safe)' for '\(command)'."
            }
            return "Unknown option '\(safe)'."
        case .unexpectedArgument(let argument, let command):
            let safe = HostDiagnostics.sanitizeUntrustedString(argument, maxLength: 64)
            if let command {
                return "Unexpected argument '\(safe)' for '\(command)'."
            }
            return "Unexpected argument '\(safe)'."
        case .unknownSchemaTarget(let target):
            let safe = HostDiagnostics.sanitizeUntrustedString(target, maxLength: 64)
            return "Unknown schema target '\(safe)'. Expected 'status', 'doctor', 'version', or 'schema'."
        case .missingOptionValue(let option, _):
            let safe = HostDiagnostics.sanitizeUntrustedString(option, maxLength: 64)
            return "Missing or empty value for option '\(safe)'."
        case .unknownField(let field, let command, _):
            let safe = HostDiagnostics.sanitizeUntrustedString(field, maxLength: 64)
            return "Unknown field '\(safe)' for '\(command)'."
        case .conflictingOptions(let first, let second, _):
            return "Conflicting options '\(first)' and '\(second)' cannot be combined."
        }
    }
}

// MARK: - Structured Error, Warning, Version & Schema Models

public struct CLIErrorDetail: Codable, Equatable, Sendable {
    public let code: String
    public let category: String
    public let retryable: Bool
    public let message: String
    public let param: String?
    public let hint: String?
    public let nextCommand: String?

    public init(
        code: String,
        category: String,
        retryable: Bool = false,
        message: String,
        param: String? = nil,
        hint: String? = nil,
        nextCommand: String? = nil
    ) {
        self.code = code
        self.category = category
        self.retryable = retryable
        self.message = message
        self.param = param
        self.hint = hint
        self.nextCommand = nextCommand
    }
}

public struct CLIErrorEnvelope: Codable, Equatable, Sendable {
    public let ok: Bool
    public let schemaVersion: Int
    public let command: String
    public let error: CLIErrorDetail

    public init(
        ok: Bool = false,
        schemaVersion: Int = HostDiagnostics.schemaVersion,
        command: String,
        error: CLIErrorDetail
    ) {
        self.ok = ok
        self.schemaVersion = schemaVersion
        self.command = command
        self.error = error
    }
}

public struct CLIWarning: Codable, Equatable, Sendable {
    public let id: String
    public let severity: CLICheckStatus
    public let detail: String
    public let hint: String?

    public init(
        id: String,
        severity: CLICheckStatus,
        detail: String,
        hint: String? = nil
    ) {
        self.id = id
        self.severity = severity
        self.detail = detail
        self.hint = hint
    }
}

public struct CLIVersionReport: Codable, Equatable, Sendable {
    public let ok: Bool
    public let schemaVersion: Int
    public let command: String
    public let cliVersion: String

    public init(
        ok: Bool = true,
        schemaVersion: Int = HostDiagnostics.schemaVersion,
        command: String = "version",
        cliVersion: String = HostDiagnostics.cliVersion
    ) {
        self.ok = ok
        self.schemaVersion = schemaVersion
        self.command = command
        self.cliVersion = cliVersion
    }
}

public struct CLIOptionSchema: Codable, Equatable, Sendable {
    public let flag: String
    public let takesValue: Bool
    public let description: String

    public init(flag: String, takesValue: Bool = false, description: String) {
        self.flag = flag
        self.takesValue = takesValue
        self.description = description
    }
}

public struct CLICommandSchema: Codable, Equatable, Sendable {
    public let name: String
    public let summary: String
    public let riskTier: String
    public let idempotent: Bool
    public let options: [CLIOptionSchema]
    public let outputFields: [String]
    public let exitCodes: [String: String]
    public let examples: [String]

    public init(
        name: String,
        summary: String,
        riskTier: String = "read",
        idempotent: Bool = true,
        options: [CLIOptionSchema],
        outputFields: [String],
        exitCodes: [String: String],
        examples: [String]
    ) {
        self.name = name
        self.summary = summary
        self.riskTier = riskTier
        self.idempotent = idempotent
        self.options = options
        self.outputFields = outputFields
        self.exitCodes = exitCodes
        self.examples = examples
    }
}

public struct CLISchemaReport: Codable, Equatable, Sendable {
    public let ok: Bool
    public let schemaVersion: Int
    public let command: String
    public let cliVersion: String
    public let commands: [CLICommandSchema]

    public init(
        ok: Bool = true,
        schemaVersion: Int = HostDiagnostics.schemaVersion,
        command: String = "schema",
        cliVersion: String = HostDiagnostics.cliVersion,
        commands: [CLICommandSchema]
    ) {
        self.ok = ok
        self.schemaVersion = schemaVersion
        self.command = command
        self.cliVersion = cliVersion
        self.commands = commands
    }
}

// MARK: - Security Posture & Doctor / Status Report Models

public struct HostSecurityPosture: Codable, Equatable, Sendable {
    public let sipEnabled: Bool?
    public let gatekeeperEnabled: Bool?
    public let firewallEnabled: Bool?

    public static let unknown = HostSecurityPosture(
        sipEnabled: nil,
        gatekeeperEnabled: nil,
        firewallEnabled: nil
    )

    public init(
        sipEnabled: Bool?,
        gatekeeperEnabled: Bool?,
        firewallEnabled: Bool?
    ) {
        self.sipEnabled = sipEnabled
        self.gatekeeperEnabled = gatekeeperEnabled
        self.firewallEnabled = firewallEnabled
    }
}

public struct CLIWatchdogStatus: Codable, Equatable, Sendable {
    public let installed: Bool
    public let loaded: Bool
    public let needsUpdate: Bool
    public let legacyDaemonDetected: Bool
    public let webhookConfigured: Bool
    public let heartbeatConfigured: Bool
    public let apfsLocalSnapshotCount: Int
    public let daemons: [DaemonMetric]

    public init(
        installed: Bool,
        loaded: Bool,
        needsUpdate: Bool,
        legacyDaemonDetected: Bool,
        webhookConfigured: Bool,
        heartbeatConfigured: Bool,
        apfsLocalSnapshotCount: Int,
        daemons: [DaemonMetric]
    ) {
        self.installed = installed
        self.loaded = loaded
        self.needsUpdate = needsUpdate
        self.legacyDaemonDetected = legacyDaemonDetected
        self.webhookConfigured = webhookConfigured
        self.heartbeatConfigured = heartbeatConfigured
        self.apfsLocalSnapshotCount = max(0, apfsLocalSnapshotCount)
        self.daemons = daemons
    }
}

public struct CLIStatusReport: Codable, Equatable, Sendable {
    public let ok: Bool
    public let schemaVersion: Int
    public let command: String
    public let cliVersion: String
    public let timestamp: String
    public let hostname: String
    public let overallHealth: GuardHealth
    public let exitCode: Int
    public let metrics: SystemMetrics
    public let watchdog: CLIWatchdogStatus
    public let hostPower: HostPowerStatus
    public let runawayProcesses: [RunawayProcess]
    public let memoryPressure: MemoryPressureLevel
    public let topMemoryConsumers: [MemoryAttributionEntry]
    public let warnings: [CLIWarning]

    public init(
        ok: Bool = true,
        schemaVersion: Int = HostDiagnostics.schemaVersion,
        command: String = "status",
        cliVersion: String = HostDiagnostics.cliVersion,
        timestamp: String,
        hostname: String,
        overallHealth: GuardHealth,
        exitCode: Int,
        metrics: SystemMetrics,
        watchdog: CLIWatchdogStatus,
        hostPower: HostPowerStatus,
        runawayProcesses: [RunawayProcess],
        memoryPressure: MemoryPressureLevel = .normal,
        topMemoryConsumers: [MemoryAttributionEntry] = [],
        warnings: [CLIWarning] = []
    ) {
        self.ok = ok
        self.schemaVersion = schemaVersion
        self.command = command
        self.cliVersion = cliVersion
        self.timestamp = timestamp
        self.hostname = hostname
        self.overallHealth = overallHealth
        self.exitCode = exitCode
        self.metrics = metrics
        self.watchdog = watchdog
        self.hostPower = hostPower
        self.runawayProcesses = runawayProcesses
        self.memoryPressure = memoryPressure
        self.topMemoryConsumers = topMemoryConsumers
        self.warnings = warnings
    }
}

public enum CLICheckStatus: String, Codable, Equatable, Sendable {
    case pass
    case warn
    case fail
    case info
}

public struct CLIReadinessCheck: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let status: CLICheckStatus
    public let detail: String
    public let informational: Bool
    public let hint: String?

    public init(
        id: String,
        title: String,
        status: CLICheckStatus,
        detail: String,
        informational: Bool = false,
        hint: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
        self.informational = informational
        self.hint = hint
    }
}

public struct CLIReadinessSummary: Codable, Equatable, Sendable {
    public let passed: Int
    public let total: Int

    public init(passed: Int, total: Int) {
        self.passed = max(0, passed)
        self.total = max(0, total)
    }
}

public struct CLIDaemonArtifact: Codable, Equatable, Sendable {
    public let id: String
    public let path: String
    public let exists: Bool
    public let isSymlink: Bool
    public let isSecret: Bool
    public let permissionsOctal: String?

    public init(
        id: String,
        path: String,
        exists: Bool,
        isSymlink: Bool,
        isSecret: Bool,
        permissionsOctal: String?
    ) {
        self.id = id
        self.path = path
        self.exists = exists
        self.isSymlink = isSymlink
        self.isSecret = isSecret
        self.permissionsOctal = permissionsOctal
    }
}

public struct CLIDoctorReport: Codable, Equatable, Sendable {
    public let ok: Bool
    public let schemaVersion: Int
    public let command: String
    public let cliVersion: String
    public let timestamp: String
    public let hostname: String
    public let overallHealth: GuardHealth
    public let exitCode: Int
    public let readinessSummary: CLIReadinessSummary
    public let readinessChecks: [CLIReadinessCheck]
    public let securityPosture: HostSecurityPosture
    public let daemonArtifacts: [CLIDaemonArtifact]
    public let artifactAudit: HostArtifactAudit
    public let remoteAccess: RemoteAccessStatus
    public let memoryPressure: MemoryPressureLevel
    public let watchdog: CLIWatchdogStatus
    public let hostPower: HostPowerStatus
    public let warnings: [CLIWarning]

    public init(
        ok: Bool = true,
        schemaVersion: Int = HostDiagnostics.schemaVersion,
        command: String = "doctor",
        cliVersion: String = HostDiagnostics.cliVersion,
        timestamp: String,
        hostname: String,
        overallHealth: GuardHealth,
        exitCode: Int,
        readinessSummary: CLIReadinessSummary,
        readinessChecks: [CLIReadinessCheck],
        securityPosture: HostSecurityPosture,
        daemonArtifacts: [CLIDaemonArtifact],
        artifactAudit: HostArtifactAudit = .notInstalled,
        remoteAccess: RemoteAccessStatus = .unknown,
        memoryPressure: MemoryPressureLevel = .normal,
        watchdog: CLIWatchdogStatus,
        hostPower: HostPowerStatus,
        warnings: [CLIWarning] = []
    ) {
        self.ok = ok
        self.schemaVersion = schemaVersion
        self.command = command
        self.cliVersion = cliVersion
        self.timestamp = timestamp
        self.hostname = hostname
        self.overallHealth = overallHealth
        self.exitCode = exitCode
        self.readinessSummary = readinessSummary
        self.readinessChecks = readinessChecks
        self.securityPosture = securityPosture
        self.daemonArtifacts = daemonArtifacts
        self.artifactAudit = artifactAudit
        self.remoteAccess = remoteAccess
        self.memoryPressure = memoryPressure
        self.watchdog = watchdog
        self.hostPower = hostPower
        self.warnings = warnings
    }
}

// MARK: - HostDiagnostics Core

public enum HostDiagnostics {
    public static let schemaVersion = 1
    public static let cliVersion = "1.2.0"
    public static let cliVersionText = "MacGuard CLI \(cliVersion)"
    public static let installedHeartbeatPath = GuardService.installedHeartbeatPath
    public static let outputEnvVarName = "MACGUARD_OUTPUT"

    public static let knownSubcommands = ["status", "doctor", "version", "schema", "help"]
    public static let schemaTargets = ["status", "doctor", "version", "schema"]

    public static let statusOutputFields = [
        "ok",
        "schemaVersion",
        "command",
        "cliVersion",
        "timestamp",
        "hostname",
        "overallHealth",
        "exitCode",
        "metrics",
        "watchdog",
        "hostPower",
        "runawayProcesses",
        "memoryPressure",
        "topMemoryConsumers",
        "warnings"
    ]

    public static let doctorOutputFields = [
        "ok",
        "schemaVersion",
        "command",
        "cliVersion",
        "timestamp",
        "hostname",
        "overallHealth",
        "exitCode",
        "readinessSummary",
        "readinessChecks",
        "securityPosture",
        "daemonArtifacts",
        "artifactAudit",
        "remoteAccess",
        "memoryPressure",
        "watchdog",
        "hostPower",
        "warnings"
    ]

    public static let versionOutputFields = [
        "ok",
        "schemaVersion",
        "command",
        "cliVersion"
    ]

    public static let schemaOutputFields = [
        "ok",
        "schemaVersion",
        "command",
        "cliVersion",
        "commands"
    ]

    private struct CommandOutput {
        let launched: Bool
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private final class DataBox: @unchecked Sendable {
        var data = Data()
    }

    // MARK: - Exit Code Mapping

    public static func exitCode(for health: GuardHealth) -> Int32 {
        switch health {
        case .healthy:
            return CLIExitCode.healthy.rawValue
        case .warning:
            return CLIExitCode.warning.rawValue
        case .critical:
            return CLIExitCode.critical.rawValue
        }
    }

    public static func effectiveExitCode(for reportExitCode: Int, exitZero: Bool) -> Int32 {
        if exitZero && (reportExitCode == Int(CLIExitCode.healthy.rawValue)
            || reportExitCode == Int(CLIExitCode.warning.rawValue)
            || reportExitCode == Int(CLIExitCode.critical.rawValue))
        {
            return CLIExitCode.healthy.rawValue
        }
        return Int32(reportExitCode)
    }

    // MARK: - Pure Damerau-Levenshtein & Suggestion Helper

    /// Optimal String Alignment (restricted Damerau-Levenshtein) edit distance supporting
    /// insertions, deletions, substitutions, and adjacent transpositions.
    public static func damerauLevenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        let m = a.count
        let n = b.count
        if m == 0 { return n }
        if n == 0 { return m }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0...m { dp[i][0] = i }
        for j in 0...n { dp[0][j] = j }

        for i in 1...m {
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(
                    dp[i - 1][j] + 1,
                    min(dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost)
                )
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    best = min(best, dp[i - 2][j - 2] + 1)
                }
                dp[i][j] = best
            }
        }
        return dp[m][n]
    }

    public static func closestMatch(
        for query: String,
        in candidates: [String],
        maxDistance: Int = 2
    ) -> String? {
        guard !query.isEmpty, maxDistance >= 0 else { return nil }
        let queryLower = query.lowercased()
        var bestCandidate: String?
        var bestLowerDist = Int.max
        var bestExactDist = Int.max

        for candidate in candidates {
            let lowerDist = Self.damerauLevenshteinDistance(queryLower, candidate.lowercased())
            guard lowerDist <= maxDistance else { continue }
            let exactDist = Self.damerauLevenshteinDistance(query, candidate)
            if lowerDist < bestLowerDist
                || (lowerDist == bestLowerDist && exactDist < bestExactDist)
                || (lowerDist == bestLowerDist && exactDist == bestExactDist && candidate < (bestCandidate ?? ""))
            {
                bestCandidate = candidate
                bestLowerDist = lowerDist
                bestExactDist = exactDist
            }
        }
        return bestCandidate
    }

    // MARK: - Untrusted OS String Sanitization (IPI Defense)

    /// Strips ANSI CSI/OSC escape sequences, ASCII C0/C1 control characters (normalizing
    /// `\r`, `\n`, `\t` to a single space), Unicode BiDi override/isolate controls
    /// (`U+202A...U+202E`, `U+2066...U+2069`), and Unicode Tag hidden characters
    /// (`U+E0000...U+E007F`), then trims whitespace and caps length to `maxLength`.
    public static func sanitizeUntrustedString(_ raw: String, maxLength: Int = 128) -> String {
        guard maxLength > 0, !raw.isEmpty else { return "" }
        let scalars = Array(raw.unicodeScalars)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(min(scalars.count, maxLength))

        var i = 0
        var lastWasNormalizedWhitespace = false

        while i < scalars.count {
            let value = scalars[i].value

            // ANSI Escape Sequences (CSI & OSC)
            if value == 0x1B {
                if i + 1 < scalars.count {
                    let next = scalars[i + 1].value
                    if next == 0x5B {
                        // ANSI CSI: ESC '[' [0x30-0x3F]* [0x20-0x2F]* [0x40-0x7E]
                        i += 2
                        while i < scalars.count && (0x30...0x3F).contains(scalars[i].value) {
                            i += 1
                        }
                        while i < scalars.count && (0x20...0x2F).contains(scalars[i].value) {
                            i += 1
                        }
                        if i < scalars.count && (0x40...0x7E).contains(scalars[i].value) {
                            i += 1
                        }
                        continue
                    } else if next == 0x5D {
                        // ANSI OSC: ESC ']' ... (BEL | ESC '\')
                        i += 2
                        while i < scalars.count {
                            if scalars[i].value == 0x07 {
                                i += 1
                                break
                            }
                            if scalars[i].value == 0x1B && i + 1 < scalars.count && scalars[i + 1].value == 0x5C {
                                i += 2
                                break
                            }
                            i += 1
                        }
                        continue
                    }
                }
                i += 1
                continue
            }

            // Normalize \t, \n, \r to a single ASCII space
            if value == 0x09 || value == 0x0A || value == 0x0D {
                if out.last != UnicodeScalar(0x20) {
                    out.append(UnicodeScalar(0x20))
                }
                lastWasNormalizedWhitespace = true
                i += 1
                continue
            }

            // Drop ASCII C0 (0x00...0x1F), DEL (0x7F), and C1 (0x80...0x9F) control chars
            if value <= 0x1F || value == 0x7F || (0x80...0x9F).contains(value) {
                i += 1
                continue
            }

            // Drop Unicode BiDi overrides / isolates (U+202A...U+202E, U+2066...U+2069)
            if (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value) {
                i += 1
                continue
            }

            // Drop Unicode Tag hidden characters (U+E0000...U+E007F)
            if (0xE0000...0xE007F).contains(value) {
                i += 1
                continue
            }

            if value == 0x20 && lastWasNormalizedWhitespace && out.last == UnicodeScalar(0x20) {
                i += 1
                continue
            }

            out.append(scalars[i])
            lastWasNormalizedWhitespace = false
            i += 1
        }

        let trimmed = String(out).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > maxLength {
            return String(trimmed.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    // MARK: - Telemetry Float Rounding & Normalization

    public static func roundDecimal(_ value: Double, places: Int) -> Double {
        guard value.isFinite else { return 0 }
        let clamped = max(0, min(places, 6))
        let factor = pow(10.0, Double(clamped))
        let rounded = (value * factor).rounded() / factor
        return rounded == 0 ? 0 : rounded
    }

    public static func normalizeDiskMetrics(_ disk: DiskSpaceMetrics) -> DiskSpaceMetrics {
        let safeName = Self.sanitizeUntrustedString(disk.name, maxLength: 128)
        let rawMount = Self.sanitizeUntrustedString(disk.mountPath, maxLength: 256)
        let safeMount = rawMount.isEmpty ? (disk.isSystemVolume ? "/" : "") : rawMount
        return DiskSpaceMetrics(
            name: safeName,
            mountPath: safeMount,
            freeGB: Self.roundDecimal(max(0, disk.freeGB), places: 2),
            totalGB: Self.roundDecimal(max(0, disk.totalGB), places: 2),
            importantFreeGB: disk.importantFreeGB.map { Self.roundDecimal(max(0, $0), places: 2) },
            isSystemVolume: disk.isSystemVolume
        )
    }

    public static func normalizeMetrics(_ metrics: SystemMetrics) -> SystemMetrics {
        let normalizedRoot = Self.normalizeDiskMetrics(metrics.rootDisk)
        let normalizedVolumes = metrics.volumes.map(Self.normalizeDiskMetrics)
        let normalizedBattery = BatteryMetrics(
            hasBattery: metrics.battery.hasBattery,
            chargePercent: metrics.battery.chargePercent,
            isPluggedIn: metrics.battery.isPluggedIn,
            isCharging: metrics.battery.isCharging,
            temperatureC: metrics.battery.temperatureC.map { Self.roundDecimal($0, places: 1) },
            fullChargeDurationSeconds: metrics.battery.fullChargeDurationSeconds
        )
        return SystemMetrics(
            cpuPercent: Self.roundDecimal(max(0, metrics.cpuPercent), places: 1),
            cpuUserPercent: Self.roundDecimal(max(0, metrics.cpuUserPercent), places: 1),
            cpuSystemPercent: Self.roundDecimal(max(0, metrics.cpuSystemPercent), places: 1),
            memoryUsedGB: Self.roundDecimal(max(0, metrics.memoryUsedGB), places: 2),
            memoryTotalGB: Self.roundDecimal(max(0, metrics.memoryTotalGB), places: 2),
            swapUsedMB: max(0, metrics.swapUsedMB),
            swapTotalMB: max(0, metrics.swapTotalMB),
            uploadBytesPerSec: Self.roundDecimal(max(0, metrics.uploadBytesPerSec), places: 1),
            downloadBytesPerSec: Self.roundDecimal(max(0, metrics.downloadBytesPerSec), places: 1),
            rootDisk: normalizedRoot,
            volumes: normalizedVolumes,
            battery: normalizedBattery,
            uptimeSeconds: Self.roundDecimal(max(0, metrics.uptimeSeconds), places: 1),
            thermalState: metrics.thermalState
        )
    }

    private static func normalizeRunawayProcesses(_ processes: [RunawayProcess]) -> [RunawayProcess] {
        processes.map { proc in
            let safeName = Self.sanitizeUntrustedString(proc.name, maxLength: 128)
            return RunawayProcess(
                pid: proc.pid,
                name: safeName.isEmpty ? "unknown" : safeName,
                cpuPercent: Self.roundDecimal(max(0, proc.cpuPercent), places: 1),
                memoryMB: max(0, proc.memoryMB),
                state: Self.sanitizeUntrustedString(proc.state, maxLength: 32),
                isCurrentUser: proc.isCurrentUser,
                reason: proc.reason
            )
        }
    }

    private static func normalizeMemoryConsumers(_ consumers: [MemoryAttributionEntry]) -> [MemoryAttributionEntry] {
        consumers.map { entry in
            let safeName = Self.sanitizeUntrustedString(entry.name, maxLength: 128)
            return MemoryAttributionEntry(
                pid: entry.pid,
                name: safeName.isEmpty ? "unknown" : safeName,
                memoryMB: max(0, entry.memoryMB),
                isCurrentUser: entry.isCurrentUser
            )
        }
    }

    // MARK: - Command Schema Registry (Single Source of Truth)

    public static func validOutputFields(for command: String) -> [String] {
        switch command {
        case "status":
            return Self.statusOutputFields
        case "doctor":
            return Self.doctorOutputFields
        case "version":
            return Self.versionOutputFields
        case "schema":
            return Self.schemaOutputFields
        default:
            return []
        }
    }

    public static func validOptions(for command: String?) -> [String] {
        switch command {
        case "status", "doctor":
            return ["--json", "--pretty", "--human", "--fields", "--exit-zero", "--help", "-h"]
        case "version":
            return ["--json", "--pretty", "--human", "--fields", "--help", "-h"]
        case "schema":
            return ["--json", "--pretty", "--help", "-h"]
        case "help":
            return ["--help", "-h"]
        default:
            return ["--json", "--pretty", "--human", "--fields", "--exit-zero", "--version", "-v", "--help", "-h"]
        }
    }

    public static func buildVersionReport() -> CLIVersionReport {
        CLIVersionReport(
            ok: true,
            schemaVersion: Self.schemaVersion,
            command: "version",
            cliVersion: Self.cliVersion
        )
    }

    public static func buildSchemaReport(target: String? = nil) -> CLISchemaReport {
        let commonExitCodes: [String: String] = [
            "0": "Healthy (or any completed probe when --exit-zero is set)",
            "1": "Internal CLI error (stderr JSON error envelope)",
            "2": "CLI usage error or unknown --fields key (stderr JSON error envelope)",
            "10": "Warning: attention recommended (stdout still contains valid JSON)",
            "11": "Critical: immediate attention required (stdout still contains valid JSON)"
        ]

        let simpleExitCodes: [String: String] = [
            "0": "Success",
            "1": "Internal CLI error (stderr JSON error envelope)",
            "2": "CLI usage error or unknown --fields key (stderr JSON error envelope)"
        ]

        let statusSpec = CLICommandSchema(
            name: "status",
            summary: "Read live telemetry, watchdog status, host power state, memory pressure, and warnings.",
            riskTier: "read",
            idempotent: true,
            options: [
                CLIOptionSchema(flag: "--json", description: "Emit single-line compact UTF-8 JSON to stdout."),
                CLIOptionSchema(flag: "--pretty", description: "Emit indented pretty JSON to stdout (implies JSON mode)."),
                CLIOptionSchema(flag: "--human", description: "Force human-readable output even when MACGUARD_OUTPUT=json."),
                CLIOptionSchema(flag: "--fields", takesValue: true, description: "Comma-separated top-level JSON keys to project (implies JSON mode; unknown keys exit 2)."),
                CLIOptionSchema(flag: "--exit-zero", description: "Return exit code 0 even when overallHealth is warning (10) or critical (11); JSON exitCode remains accurate."),
                CLIOptionSchema(flag: "--help", description: "Show usage summary.")
            ],
            outputFields: Self.statusOutputFields,
            exitCodes: commonExitCodes,
            examples: [
                "macguard status --json",
                "macguard status --json --fields overallHealth,exitCode,memoryPressure,warnings --exit-zero"
            ]
        )

        let doctorSpec = CLICommandSchema(
            name: "doctor",
            summary: "Run 24x7 host readiness audit, OS security posture checks, and metadata-only daemon artifact audit.",
            riskTier: "read",
            idempotent: true,
            options: [
                CLIOptionSchema(flag: "--json", description: "Emit single-line compact UTF-8 JSON to stdout."),
                CLIOptionSchema(flag: "--pretty", description: "Emit indented pretty JSON to stdout (implies JSON mode)."),
                CLIOptionSchema(flag: "--human", description: "Force human-readable output even when MACGUARD_OUTPUT=json."),
                CLIOptionSchema(flag: "--fields", takesValue: true, description: "Comma-separated top-level JSON keys to project (implies JSON mode; unknown keys exit 2)."),
                CLIOptionSchema(flag: "--exit-zero", description: "Return exit code 0 even when overallHealth is warning (10) or critical (11); JSON exitCode remains accurate."),
                CLIOptionSchema(flag: "--help", description: "Show usage summary.")
            ],
            outputFields: Self.doctorOutputFields,
            exitCodes: commonExitCodes,
            examples: [
                "macguard doctor --json",
                "macguard doctor --json --fields overallHealth,readinessSummary,warnings,artifactAudit --exit-zero"
            ]
        )

        let versionSpec = CLICommandSchema(
            name: "version",
            summary: "Print MacGuard CLI semver and schema version.",
            riskTier: "read",
            idempotent: true,
            options: [
                CLIOptionSchema(flag: "--json", description: "Emit single-line compact UTF-8 JSON to stdout."),
                CLIOptionSchema(flag: "--pretty", description: "Emit indented pretty JSON to stdout (implies JSON mode)."),
                CLIOptionSchema(flag: "--human", description: "Force human-readable output even when MACGUARD_OUTPUT=json."),
                CLIOptionSchema(flag: "--fields", takesValue: true, description: "Comma-separated top-level JSON keys to project (implies JSON mode; unknown keys exit 2)."),
                CLIOptionSchema(flag: "--help", description: "Show usage summary.")
            ],
            outputFields: Self.versionOutputFields,
            exitCodes: simpleExitCodes,
            examples: [
                "macguard version --json",
                "macguard --version --json"
            ]
        )

        let schemaSpec = CLICommandSchema(
            name: "schema",
            summary: "Offline self-describing JSON contract for MacGuard CLI subcommands.",
            riskTier: "read",
            idempotent: true,
            options: [
                CLIOptionSchema(flag: "--json", description: "No-op alias (schema always outputs JSON)."),
                CLIOptionSchema(flag: "--pretty", description: "Emit indented pretty JSON to stdout."),
                CLIOptionSchema(flag: "--help", description: "Show usage summary.")
            ],
            outputFields: Self.schemaOutputFields,
            exitCodes: simpleExitCodes,
            examples: [
                "macguard schema",
                "macguard schema doctor --pretty"
            ]
        )

        let allSpecs = [statusSpec, doctorSpec, versionSpec, schemaSpec]
        let filtered: [CLICommandSchema]
        if let target {
            filtered = allSpecs.filter { $0.name == target }
        } else {
            filtered = allSpecs
        }

        return CLISchemaReport(
            ok: true,
            schemaVersion: Self.schemaVersion,
            command: "schema",
            cliVersion: Self.cliVersion,
            commands: filtered
        )
    }

    // MARK: - CLI Argument Parsing, JSON Mode Detection & Error Envelopes

    public static func isJSONModeRequested(
        arguments: [String],
        environment: [String: String] = [:]
    ) -> Bool {
        var explicitJSON = false
        var explicitHuman = false
        var firstPositional: String?

        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            switch arg {
            case "--json", "--pretty":
                explicitJSON = true
            case "--human":
                explicitHuman = true
            case "--fields":
                explicitJSON = true
                if i + 1 < arguments.count && !arguments[i + 1].hasPrefix("-") {
                    i += 1
                }
            default:
                if arg.hasPrefix("--fields=") {
                    explicitJSON = true
                } else if !arg.hasPrefix("-") && firstPositional == nil {
                    firstPositional = arg
                }
            }
            i += 1
        }

        if firstPositional == "schema" || explicitJSON {
            return true
        }
        if explicitHuman {
            return false
        }
        let envMode = environment[Self.outputEnvVarName]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return envMode == "json"
    }

    public static func parseCLIArguments(
        _ arguments: [String],
        environment: [String: String] = [:]
    ) -> Result<CLICommand, CLIParseError> {
        guard !arguments.isEmpty else {
            return .failure(.missingCommand)
        }

        var subcommand: String?
        var positionalArgs: [String] = []
        var explicitJSON = false
        var explicitPretty = false
        var explicitHuman = false
        var explicitExitZero = false
        var hasFieldsFlag = false
        var rawFields: [String] = []
        var firstUnknownOption: String?
        var firstMissingValueOption: String?

        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            switch arg {
            case "-h", "--help":
                return .success(.help)
            case "-v", "--version":
                if subcommand == nil {
                    subcommand = "version"
                } else if firstUnknownOption == nil {
                    firstUnknownOption = arg
                }
            case "--json":
                explicitJSON = true
            case "--pretty":
                explicitPretty = true
            case "--human":
                explicitHuman = true
            case "--exit-zero":
                explicitExitZero = true
            case "--fields":
                hasFieldsFlag = true
                if i + 1 < arguments.count && !arguments[i + 1].hasPrefix("-") {
                    let parsed = Self.splitFieldList(arguments[i + 1])
                    if let parsed {
                        rawFields.append(contentsOf: parsed)
                    } else if firstMissingValueOption == nil {
                        firstMissingValueOption = "--fields"
                    }
                    i += 1
                } else if firstMissingValueOption == nil {
                    firstMissingValueOption = "--fields"
                }
            default:
                if arg.hasPrefix("--fields=") {
                    hasFieldsFlag = true
                    let value = String(arg.dropFirst("--fields=".count))
                    if let parsed = Self.splitFieldList(value) {
                        rawFields.append(contentsOf: parsed)
                    } else if firstMissingValueOption == nil {
                        firstMissingValueOption = "--fields"
                    }
                } else if arg.hasPrefix("-") {
                    if firstUnknownOption == nil {
                        firstUnknownOption = arg
                    }
                } else if subcommand == nil {
                    subcommand = arg
                } else {
                    positionalArgs.append(arg)
                }
            }
            i += 1
        }

        guard let cmd = subcommand else {
            if let unknown = firstUnknownOption {
                return .failure(.unknownOption(unknown, command: nil))
            }
            if let missing = firstMissingValueOption {
                return .failure(.missingOptionValue(missing, command: nil))
            }
            return .failure(.missingCommand)
        }

        guard Self.knownSubcommands.contains(cmd) else {
            return .failure(.unknownCommand(cmd))
        }

        if let unknown = firstUnknownOption {
            return .failure(.unknownOption(unknown, command: cmd))
        }

        if let missing = firstMissingValueOption {
            return .failure(.missingOptionValue(missing, command: cmd))
        }

        let envJSON = environment[Self.outputEnvVarName]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "json"

        switch cmd {
        case "help":
            if explicitJSON { return .failure(.unknownOption("--json", command: "help")) }
            if explicitPretty { return .failure(.unknownOption("--pretty", command: "help")) }
            if explicitHuman { return .failure(.unknownOption("--human", command: "help")) }
            if hasFieldsFlag { return .failure(.unknownOption("--fields", command: "help")) }
            if explicitExitZero { return .failure(.unknownOption("--exit-zero", command: "help")) }
            if let extra = positionalArgs.first {
                return .failure(.unexpectedArgument(extra, command: "help"))
            }
            return .success(.help)

        case "schema":
            if explicitHuman { return .failure(.unknownOption("--human", command: "schema")) }
            if hasFieldsFlag { return .failure(.unknownOption("--fields", command: "schema")) }
            if explicitExitZero { return .failure(.unknownOption("--exit-zero", command: "schema")) }
            if positionalArgs.count > 1 {
                return .failure(.unexpectedArgument(positionalArgs[1], command: "schema"))
            }
            if let target = positionalArgs.first {
                guard Self.schemaTargets.contains(target) else {
                    return .failure(.unknownSchemaTarget(target))
                }
                return .success(.schema(target: target, pretty: explicitPretty))
            }
            return .success(.schema(target: nil, pretty: explicitPretty))

        case "version":
            if explicitExitZero {
                return .failure(.unknownOption("--exit-zero", command: "version"))
            }
            if let extra = positionalArgs.first {
                return .failure(.unexpectedArgument(extra, command: "version"))
            }
            if let conflict = Self.checkHumanConflict(
                explicitHuman: explicitHuman,
                explicitJSON: explicitJSON,
                explicitPretty: explicitPretty,
                hasFieldsFlag: hasFieldsFlag,
                command: "version"
            ) {
                return .failure(conflict)
            }
            let validatedFields: [String]?
            if hasFieldsFlag {
                switch Self.validateFields(rawFields, for: "version") {
                case .success(let fields):
                    validatedFields = fields
                case .failure(let error):
                    return .failure(error)
                }
            } else {
                validatedFields = nil
            }
            let useJSON = explicitJSON || explicitPretty || hasFieldsFlag || (envJSON && !explicitHuman)
            return .success(.version(CLIOutputOptions(
                json: useJSON,
                pretty: explicitPretty,
                fields: validatedFields,
                exitZero: false
            )))

        case "status", "doctor":
            if let extra = positionalArgs.first {
                return .failure(.unexpectedArgument(extra, command: cmd))
            }
            if let conflict = Self.checkHumanConflict(
                explicitHuman: explicitHuman,
                explicitJSON: explicitJSON,
                explicitPretty: explicitPretty,
                hasFieldsFlag: hasFieldsFlag,
                command: cmd
            ) {
                return .failure(conflict)
            }
            let validatedFields: [String]?
            if hasFieldsFlag {
                switch Self.validateFields(rawFields, for: cmd) {
                case .success(let fields):
                    validatedFields = fields
                case .failure(let error):
                    return .failure(error)
                }
            } else {
                validatedFields = nil
            }
            let useJSON = explicitJSON || explicitPretty || hasFieldsFlag || (envJSON && !explicitHuman)
            let options = CLIOutputOptions(
                json: useJSON,
                pretty: explicitPretty,
                fields: validatedFields,
                exitZero: explicitExitZero
            )
            return cmd == "status" ? .success(.status(options)) : .success(.doctor(options))

        default:
            return .failure(.unknownCommand(cmd))
        }
    }

    public static func errorEnvelope(for error: CLIParseError) -> CLIErrorEnvelope {
        switch error {
        case .missingCommand:
            return CLIErrorEnvelope(
                command: "macguard",
                error: CLIErrorDetail(
                    code: error.errorCode,
                    category: "usage",
                    retryable: false,
                    message: error.localizedDescription,
                    param: nil,
                    hint: "Valid subcommands: \(Self.knownSubcommands.joined(separator: ", ")).",
                    nextCommand: "macguard schema"
                )
            )

        case .unknownCommand(let rawCmd):
            let safeCmd = Self.sanitizeUntrustedString(rawCmd, maxLength: 64)
            let suggestion = Self.closestMatch(for: safeCmd, in: Self.knownSubcommands)
            let hint: String
            let nextCmd: String
            if let suggestion {
                hint = "Did you mean '\(suggestion)'? Valid subcommands: \(Self.knownSubcommands.joined(separator: ", "))."
                nextCmd = Self.schemaTargets.contains(suggestion) ? "macguard schema \(suggestion)" : "macguard schema"
            } else {
                hint = "Valid subcommands: \(Self.knownSubcommands.joined(separator: ", "))."
                nextCmd = "macguard schema"
            }
            return CLIErrorEnvelope(
                command: "macguard",
                error: CLIErrorDetail(
                    code: error.errorCode,
                    category: "usage",
                    retryable: false,
                    message: error.localizedDescription,
                    param: safeCmd,
                    hint: hint,
                    nextCommand: nextCmd
                )
            )

        case .unknownOption(let rawOpt, let command):
            let safeOpt = Self.sanitizeUntrustedString(rawOpt, maxLength: 64)
            let candidates = Self.validOptions(for: command)
            let suggestion = Self.closestMatch(for: safeOpt, in: candidates)
            let optionsList = candidates.joined(separator: ", ")
            let hint: String
            if let suggestion {
                hint = "Did you mean '\(suggestion)'? Valid options: \(optionsList)."
            } else {
                hint = "Valid options: \(optionsList)."
            }
            let nextCmd: String
            if let command, Self.schemaTargets.contains(command) {
                nextCmd = "macguard schema \(command)"
            } else {
                nextCmd = "macguard schema"
            }
            return CLIErrorEnvelope(
                command: command ?? "macguard",
                error: CLIErrorDetail(
                    code: error.errorCode,
                    category: "usage",
                    retryable: false,
                    message: error.localizedDescription,
                    param: safeOpt,
                    hint: hint,
                    nextCommand: nextCmd
                )
            )

        case .unexpectedArgument(let rawArg, let command):
            let safeArg = Self.sanitizeUntrustedString(rawArg, maxLength: 64)
            let nextCmd: String
            if let command, Self.schemaTargets.contains(command) {
                nextCmd = "macguard schema \(command)"
            } else {
                nextCmd = "macguard schema"
            }
            return CLIErrorEnvelope(
                command: command ?? "macguard",
                error: CLIErrorDetail(
                    code: error.errorCode,
                    category: "usage",
                    retryable: false,
                    message: error.localizedDescription,
                    param: safeArg,
                    hint: "Remove the extra positional argument and inspect valid usage via schema.",
                    nextCommand: nextCmd
                )
            )

        case .unknownSchemaTarget(let rawTarget):
            let safeTarget = Self.sanitizeUntrustedString(rawTarget, maxLength: 64)
            let suggestion = Self.closestMatch(for: safeTarget, in: Self.schemaTargets)
            let hint: String
            let nextCmd: String
            if let suggestion {
                hint = "Did you mean '\(suggestion)'? Valid schema targets: \(Self.schemaTargets.joined(separator: ", "))."
                nextCmd = "macguard schema \(suggestion)"
            } else {
                hint = "Valid schema targets: \(Self.schemaTargets.joined(separator: ", "))."
                nextCmd = "macguard schema"
            }
            return CLIErrorEnvelope(
                command: "schema",
                error: CLIErrorDetail(
                    code: error.errorCode,
                    category: "usage",
                    retryable: false,
                    message: error.localizedDescription,
                    param: safeTarget,
                    hint: hint,
                    nextCommand: nextCmd
                )
            )

        case .missingOptionValue(let rawOpt, let command):
            let safeOpt = Self.sanitizeUntrustedString(rawOpt, maxLength: 64)
            let nextCmd: String
            if let command, Self.schemaTargets.contains(command) {
                nextCmd = "macguard schema \(command)"
            } else {
                nextCmd = "macguard schema"
            }
            return CLIErrorEnvelope(
                command: command ?? "macguard",
                error: CLIErrorDetail(
                    code: error.errorCode,
                    category: "usage",
                    retryable: false,
                    message: error.localizedDescription,
                    param: safeOpt,
                    hint: "Provide a non-empty comma-separated key list, e.g. --fields overallHealth,exitCode.",
                    nextCommand: nextCmd
                )
            )

        case .unknownField(let rawField, let command, let validFields):
            let safeField = Self.sanitizeUntrustedString(rawField, maxLength: 64)
            let suggestion = Self.closestMatch(for: safeField, in: validFields)
            let fieldsList = validFields.joined(separator: ", ")
            let hint: String
            if let suggestion {
                hint = "Did you mean '\(suggestion)'? Valid fields: \(fieldsList)."
            } else {
                hint = "Valid fields: \(fieldsList)."
            }
            let nextCmd = Self.schemaTargets.contains(command) ? "macguard schema \(command)" : "macguard schema"
            return CLIErrorEnvelope(
                command: command,
                error: CLIErrorDetail(
                    code: error.errorCode,
                    category: "usage",
                    retryable: false,
                    message: error.localizedDescription,
                    param: "--fields",
                    hint: hint,
                    nextCommand: nextCmd
                )
            )

        case .conflictingOptions(let first, let second, let command):
            let nextCmd: String
            if let command, Self.schemaTargets.contains(command) {
                nextCmd = "macguard schema \(command)"
            } else {
                nextCmd = "macguard schema"
            }
            return CLIErrorEnvelope(
                command: command ?? "macguard",
                error: CLIErrorDetail(
                    code: error.errorCode,
                    category: "usage",
                    retryable: false,
                    message: error.localizedDescription,
                    param: second,
                    hint: "Choose either '\(first)' or '\(second)', not both.",
                    nextCommand: nextCmd
                )
            )
        }
    }

    public static func internalErrorEnvelope(command: String, message: String) -> CLIErrorEnvelope {
        let safeMessage = Self.sanitizeUntrustedString(message, maxLength: 256)
        return CLIErrorEnvelope(
            command: command,
            error: CLIErrorDetail(
                code: "ERR_INTERNAL",
                category: "internal",
                retryable: false,
                message: safeMessage.isEmpty ? "Internal CLI error." : safeMessage,
                param: nil,
                hint: "Retry the command; if the issue persists, run 'macguard doctor --json'.",
                nextCommand: "macguard doctor --json"
            )
        )
    }

    public static func usageText() -> String {
        return """
        MacGuard CLI \(Self.cliVersion) — Read-only host health & 24x7 readiness diagnostics

        USAGE:
          macguard status [OPTIONS]      Live telemetry, watchdog, host power, memory pressure [read]
          macguard doctor [OPTIONS]      24x7 readiness audit, OS posture, daemon artifact audit [read]
          macguard version [OPTIONS]     Print CLI semver and schema version [read]
          macguard schema [COMMAND]      Offline JSON schema for status|doctor|version|schema [read]
          macguard --help | -h           Show this help message

        OPTIONS:
          --json                         Single-line compact JSON on stdout (or set MACGUARD_OUTPUT=json)
          --pretty                       Indented JSON on stdout (implies JSON mode)
          --human                        Force human-readable output when MACGUARD_OUTPUT=json is set
          --fields <k1,k2,...>           Project top-level JSON keys (unknown keys exit 2)
          --exit-zero                    Return exit 0 on warning (10) / critical (11) (status/doctor)

        EXIT CODES:
          0   Healthy (or any completed probe with --exit-zero)
          1   Internal CLI error
          2   CLI usage error or unknown --fields key
          10  Warning (stdout still emits complete valid JSON)
          11  Critical (stdout still emits complete valid JSON)
        """
    }

    // MARK: - Timestamp & Hostname

    public static func iso8601Timestamp(from date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    public static func readHostname() -> String {
        if let computerName = SCDynamicStoreCopyComputerName(nil, nil) as String? {
            let sanitized = Self.sanitizeUntrustedString(computerName, maxLength: 128)
            if !sanitized.isEmpty {
                return sanitized
            }
        }
        let processHost = Self.sanitizeUntrustedString(ProcessInfo.processInfo.hostName, maxLength: 128)
        return processHost.isEmpty ? "unknown-mac" : processHost
    }

    // MARK: - Static OS Security Posture Parsers & Reader

    public static func parseSIPStatus(_ output: String) -> Bool? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            if lower.contains("system integrity protection status:"),
               let colonIndex = lower.firstIndex(of: ":")
            {
                let value = lower[lower.index(after: colonIndex)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("enabled") {
                    return true
                }
                if value.hasPrefix("disabled") {
                    return false
                }
                return nil
            }
        }

        let normalized = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "enabled" || normalized == "enabled." {
            return true
        }
        if normalized == "disabled" || normalized == "disabled." {
            return false
        }
        return nil
    }

    public static func parseGatekeeperStatus(_ output: String) -> Bool? {
        let lower = output.lowercased()
        if lower.contains("assessments enabled") {
            return true
        }
        if lower.contains("assessments disabled") {
            return false
        }
        return nil
    }

    public static func parseFirewallStatus(_ output: String) -> Bool? {
        let lower = output.lowercased()
        if lower.contains("firewall is enabled")
            || lower.contains("state = 1")
            || lower.contains("state = 2")
        {
            return true
        }
        if lower.contains("firewall is disabled") || lower.contains("state = 0") {
            return false
        }
        return nil
    }

    public static func readSecurityPosture() -> HostSecurityPosture {
        let sipResult = Self.runReadOnlyCommand(
            executable: "/usr/bin/csrutil",
            arguments: ["status"],
            timeout: 4.0
        )
        let spctlResult = Self.runReadOnlyCommand(
            executable: "/usr/sbin/spctl",
            arguments: ["--status"],
            timeout: 4.0
        )
        let fwResult = Self.runReadOnlyCommand(
            executable: "/usr/libexec/ApplicationFirewall/socketfilterfw",
            arguments: ["--getglobalstate"],
            timeout: 4.0
        )

        let sipCombined = [sipResult.stdout, sipResult.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
        let spctlCombined = [spctlResult.stdout, spctlResult.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
        let fwCombined = [fwResult.stdout, fwResult.stderr].filter { !$0.isEmpty }.joined(separator: "\n")

        return HostSecurityPosture(
            sipEnabled: sipResult.launched ? Self.parseSIPStatus(sipCombined) : nil,
            gatekeeperEnabled: spctlResult.launched ? Self.parseGatekeeperStatus(spctlCombined) : nil,
            firewallEnabled: fwResult.launched ? Self.parseFirewallStatus(fwCombined) : nil
        )
    }

    // MARK: - Read-Only Daemon Artifact Inspection (Metadata Only via lstat)

    public static func inspectDaemonArtifacts(logPath: String? = nil) -> [CLIDaemonArtifact] {
        let resolvedLogPath = GuardConfig.sanitizedLogFilePath(logPath ?? GuardService.defaultLogPath)
        let specs: [(id: String, path: String, isSecret: Bool)] = [
            ("watchdog_plist", GuardService.installedPlistPath, false),
            ("watchdog_script", GuardService.installedScriptPath, false),
            ("watchdog_config", GuardService.installedConfigPath, false),
            ("watchdog_webhook", GuardService.installedWebhookPath, true),
            ("watchdog_heartbeat", Self.installedHeartbeatPath, true),
            ("watchdog_log", resolvedLogPath, false),
            ("clamshell_plist", GuardService.installedClamshellPlistPath, false),
            ("macguard_helper", GuardService.installedHelperPath, false)
        ]

        return specs.map { spec in
            Self.inspectPathMetadata(id: spec.id, path: spec.path, isSecret: spec.isSecret)
        }
    }

    public static func inspectPathMetadata(id: String, path: String, isSecret: Bool) -> CLIDaemonArtifact {
        var st = stat()
        let rc = path.withCString { cPath in
            lstat(cPath, &st)
        }
        guard rc == 0 else {
            return CLIDaemonArtifact(
                id: id,
                path: path,
                exists: false,
                isSymlink: false,
                isSecret: isSecret,
                permissionsOctal: nil
            )
        }

        let mode = st.st_mode
        let isSymlink = (mode & S_IFMT) == S_IFLNK
        let perms = mode & 0o7777
        let octal = String(format: "%04o", perms)

        return CLIDaemonArtifact(
            id: id,
            path: path,
            exists: true,
            isSymlink: isSymlink,
            isSecret: isSecret,
            permissionsOctal: octal
        )
    }

    // MARK: - Live Sampling & Report Builders

    /// Takes two samples separated by `intervalSeconds` (~150ms by default) so CPU and
    /// network throughput deltas are populated accurately in one-shot CLI invocations
    /// without invoking slow CacheDelete XPC.
    public static func sampleMetricsForCLI(
        collector: SystemMetricsCollector = SystemMetricsCollector(),
        intervalSeconds: TimeInterval = 0.15
    ) -> SystemMetrics {
        let baselineOptions = SystemMetricsCollector.SampleOptions.menuBarFast(
            showCPU: true,
            showMemory: false,
            showNetwork: true
        )
        let finalOptions = SystemMetricsCollector.SampleOptions(
            includeCPU: true,
            includeMemory: true,
            includeNetwork: true,
            includeDisk: true,
            includePurgeableDisk: false,
            includeBattery: true,
            includeBatteryTemperature: true,
            includeThermal: true
        )
        _ = collector.sample(options: baselineOptions)
        if intervalSeconds > 0 {
            Thread.sleep(forTimeInterval: intervalSeconds)
        }
        return collector.sample(options: finalOptions)
    }

    public static func collectStatusReport(
        service: GuardService = .shared,
        collector: SystemMetricsCollector = SystemMetricsCollector(),
        sampleIntervalSeconds: TimeInterval = 0.15
    ) -> CLIStatusReport {
        // Take ultra-light CPU/network baseline before snapshot collection (0 disk / 0 CacheDelete XPC).
        let baselineOptions = SystemMetricsCollector.SampleOptions.menuBarFast(
            showCPU: true,
            showMemory: false,
            showNetwork: true
        )
        let finalOptions = SystemMetricsCollector.SampleOptions(
            includeCPU: true,
            includeMemory: true,
            includeNetwork: true,
            includeDisk: true,
            includePurgeableDisk: false,
            includeBattery: true,
            includeBatteryTemperature: true,
            includeThermal: true
        )
        _ = collector.sample(options: baselineOptions)
        let baselineTime = Date()
        // Reuse ONE `MemoryPressureMonitor.readProcessSamples()` call for both runaway detection
        // and top memory consumers, and pass `includeSpotlightAndLogs: false` to skip slow
        // `mdutil`/`fdesetup`/`tmutil`/log reads on `status`.
        let processSamples = MemoryPressureMonitor.readProcessSamples()
        let snapshot = service.collectSnapshot(
            includeSpotlightAndLogs: false,
            processSamples: processSamples
        )
        let memoryPressure = MemoryPressureMonitor.readKernelMemoryPressureLevel()
        let topMemoryConsumers = MemoryPressureMonitor.topMemoryConsumers(
            samples: processSamples,
            limit: 3
        )
        let elapsed = Date().timeIntervalSince(baselineTime)
        if sampleIntervalSeconds > elapsed {
            Thread.sleep(forTimeInterval: sampleIntervalSeconds - elapsed)
        }
        let metrics = collector.sample(options: finalOptions)
        return Self.buildStatusReport(
            snapshot: snapshot,
            metrics: metrics,
            hostname: Self.readHostname(),
            heartbeatConfigured: snapshot.heartbeatConfiguredOnHost,
            memoryPressure: memoryPressure,
            topMemoryConsumers: topMemoryConsumers
        )
    }

    public static func collectDoctorReport(
        service: GuardService = .shared,
        collector: SystemMetricsCollector = SystemMetricsCollector(),
        sampleIntervalSeconds: TimeInterval = 0.15
    ) -> CLIDoctorReport {
        let baselineOptions = SystemMetricsCollector.SampleOptions.menuBarFast(
            showCPU: true,
            showMemory: false,
            showNetwork: true
        )
        let finalOptions = SystemMetricsCollector.SampleOptions(
            includeCPU: true,
            includeMemory: true,
            includeNetwork: true,
            includeDisk: true,
            includePurgeableDisk: false,
            includeBattery: true,
            includeBatteryTemperature: true,
            includeThermal: true
        )
        _ = collector.sample(options: baselineOptions)
        let baselineTime = Date()
        let processSamples = MemoryPressureMonitor.readProcessSamples()
        let snapshot = service.collectSnapshot(
            includeSpotlightAndLogs: true,
            forceFresh: true,
            processSamples: processSamples
        )
        let securityPosture = Self.readSecurityPosture()
        let artifacts = Self.inspectDaemonArtifacts(logPath: snapshot.config.logFile)
        let memoryPressure = MemoryPressureMonitor.readKernelMemoryPressureLevel()
        let elapsed = Date().timeIntervalSince(baselineTime)
        if sampleIntervalSeconds > elapsed {
            Thread.sleep(forTimeInterval: sampleIntervalSeconds - elapsed)
        }
        let metrics = collector.sample(options: finalOptions)
        let heartbeatConfigured = snapshot.heartbeatConfiguredOnHost
            || (artifacts.first(where: { $0.id == "watchdog_heartbeat" })?.exists ?? false)
        return Self.buildDoctorReport(
            snapshot: snapshot,
            metrics: metrics,
            securityPosture: securityPosture,
            daemonArtifacts: artifacts,
            hostname: Self.readHostname(),
            heartbeatConfigured: heartbeatConfigured,
            memoryPressure: memoryPressure
        )
    }

    public static func buildStatusReport(
        snapshot: GuardStatusSnapshot,
        metrics: SystemMetrics,
        hostname: String,
        heartbeatConfigured: Bool? = nil,
        memoryPressure: MemoryPressureLevel = .normal,
        topMemoryConsumers: [MemoryAttributionEntry] = []
    ) -> CLIStatusReport {
        let normalizedMetrics = Self.normalizeMetrics(metrics)
        let safeHostname = {
            let cleaned = Self.sanitizeUntrustedString(hostname, maxLength: 128)
            return cleaned.isEmpty ? "unknown-mac" : cleaned
        }()
        let safeRunaway = Self.normalizeRunawayProcesses(snapshot.runawayProcesses)
        let safeConsumers = Self.normalizeMemoryConsumers(topMemoryConsumers)

        let rootDiskFree: Double? = normalizedMetrics.rootDisk.totalGB > 0 ? normalizedMetrics.rootDisk.freeGB : nil
        let volumeFreeGBs = normalizedMetrics.volumes.filter { $0.totalGB > 0 }.map(\.freeGB)
        let overallHealth = snapshot.overallHealth(
            swapUsedMB: normalizedMetrics.swapUsedMB,
            rootDiskFreeGB: rootDiskFree,
            volumeFreeGBs: volumeFreeGBs
        )
        let code = Int(Self.exitCode(for: overallHealth))
        let resolvedHeartbeat = heartbeatConfigured ?? snapshot.heartbeatConfiguredOnHost

        let watchdog = CLIWatchdogStatus(
            installed: snapshot.daemonInstalled,
            loaded: snapshot.daemonLoaded,
            needsUpdate: snapshot.daemonNeedsUpdate,
            legacyDaemonDetected: snapshot.legacyDaemonDetected,
            webhookConfigured: snapshot.webhookConfiguredOnHost,
            heartbeatConfigured: resolvedHeartbeat,
            apfsLocalSnapshotCount: snapshot.apfsLocalSnapshotCount,
            daemons: snapshot.daemons
        )

        let warnings = Self.buildStatusWarnings(
            snapshot: snapshot,
            metrics: normalizedMetrics,
            runawayProcesses: safeRunaway,
            memoryPressure: memoryPressure
        )

        return CLIStatusReport(
            ok: true,
            schemaVersion: Self.schemaVersion,
            command: "status",
            cliVersion: Self.cliVersion,
            timestamp: Self.iso8601Timestamp(from: snapshot.timestamp),
            hostname: safeHostname,
            overallHealth: overallHealth,
            exitCode: code,
            metrics: normalizedMetrics,
            watchdog: watchdog,
            hostPower: snapshot.hostPower,
            runawayProcesses: safeRunaway,
            memoryPressure: memoryPressure,
            topMemoryConsumers: safeConsumers,
            warnings: warnings
        )
    }

    public static func buildDoctorReport(
        snapshot: GuardStatusSnapshot,
        metrics: SystemMetrics,
        securityPosture: HostSecurityPosture,
        daemonArtifacts: [CLIDaemonArtifact],
        hostname: String,
        heartbeatConfigured: Bool? = nil,
        memoryPressure: MemoryPressureLevel = .normal
    ) -> CLIDoctorReport {
        let normalizedMetrics = Self.normalizeMetrics(metrics)
        let safeHostname = {
            let cleaned = Self.sanitizeUntrustedString(hostname, maxLength: 128)
            return cleaned.isEmpty ? "unknown-mac" : cleaned
        }()
        let safeRunaway = Self.normalizeRunawayProcesses(snapshot.runawayProcesses)

        let resolvedHeartbeatConfigured = heartbeatConfigured
            ?? (snapshot.heartbeatConfiguredOnHost
                || (daemonArtifacts.first(where: { $0.id == "watchdog_heartbeat" })?.exists ?? false))
        let power = snapshot.hostPower
        var checks: [CLIReadinessCheck] = []

        // 1. AC Power 24x7 profile (sleep=0, disksleep=0, womp=1 + supported AC hardening flags)
        let acPowerOK = power.acSleepMinutes == 0
            && power.acDiskSleepMinutes == 0
            && power.acWakeOnNetwork == true
            && power.acHardening.isHardenedFor24x7
        var acParts = [
            "sleep=\(power.acSleepMinutes.map(String.init) ?? "unknown")m",
            "disksleep=\(power.acDiskSleepMinutes.map(String.init) ?? "unknown")m",
            "womp=\(Self.formatOptionalBool(power.acWakeOnNetwork))"
        ]
        if let standby = power.acHardening.standby {
            acParts.append("standby=\(standby ? "1" : "0")")
        }
        if let autoPowerOff = power.acHardening.autoPowerOff {
            acParts.append("autopoweroff=\(autoPowerOff ? "1" : "0")")
        }
        if let ttys = power.acHardening.ttysKeepAwake {
            acParts.append("ttyskeepawake=\(ttys ? "1" : "0")")
        }
        if let tcp = power.acHardening.tcpKeepAlive {
            acParts.append("tcpkeepalive=\(tcp ? "1" : "0")")
        }
        checks.append(CLIReadinessCheck(
            id: "ac_power",
            title: "AC Power 24x7 Policy",
            status: acPowerOK ? .pass : .warn,
            detail: acParts.joined(separator: ", "),
            informational: false,
            hint: acPowerOK ? nil : "Open MacGuard.app -> 24x7 Host -> Apply All 24x7 Settings (or apply pmset -c sleep 0 disksleep 0 womp 1)."
        ))

        // 2. Desktop Auto-Restart on Power Loss (only when hardware supports it)
        if let autoRestart = power.autoRestartOnPowerLoss {
            checks.append(CLIReadinessCheck(
                id: "auto_restart",
                title: "Auto-Restart on Power Loss",
                status: autoRestart ? .pass : .warn,
                detail: autoRestart ? "Enabled (autorestart=1)" : "Disabled (autorestart=0)",
                informational: false,
                hint: autoRestart ? nil : "Open MacGuard.app -> 24x7 Host -> Apply All 24x7 Settings (or run sudo pmset -a autorestart 1)."
            ))
        }

        // 3. Watchdog LaunchDaemon
        let watchdogStatus: CLICheckStatus
        let watchdogDetail: String
        let watchdogHint: String?
        if snapshot.daemonInstalled && snapshot.daemonLoaded {
            if snapshot.daemonNeedsUpdate {
                watchdogStatus = .warn
                watchdogDetail = "Installed and loaded, but daemon files are outdated"
                watchdogHint = "Open MacGuard.app -> 24x7 Host -> Resync Daemon (or Apply All 24x7 Settings)."
            } else {
                watchdogStatus = .pass
                watchdogDetail = "Installed and loaded (\(GuardService.daemonLabel))"
                watchdogHint = nil
            }
        } else if snapshot.daemonInstalled {
            watchdogStatus = .warn
            watchdogDetail = "Installed on disk, but LaunchDaemon is not loaded"
            watchdogHint = "Open MacGuard.app -> Preferences -> Daemon Service to reload or reinstall the watchdog."
        } else {
            watchdogStatus = .warn
            watchdogDetail = "Not installed (optional background LaunchDaemon)"
            watchdogHint = "Open MacGuard.app -> 24x7 Host -> Install Watchdog (or Apply All 24x7 Settings)."
        }
        checks.append(CLIReadinessCheck(
            id: "watchdog_daemon",
            title: "Watchdog LaunchDaemon",
            status: watchdogStatus,
            detail: watchdogDetail,
            informational: false,
            hint: watchdogHint
        ))

        // 3b. Installed Daemon Script Sync & POSIX Audit (only when installed; never penalizes rootless hosts)
        let audit = snapshot.artifactAudit
        if audit.state != .notInstalled {
            let auditStatus: CLICheckStatus
            let auditDetail: String
            let auditHint: String?
            switch audit.state {
            case .inSync:
                auditStatus = .pass
                auditDetail = "Installed scripts/plists match bundled SHA-256 and pass POSIX audit"
                auditHint = nil
            case .needsSync:
                auditStatus = .warn
                auditDetail = "Version drift detected on \(audit.driftedArtifacts.count) artifact(s); resync recommended"
                auditHint = "Open MacGuard.app -> 24x7 Host -> Resync Daemon to update installed scripts and plists."
            case .permissionAnomaly:
                auditStatus = .fail
                auditDetail = "POSIX permission/ownership/symlink anomaly on \(audit.permissionAnomalies.count) path(s)"
                auditHint = "Open MacGuard.app -> 24x7 Host -> Resync Daemon to repair root:wheel ownership and POSIX permissions."
            case .notInstalled:
                auditStatus = .info
                auditDetail = "Not installed"
                auditHint = nil
            }
            checks.append(CLIReadinessCheck(
                id: "daemon_artifact_audit",
                title: "Daemon Script Sync & POSIX Audit",
                status: auditStatus,
                detail: auditDetail,
                informational: false,
                hint: auditHint
            ))
        }

        // 4. Automatic macOS Update Reboots
        if let autoUpdate = power.autoOSUpdateRestart {
            checks.append(CLIReadinessCheck(
                id: "auto_os_update",
                title: "Automatic macOS Update Reboots",
                status: autoUpdate ? .warn : .pass,
                detail: autoUpdate
                    ? "Enabled (may reboot unattended 24x7 host)"
                    : "Disabled (manual OS reboot control)",
                informational: false,
                hint: autoUpdate ? "Open MacGuard.app -> 24x7 Host -> Disable Auto macOS Update Reboots (or adjust System Settings -> Software Update)." : nil
            ))
        }

        // 5. Closed-Display Mode + Clamshell Safety Guard (MacBooks only)
        if normalizedMetrics.battery.hasBattery {
            let status: CLICheckStatus
            let detail: String
            let hint: String?
            if power.closedDisplaySleepDisabled && power.closedDisplayGuardLoaded {
                status = .pass
                detail = "Enabled with bag-safety guard (\(GuardService.clamshellDaemonLabel)) loaded"
                hint = nil
            } else if power.closedDisplaySleepDisabled && !power.closedDisplayGuardLoaded {
                status = .fail
                detail = "disablesleep=1 is active WITHOUT clamshell safety guard loaded"
                hint = "Re-enable Closed-Display Mode in MacGuard.app -> 24x7 Host so the bag-safety guard loads, or restore sleep with sudo pmset -a disablesleep 0."
            } else {
                status = .warn
                detail = "Disabled (MacBook may sleep when lid closes without external display)"
                hint = "Optional for lid-shut operation: enable Closed-Display Mode in MacGuard.app -> 24x7 Host."
            }
            checks.append(CLIReadinessCheck(
                id: "closed_display",
                title: "Closed-Display Mode & Safety Guard",
                status: status,
                detail: detail,
                informational: false,
                hint: hint
            ))
        }

        // 6. Local Disk Space Redline
        let activeVolumes = normalizedMetrics.volumes.filter { $0.totalGB > 0 }
        let lowestVolume = activeVolumes.min(by: { $0.freeGB < $1.freeGB })
            ?? (normalizedMetrics.rootDisk.totalGB > 0 ? normalizedMetrics.rootDisk : nil)
        if let volume = lowestVolume {
            let warnThreshold = Double(snapshot.config.diskWarnFreeGB)
            let criticalThreshold = min(warnThreshold, Double(max(10, snapshot.config.diskWarnFreeGB / 2)))
            let status: CLICheckStatus
            let hint: String?
            if snapshot.config.diskWarnFreeGB > 0 && volume.freeGB < criticalThreshold {
                status = .fail
                hint = "Free disk space immediately or thin APFS local snapshots in MacGuard.app -> Overview -> Disk."
            } else if snapshot.config.diskWarnFreeGB > 0 && volume.freeGB < warnThreshold {
                status = .warn
                hint = "Thin APFS local snapshots or reclaim disk space in MacGuard.app -> Overview -> Disk."
            } else {
                status = .pass
                hint = nil
            }
            checks.append(CLIReadinessCheck(
                id: "disk_space",
                title: "Disk Free Space",
                status: status,
                detail: "\(volume.mountPath): \(ByteFormatting.formatGB(volume.freeGB)) free of \(ByteFormatting.formatGB(volume.totalGB)) (warn < \(snapshot.config.diskWarnFreeGB) GB)",
                informational: false,
                hint: hint
            ))
        }

        // 7. FileVault (strictly informational — security-degrading controls are NEVER penalized)
        if let fileVault = power.fileVaultEnabled {
            checks.append(CLIReadinessCheck(
                id: "filevault",
                title: "FileVault Disk Encryption",
                status: .info,
                detail: fileVault
                    ? "Enabled (unattended reboot requires console unlock; keep enabled for security)"
                    : "Disabled (unattended reboot proceeds without pre-boot unlock)",
                informational: true,
                hint: nil
            ))
        }

        // 8. Remote Access / Reachability (strictly read-only .info — never opens ports or penalizes)
        if power.remoteAccess.sshRemoteLoginEnabled != nil || power.remoteAccess.screenSharingEnabled != nil {
            let sshText = Self.formatOptionalBool(power.remoteAccess.sshRemoteLoginEnabled)
            let vncText = Self.formatOptionalBool(power.remoteAccess.screenSharingEnabled)
            checks.append(CLIReadinessCheck(
                id: "remote_access",
                title: "Remote Access (SSH / Screen Sharing)",
                status: .info,
                detail: "SSH=\(sshText), Screen Sharing=\(vncText) (read-only audit)",
                informational: true,
                hint: nil
            ))
        }

        let actionableChecks = checks.filter { !$0.informational }
        let passedCount = actionableChecks.filter { $0.status == .pass }.count
        let summary = CLIReadinessSummary(passed: passedCount, total: actionableChecks.count)

        let rootDiskFree: Double? = normalizedMetrics.rootDisk.totalGB > 0 ? normalizedMetrics.rootDisk.freeGB : nil
        let volumeFreeGBs = activeVolumes.map(\.freeGB)
        var overallHealth = snapshot.overallHealth(
            swapUsedMB: normalizedMetrics.swapUsedMB,
            rootDiskFreeGB: rootDiskFree,
            volumeFreeGBs: volumeFreeGBs
        )

        if actionableChecks.contains(where: { $0.status == .fail }) {
            overallHealth = .critical
        } else if actionableChecks.contains(where: { $0.status == .warn }) && overallHealth == .healthy {
            overallHealth = .warning
        }

        let code = Int(Self.exitCode(for: overallHealth))
        let watchdog = CLIWatchdogStatus(
            installed: snapshot.daemonInstalled,
            loaded: snapshot.daemonLoaded,
            needsUpdate: snapshot.daemonNeedsUpdate,
            legacyDaemonDetected: snapshot.legacyDaemonDetected,
            webhookConfigured: snapshot.webhookConfiguredOnHost,
            heartbeatConfigured: resolvedHeartbeatConfigured,
            apfsLocalSnapshotCount: snapshot.apfsLocalSnapshotCount,
            daemons: snapshot.daemons
        )

        let warnings = Self.buildDoctorWarnings(
            actionableChecks: actionableChecks,
            snapshot: snapshot,
            metrics: normalizedMetrics,
            runawayProcesses: safeRunaway,
            memoryPressure: memoryPressure
        )

        return CLIDoctorReport(
            ok: true,
            schemaVersion: Self.schemaVersion,
            command: "doctor",
            cliVersion: Self.cliVersion,
            timestamp: Self.iso8601Timestamp(from: snapshot.timestamp),
            hostname: safeHostname,
            overallHealth: overallHealth,
            exitCode: code,
            readinessSummary: summary,
            readinessChecks: checks,
            securityPosture: securityPosture,
            daemonArtifacts: daemonArtifacts,
            artifactAudit: audit,
            remoteAccess: power.remoteAccess,
            memoryPressure: memoryPressure,
            watchdog: watchdog,
            hostPower: snapshot.hostPower,
            warnings: warnings
        )
    }

    // MARK: - JSON Encoding & Top-Level Field Projection

    public static func encodeJSON<T: Encodable>(
        _ value: T,
        prettyPrinted: Bool = false,
        fields: [String]? = nil
    ) throws -> String {
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted && fields == nil {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        let data = try encoder.encode(value)

        guard let fields else {
            return String(decoding: data, as: UTF8.self)
        }

        guard !fields.isEmpty else {
            throw CLIParseError.missingOptionValue("--fields", command: nil)
        }

        guard let rawObject = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIParseError.missingOptionValue("--fields", command: nil)
        }

        let validKeys = rawObject.keys.sorted()
        let commandName = (rawObject["command"] as? String) ?? "macguard"
        var projected: [String: Any] = [:]
        projected.reserveCapacity(fields.count)

        for key in fields {
            guard let keyValue = rawObject[key] else {
                throw CLIParseError.unknownField(key, command: commandName, validFields: validKeys)
            }
            projected[key] = Self.stabilizeJSONNumbers(keyValue)
        }

        var writingOptions: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted {
            writingOptions.insert(.prettyPrinted)
        }
        let projectedData = try JSONSerialization.data(withJSONObject: projected, options: writingOptions)
        return String(decoding: projectedData, as: UTF8.self)
    }

    /// Converts floating-point `NSNumber` leaves to `NSDecimalNumber` via Swift's shortest
    /// round-trip string representation so `JSONSerialization` never expands `54.4` into
    /// `54.399999999999999`.
    private static func stabilizeJSONNumbers(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = Self.stabilizeJSONNumbers(v)
            }
            return out
        }
        if let array = value as? [Any] {
            return array.map(Self.stabilizeJSONNumbers)
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number
            }
            if CFNumberIsFloatType(number) {
                let doubleValue = number.doubleValue
                if doubleValue.isFinite {
                    return NSDecimalNumber(string: String(doubleValue))
                }
            }
            return number
        }
        return value
    }

    // MARK: - Human-Readable Terminal Formatters (Zero ANSI)

    public static func formatStatusHuman(_ report: CLIStatusReport) -> String {
        var lines: [String] = []
        let healthTag = report.overallHealth.rawValue.uppercased()
        lines.append("MacGuard Status — \(report.hostname) [\(healthTag)]")
        lines.append("Timestamp: \(report.timestamp)  |  Uptime: \(ByteFormatting.formatUptime(report.metrics.uptimeSeconds, isChinese: false))  |  Thermal: \(report.metrics.thermalState.rawValue)")

        let m = report.metrics
        lines.append(String(
            format: "CPU:       %.1f%% (user %.1f%%, sys %.1f%%)",
            m.cpuPercent, m.cpuUserPercent, m.cpuSystemPercent
        ))
        lines.append(String(
            format: "Memory:    %@ / %@ (%.0f%%)  |  Swap: %@ / %@  |  Pressure: %@",
            ByteFormatting.formatGB(m.memoryUsedGB),
            ByteFormatting.formatGB(m.memoryTotalGB),
            m.memoryPercent,
            ByteFormatting.formatMB(m.swapUsedMB),
            ByteFormatting.formatMB(m.swapTotalMB),
            report.memoryPressure.rawValue
        ))
        if !report.topMemoryConsumers.isEmpty {
            lines.append("Top Mem:   \(MemoryPressureMonitor.formatAttributionSummary(report.topMemoryConsumers))")
        }
        lines.append("Network:   down \(ByteFormatting.formatSpeed(m.downloadBytesPerSec, compact: false))  |  up \(ByteFormatting.formatSpeed(m.uploadBytesPerSec, compact: false))")

        if !m.volumes.isEmpty {
            let volSummary = m.volumes.map { vol in
                String(
                    format: "%@ %@/%@ (%.0f%% free)",
                    vol.mountPath,
                    ByteFormatting.formatGB(vol.freeGB),
                    ByteFormatting.formatGB(vol.totalGB),
                    vol.freePercent
                )
            }.joined(separator: "; ")
            lines.append("Disk:      \(volSummary)")
        } else if m.rootDisk.totalGB > 0 {
            lines.append("Disk:      / \(ByteFormatting.formatGB(m.rootDisk.freeGB)) / \(ByteFormatting.formatGB(m.rootDisk.totalGB))")
        }

        if m.battery.hasBattery {
            let powerSource = m.battery.isPluggedIn ? (m.battery.isCharging ? "AC charging" : "AC") : "Battery"
            let tempPart = m.battery.temperatureC.map { String(format: ", %.1f°C", $0) } ?? ""
            lines.append("Battery:   \(m.battery.chargePercent)% (\(powerSource)\(tempPart))")
        }

        let wd = report.watchdog
        let wdState: String
        if wd.installed && wd.loaded {
            wdState = wd.needsUpdate ? "loaded (update available)" : "loaded"
        } else if wd.installed {
            wdState = "installed (not loaded)"
        } else {
            wdState = "not installed"
        }
        lines.append("Watchdog:  \(wdState)  |  Webhook: \(wd.webhookConfigured ? "configured" : "off")  |  Heartbeat: \(wd.heartbeatConfigured ? "configured" : "off")")

        if !wd.daemons.isEmpty {
            let daemonSummary = wd.daemons.map { d in
                let pidText = d.pid.map(String.init) ?? "-"
                return "\(d.name)(pid:\(pidText) \(ByteFormatting.formatMB(d.memoryMB))/\(ByteFormatting.formatMB(d.thresholdMB)) \(d.state))"
            }.joined(separator: ", ")
            lines.append("Daemons:   \(daemonSummary)")
        }

        let power = report.hostPower
        lines.append("Power:     AC sleep=\(power.acSleepMinutes.map(String.init) ?? "-")m disksleep=\(power.acDiskSleepMinutes.map(String.init) ?? "-")m womp=\(Self.formatOptionalBool(power.acWakeOnNetwork)) autorestart=\(Self.formatOptionalBool(power.autoRestartOnPowerLoss))")

        if !report.runawayProcesses.isEmpty {
            let runawaySummary = report.runawayProcesses.map { proc in
                String(format: "%@(pid:%d %.0f%% %@ %@)", proc.name, proc.pid, proc.cpuPercent, ByteFormatting.formatMB(proc.memoryMB), proc.reason.rawValue)
            }.joined(separator: ", ")
            lines.append("Runaway:   \(runawaySummary)")
        }

        return lines.joined(separator: "\n")
    }

    public static func formatDoctorHuman(_ report: CLIDoctorReport) -> String {
        var lines: [String] = []
        let healthTag = report.overallHealth.rawValue.uppercased()
        lines.append("MacGuard Doctor — \(report.hostname) [\(healthTag)]")
        lines.append("Timestamp: \(report.timestamp)  |  Readiness: \(report.readinessSummary.passed)/\(report.readinessSummary.total) passed")
        lines.append("")
        lines.append("24x7 Readiness Checks:")
        for check in report.readinessChecks {
            let tag = check.status.rawValue.uppercased()
            lines.append("  [\(tag)] \(check.title): \(check.detail)")
            if let hint = check.hint {
                lines.append("         Hint: \(hint)")
            }
        }

        lines.append("")
        lines.append("OS Security Posture (informational):")
        lines.append("  SIP:        \(Self.formatPostureBool(report.securityPosture.sipEnabled))")
        lines.append("  Gatekeeper: \(Self.formatPostureBool(report.securityPosture.gatekeeperEnabled))")
        lines.append("  Firewall:   \(Self.formatPostureBool(report.securityPosture.firewallEnabled))")

        lines.append("")
        lines.append("Daemon Artifacts:")
        for artifact in report.daemonArtifacts {
            let presence = artifact.exists ? "present" : "absent"
            let modePart = artifact.permissionsOctal.map { " mode=\($0)" } ?? ""
            let symlinkPart = artifact.isSymlink ? " [SYMLINK]" : ""
            let secretPart = artifact.isSecret ? " (secret redacted)" : ""
            lines.append("  \(artifact.id): \(presence)\(modePart)\(symlinkPart)\(secretPart) — \(artifact.path)")
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Private Helpers

    private static func splitFieldList(_ raw: String) -> [String]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty }) else {
            return nil
        }
        return parts
    }

    private static func validateFields(_ rawFields: [String], for command: String) -> Result<[String], CLIParseError> {
        let validFields = Self.validOutputFields(for: command)
        let validSet = Set(validFields)
        var deduplicated: [String] = []
        var seen: Set<String> = []
        for field in rawFields {
            guard validSet.contains(field) else {
                return .failure(.unknownField(field, command: command, validFields: validFields))
            }
            if seen.insert(field).inserted {
                deduplicated.append(field)
            }
        }
        return .success(deduplicated)
    }

    private static func checkHumanConflict(
        explicitHuman: Bool,
        explicitJSON: Bool,
        explicitPretty: Bool,
        hasFieldsFlag: Bool,
        command: String
    ) -> CLIParseError? {
        guard explicitHuman else { return nil }
        if explicitJSON {
            return .conflictingOptions("--human", "--json", command: command)
        }
        if explicitPretty {
            return .conflictingOptions("--human", "--pretty", command: command)
        }
        if hasFieldsFlag {
            return .conflictingOptions("--human", "--fields", command: command)
        }
        return nil
    }

    private static func buildStatusWarnings(
        snapshot: GuardStatusSnapshot,
        metrics: SystemMetrics,
        runawayProcesses: [RunawayProcess],
        memoryPressure: MemoryPressureLevel
    ) -> [CLIWarning] {
        var warnings: [CLIWarning] = []

        if !snapshot.daemonInstalled {
            warnings.append(CLIWarning(
                id: "watchdog_daemon",
                severity: .warn,
                detail: "Watchdog LaunchDaemon is not installed.",
                hint: "Open MacGuard.app -> 24x7 Host -> Install Watchdog."
            ))
        } else if !snapshot.daemonLoaded {
            warnings.append(CLIWarning(
                id: "watchdog_daemon",
                severity: .warn,
                detail: "Watchdog LaunchDaemon is installed but not loaded.",
                hint: "Open MacGuard.app -> Preferences -> Daemon Service to reload the watchdog."
            ))
        } else if snapshot.daemonNeedsUpdate {
            warnings.append(CLIWarning(
                id: "watchdog_daemon",
                severity: .warn,
                detail: "Installed watchdog daemon files are outdated.",
                hint: "Open MacGuard.app -> 24x7 Host -> Resync Daemon."
            ))
        }

        if snapshot.artifactAudit.hasPermissionAnomaly {
            warnings.append(CLIWarning(
                id: "daemon_artifact_audit",
                severity: .fail,
                detail: "POSIX permission/ownership/symlink anomaly on \(snapshot.artifactAudit.permissionAnomalies.count) daemon path(s).",
                hint: "Open MacGuard.app -> 24x7 Host -> Resync Daemon to repair root:wheel ownership and POSIX permissions."
            ))
        }

        for daemon in snapshot.daemons where daemon.health != .healthy {
            warnings.append(CLIWarning(
                id: "daemon_\(daemon.name)",
                severity: daemon.health == .critical ? .fail : .warn,
                detail: "\(daemon.name) is \(daemon.state) using \(ByteFormatting.formatMB(daemon.memoryMB)) (threshold \(ByteFormatting.formatMB(daemon.thresholdMB))).",
                hint: "Run 'macguard doctor --json' or inspect watchdog logs in MacGuard.app."
            ))
        }

        let activeVolumes = metrics.volumes.filter { $0.totalGB > 0 }
        let lowestVolume = activeVolumes.min(by: { $0.freeGB < $1.freeGB })
            ?? (metrics.rootDisk.totalGB > 0 ? metrics.rootDisk : nil)
        if let volume = lowestVolume, snapshot.config.diskWarnFreeGB > 0 {
            let warnThreshold = Double(snapshot.config.diskWarnFreeGB)
            let criticalThreshold = min(warnThreshold, Double(max(10, snapshot.config.diskWarnFreeGB / 2)))
            if volume.freeGB < criticalThreshold {
                warnings.append(CLIWarning(
                    id: "disk_space",
                    severity: .fail,
                    detail: "\(volume.mountPath) has \(ByteFormatting.formatGB(volume.freeGB)) free (critical < \(Int(criticalThreshold)) GB).",
                    hint: "Free disk space immediately or thin APFS local snapshots in MacGuard.app -> Overview -> Disk."
                ))
            } else if volume.freeGB < warnThreshold {
                warnings.append(CLIWarning(
                    id: "disk_space",
                    severity: .warn,
                    detail: "\(volume.mountPath) has \(ByteFormatting.formatGB(volume.freeGB)) free (warn < \(snapshot.config.diskWarnFreeGB) GB).",
                    hint: "Thin APFS local snapshots or reclaim disk space in MacGuard.app -> Overview -> Disk."
                ))
            }
        }

        if snapshot.config.swapWarnMB > 0 && metrics.swapUsedMB >= snapshot.config.swapWarnMB {
            warnings.append(CLIWarning(
                id: "swap_usage",
                severity: .warn,
                detail: "Swap usage is \(ByteFormatting.formatMB(metrics.swapUsedMB)) (warn >= \(ByteFormatting.formatMB(snapshot.config.swapWarnMB))).",
                hint: "Inspect topMemoryConsumers and close unneeded memory-heavy apps."
            ))
        }

        if memoryPressure.isElevated {
            warnings.append(CLIWarning(
                id: "memory_pressure",
                severity: memoryPressure == .critical ? .fail : .warn,
                detail: "Kernel memory pressure is \(memoryPressure.rawValue).",
                hint: "Inspect topMemoryConsumers and relieve memory load."
            ))
        }

        if metrics.thermalState.isElevated {
            warnings.append(CLIWarning(
                id: "thermal_pressure",
                severity: metrics.thermalState == .critical ? .fail : .warn,
                detail: "macOS thermal pressure is \(metrics.thermalState.rawValue).",
                hint: "Reduce sustained CPU load and verify ventilation."
            ))
        }

        if !runawayProcesses.isEmpty {
            let names = runawayProcesses.prefix(3).map(\.name).joined(separator: ", ")
            warnings.append(CLIWarning(
                id: "runaway_processes",
                severity: .warn,
                detail: "\(runawayProcesses.count) runaway process(es) detected: \(names).",
                hint: "Review runawayProcesses and terminate unneeded current-user processes in MacGuard.app if appropriate."
            ))
        }

        return warnings
    }

    private static func buildDoctorWarnings(
        actionableChecks: [CLIReadinessCheck],
        snapshot: GuardStatusSnapshot,
        metrics: SystemMetrics,
        runawayProcesses: [RunawayProcess],
        memoryPressure: MemoryPressureLevel
    ) -> [CLIWarning] {
        var warnings: [CLIWarning] = actionableChecks
            .filter { $0.status == .warn || $0.status == .fail }
            .map { check in
                CLIWarning(
                    id: check.id,
                    severity: check.status,
                    detail: check.detail,
                    hint: check.hint
                )
            }

        for daemon in snapshot.daemons where daemon.health != .healthy {
            warnings.append(CLIWarning(
                id: "daemon_\(daemon.name)",
                severity: daemon.health == .critical ? .fail : .warn,
                detail: "\(daemon.name) is \(daemon.state) using \(ByteFormatting.formatMB(daemon.memoryMB)) (threshold \(ByteFormatting.formatMB(daemon.thresholdMB))).",
                hint: "Inspect watchdog logs or restart the watchdog in MacGuard.app."
            ))
        }

        if snapshot.config.swapWarnMB > 0 && metrics.swapUsedMB >= snapshot.config.swapWarnMB {
            warnings.append(CLIWarning(
                id: "swap_usage",
                severity: .warn,
                detail: "Swap usage is \(ByteFormatting.formatMB(metrics.swapUsedMB)) (warn >= \(ByteFormatting.formatMB(snapshot.config.swapWarnMB))).",
                hint: "Run 'macguard status --json --fields memoryPressure,topMemoryConsumers' to inspect heavy consumers."
            ))
        }

        if memoryPressure.isElevated {
            warnings.append(CLIWarning(
                id: "memory_pressure",
                severity: memoryPressure == .critical ? .fail : .warn,
                detail: "Kernel memory pressure is \(memoryPressure.rawValue).",
                hint: "Run 'macguard status --json --fields memoryPressure,topMemoryConsumers' to inspect heavy consumers."
            ))
        }

        if !runawayProcesses.isEmpty {
            let names = runawayProcesses.prefix(3).map(\.name).joined(separator: ", ")
            warnings.append(CLIWarning(
                id: "runaway_processes",
                severity: .warn,
                detail: "\(runawayProcesses.count) runaway process(es) detected: \(names).",
                hint: "Run 'macguard status --json --fields runawayProcesses' to inspect runaway processes."
            ))
        }

        return warnings
    }

    private static func formatOptionalBool(_ value: Bool?) -> String {
        guard let value else { return "n/a" }
        return value ? "on" : "off"
    }

    private static func formatPostureBool(_ value: Bool?) -> String {
        guard let value else { return "unknown" }
        return value ? "enabled" : "disabled"
    }

    private static func runReadOnlyCommand(
        executable: String,
        arguments: [String],
        timeout: TimeInterval
    ) -> CommandOutput {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            return CommandOutput(launched: false, exitCode: -1, stdout: "", stderr: "Executable not found")
        }

        let process = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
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
            return CommandOutput(launched: false, exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        let group = DispatchGroup()
        let stdoutBox = DataBox()
        let stderrBox = DataBox()
        let readQueue = DispatchQueue.global(qos: .userInitiated)

        group.enter()
        readQueue.async {
            stdoutBox.data = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            group.leave()
        }

        group.enter()
        readQueue.async {
            stderrBox.data = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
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

        let stdout = String(decoding: stdoutBox.data, as: UTF8.self)
        let stderr = String(decoding: stderrBox.data, as: UTF8.self)
        if timedOut {
            return CommandOutput(launched: false, exitCode: -124, stdout: stdout, stderr: stderr)
        }
        return CommandOutput(launched: true, exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }
}
