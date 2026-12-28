import CryptoKit
import Darwin
import Foundation

// MARK: - Feature #1: Daemon Script Version Sync & POSIX Permission Audit

public enum HostArtifactAuditState: String, Codable, Equatable, Sendable {
    /// No MacGuard daemon artifacts are installed (e.g. rootless user). Never penalized.
    case notInstalled
    /// All installed daemon scripts/plists match bundled SHA-256 hashes and pass POSIX checks.
    case inSync
    /// Installed daemon scripts/plists pass all POSIX checks, but one or more files differ in
    /// SHA-256 from the bundled app resources (normal upgrade version drift).
    case needsSync
    /// One or more installed files or shared parent directories failed symlink, ownership
    /// (`root:wheel`), or POSIX permission checks.
    case permissionAnomaly
}

public enum HostArtifactKind: String, Codable, Equatable, Sendable {
    case watchdogScript
    case watchdogPlist
    case watchdogConfig
    case watchdogWebhook
    case watchdogHeartbeat
    case helperBinary
    case clamshellScript
    case clamshellPlist
    case libexecDirectory
    case etcDirectory
}

public enum HostArtifactAnomalyKind: String, Codable, Equatable, Sendable {
    case symlinkRefused
    case unexpectedFileType
    case invalidOwnership
    case invalidPermissions
    case directoryNotTraversable
    case unreadableMetadata
}

public struct HostArtifactAnomaly: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(self.kind.rawValue)|\(self.path)|\(self.anomaly.rawValue)" }
    public let kind: HostArtifactKind
    public let path: String
    public let anomaly: HostArtifactAnomalyKind
    public let detail: String

    public init(
        kind: HostArtifactKind,
        path: String,
        anomaly: HostArtifactAnomalyKind,
        detail: String
    ) {
        self.kind = kind
        self.path = path
        self.anomaly = anomaly
        self.detail = detail
    }
}

public struct HostArtifactDrift: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(self.kind.rawValue)|\(self.installedPath)" }
    public let kind: HostArtifactKind
    public let installedPath: String
    public let bundledSHA256: String
    public let installedSHA256: String?

    public init(
        kind: HostArtifactKind,
        installedPath: String,
        bundledSHA256: String,
        installedSHA256: String?
    ) {
        self.kind = kind
        self.installedPath = installedPath
        self.bundledSHA256 = bundledSHA256
        self.installedSHA256 = installedSHA256
    }
}

public struct HostArtifactAuditPaths: Equatable, Sendable {
    public static let defaultHeartbeatPath = "/usr/local/etc/macguard-watchdog.heartbeat"

    public let libexecDirectory: String
    public let etcDirectory: String
    public let watchdogScriptPath: String
    public let watchdogPlistPath: String
    public let watchdogConfigPath: String
    public let watchdogWebhookPath: String
    public let watchdogHeartbeatPath: String
    public let helperBinaryPath: String
    public let clamshellScriptPath: String
    public let clamshellPlistPath: String

    public static let system = HostArtifactAuditPaths(
        libexecDirectory: "/usr/local/libexec",
        etcDirectory: "/usr/local/etc",
        watchdogScriptPath: GuardService.installedScriptPath,
        watchdogPlistPath: GuardService.installedPlistPath,
        watchdogConfigPath: GuardService.installedConfigPath,
        watchdogWebhookPath: GuardService.installedWebhookPath,
        watchdogHeartbeatPath: HostArtifactAuditPaths.defaultHeartbeatPath,
        helperBinaryPath: GuardService.installedHelperPath,
        clamshellScriptPath: GuardService.installedClamshellScriptPath,
        clamshellPlistPath: GuardService.installedClamshellPlistPath
    )

    public init(
        libexecDirectory: String,
        etcDirectory: String,
        watchdogScriptPath: String,
        watchdogPlistPath: String,
        watchdogConfigPath: String,
        watchdogWebhookPath: String,
        watchdogHeartbeatPath: String,
        helperBinaryPath: String = GuardService.installedHelperPath,
        clamshellScriptPath: String,
        clamshellPlistPath: String
    ) {
        self.libexecDirectory = libexecDirectory
        self.etcDirectory = etcDirectory
        self.watchdogScriptPath = watchdogScriptPath
        self.watchdogPlistPath = watchdogPlistPath
        self.watchdogConfigPath = watchdogConfigPath
        self.watchdogWebhookPath = watchdogWebhookPath
        self.watchdogHeartbeatPath = watchdogHeartbeatPath
        self.helperBinaryPath = helperBinaryPath
        self.clamshellScriptPath = clamshellScriptPath
        self.clamshellPlistPath = clamshellPlistPath
    }
}

public struct BundledDaemonArtifactPaths: Equatable, Sendable {
    public let watchdogScriptPath: String?
    public let watchdogPlistPath: String?
    public let helperBinaryPath: String?
    public let clamshellScriptPath: String?
    public let clamshellPlistPath: String?

    public init(
        watchdogScriptPath: String?,
        watchdogPlistPath: String?,
        helperBinaryPath: String? = nil,
        clamshellScriptPath: String? = nil,
        clamshellPlistPath: String? = nil
    ) {
        self.watchdogScriptPath = watchdogScriptPath
        self.watchdogPlistPath = watchdogPlistPath
        self.helperBinaryPath = helperBinaryPath
        self.clamshellScriptPath = clamshellScriptPath
        self.clamshellPlistPath = clamshellPlistPath
    }
}

public struct HostArtifactAudit: Codable, Equatable, Sendable {
    public let state: HostArtifactAuditState
    public let watchdogInstalled: Bool
    public let clamshellInstalled: Bool
    public let watchdogNeedsSync: Bool
    public let clamshellNeedsSync: Bool
    public let helperNeedsSync: Bool
    public let driftedArtifacts: [HostArtifactDrift]
    public let permissionAnomalies: [HostArtifactAnomaly]

    public var needsSync: Bool {
        self.watchdogNeedsSync || self.clamshellNeedsSync || self.helperNeedsSync
    }

    public var hasPermissionAnomaly: Bool {
        !self.permissionAnomalies.isEmpty
    }

    public var needsAttention: Bool {
        self.needsSync || self.hasPermissionAnomaly
    }

    public static let notInstalled = HostArtifactAudit(
        state: .notInstalled,
        watchdogInstalled: false,
        clamshellInstalled: false,
        watchdogNeedsSync: false,
        clamshellNeedsSync: false,
        helperNeedsSync: false,
        driftedArtifacts: [],
        permissionAnomalies: []
    )

    public init(
        state: HostArtifactAuditState,
        watchdogInstalled: Bool,
        clamshellInstalled: Bool,
        watchdogNeedsSync: Bool,
        clamshellNeedsSync: Bool,
        helperNeedsSync: Bool = false,
        driftedArtifacts: [HostArtifactDrift],
        permissionAnomalies: [HostArtifactAnomaly]
    ) {
        self.state = state
        self.watchdogInstalled = watchdogInstalled
        self.clamshellInstalled = clamshellInstalled
        self.watchdogNeedsSync = watchdogNeedsSync
        self.clamshellNeedsSync = clamshellNeedsSync
        self.helperNeedsSync = helperNeedsSync
        self.driftedArtifacts = driftedArtifacts
        self.permissionAnomalies = permissionAnomalies
    }

    private enum CodingKeys: String, CodingKey {
        case state
        case watchdogInstalled
        case clamshellInstalled
        case watchdogNeedsSync
        case clamshellNeedsSync
        case helperNeedsSync
        case driftedArtifacts
        case permissionAnomalies
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.state = try container.decode(HostArtifactAuditState.self, forKey: .state)
        self.watchdogInstalled = try container.decode(Bool.self, forKey: .watchdogInstalled)
        self.clamshellInstalled = try container.decode(Bool.self, forKey: .clamshellInstalled)
        self.watchdogNeedsSync = try container.decode(Bool.self, forKey: .watchdogNeedsSync)
        self.clamshellNeedsSync = try container.decode(Bool.self, forKey: .clamshellNeedsSync)
        self.helperNeedsSync = try container.decodeIfPresent(Bool.self, forKey: .helperNeedsSync) ?? false
        self.driftedArtifacts = try container.decode([HostArtifactDrift].self, forKey: .driftedArtifacts)
        self.permissionAnomalies = try container.decode([HostArtifactAnomaly].self, forKey: .permissionAnomalies)
    }
}

// MARK: - Feature #4: 24x7 AC Power Hardening & Read-Only Remote Reachability Audit

public struct ACPowerHardeningStatus: Codable, Equatable, Sendable {
    public let standby: Bool?
    public let autoPowerOff: Bool?
    public let ttysKeepAwake: Bool?
    public let tcpKeepAlive: Bool?
    public let powerNap: Bool?

    public static let unknown = ACPowerHardeningStatus(
        standby: nil,
        autoPowerOff: nil,
        ttysKeepAwake: nil,
        tcpKeepAlive: nil,
        powerNap: nil
    )

    /// True only when `standby` is explicitly supported on this Mac and currently enabled (`1`).
    public var needsStandbyHardening: Bool {
        self.standby == true
    }

    /// True only when `autopoweroff` is explicitly supported on this Mac and currently enabled (`1`).
    public var needsAutoPowerOffHardening: Bool {
        self.autoPowerOff == true
    }

    /// True only when `ttyskeepawake` is explicitly supported on this Mac and currently disabled (`0`).
    public var needsTTYsKeepAwakeHardening: Bool {
        self.ttysKeepAwake == false
    }

    /// True only when `tcpkeepalive` is explicitly supported on this Mac and currently disabled (`0`).
    public var needsTCPKeepAliveHardening: Bool {
        self.tcpKeepAlive == false
    }

    /// True when every supported 24x7 AC hardening key is in its recommended state.
    /// Unsupported (`nil`) keys are ignored and never penalized.
    public var isHardenedFor24x7: Bool {
        !self.needsStandbyHardening
            && !self.needsAutoPowerOffHardening
            && !self.needsTTYsKeepAwakeHardening
            && !self.needsTCPKeepAliveHardening
    }

    public var hasAnySupportedSetting: Bool {
        self.standby != nil
            || self.autoPowerOff != nil
            || self.ttysKeepAwake != nil
            || self.tcpKeepAlive != nil
            || self.powerNap != nil
    }

    public init(
        standby: Bool? = nil,
        autoPowerOff: Bool? = nil,
        ttysKeepAwake: Bool? = nil,
        tcpKeepAlive: Bool? = nil,
        powerNap: Bool? = nil
    ) {
        self.standby = standby
        self.autoPowerOff = autoPowerOff
        self.ttysKeepAwake = ttysKeepAwake
        self.tcpKeepAlive = tcpKeepAlive
        self.powerNap = powerNap
    }
}

/// Strictly read-only `.info` reachability audit derived from `launchctl print` on macOS
/// system services. Never probes TCP ports (22/5900) and never mutates sharing services.
public struct RemoteAccessStatus: Codable, Equatable, Sendable {
    public let sshRemoteLoginEnabled: Bool?
    public let screenSharingEnabled: Bool?

    public static let unknown = RemoteAccessStatus(
        sshRemoteLoginEnabled: nil,
        screenSharingEnabled: nil
    )

    public var hasAnyRemoteAccessEnabled: Bool {
        self.sshRemoteLoginEnabled == true || self.screenSharingEnabled == true
    }

    public init(
        sshRemoteLoginEnabled: Bool?,
        screenSharingEnabled: Bool?
    ) {
        self.sshRemoteLoginEnabled = sshRemoteLoginEnabled
        self.screenSharingEnabled = screenSharingEnabled
    }
}

// MARK: - GuardService Extensions

public extension GuardService {
    // MARK: SHA-256 Helpers

    static func sha256Hex(data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Computes SHA-256 of a regular file without following symlinks (`O_NOFOLLOW`).
    /// Never call this on secret files (`.webhook` / `.heartbeat`).
    static func sha256Hex(regularFileAtPath path: String, maxBytes: Int = 64 * 1024 * 1024) -> String? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes)
        else {
            return nil
        }

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var totalRead = 0
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, rawBuf.count)
            }
            if bytesRead == 0 {
                break
            }
            if bytesRead < 0 {
                if Darwin.errno == EINTR {
                    continue
                }
                return nil
            }
            totalRead += bytesRead
            if totalRead > maxBytes {
                return nil
            }
            hasher.update(data: buffer[0..<bytesRead])
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Feature #1 Read-Only Audit

    /// Performs a read-only `lstat` POSIX permission/symlink/ownership audit and CryptoKit SHA-256
    /// version comparison against bundled daemon scripts, plists, and `macguard-helper`.
    /// Never reads secret file contents.
    func auditHostArtifacts(
        watchdogLoaded: Bool? = nil,
        clamshellLoaded: Bool? = nil
    ) -> HostArtifactAudit {
        let bundled = BundledDaemonArtifactPaths(
            watchdogScriptPath: Self.locateSyncBundledResource(filename: "macguard-watchdog.sh")?.path,
            watchdogPlistPath: Self.locateSyncBundledResource(filename: "io.github.macguard.watchdog.plist")?.path,
            helperBinaryPath: Self.locateBundledCLI()?.path,
            clamshellScriptPath: nil,
            clamshellPlistPath: Self.locateSyncBundledResource(filename: "io.github.macguard.clamshell.plist")?.path
        )
        let resolvedWatchdogLoaded = watchdogLoaded ?? Self.isLaunchdSystemServiceLoaded(label: Self.daemonLabel)
        let resolvedClamshellLoaded = clamshellLoaded ?? Self.isLaunchdSystemServiceLoaded(label: Self.clamshellDaemonLabel)

        return Self.auditHostArtifacts(
            installedPaths: .system,
            bundledPaths: bundled,
            watchdogLoaded: resolvedWatchdogLoaded,
            clamshellLoaded: resolvedClamshellLoaded,
            expectedUID: 0,
            expectedGID: 0
        )
    }

    static func auditHostArtifacts(
        installedPaths: HostArtifactAuditPaths = .system,
        bundledPaths: BundledDaemonArtifactPaths,
        watchdogLoaded: Bool = false,
        clamshellLoaded: Bool = false,
        expectedUID: UInt32 = 0,
        expectedGID: UInt32 = 0
    ) -> HostArtifactAudit {
        let wdScriptStat = Self.lstatPath(installedPaths.watchdogScriptPath)
        let wdPlistStat = Self.lstatPath(installedPaths.watchdogPlistPath)
        let wdConfigStat = Self.lstatPath(installedPaths.watchdogConfigPath)
        let wdWebhookStat = Self.lstatPath(installedPaths.watchdogWebhookPath)
        let wdHeartbeatStat = Self.lstatPath(installedPaths.watchdogHeartbeatPath)
        let helperStat = Self.lstatPath(installedPaths.helperBinaryPath)
        let csLegacyScriptStat = Self.lstatPath(installedPaths.clamshellScriptPath)
        let csPlistStat = Self.lstatPath(installedPaths.clamshellPlistPath)

        let watchdogInstalled = watchdogLoaded
            || wdScriptStat.isPresent
            || wdPlistStat.isPresent
        let clamshellInstalled = clamshellLoaded
            || csLegacyScriptStat.isPresent
            || csPlistStat.isPresent
        let anyEtcArtifactPresent = wdConfigStat.isPresent
            || wdWebhookStat.isPresent
            || wdHeartbeatStat.isPresent

        // Rootless users who have not installed any daemon or host secret file are never penalized.
        if !watchdogInstalled && !clamshellInstalled && !helperStat.isPresent && !anyEtcArtifactPresent {
            return .notInstalled
        }

        var anomalies: [HostArtifactAnomaly] = []
        var drifted: [HostArtifactDrift] = []

        // 1. Audit shared parent directories via lstat (only when relevant artifacts are installed).
        if watchdogInstalled || clamshellInstalled || helperStat.isPresent {
            Self.auditDirectoryMetadata(
                kind: .libexecDirectory,
                path: installedPaths.libexecDirectory,
                anomalies: &anomalies
            )
        }
        if watchdogInstalled || anyEtcArtifactPresent {
            Self.auditDirectoryMetadata(
                kind: .etcDirectory,
                path: installedPaths.etcDirectory,
                anomalies: &anomalies
            )
        }

        // 2. Audit Watchdog files (POSIX metadata + SHA-256 comparison).
        var watchdogNeedsSync = false
        if watchdogInstalled {
            let wdScriptPOSIXOK = Self.auditRegularFileMetadata(
                kind: .watchdogScript,
                path: installedPaths.watchdogScriptPath,
                statResult: wdScriptStat,
                expectedMode: 0o755,
                expectedUID: expectedUID,
                expectedGID: expectedGID,
                requiredWhenSectionActive: false,
                anomalies: &anomalies
            )
            let wdPlistPOSIXOK = Self.auditRegularFileMetadata(
                kind: .watchdogPlist,
                path: installedPaths.watchdogPlistPath,
                statResult: wdPlistStat,
                expectedMode: 0o644,
                expectedUID: expectedUID,
                expectedGID: expectedGID,
                requiredWhenSectionActive: false,
                anomalies: &anomalies
            )

            if wdConfigStat.isPresent {
                _ = Self.auditRegularFileMetadata(
                    kind: .watchdogConfig,
                    path: installedPaths.watchdogConfigPath,
                    statResult: wdConfigStat,
                    expectedMode: 0o644,
                    expectedUID: expectedUID,
                    expectedGID: expectedGID,
                    requiredWhenSectionActive: false,
                    anomalies: &anomalies
                )
            }

            if Self.compareArtifactSHA256(
                kind: .watchdogScript,
                installedPath: installedPaths.watchdogScriptPath,
                bundledPath: bundledPaths.watchdogScriptPath,
                installedStat: wdScriptStat,
                posixAllowsRead: wdScriptPOSIXOK,
                drifted: &drifted
            ) {
                watchdogNeedsSync = true
            }
            if Self.compareArtifactSHA256(
                kind: .watchdogPlist,
                installedPath: installedPaths.watchdogPlistPath,
                bundledPath: bundledPaths.watchdogPlistPath,
                installedStat: wdPlistStat,
                posixAllowsRead: wdPlistPOSIXOK,
                drifted: &drifted
            ) {
                watchdogNeedsSync = true
            }
        }

        // 2b. Audit root-owned `/usr/local/libexec/macguard-helper` binary whenever watchdog,
        // clamshell, or the helper itself is present (SHA-256 vs bundled `macguard-cli`, 0755 root:wheel).
        var helperNeedsSync = false
        if watchdogInstalled || clamshellInstalled || helperStat.isPresent {
            let helperPOSIXOK = Self.auditRegularFileMetadata(
                kind: .helperBinary,
                path: installedPaths.helperBinaryPath,
                statResult: helperStat,
                expectedMode: 0o755,
                expectedUID: expectedUID,
                expectedGID: expectedGID,
                requiredWhenSectionActive: false,
                anomalies: &anomalies
            )
            if Self.compareArtifactSHA256(
                kind: .helperBinary,
                installedPath: installedPaths.helperBinaryPath,
                bundledPath: bundledPaths.helperBinaryPath,
                installedStat: helperStat,
                posixAllowsRead: helperPOSIXOK,
                drifted: &drifted
            ) {
                helperNeedsSync = true
            }
        }

        // 3. Audit Clamshell files ONLY when installed or active.
        var clamshellNeedsSync = false
        if clamshellInstalled {
            let csPlistPOSIXOK = Self.auditRegularFileMetadata(
                kind: .clamshellPlist,
                path: installedPaths.clamshellPlistPath,
                statResult: csPlistStat,
                expectedMode: 0o644,
                expectedUID: expectedUID,
                expectedGID: expectedGID,
                requiredWhenSectionActive: false,
                anomalies: &anomalies
            )

            if Self.compareArtifactSHA256(
                kind: .clamshellPlist,
                installedPath: installedPaths.clamshellPlistPath,
                bundledPath: bundledPaths.clamshellPlistPath,
                installedStat: csPlistStat,
                posixAllowsRead: csPlistPOSIXOK,
                drifted: &drifted
            ) {
                clamshellNeedsSync = true
            }

            // Backward compatibility for pre-v1.2 hosts still carrying legacy `macguard-clamshell.sh`:
            // flag drift so Apply All / Resync upgrades cleanly to event-driven `macguard-helper`.
            if csLegacyScriptStat.isPresent {
                if case .found(let st) = csLegacyScriptStat, (st.st_mode & S_IFMT) == S_IFLNK {
                    anomalies.append(HostArtifactAnomaly(
                        kind: .clamshellScript,
                        path: installedPaths.clamshellScriptPath,
                        anomaly: .symlinkRefused,
                        detail: "Legacy clamshell script path must not be a symlink"
                    ))
                }
                let legacyHash = Self.sha256Hex(regularFileAtPath: installedPaths.clamshellScriptPath)
                drifted.append(HostArtifactDrift(
                    kind: .clamshellScript,
                    installedPath: installedPaths.clamshellScriptPath,
                    bundledSHA256: "obsolete-replaced-by-macguard-helper",
                    installedSHA256: legacyHash
                ))
                clamshellNeedsSync = true
            }
        }

        // 4. Audit secret files via lstat metadata ONLY (0600 root:wheel, no symlinks).
        // NEVER opens or reads secret file contents.
        if wdWebhookStat.isPresent {
            _ = Self.auditRegularFileMetadata(
                kind: .watchdogWebhook,
                path: installedPaths.watchdogWebhookPath,
                statResult: wdWebhookStat,
                expectedMode: 0o600,
                expectedUID: expectedUID,
                expectedGID: expectedGID,
                requiredWhenSectionActive: false,
                anomalies: &anomalies
            )
        }
        if wdHeartbeatStat.isPresent {
            _ = Self.auditRegularFileMetadata(
                kind: .watchdogHeartbeat,
                path: installedPaths.watchdogHeartbeatPath,
                statResult: wdHeartbeatStat,
                expectedMode: 0o600,
                expectedUID: expectedUID,
                expectedGID: expectedGID,
                requiredWhenSectionActive: false,
                anomalies: &anomalies
            )
        }

        let state: HostArtifactAuditState
        if !anomalies.isEmpty {
            state = .permissionAnomaly
        } else if watchdogNeedsSync || clamshellNeedsSync || helperNeedsSync {
            state = .needsSync
        } else {
            state = .inSync
        }

        return HostArtifactAudit(
            state: state,
            watchdogInstalled: watchdogInstalled,
            clamshellInstalled: clamshellInstalled,
            watchdogNeedsSync: watchdogNeedsSync,
            clamshellNeedsSync: clamshellNeedsSync,
            helperNeedsSync: helperNeedsSync,
            driftedArtifacts: drifted,
            permissionAnomalies: anomalies
        )
    }

    // MARK: Feature #4 Read-Only Inspection & Parsers

    /// Parses 24x7 AC power hardening keys from `pmset -g custom` output.
    /// Reads ONLY the `AC Power:` section; unsupported keys remain `nil` and are never penalized.
    static func parseACPowerHardening(pmsetOutput: String) -> ACPowerHardeningStatus {
        var inACPowerSection = false
        var standby: Bool?
        var autoPowerOff: Bool?
        var ttysKeepAwake: Bool?
        var tcpKeepAlive: Bool?
        var powerNap: Bool?

        for rawLine in pmsetOutput.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            let startsWithWhitespace = rawLine.first?.isWhitespace ?? false
            if !startsWithWhitespace && trimmed.hasSuffix(":") {
                inACPowerSection = (trimmed.lowercased() == "ac power:")
                continue
            }

            guard inACPowerSection else { continue }

            let tokens = trimmed.split(whereSeparator: \.isWhitespace)
            guard tokens.count >= 2 else { continue }
            let key = tokens[0].lowercased()
            let rawValue = String(tokens[1])
            let parsedBool: Bool?
            if rawValue == "1" {
                parsedBool = true
            } else if rawValue == "0" {
                parsedBool = false
            } else {
                parsedBool = nil
            }
            guard let parsedBool else { continue }

            switch key {
            case "standby":
                standby = parsedBool
            case "autopoweroff":
                autoPowerOff = parsedBool
            case "ttyskeepawake":
                ttysKeepAwake = parsedBool
            case "tcpkeepalive":
                tcpKeepAlive = parsedBool
            case "powernap":
                powerNap = parsedBool
            default:
                break
            }
        }

        return ACPowerHardeningStatus(
            standby: standby,
            autoPowerOff: autoPowerOff,
            ttysKeepAwake: ttysKeepAwake,
            tcpKeepAlive: tcpKeepAlive,
            powerNap: powerNap
        )
    }

    func readACPowerHardeningStatus() -> ACPowerHardeningStatus {
        let result = Self.runReadOnlyCommand(
            executable: "/usr/bin/pmset",
            arguments: ["-g", "custom"],
            timeout: 5.0
        )
        guard result.exitCode == 0 else {
            return .unknown
        }
        return Self.parseACPowerHardening(pmsetOutput: result.stdout)
    }

    /// Parses the result of `launchctl print system/<label>` into a tri-state `Bool?`:
    /// - `true`: service is loaded in launchd's system domain
    /// - `false`: launchd explicitly reported service not found (`113` / "Could not find service")
    /// - `nil`: indeterminate (timeout, execution error, or unexpected failure)
    static func parseLaunchctlServiceEnabled(
        exitCode: Int32,
        stdout: String,
        stderr: String
    ) -> Bool? {
        let combinedLower = (stdout + "\n" + stderr).lowercased()
        if exitCode == 0 {
            if combinedLower.contains("could not find service") {
                return false
            }
            return true
        }
        if exitCode == 113
            || combinedLower.contains("could not find service")
            || combinedLower.contains("no such process")
            || combinedLower.contains("service is disabled")
        {
            return false
        }
        return nil
    }

    /// Read-only `.info` check for macOS Remote Login (SSH) and Screen Sharing (VNC) via
    /// `launchctl print system/...`. Never probes TCP ports and never mutates system services.
    func readRemoteAccessStatus() -> RemoteAccessStatus {
        let sshResult = Self.runReadOnlyCommand(
            executable: "/bin/launchctl",
            arguments: ["print", "system/com.openssh.sshd"],
            timeout: 4.0
        )
        let vncResult = Self.runReadOnlyCommand(
            executable: "/bin/launchctl",
            arguments: ["print", "system/com.apple.screensharing"],
            timeout: 4.0
        )
        return RemoteAccessStatus(
            sshRemoteLoginEnabled: Self.parseLaunchctlServiceEnabled(
                exitCode: sshResult.exitCode,
                stdout: sshResult.stdout,
                stderr: sshResult.stderr
            ),
            screenSharingEnabled: Self.parseLaunchctlServiceEnabled(
                exitCode: vncResult.exitCode,
                stdout: vncResult.stdout,
                stderr: vncResult.stderr
            )
        )
    }
}

// MARK: - Internal Privileged Script Builders

extension GuardService {
    /// Builds shell lines to atomically resync installed MacGuard daemon scripts, plists,
    /// and `/usr/local/libexec/macguard-helper` (`mktemp` + `install` + `mv -f`) using
    /// `GuardService.buildEnsureTraversableDirectoriesLines`
    /// (`umask 022` -> symlink guard -> `mkdir -p` -> `chmod a+rX` -> `umask 077`).
    ///
    /// - Never touches `.webhook` or `.heartbeat` secret files or user policy `.conf`.
    /// - Cleans up obsolete `/usr/local/libexec/macguard-clamshell.sh` when syncing clamshell.
    /// - Only runs `launchctl kickstart -k` for daemons that are currently loaded in `system`.
    /// - Emits `MACGUARD_DAEMON_SYNC=OK` when sync/repair executes, or `MACGUARD_DAEMON_SYNC=SKIPPED`.
    internal static func buildResyncInstalledDaemonsScriptLines(
        syncWatchdog: Bool,
        watchdogScriptSourcePath: String?,
        watchdogPlistSourcePath: String?,
        syncClamshell: Bool = false,
        clamshellPlistSourcePath: String? = nil,
        syncHelper: Bool = false,
        helperSourcePath: String? = nil,
        targetLogPath: String = GuardService.defaultLogPath,
        repairPermissionsOnly: Bool = false
    ) -> [String] {
        let shouldSyncWatchdog = syncWatchdog
            && (watchdogScriptSourcePath?.isEmpty == false)
            && (watchdogPlistSourcePath?.isEmpty == false)
        let shouldSyncClamshell = syncClamshell
            && (clamshellPlistSourcePath?.isEmpty == false)
        let shouldSyncHelper = (syncHelper || shouldSyncClamshell || shouldSyncWatchdog)
            && (helperSourcePath?.isEmpty == false)

        guard shouldSyncWatchdog || shouldSyncClamshell || shouldSyncHelper || repairPermissionsOnly else {
            return ["echo \"MACGUARD_DAEMON_SYNC=SKIPPED\""]
        }

        let sanitizedLogPath = GuardConfig.sanitizedLogFilePath(targetLogPath)
        let logDirPath = URL(fileURLWithPath: sanitizedLogPath).deletingLastPathComponent().path

        var lines: [String] = []
        lines.append(contentsOf: Self.buildEnsureTraversableDirectoriesLines(
            directories: ["/usr/local/libexec", "/usr/local/etc", "/Library/LaunchDaemons", logDirPath],
            symlinkGuardDirectories: ["/usr/local/libexec", "/usr/local/etc"],
            repairDirectories: ["/usr/local", "/usr/local/libexec", "/usr/local/etc", logDirPath]
        ))

        if shouldSyncHelper, let helperSrc = helperSourcePath {
            lines.append(contentsOf: Self.buildInstallHelperLines(helperSourcePath: helperSrc))
        }

        if shouldSyncWatchdog,
           let scriptSrc = watchdogScriptSourcePath,
           let plistSrc = watchdogPlistSourcePath
        {
            let quotedScriptSrc = Self.shellQuote(scriptSrc)
            let quotedPlistSrc = Self.shellQuote(plistSrc)
            let quotedScriptDst = Self.shellQuote(Self.installedScriptPath)
            let quotedPlistDst = Self.shellQuote(Self.installedPlistPath)
            let watchdogTarget = Self.shellQuote("system/\(Self.daemonLabel)")

            lines.append(contentsOf: [
                "if [ ! -f \(quotedScriptSrc) ] || [ -L \(quotedScriptSrc) ]; then echo \"Invalid watchdog script source\" >&2; exit 1; fi",
                "if [ ! -f \(quotedPlistSrc) ] || [ -L \(quotedPlistSrc) ]; then echo \"Invalid watchdog plist source\" >&2; exit 1; fi",
                "for p in \(quotedScriptDst) \(quotedPlistDst); do if [ -L \"$p\" ]; then echo \"Refusing symlink target: $p\" >&2; exit 1; fi; done",
                "tmp_wd_sh=\"$(mktemp /usr/local/libexec/.macguard-watchdog.sh.XXXXXX)\"",
                "install -m 755 -o root -g wheel \(quotedScriptSrc) \"$tmp_wd_sh\" || { rm -f \"$tmp_wd_sh\"; exit 1; }",
                "mv -f \"$tmp_wd_sh\" \(quotedScriptDst) || { rm -f \"$tmp_wd_sh\"; exit 1; }",
                "tmp_wd_pl=\"$(mktemp /Library/LaunchDaemons/.io.github.macguard.watchdog.plist.XXXXXX)\"",
                "install -m 644 -o root -g wheel \(quotedPlistSrc) \"$tmp_wd_pl\" || { rm -f \"$tmp_wd_pl\"; exit 1; }",
                "mv -f \"$tmp_wd_pl\" \(quotedPlistDst) || { rm -f \"$tmp_wd_pl\"; exit 1; }",
                "if /bin/launchctl print \(watchdogTarget) >/dev/null 2>&1; then /bin/launchctl kickstart -k \(watchdogTarget) >/dev/null 2>&1 || true; fi"
            ])
        }

        if shouldSyncClamshell, let csPlistSrc = clamshellPlistSourcePath {
            let quotedPlistSrc = Self.shellQuote(csPlistSrc)
            let quotedPlistDst = Self.shellQuote(Self.installedClamshellPlistPath)
            let quotedLegacyScriptDst = Self.shellQuote(Self.installedClamshellScriptPath)

            lines.append(contentsOf: [
                "if [ ! -f \(quotedPlistSrc) ] || [ -L \(quotedPlistSrc) ]; then echo \"Invalid clamshell plist source\" >&2; exit 1; fi",
                "if [ -L \(quotedPlistDst) ]; then echo \"Refusing symlink target: \(Self.installedClamshellPlistPath)\" >&2; exit 1; fi",
                "tmp_cs_pl=\"$(mktemp /Library/LaunchDaemons/.io.github.macguard.clamshell.plist.XXXXXX)\"",
                "install -m 644 -o root -g wheel \(quotedPlistSrc) \"$tmp_cs_pl\" || { rm -f \"$tmp_cs_pl\"; exit 1; }",
                "mv -f \"$tmp_cs_pl\" \(quotedPlistDst) || { rm -f \"$tmp_cs_pl\"; exit 1; }",
                "rm -f \(quotedLegacyScriptDst)"
            ])
        }

        if shouldSyncClamshell || shouldSyncHelper {
            let clamshellTarget = Self.shellQuote("system/\(Self.clamshellDaemonLabel)")
            lines.append(
                "if /bin/launchctl print \(clamshellTarget) >/dev/null 2>&1; then /bin/launchctl kickstart -k \(clamshellTarget) >/dev/null 2>&1 || true; fi"
            )
        }

        if repairPermissionsOnly {
            let quotedWdScript = Self.shellQuote(Self.installedScriptPath)
            let quotedHelper = Self.shellQuote(Self.installedHelperPath)
            let quotedWdPlist = Self.shellQuote(Self.installedPlistPath)
            let quotedWdConf = Self.shellQuote(Self.installedConfigPath)
            let quotedCsPlist = Self.shellQuote(Self.installedClamshellPlistPath)
            let quotedWebhook = Self.shellQuote(Self.installedWebhookPath)
            let quotedHeartbeat = Self.shellQuote(Self.installedHeartbeatPath)
            lines.append(contentsOf: [
                "for d in '/usr/local/libexec' '/usr/local/etc'; do if [ -d \"$d\" ] && [ ! -L \"$d\" ]; then chmod o-w \"$d\"; fi; done",
                "for p in \(quotedWdScript) \(quotedHelper); do if [ -f \"$p\" ] && [ ! -L \"$p\" ]; then chown root:wheel \"$p\" && chmod 755 \"$p\"; fi; done",
                "for p in \(quotedWdPlist) \(quotedWdConf) \(quotedCsPlist); do if [ -f \"$p\" ] && [ ! -L \"$p\" ]; then chown root:wheel \"$p\" && chmod 644 \"$p\"; fi; done",
                "for p in \(quotedWebhook) \(quotedHeartbeat); do if [ -f \"$p\" ] && [ ! -L \"$p\" ]; then chown root:wheel \"$p\" && chmod 600 \"$p\"; fi; done"
            ])
        }

        lines.append("echo \"MACGUARD_DAEMON_SYNC=OK\"")
        return lines
    }

    internal static func buildResyncInstalledDaemonsScript(
        syncWatchdog: Bool,
        watchdogScriptSourcePath: String?,
        watchdogPlistSourcePath: String?,
        syncClamshell: Bool = false,
        clamshellPlistSourcePath: String? = nil,
        syncHelper: Bool = false,
        helperSourcePath: String? = nil,
        targetLogPath: String = GuardService.defaultLogPath,
        repairPermissionsOnly: Bool = false
    ) -> String {
        var lines = ["set -e"]
        lines.append(contentsOf: Self.buildResyncInstalledDaemonsScriptLines(
            syncWatchdog: syncWatchdog,
            watchdogScriptSourcePath: watchdogScriptSourcePath,
            watchdogPlistSourcePath: watchdogPlistSourcePath,
            syncClamshell: syncClamshell,
            clamshellPlistSourcePath: clamshellPlistSourcePath,
            syncHelper: syncHelper,
            helperSourcePath: helperSourcePath,
            targetLogPath: targetLogPath,
            repairPermissionsOnly: repairPermissionsOnly
        ))
        return lines.joined(separator: "\n")
    }

    /// Builds shell lines for 24x7 AC-only `pmset -c` hardening.
    ///
    /// - Strictly uses `pmset -c` (NEVER `pmset -a` and NEVER touches `-b` battery or `displaysleep`).
    /// - Applies extra flags individually with graceful per-flag fallback so an unsupported key on
    ///   a specific Mac model never blocks sibling flags, emitting `MACGUARD_PMSET_EXTRA=OK|FALLBACK`.
    internal static func buildHardenedACPowerScriptLines(
        includeAutoRestart: Bool,
        hardenStandby: Bool,
        hardenAutoPowerOff: Bool,
        hardenTTYs: Bool,
        hardenTCPKeepAlive: Bool
    ) -> [String] {
        var lines: [String] = [
            "/usr/bin/pmset -c sleep 0 disksleep 0 womp 1"
        ]
        if includeAutoRestart {
            lines.append("/usr/bin/pmset -c autorestart 1")
        }

        var extraFlags: [(key: String, value: String)] = []
        if hardenStandby {
            extraFlags.append(("standby", "0"))
        }
        if hardenAutoPowerOff {
            extraFlags.append(("autopoweroff", "0"))
        }
        if hardenTTYs {
            extraFlags.append(("ttyskeepawake", "1"))
        }
        if hardenTCPKeepAlive {
            extraFlags.append(("tcpkeepalive", "1"))
        }

        if extraFlags.isEmpty {
            lines.append("echo \"MACGUARD_PMSET_EXTRA=OK\"")
            return lines
        }

        lines.append("macguard_pmset_extra_ok=1")
        for flag in extraFlags {
            lines.append("/usr/bin/pmset -c \(flag.key) \(flag.value) 2>/dev/null || macguard_pmset_extra_ok=0")
        }
        lines.append("""
        if [ "$macguard_pmset_extra_ok" -eq 1 ]; then
          echo "MACGUARD_PMSET_EXTRA=OK"
        else
          echo "MACGUARD_PMSET_EXTRA=FALLBACK"
        fi
        """)
        return lines
    }

    internal static func buildHardenedACPowerScript(
        includeAutoRestart: Bool,
        hardenStandby: Bool,
        hardenAutoPowerOff: Bool,
        hardenTTYs: Bool,
        hardenTCPKeepAlive: Bool
    ) -> String {
        var lines = ["set -e"]
        lines.append(contentsOf: Self.buildHardenedACPowerScriptLines(
            includeAutoRestart: includeAutoRestart,
            hardenStandby: hardenStandby,
            hardenAutoPowerOff: hardenAutoPowerOff,
            hardenTTYs: hardenTTYs,
            hardenTCPKeepAlive: hardenTCPKeepAlive
        ))
        return lines.joined(separator: "\n")
    }
}

// MARK: - Private POSIX & Subprocess Helpers

private extension GuardService {
    enum LstatOutcome {
        case found(stat)
        case missing
        case error(Int32)

        var isPresent: Bool {
            if case .found = self {
                return true
            }
            return false
        }
    }

    struct ReadOnlyCommandResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    final class ReadOnlyDataBox: @unchecked Sendable {
        var data = Data()
    }

    static func lstatPath(_ path: String) -> LstatOutcome {
        var st = stat()
        if Darwin.lstat(path, &st) == 0 {
            return .found(st)
        }
        let code = Darwin.errno
        if code == ENOENT || code == ENOTDIR {
            return .missing
        }
        return .error(code)
    }

    static func formatOctalMode(_ mode: UInt16) -> String {
        String(format: "%04o", mode)
    }

    static func auditDirectoryMetadata(
        kind: HostArtifactKind,
        path: String,
        anomalies: inout [HostArtifactAnomaly]
    ) {
        switch Self.lstatPath(path) {
        case .missing:
            anomalies.append(HostArtifactAnomaly(
                kind: kind,
                path: path,
                anomaly: .directoryNotTraversable,
                detail: "Expected directory is missing"
            ))
        case .error(let code):
            anomalies.append(HostArtifactAnomaly(
                kind: kind,
                path: path,
                anomaly: .unreadableMetadata,
                detail: "lstat failed with errno \(code): \(String(cString: strerror(code)))"
            ))
        case .found(let st):
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                anomalies.append(HostArtifactAnomaly(
                    kind: kind,
                    path: path,
                    anomaly: .symlinkRefused,
                    detail: "Directory path must not be a symlink"
                ))
                return
            }
            if fileType != S_IFDIR {
                anomalies.append(HostArtifactAnomaly(
                    kind: kind,
                    path: path,
                    anomaly: .unexpectedFileType,
                    detail: "Expected directory at path"
                ))
                return
            }
            let perms = UInt16(st.st_mode & 0o7777)
            // Require world-readable & world-traversable (o+rx, e.g. 0755 or Homebrew 0775)
            // so non-root MacGuard.app can inspect installed artifacts.
            if (perms & 0o005) != 0o005 {
                anomalies.append(HostArtifactAnomaly(
                    kind: kind,
                    path: path,
                    anomaly: .directoryNotTraversable,
                    detail: "Directory is not world-traversable (mode \(Self.formatOctalMode(perms)), expected 0755)"
                ))
            }
            if (perms & 0o002) != 0 {
                anomalies.append(HostArtifactAnomaly(
                    kind: kind,
                    path: path,
                    anomaly: .invalidPermissions,
                    detail: "Directory is world-writable (mode \(Self.formatOctalMode(perms)))"
                ))
            }
        }
    }

    /// Audits a file's POSIX metadata strictly via `lstat` (never opens or reads file contents).
    /// Returns `true` when the path is a clean regular file safe for SHA-256 reading (for non-secret artifacts).
    @discardableResult
    static func auditRegularFileMetadata(
        kind: HostArtifactKind,
        path: String,
        statResult: LstatOutcome,
        expectedMode: UInt16,
        expectedUID: UInt32,
        expectedGID: UInt32,
        requiredWhenSectionActive: Bool,
        anomalies: inout [HostArtifactAnomaly]
    ) -> Bool {
        switch statResult {
        case .missing:
            if requiredWhenSectionActive {
                anomalies.append(HostArtifactAnomaly(
                    kind: kind,
                    path: path,
                    anomaly: .unreadableMetadata,
                    detail: "Required file is missing"
                ))
            }
            return false
        case .error(let code):
            anomalies.append(HostArtifactAnomaly(
                kind: kind,
                path: path,
                anomaly: .unreadableMetadata,
                detail: "lstat failed with errno \(code): \(String(cString: strerror(code)))"
            ))
            return false
        case .found(let st):
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                anomalies.append(HostArtifactAnomaly(
                    kind: kind,
                    path: path,
                    anomaly: .symlinkRefused,
                    detail: "Installed file must not be a symlink"
                ))
                return false
            }
            if fileType != S_IFREG {
                anomalies.append(HostArtifactAnomaly(
                    kind: kind,
                    path: path,
                    anomaly: .unexpectedFileType,
                    detail: "Expected regular file"
                ))
                return false
            }

            var clean = true
            if st.st_uid != expectedUID || st.st_gid != expectedGID {
                clean = false
                anomalies.append(HostArtifactAnomaly(
                    kind: kind,
                    path: path,
                    anomaly: .invalidOwnership,
                    detail: "Expected uid:gid \(expectedUID):\(expectedGID), found \(st.st_uid):\(st.st_gid)"
                ))
            }

            let perms = UInt16(st.st_mode & 0o7777)
            if perms != expectedMode {
                clean = false
                anomalies.append(HostArtifactAnomaly(
                    kind: kind,
                    path: path,
                    anomaly: .invalidPermissions,
                    detail: "Expected mode \(Self.formatOctalMode(expectedMode)), found \(Self.formatOctalMode(perms))"
                ))
            }
            return clean
        }
    }

    static func compareArtifactSHA256(
        kind: HostArtifactKind,
        installedPath: String,
        bundledPath: String?,
        installedStat: LstatOutcome,
        posixAllowsRead: Bool,
        drifted: inout [HostArtifactDrift]
    ) -> Bool {
        guard let bundledPath,
              let bundledHash = Self.sha256Hex(regularFileAtPath: bundledPath)
        else {
            return false
        }

        switch installedStat {
        case .missing:
            drifted.append(HostArtifactDrift(
                kind: kind,
                installedPath: installedPath,
                bundledSHA256: bundledHash,
                installedSHA256: nil
            ))
            return true
        case .error:
            return false
        case .found(let st):
            // Never read symlinks or non-regular files; those are already flagged as POSIX anomalies.
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                return false
            }
            guard let installedHash = Self.sha256Hex(regularFileAtPath: installedPath) else {
                // If POSIX metadata was clean yet file is unreadable, flag drift so resync can heal it.
                if posixAllowsRead {
                    drifted.append(HostArtifactDrift(
                        kind: kind,
                        installedPath: installedPath,
                        bundledSHA256: bundledHash,
                        installedSHA256: nil
                    ))
                    return true
                }
                return false
            }
            if installedHash != bundledHash {
                drifted.append(HostArtifactDrift(
                    kind: kind,
                    installedPath: installedPath,
                    bundledSHA256: bundledHash,
                    installedSHA256: installedHash
                ))
                return true
            }
            return false
        }
    }

    static func locateSyncBundledResource(filename: String) -> URL? {
        let fileManager = FileManager.default
        let fileURL = URL(fileURLWithPath: filename)
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension

        func find(in bundle: Bundle) -> URL? {
            let candidates: [URL?] = [
                bundle.url(forResource: stem, withExtension: ext, subdirectory: "Resources"),
                bundle.url(forResource: stem, withExtension: ext),
                bundle.resourceURL?.appendingPathComponent("Resources").appendingPathComponent(filename),
                bundle.resourceURL?.appendingPathComponent(filename)
            ]
            for candidate in candidates {
                if let candidate, fileManager.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
            return nil
        }

        if let found = find(in: Bundle.main) {
            return found
        }

        let resourceBundleName = "MacGuard_MacGuardCore.bundle"
        let nestedBundleURLs: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent(resourceBundleName),
            Bundle.main.bundleURL.appendingPathComponent(resourceBundleName)
        ]
        for bundleURL in nestedBundleURLs {
            if let bundleURL,
               let nestedBundle = Bundle(url: bundleURL),
               let found = find(in: nestedBundle)
            {
                return found
            }
        }

        if let found = find(in: Bundle(for: GuardService.self)) {
            return found
        }

        return find(in: Bundle.module)
    }

    static func isLaunchdSystemServiceLoaded(label: String) -> Bool {
        let result = Self.runReadOnlyCommand(
            executable: "/bin/launchctl",
            arguments: ["print", "system/\(label)"],
            timeout: 4.0
        )
        return Self.parseLaunchctlServiceEnabled(
            exitCode: result.exitCode,
            stdout: result.stdout,
            stderr: result.stderr
        ) == true
    }

    static func runReadOnlyCommand(
        executable: String,
        arguments: [String],
        timeout: TimeInterval = 5.0
    ) -> ReadOnlyCommandResult {
        let process = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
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
            return ReadOnlyCommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        let group = DispatchGroup()
        let stdoutBox = ReadOnlyDataBox()
        let stderrBox = ReadOnlyDataBox()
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
            return ReadOnlyCommandResult(
                exitCode: -124,
                stdout: stdout,
                stderr: stderr.isEmpty ? "Command timed out" : stderr
            )
        }
        return ReadOnlyCommandResult(
            exitCode: process.terminationStatus,
            stdout: stdout,
            stderr: stderr
        )
    }
}
