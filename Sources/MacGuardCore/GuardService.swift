import Darwin
import Foundation

/// Read-only inspection and privileged management layer for the MacGuard
/// LaunchDaemon, Spotlight indexing state, runaway processes, host power settings,
/// webhook configuration, and logs.
public final class GuardService: @unchecked Sendable {
    public static let shared = GuardService()

    public static let daemonLabel = "io.github.macguard.watchdog"
    public static let installedScriptPath = "/usr/local/libexec/macguard-watchdog.sh"
    public static let installedHelperPath = "/usr/local/libexec/macguard-helper"
    public static let installedConfigPath = "/usr/local/etc/macguard-watchdog.conf"
    public static let installedWebhookPath = "/usr/local/etc/macguard-watchdog.webhook"
    public static let installedPlistPath = "/Library/LaunchDaemons/io.github.macguard.watchdog.plist"
    public static let defaultLogPath = "/var/log/macguard-watchdog.log"

    public static let clamshellDaemonLabel = "io.github.macguard.clamshell"
    /// Legacy pre-v1.2 polling shell script path (removed automatically on upgrade/enable/uninstall).
    public static let installedClamshellScriptPath = "/usr/local/libexec/macguard-clamshell.sh"
    public static let installedClamshellPlistPath = "/Library/LaunchDaemons/io.github.macguard.clamshell.plist"

    // Pre-v1.0 legacy daemon paths cleaned up automatically during install/uninstall.
    private static let legacyDaemonLabel = "com.local.mac-daemon-watchdog"
    private static let legacyPlistPath = "/Library/LaunchDaemons/com.local.mac-daemon-watchdog.plist"
    private static let legacyScriptPath = "/usr/local/libexec/mac-daemon-watchdog.sh"
    private static let legacyConfigPath = "/usr/local/etc/mac-daemon-watchdog.conf"
    private static let legacyWebhookPath = "/usr/local/etc/mac-daemon-watchdog.webhook"

    public struct RunawaySample: Equatable, Sendable {
        public let pid: Int
        public let uid: Int
        public let cpuPercent: Double
        public let memoryMB: Int
        public let state: String
        public let name: String

        public init(pid: Int, uid: Int, cpuPercent: Double, memoryMB: Int, state: String, name: String) {
            self.pid = pid
            self.uid = uid
            self.cpuPercent = cpuPercent
            self.memoryMB = memoryMB
            self.state = state
            self.name = name
        }
    }

    private struct RunawayTrackEntry {
        let firstSeen: Date
        let hits: Int
    }

    private static let excludedRunawayProcessNames: Set<String> = [
        "fseventsd",
        "mds",
        "mds_stores",
        "kernel_task",
        "WindowServer",
        "WindowManager",
        "loginwindow",
        "Dock",
        "Finder",
        "SystemUIServer"
    ]

    private static let spotlightHelperNames: Set<String> = [
        "mdworker",
        "mdworker_shared",
        "mds_sync",
        "mdbulkimport",
        "mdimport",
        "mdwrite"
    ]

    private static let scriptResourceName = "macguard-watchdog.sh"
    private static let configResourceName = "macguard-watchdog.conf"
    private static let plistResourceName = "io.github.macguard.watchdog.plist"
    private static let clamshellPlistResourceName = "io.github.macguard.clamshell.plist"
    private static let resourceBundleName = "MacGuard_MacGuardCore.bundle"
    private static let bundledCLIExecutableName = "macguard-cli"
    private static let staticHostCacheTTL: TimeInterval = 300.0

    private static let swapUsedRegex = try? NSRegularExpression(
        pattern: #"used\s*=\s*([0-9]+(?:\.[0-9]+)?[BKMGTbkmgt]?)"#,
        options: [.caseInsensitive]
    )
    private static let swapTotalRegex = try? NSRegularExpression(
        pattern: #"total\s*=\s*([0-9]+(?:\.[0-9]+)?[BKMGTbkmgt]?)"#,
        options: [.caseInsensitive]
    )

    private struct CommandResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private struct CachedValue<T> {
        let value: T
        let fetchedAt: Date
    }

    private final class DataBox: @unchecked Sendable {
        var data = Data()
    }

    private let workQueue = DispatchQueue(
        label: "io.github.macguard.service",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let runawayLock = NSLock()
    private var highCPUTracker: [Int: RunawayTrackEntry] = [:]
    private var stuckTracker: [Int: RunawayTrackEntry] = [:]
    private let memoryLeakDetector = MemoryLeakDetector()

    private let hostCacheLock = NSLock()
    private var cachedHostPower: CachedValue<HostPowerStatus>?
    private var cachedSpotlightVolumes: CachedValue<[SpotlightVolume]>?
    private var cachedAPFSSnapshotCount: CachedValue<Int>?
    private var cachedArtifactAudit: CachedValue<HostArtifactAudit>?

    public init() {}

    /// Clears all TTL-cached static Host checks and artifact SHA-256 audits.
    /// Automatically called after every privileged host mutation.
    public func invalidateHostCaches() {
        self.hostCacheLock.lock()
        self.cachedHostPower = nil
        self.cachedSpotlightVolumes = nil
        self.cachedAPFSSnapshotCount = nil
        self.cachedArtifactAudit = nil
        self.hostCacheLock.unlock()
    }

    /// Locates the bundled headless `macguard-cli` executable inside `MacGuard.app/Contents/MacOS/macguard-cli`
    /// (checking `Bundle.main.executableURL`'s directory first, then `Bundle.main.bundleURL/Contents/MacOS/macguard-cli`).
    public static func locateBundledCLI() -> URL? {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(execDir.appendingPathComponent(Self.bundledCLIExecutableName))
        }
        candidates.append(
            Bundle.main.bundleURL
                .appendingPathComponent("Contents", isDirectory: true)
                .appendingPathComponent("MacOS", isDirectory: true)
                .appendingPathComponent(Self.bundledCLIExecutableName)
        )

        var seen = Set<String>()
        for candidate in candidates {
            let path = candidate.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            var st = stat()
            if Darwin.lstat(path, &st) == 0,
               (st.st_mode & S_IFMT) == S_IFREG,
               fileManager.isExecutableFile(atPath: path)
            {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    // MARK: - Read-Only Inspection

    public func collectSnapshot(
        includeSpotlightAndLogs: Bool = true,
        includeRecentLogs: Bool? = nil,
        includeHostPower: Bool? = nil,
        includeArtifactAudit: Bool = true,
        forceFresh: Bool = false,
        processSamples: [MemoryProcessSample]? = nil
    ) -> GuardStatusSnapshot {
        let now = Date()
        let fileManager = FileManager.default
        let daemonInstalled = fileManager.fileExists(atPath: Self.installedScriptPath)
            && fileManager.fileExists(atPath: Self.installedPlistPath)
        // Deduplicate `launchctl print` calls: query each system LaunchDaemon label ONCE per snapshot.
        let watchdogLoaded = self.isSystemServiceLoaded(label: Self.daemonLabel)
        let clamshellLoaded = self.isSystemServiceLoaded(label: Self.clamshellDaemonLabel)

        let artifactAudit = self.resolveArtifactAudit(
            includeAudit: includeArtifactAudit,
            watchdogLoaded: watchdogLoaded,
            clamshellLoaded: clamshellLoaded,
            forceFresh: forceFresh,
            now: now
        )
        let daemonNeedsUpdate = daemonInstalled && (artifactAudit.watchdogNeedsSync || artifactAudit.helperNeedsSync)
        let legacyDaemonDetected = fileManager.fileExists(atPath: Self.legacyPlistPath)
            || fileManager.fileExists(atPath: Self.legacyScriptPath)
        let config = self.readConfig()
        let daemons = self.readDaemonMetrics(config: config)
        let runawayProcesses = self.readRunawayProcesses(config: config, processSamples: processSamples)
        let spotlightVolumes = includeSpotlightAndLogs
            ? self.resolveSpotlightVolumes(forceFresh: forceFresh, now: now)
            : []
        let logPath = GuardConfig.sanitizedLogFilePath(config.logFile)
        let shouldReadLogs = includeRecentLogs ?? includeSpotlightAndLogs
        let recentLogs = shouldReadLogs ? self.readRecentLogs(logPath: logPath, limit: 15) : []
        let shouldIncludeHostPower = includeHostPower ?? includeSpotlightAndLogs
        let hostPower = shouldIncludeHostPower
            ? self.resolveHostPowerStatus(clamshellLoaded: clamshellLoaded, forceFresh: forceFresh, now: now)
            : .unknown
        let webhookConfiguredOnHost = fileManager.fileExists(atPath: Self.installedWebhookPath)
        let heartbeatConfiguredOnHost = self.isHeartbeatConfiguredOnHost()
        let apfsSnapshotCount = includeSpotlightAndLogs
            ? self.resolveAPFSLocalSnapshotCount(forceFresh: forceFresh, now: now)
            : 0

        return GuardStatusSnapshot(
            timestamp: now,
            daemonInstalled: daemonInstalled,
            daemonLoaded: watchdogLoaded,
            daemonNeedsUpdate: daemonNeedsUpdate,
            legacyDaemonDetected: legacyDaemonDetected,
            daemons: daemons,
            runawayProcesses: runawayProcesses,
            spotlightVolumes: spotlightVolumes,
            recentLogs: recentLogs,
            config: config,
            hostPower: hostPower,
            webhookConfiguredOnHost: webhookConfiguredOnHost,
            heartbeatConfiguredOnHost: heartbeatConfiguredOnHost,
            apfsLocalSnapshotCount: apfsSnapshotCount,
            artifactAudit: artifactAudit
        )
    }

    public func readConfig() -> GuardConfig {
        if let content = try? String(contentsOfFile: Self.installedConfigPath, encoding: .utf8) {
            return Self.parseConfig(content: content)
        }
        if let bundledURL = self.locateBundledResource(filename: Self.configResourceName),
           let content = try? String(contentsOf: bundledURL, encoding: .utf8)
        {
            return Self.parseConfig(content: content)
        }
        return .defaults
    }

    public func readRecentLogs(logPath: String = GuardService.defaultLogPath, limit: Int = 15) -> [GuardLogEntry] {
        guard limit > 0 else { return [] }
        let fileURL = URL(fileURLWithPath: logPath)
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
            return []
        }

        let content: String
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }

            let fileSize = try handle.seekToEnd()
            let maxTailBytes: UInt64 = 131_072
            let offset: UInt64 = fileSize > maxTailBytes ? (fileSize - maxTailBytes) : 0
            try handle.seek(toOffset: offset)

            var data = (try handle.readToEnd()) ?? Data()
            if offset > 0, let firstNewline = data.firstIndex(of: 0x0A) {
                data = Data(data[data.index(after: firstNewline)...])
            }
            content = String(decoding: data, as: UTF8.self)
        } catch {
            return []
        }

        let parsed = content
            .split(whereSeparator: \.isNewline)
            .enumerated()
            .compactMap { index, rawLine in
                Self.parseLogLine(String(rawLine), idPrefix: "\(index)")
            }

        return Array(parsed.suffix(limit).reversed())
    }

    public func readSpotlightVolumes() -> [SpotlightVolume] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeIsLocalKey,
            .volumeIsReadOnlyKey
        ]
        let mountedURLs = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) ?? []

        var seenPaths = Set<String>()
        var candidates: [(name: String, path: String, isSystem: Bool)] = []

        // Always include the root system volume "/" (Sealed System Volume reports volumeIsReadOnly == true on macOS 10.15+).
        let rootURL = URL(fileURLWithPath: "/")
        let rootValues = try? rootURL.resourceValues(forKeys: [.volumeNameKey])
        let rootName = (rootValues?.volumeName).flatMap { $0.isEmpty ? nil : $0 } ?? "Macintosh HD"
        candidates.append((name: rootName, path: "/", isSystem: true))
        seenPaths.insert("/")

        var externalCandidates: [(name: String, path: String, isSystem: Bool)] = []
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
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsLocal == true,
                  values.volumeIsReadOnly != true
            else {
                continue
            }
            let volumeName = (values.volumeName).flatMap { $0.isEmpty ? nil : $0 } ?? url.lastPathComponent
            externalCandidates.append((name: volumeName, path: standardizedPath, isSystem: false))
        }

        externalCandidates.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        candidates.append(contentsOf: externalCandidates)

        return candidates.map { candidate in
            let result = self.runCommand(
                executable: "/usr/bin/mdutil",
                arguments: ["-s", "--", candidate.path],
                timeout: 5.0
            )
            let combined = [result.stdout, result.stderr]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            let state = Self.parseSpotlightState(output: combined)
            return SpotlightVolume(
                name: candidate.name,
                path: candidate.path,
                state: state,
                isSystemVolume: candidate.isSystem
            )
        }
    }

    // MARK: - Privileged & Management Actions

    internal static func buildEnsureTraversableDirectoriesLines(
        directories: [String],
        symlinkGuardDirectories: [String],
        repairDirectories: [String]
    ) -> [String] {
        var uniqueCreateDirs: [String] = []
        for dir in directories where !dir.isEmpty && !uniqueCreateDirs.contains(dir) {
            uniqueCreateDirs.append(dir)
        }
        var uniqueGuardDirs: [String] = []
        for dir in symlinkGuardDirectories where !dir.isEmpty && !uniqueGuardDirs.contains(dir) {
            uniqueGuardDirs.append(dir)
        }
        var uniqueRepairDirs: [String] = []
        for dir in repairDirectories where !dir.isEmpty && dir != "/" && !uniqueRepairDirs.contains(dir) {
            uniqueRepairDirs.append(dir)
        }

        // Create/repair shared system directories under umask 022 so non-root MacGuard.app
        // can stat installed script/config/webhook paths, then switch to umask 077 before
        // creating temporary staging files or secret credentials.
        var lines: [String] = ["umask 022"]
        if !uniqueGuardDirs.isEmpty {
            let quotedGuards = uniqueGuardDirs.map(Self.shellQuote).joined(separator: " ")
            lines.append("for d in \(quotedGuards); do if [ -L \"$d\" ]; then echo \"Refusing symlink directory: $d\" >&2; exit 1; fi; done")
        }
        if !uniqueCreateDirs.isEmpty {
            let quotedCreates = uniqueCreateDirs.map(Self.shellQuote).joined(separator: " ")
            lines.append("mkdir -p \(quotedCreates)")
        }
        if !uniqueRepairDirs.isEmpty {
            let quotedRepairs = uniqueRepairDirs.map(Self.shellQuote).joined(separator: " ")
            lines.append("for d in \(quotedRepairs); do if [ -d \"$d\" ] && [ ! -L \"$d\" ]; then chmod a+rX \"$d\"; fi; done")
        }
        lines.append("umask 077")
        return lines
    }

    /// Builds atomic installation lines for `/usr/local/libexec/macguard-helper` (`0755 root:wheel`)
    /// staged via `mktemp` + `install` + `mv -f`, refusing symlinks on source and destination.
    /// Root LaunchDaemons NEVER execute `/Applications/MacGuard.app/...` directly.
    internal static func buildInstallHelperLines(helperSourcePath: String) -> [String] {
        let quotedSrc = Self.shellQuote(helperSourcePath)
        let quotedDst = Self.shellQuote(Self.installedHelperPath)
        return [
            "if [ ! -f \(quotedSrc) ] || [ -L \(quotedSrc) ]; then echo \"Invalid helper binary source\" >&2; exit 1; fi",
            "if [ -L \(quotedDst) ]; then echo \"Refusing symlink target: \(Self.installedHelperPath)\" >&2; exit 1; fi",
            "tmp_helper=\"$(mktemp /usr/local/libexec/.macguard-helper.XXXXXX)\"",
            "install -m 755 -o root -g wheel \(quotedSrc) \"$tmp_helper\" || { rm -f \"$tmp_helper\"; exit 1; }",
            "mv -f \"$tmp_helper\" \(quotedDst) || { rm -f \"$tmp_helper\"; exit 1; }"
        ]
    }

    internal static func buildInstallDaemonScriptLines(
        scriptSourcePath: String,
        plistSourcePath: String,
        helperSourcePath: String? = nil,
        defaultConfigContent: String,
        overwriteExistingConfig: Bool,
        targetLogPath: String,
        runNow: Bool,
        language: String
    ) -> [String] {
        let logDirPath = URL(fileURLWithPath: targetLogPath).deletingLastPathComponent().path
        let serviceTarget = "system/\(Self.daemonLabel)"
        let legacyServiceTarget = "system/\(Self.legacyDaemonLabel)"
        let quotedConfDst = Self.shellQuote(Self.installedConfigPath)
        let quotedScriptDst = Self.shellQuote(Self.installedScriptPath)
        let quotedPlistDst = Self.shellQuote(Self.installedPlistPath)
        let quotedLogPath = Self.shellQuote(targetLogPath)
        let heredocMarker = "MACGUARD_CONF_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"

        var lines: [String] = [
            // Cleanly retire any pre-v1.0 legacy daemon before bootstrapping io.github.macguard.watchdog.
            "/bin/launchctl bootout \(Self.shellQuote(legacyServiceTarget)) 2>/dev/null || true",
            "/bin/launchctl disable \(Self.shellQuote(legacyServiceTarget)) 2>/dev/null || true",
            "rm -f \(Self.shellQuote(Self.legacyPlistPath)) \(Self.shellQuote(Self.legacyScriptPath))",
            "rm -rf /var/run/mac-daemon-watchdog /var/tmp/mac-daemon-watchdog",
            "/bin/launchctl bootout \(Self.shellQuote(serviceTarget)) 2>/dev/null || true"
        ]

        lines.append(contentsOf: Self.buildEnsureTraversableDirectoriesLines(
            directories: ["/usr/local/libexec", "/usr/local/etc", "/Library/LaunchDaemons", logDirPath],
            symlinkGuardDirectories: ["/usr/local/libexec", "/usr/local/etc"],
            repairDirectories: ["/usr/local", "/usr/local/libexec", "/usr/local/etc", logDirPath]
        ))

        lines.append(contentsOf: [
            "for p in \(quotedScriptDst) \(quotedConfDst) \(quotedPlistDst) \(quotedLogPath); do if [ -L \"$p\" ]; then echo \"Refusing symlink target: $p\" >&2; exit 1; fi; done",
            "install -m 755 -o root -g wheel \(Self.shellQuote(scriptSourcePath)) \(quotedScriptDst)"
        ])

        // Install root-owned `/usr/local/libexec/macguard-helper` BEFORE `--now` so
        // `macguard-watchdog.sh` immediately uses `<5ms` `libproc` instead of 1.06s `top`.
        if let helperSourcePath, !helperSourcePath.isEmpty {
            lines.append(contentsOf: Self.buildInstallHelperLines(helperSourcePath: helperSourcePath))
        }

        let writeConfigSnippet = """
        tmp_conf="$(mktemp /usr/local/etc/.macguard-watchdog.XXXXXX)"
        cat <<'\(heredocMarker)' > "$tmp_conf"
        \(defaultConfigContent)\(heredocMarker)
        chown root:wheel "$tmp_conf" && chmod 644 "$tmp_conf"
        mv -f "$tmp_conf" \(quotedConfDst)
        """

        if overwriteExistingConfig {
            lines.append(writeConfigSnippet)
        } else {
            lines.append(
                "if [ ! -f \(quotedConfDst) ]; then\n\(writeConfigSnippet)\nelse\nchown root:wheel \(quotedConfDst) && chmod 644 \(quotedConfDst)\nfi"
            )
        }

        lines.append(
            "install -m 644 -o root -g wheel \(Self.shellQuote(plistSourcePath)) \(quotedPlistDst)"
        )
        lines.append(
            "touch \(quotedLogPath) && chown root:wheel \(quotedLogPath) && chmod 644 \(quotedLogPath)"
        )

        // Execute --now BEFORE bootstrapping launchd to prevent RunAtLoad from racing on run.lock.
        if runNow {
            let langArg = GuardConfig.sanitizedLanguage(language)
            lines.append("/bin/bash \(quotedScriptDst) --now --lang \(langArg)")
        }

        lines.append("/bin/launchctl bootout \(Self.shellQuote(serviceTarget)) 2>/dev/null || true")
        // Enable BEFORE bootstrap so re-installing after uninstall (which calls disable) always succeeds.
        lines.append("/bin/launchctl enable \(Self.shellQuote(serviceTarget))")
        lines.append("/bin/launchctl bootstrap system \(quotedPlistDst)")

        return lines
    }

    internal static func buildInstallDaemonScript(
        scriptSourcePath: String,
        plistSourcePath: String,
        helperSourcePath: String? = nil,
        defaultConfigContent: String,
        overwriteExistingConfig: Bool,
        targetLogPath: String,
        runNow: Bool,
        language: String
    ) -> String {
        var lines = ["set -e"]
        lines.append(contentsOf: Self.buildInstallDaemonScriptLines(
            scriptSourcePath: scriptSourcePath,
            plistSourcePath: plistSourcePath,
            helperSourcePath: helperSourcePath,
            defaultConfigContent: defaultConfigContent,
            overwriteExistingConfig: overwriteExistingConfig,
            targetLogPath: targetLogPath,
            runNow: runNow,
            language: language
        ))
        return lines.joined(separator: "\n")
    }

    internal static func buildSaveConfigScript(serializedConfig: String) -> String {
        let quotedConfDst = Self.shellQuote(Self.installedConfigPath)
        let heredocMarker = "MACGUARD_CONF_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"

        var lines: [String] = ["set -e"]
        lines.append(contentsOf: Self.buildEnsureTraversableDirectoriesLines(
            directories: ["/usr/local/etc"],
            symlinkGuardDirectories: ["/usr/local/etc"],
            repairDirectories: ["/usr/local", "/usr/local/etc"]
        ))
        lines.append(contentsOf: [
            "if [ -L \(quotedConfDst) ]; then echo \"Refusing symlink target: \(Self.installedConfigPath)\" >&2; exit 1; fi",
            "tmp_conf=\"$(mktemp /usr/local/etc/.macguard-watchdog.XXXXXX)\"",
            "cat <<'\(heredocMarker)' > \"$tmp_conf\"\n\(serializedConfig)\(heredocMarker)",
            "chown root:wheel \"$tmp_conf\" && chmod 644 \"$tmp_conf\"",
            "mv -f \"$tmp_conf\" \(quotedConfDst)"
        ])
        return lines.joined(separator: "\n")
    }

    internal static func buildSaveWebhookScript(stagingFilePath: String) -> String {
        let quotedSrc = Self.shellQuote(stagingFilePath)
        let quotedWebhookDst = Self.shellQuote(Self.installedWebhookPath)

        var lines: [String] = ["set -e"]
        lines.append(contentsOf: Self.buildEnsureTraversableDirectoriesLines(
            directories: ["/usr/local/etc"],
            symlinkGuardDirectories: ["/usr/local/etc"],
            repairDirectories: ["/usr/local", "/usr/local/etc"]
        ))
        lines.append(contentsOf: [
            "if [ ! -f \(quotedSrc) ] || [ -L \(quotedSrc) ]; then echo \"Invalid staging webhook file\" >&2; exit 1; fi",
            "if [ -L \(quotedWebhookDst) ]; then echo \"Refusing symlink target: \(Self.installedWebhookPath)\" >&2; exit 1; fi",
            "tmp_wh=\"$(mktemp /usr/local/etc/.macguard-watchdog-webhook.XXXXXX)\"",
            "trap 'rm -f \"$tmp_wh\"' EXIT",
            "install -m 600 -o root -g wheel \(quotedSrc) \"$tmp_wh\"",
            "mv -f \"$tmp_wh\" \(quotedWebhookDst)",
            "trap - EXIT"
        ])
        return lines.joined(separator: "\n")
    }

    public func installOrUpdateDaemon(config: GuardConfig? = nil, runNow: Bool = true) async throws -> String {
        try await self.runOffMain {
            let scriptURL = try self.requireBundledResource(filename: Self.scriptResourceName)
            let plistURL = try self.requireBundledResource(filename: Self.plistResourceName)
            let helperURL = Self.locateBundledCLI()

            let defaultConfigContent: String
            if let config {
                defaultConfigContent = config.serialize() + "\n"
            } else {
                let defaultConfigURL = try self.requireBundledResource(filename: Self.configResourceName)
                defaultConfigContent = (try? String(contentsOf: defaultConfigURL, encoding: .utf8))
                    ?? (GuardConfig.defaults.serialize() + "\n")
            }

            let targetLogPath = GuardConfig.sanitizedLogFilePath(config?.logFile ?? Self.defaultLogPath)
            let script = Self.buildInstallDaemonScript(
                scriptSourcePath: scriptURL.path,
                plistSourcePath: plistURL.path,
                helperSourcePath: helperURL?.path,
                defaultConfigContent: defaultConfigContent,
                overwriteExistingConfig: (config != nil),
                targetLogPath: targetLogPath,
                runNow: runNow,
                language: config?.language ?? "en"
            )
            let output = try self.runPrivilegedShellScript(script)
            self.invalidateHostCaches()
            return output
        }
    }

    internal static func buildUninstallDaemonScript() -> String {
        let serviceTarget = "system/\(Self.daemonLabel)"
        let clamshellTarget = "system/\(Self.clamshellDaemonLabel)"
        let legacyServiceTarget = "system/\(Self.legacyDaemonLabel)"
        let lines: [String] = [
            "set -e",
            "/usr/bin/pmset -a disablesleep 0 2>/dev/null || true",
            "/bin/launchctl bootout \(Self.shellQuote(clamshellTarget)) 2>/dev/null || true",
            "/bin/launchctl disable \(Self.shellQuote(clamshellTarget)) 2>/dev/null || true",
            "/bin/launchctl bootout \(Self.shellQuote(serviceTarget)) 2>/dev/null || true",
            "/bin/launchctl disable \(Self.shellQuote(serviceTarget)) 2>/dev/null || true",
            "/bin/launchctl bootout \(Self.shellQuote(legacyServiceTarget)) 2>/dev/null || true",
            "/bin/launchctl disable \(Self.shellQuote(legacyServiceTarget)) 2>/dev/null || true",
            "rm -f \(Self.shellQuote(Self.installedClamshellPlistPath)) \(Self.shellQuote(Self.installedClamshellScriptPath)) \(Self.shellQuote(Self.installedHelperPath)) /var/log/macguard-clamshell.stdout.log /var/log/macguard-clamshell.stderr.log",
            "rm -f \(Self.shellQuote(Self.installedPlistPath))",
            "rm -f \(Self.shellQuote(Self.installedScriptPath))",
            "rm -f \(Self.shellQuote(Self.installedConfigPath))",
            "rm -f \(Self.shellQuote(Self.installedWebhookPath))",
            "rm -f \(Self.shellQuote(Self.installedHeartbeatPath))",
            "rm -f \(Self.shellQuote(Self.legacyPlistPath)) \(Self.shellQuote(Self.legacyScriptPath)) \(Self.shellQuote(Self.legacyConfigPath)) \(Self.shellQuote(Self.legacyWebhookPath))",
            "rm -f \(Self.shellQuote(NativeProcessInspector.defaultStatePath))",
            "if [ -L '/usr/local/bin/macguard' ]; then mg_cli_target=\"$(/usr/bin/readlink '/usr/local/bin/macguard' 2>/dev/null || true)\"; case \"$mg_cli_target\" in /Applications/MacGuard.app/*) rm -f '/usr/local/bin/macguard' ;; esac; fi",
            "rm -rf /var/run/macguard-watchdog /var/run/mac-daemon-watchdog /var/tmp/mac-daemon-watchdog"
        ]
        return lines.joined(separator: "\n")
    }

    public func uninstallDaemon() async throws -> String {
        try await self.runOffMain {
            let script = Self.buildUninstallDaemonScript()
            let output = try self.runPrivilegedShellScript(script)
            self.invalidateHostCaches()
            return output
        }
    }

    /// Atomically resyncs installed watchdog/clamshell scripts, plists, and `/usr/local/libexec/macguard-helper`
    /// from bundled resources and/or repairs POSIX directory/file permissions without touching `.webhook`,
    /// `.heartbeat`, or `.conf`.
    public func resyncInstalledDaemons(
        syncWatchdog: Bool,
        syncClamshell: Bool,
        syncHelper: Bool = false,
        repairPermissionsOnly: Bool = false,
        logPath: String? = nil
    ) async throws -> String {
        try await self.runOffMain {
            let wdScriptPath = syncWatchdog ? try self.requireBundledResource(filename: Self.scriptResourceName).path : nil
            let wdPlistPath = syncWatchdog ? try self.requireBundledResource(filename: Self.plistResourceName).path : nil
            let csPlistPath = syncClamshell ? try self.requireBundledResource(filename: Self.clamshellPlistResourceName).path : nil
            let helperPath: String?
            if syncHelper || syncClamshell {
                helperPath = try self.requireBundledCLI().path
            } else if syncWatchdog {
                helperPath = Self.locateBundledCLI()?.path
            } else {
                helperPath = nil
            }
            let targetLogPath = GuardConfig.sanitizedLogFilePath(logPath ?? Self.defaultLogPath)

            let script = Self.buildResyncInstalledDaemonsScript(
                syncWatchdog: syncWatchdog,
                watchdogScriptSourcePath: wdScriptPath,
                watchdogPlistSourcePath: wdPlistPath,
                syncClamshell: syncClamshell,
                clamshellPlistSourcePath: csPlistPath,
                syncHelper: syncHelper || syncClamshell || (syncWatchdog && helperPath != nil),
                helperSourcePath: helperPath,
                targetLogPath: targetLogPath,
                repairPermissionsOnly: repairPermissionsOnly
            )
            let output = try self.runPrivilegedShellScript(script)
            self.invalidateHostCaches()
            return output
        }
    }

    public func saveConfig(_ config: GuardConfig) async throws -> String {
        try await self.runOffMain {
            let script = Self.buildSaveConfigScript(serializedConfig: config.serialize() + "\n")
            let output = try self.runPrivilegedShellScript(script)
            self.invalidateHostCaches()
            return output
        }
    }

    public func runCleanupNow(language: String = "en") async throws -> String {
        try await self.runOffMain {
            let scriptPath: String
            if FileManager.default.fileExists(atPath: Self.installedScriptPath) {
                scriptPath = Self.installedScriptPath
            } else {
                scriptPath = try self.requireBundledResource(filename: Self.scriptResourceName).path
            }

            let safeLang = GuardConfig.sanitizedLanguage(language)
            let command = "/bin/bash \(Self.shellQuote(scriptPath)) --now --lang \(safeLang)"
            let output = try self.runPrivilegedShellScript(command)
            return output
        }
    }

    public func sendTestSavedWebhook(language: String = "en") async throws -> String {
        try await self.runOffMain {
            let scriptPath: String
            if FileManager.default.fileExists(atPath: Self.installedScriptPath) {
                scriptPath = Self.installedScriptPath
            } else {
                scriptPath = try self.requireBundledResource(filename: Self.scriptResourceName).path
            }

            let safeLang = GuardConfig.sanitizedLanguage(language)
            let command = "/bin/bash \(Self.shellQuote(scriptPath)) --test-webhook --lang \(safeLang)"
            return try self.runPrivilegedShellScript(command)
        }
    }

    public func sendTestNotification(
        title: String = "MacGuard Watchdog",
        subtitle: String = "Notifications Active",
        body: String = "MacGuard will notify you here after automatic daemon cleanup or host alerts."
    ) async throws {
        try await self.runOffMain {
            let result = self.runCommand(
                executable: "/usr/bin/osascript",
                arguments: [
                    "-e", "on run argv",
                    "-e", "display notification (item 3 of argv) with title (item 1 of argv) subtitle (item 2 of argv)",
                    "-e", "end run",
                    "--",
                    title,
                    subtitle,
                    body
                ]
            )
            if result.exitCode != 0 {
                let message = [result.stderr, result.stdout]
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw GuardActionError.executionFailed(message.isEmpty ? "Failed to deliver desktop notification" : message)
            }
        }
    }

    public func setSpotlight(enabled: Bool, forVolumePath path: String) async throws -> String {
        try await self.runOffMain {
            let validPath = try Self.validateVolumePath(path)
            let flag = enabled ? "on" : "off"
            let command = "/usr/bin/mdutil -i \(flag) -- \(Self.shellQuote(validPath))"
            let output = try self.runPrivilegedShellScript(command)
            self.invalidateHostCaches()
            return output
        }
    }

    public func eraseSpotlightIndex(forVolumePath path: String) async throws -> String {
        try await self.runOffMain {
            let validPath = try Self.validateVolumePath(path)
            let command = "/usr/bin/mdutil -E -- \(Self.shellQuote(validPath))"
            let output = try self.runPrivilegedShellScript(command)
            self.invalidateHostCaches()
            return output
        }
    }

    public func setAutoRestartOnPowerLoss(enabled: Bool) async throws -> String {
        try await self.runOffMain {
            let value = enabled ? "1" : "0"
            let command = "/usr/bin/pmset -a autorestart \(value)"
            let output = try self.runPrivilegedShellScript(command)
            self.invalidateHostCaches()
            return output
        }
    }

    /// Applies recommended 24/7 AC-only power settings (`sleep 0`, `disksleep 0`, `womp 1`,
    /// optional `standby 0` / `autopoweroff 0` / `ttyskeepawake 1` / `tcpkeepalive 1`,
    /// plus `autorestart 1` on desktop Macs that support it). Leaves Battery Power untouched.
    public func applyHost24x7ACPowerProfile(
        includeAutoRestart: Bool,
        hardenStandby: Bool = false,
        hardenAutoPowerOff: Bool = false,
        hardenTTYs: Bool = false,
        hardenTCPKeepAlive: Bool = false
    ) async throws -> String {
        try await self.runOffMain {
            let script = Self.buildHardenedACPowerScript(
                includeAutoRestart: includeAutoRestart,
                hardenStandby: hardenStandby,
                hardenAutoPowerOff: hardenAutoPowerOff,
                hardenTTYs: hardenTTYs,
                hardenTCPKeepAlive: hardenTCPKeepAlive
            )
            let output = try self.runPrivilegedShellScript(script)
            self.invalidateHostCaches()
            return output
        }
    }

    internal static func buildSetAutoOSUpdateRestartScript(enabled: Bool) -> String {
        let boolArg = enabled ? "true" : "false"
        let expectedPattern = enabled ? "1|true|TRUE|yes|YES" : "0|false|FALSE|no|NO"
        return [
            "set -e",
            "managed=\"$(/usr/bin/defaults read '/Library/Managed Preferences/com.apple.SoftwareUpdate' AutomaticallyInstallMacOSUpdates 2>/dev/null || true)\"",
            "if [ -n \"$managed\" ]; then case \"$managed\" in \(expectedPattern)) ;; *) echo \"Managed by MDM profile\" >&2; exit 1 ;; esac; fi",
            "/usr/bin/defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool \(boolArg)",
            "actual=\"$(/usr/bin/defaults read /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates 2>/dev/null || true)\"",
            "case \"$actual\" in \(expectedPattern)) ;; *) echo \"Preference did not update (may be restricted by MDM or macOS)\" >&2; exit 1 ;; esac"
        ].joined(separator: "\n")
    }

    /// Toggles `AutomaticallyInstallMacOSUpdates` in system Software Update preferences while
    /// preserving update checks and background security responses.
    public func setAutoOSUpdateRestart(enabled: Bool) async throws -> String {
        try await self.runOffMain {
            let script = Self.buildSetAutoOSUpdateRestartScript(enabled: enabled)
            let output = try self.runPrivilegedShellScript(script)
            self.invalidateHostCaches()
            return output
        }
    }

    internal static func buildEnableClosedDisplayScriptLines(
        helperSourcePath: String,
        plistSourcePath: String,
        targetLogPath: String
    ) -> [String] {
        let serviceTarget = "system/\(Self.clamshellDaemonLabel)"
        let quotedPlistDst = Self.shellQuote(Self.installedClamshellPlistPath)
        let quotedLegacyScriptDst = Self.shellQuote(Self.installedClamshellScriptPath)
        let quotedLogPath = Self.shellQuote(targetLogPath)
        let logDirPath = URL(fileURLWithPath: targetLogPath).deletingLastPathComponent().path

        var lines: [String] = [
            "/bin/launchctl bootout \(Self.shellQuote(serviceTarget)) 2>/dev/null || true"
        ]
        lines.append(contentsOf: Self.buildEnsureTraversableDirectoriesLines(
            directories: ["/usr/local/libexec", "/usr/local/etc", "/Library/LaunchDaemons", logDirPath],
            symlinkGuardDirectories: ["/usr/local/libexec", "/usr/local/etc"],
            repairDirectories: ["/usr/local", "/usr/local/libexec", "/usr/local/etc", logDirPath]
        ))
        lines.append("for p in \(quotedPlistDst) \(quotedLogPath); do if [ -L \"$p\" ]; then echo \"Refusing symlink target: $p\" >&2; exit 1; fi; done")
        lines.append(contentsOf: Self.buildInstallHelperLines(helperSourcePath: helperSourcePath))
        lines.append("install -m 644 -o root -g wheel \(Self.shellQuote(plistSourcePath)) \(quotedPlistDst)")
        // Clean up obsolete pre-v1.2 polling bash script if upgrading from v1.1.x.
        lines.append("rm -f \(quotedLegacyScriptDst)")
        lines.append("touch \(quotedLogPath) && chown root:wheel \(quotedLogPath) && chmod 644 \(quotedLogPath)")
        lines.append("/usr/bin/pmset -a disablesleep 1")
        lines.append("if ! /usr/sbin/ioreg -r -c IOPMrootDomain -d 1 2>/dev/null | /usr/bin/grep -qi '\"SleepDisabled\"[[:space:]]*=[[:space:]]*Yes'; then echo 'Failed to verify SleepDisabled=Yes' >&2; exit 1; fi")
        lines.append("/bin/launchctl enable \(Self.shellQuote(serviceTarget))")
        lines.append("/bin/launchctl bootstrap system \(quotedPlistDst)")
        return lines
    }

    internal static func buildSetClosedDisplayModeScript(
        enabled: Bool,
        helperSourcePath: String?,
        plistSourcePath: String?,
        targetLogPath: String
    ) -> String {
        let serviceTarget = "system/\(Self.clamshellDaemonLabel)"
        let quotedLegacyScriptDst = Self.shellQuote(Self.installedClamshellScriptPath)
        let quotedPlistDst = Self.shellQuote(Self.installedClamshellPlistPath)

        if !enabled {
            return [
                "set -e",
                "/usr/bin/pmset -a disablesleep 0",
                "/bin/launchctl bootout \(Self.shellQuote(serviceTarget)) 2>/dev/null || true",
                "/bin/launchctl disable \(Self.shellQuote(serviceTarget)) 2>/dev/null || true",
                "rm -f \(quotedPlistDst) \(quotedLegacyScriptDst) /var/log/macguard-clamshell.stdout.log /var/log/macguard-clamshell.stderr.log",
                "if /usr/sbin/ioreg -r -c IOPMrootDomain -d 1 2>/dev/null | /usr/bin/grep -qi '\"SleepDisabled\"[[:space:]]*=[[:space:]]*Yes'; then echo 'Failed to restore normal sleep (disablesleep 0)' >&2; exit 1; fi"
            ].joined(separator: "\n")
        }

        var lines: [String] = [
            "set -e",
            "if ! /usr/bin/pmset -g batt 2>/dev/null | /usr/bin/head -n 1 | /usr/bin/grep -q \"'AC Power'\"; then echo 'AC power is required to enable Closed-Display Mode' >&2; exit 1; fi"
        ]
        if let helperSourcePath, let plistSourcePath {
            lines.append(contentsOf: Self.buildEnableClosedDisplayScriptLines(
                helperSourcePath: helperSourcePath,
                plistSourcePath: plistSourcePath,
                targetLogPath: targetLogPath
            ))
        }
        return lines.joined(separator: "\n")
    }

    /// Enables or disables Closed-Display Mode (`pmset -a disablesleep 1/0`) paired with the
    /// event-driven `io.github.macguard.clamshell` root safety guard (`/usr/local/libexec/macguard-helper clamshell-guard`)
    /// that automatically restores normal sleep in `<10ms` on AC unplug, critical battery drain, or severe thermal throttling.
    public func setClosedDisplayMode(enabled: Bool, logPath: String? = nil) async throws -> String {
        try await self.runOffMain {
            let targetLogPath = GuardConfig.sanitizedLogFilePath(logPath ?? Self.defaultLogPath)
            let helperSourcePath: String?
            let plistSourcePath: String?
            if enabled {
                helperSourcePath = try self.requireBundledCLI().path
                plistSourcePath = try self.requireBundledResource(filename: Self.clamshellPlistResourceName).path
            } else {
                helperSourcePath = nil
                plistSourcePath = nil
            }
            let script = Self.buildSetClosedDisplayModeScript(
                enabled: enabled,
                helperSourcePath: helperSourcePath,
                plistSourcePath: plistSourcePath,
                targetLogPath: targetLogPath
            )
            let output = try self.runPrivilegedShellScript(script)
            self.invalidateHostCaches()
            return output
        }
    }

    public struct Host24x7ApplyResult: Equatable, Sendable {
        public let autoUpdateDisabled: Bool
        public let autoUpdateNeedsManualFallback: Bool
        public let closedDisplayEnabled: Bool
        public let closedDisplaySkippedUnplugged: Bool
        public let pmsetExtraFallback: Bool
        public let daemonResynced: Bool

        public init(
            autoUpdateDisabled: Bool,
            autoUpdateNeedsManualFallback: Bool,
            closedDisplayEnabled: Bool = false,
            closedDisplaySkippedUnplugged: Bool = false,
            pmsetExtraFallback: Bool = false,
            daemonResynced: Bool = false
        ) {
            self.autoUpdateDisabled = autoUpdateDisabled
            self.autoUpdateNeedsManualFallback = autoUpdateNeedsManualFallback
            self.closedDisplayEnabled = closedDisplayEnabled
            self.closedDisplaySkippedUnplugged = closedDisplaySkippedUnplugged
            self.pmsetExtraFallback = pmsetExtraFallback
            self.daemonResynced = daemonResynced
        }
    }

    internal static func buildApplyAllHost24x7Script(
        applyACPower: Bool,
        includeAutoRestart: Bool,
        hardenStandby: Bool = false,
        hardenAutoPowerOff: Bool = false,
        hardenTTYs: Bool = false,
        hardenTCPKeepAlive: Bool = false,
        installDaemon: Bool,
        scriptSourcePath: String?,
        plistSourcePath: String?,
        helperSourcePath: String? = nil,
        defaultConfigContent: String?,
        overwriteExistingConfig: Bool,
        targetLogPath: String,
        language: String,
        disableAutoUpdate: Bool,
        enableClosedDisplay: Bool = false,
        clamshellPlistSourcePath: String? = nil,
        resyncInstalledDaemons: Bool = false,
        resyncWatchdog: Bool = false,
        resyncClamshell: Bool = false,
        resyncHelper: Bool = false,
        repairPermissionsOnly: Bool = false
    ) -> String {
        var lines: [String] = ["set -e"]

        if applyACPower {
            lines.append(contentsOf: Self.buildHardenedACPowerScriptLines(
                includeAutoRestart: includeAutoRestart,
                hardenStandby: hardenStandby,
                hardenAutoPowerOff: hardenAutoPowerOff,
                hardenTTYs: hardenTTYs,
                hardenTCPKeepAlive: hardenTCPKeepAlive
            ))
        }

        if installDaemon,
           let scriptSourcePath,
           let plistSourcePath,
           let defaultConfigContent
        {
            lines.append(contentsOf: Self.buildInstallDaemonScriptLines(
                scriptSourcePath: scriptSourcePath,
                plistSourcePath: plistSourcePath,
                helperSourcePath: helperSourcePath,
                defaultConfigContent: defaultConfigContent,
                overwriteExistingConfig: overwriteExistingConfig,
                targetLogPath: targetLogPath,
                runNow: true,
                language: language
            ))
        }

        if resyncInstalledDaemons {
            let effectiveSyncWatchdog = resyncWatchdog && !installDaemon
            let effectiveSyncClamshell = resyncClamshell && !enableClosedDisplay
            let helperAlreadyInstalled = installDaemon && (helperSourcePath?.isEmpty == false)
            let effectiveSyncHelper = (resyncHelper || effectiveSyncClamshell) && !helperAlreadyInstalled && !enableClosedDisplay
            if effectiveSyncWatchdog || effectiveSyncClamshell || effectiveSyncHelper || repairPermissionsOnly {
                lines.append(contentsOf: Self.buildResyncInstalledDaemonsScriptLines(
                    syncWatchdog: effectiveSyncWatchdog,
                    watchdogScriptSourcePath: effectiveSyncWatchdog ? scriptSourcePath : nil,
                    watchdogPlistSourcePath: effectiveSyncWatchdog ? plistSourcePath : nil,
                    syncClamshell: effectiveSyncClamshell,
                    clamshellPlistSourcePath: effectiveSyncClamshell ? clamshellPlistSourcePath : nil,
                    syncHelper: effectiveSyncHelper,
                    helperSourcePath: (effectiveSyncHelper || effectiveSyncWatchdog) ? helperSourcePath : nil,
                    targetLogPath: targetLogPath,
                    repairPermissionsOnly: repairPermissionsOnly
                ))
            }
        }

        if disableAutoUpdate {
            lines.append("""
            if (
              managed="$(/usr/bin/defaults read '/Library/Managed Preferences/com.apple.SoftwareUpdate' AutomaticallyInstallMacOSUpdates 2>/dev/null || true)"
              if [ -n "$managed" ]; then
                case "$managed" in 0|false|FALSE|no|NO) ;; *) exit 1 ;; esac
              fi
              /usr/bin/defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false
              actual="$(/usr/bin/defaults read /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates 2>/dev/null || true)"
              case "$actual" in 0|false|FALSE|no|NO) ;; *) exit 1 ;; esac
            ); then
              echo "MACGUARD_AUTO_UPDATE=OK"
            else
              echo "MACGUARD_AUTO_UPDATE=FALLBACK"
            fi
            """)
        }

        if enableClosedDisplay,
           let helperSourcePath,
           let clamshellPlistSourcePath
        {
            let enableLines = Self.buildEnableClosedDisplayScriptLines(
                helperSourcePath: helperSourcePath,
                plistSourcePath: clamshellPlistSourcePath,
                targetLogPath: targetLogPath
            ).joined(separator: "\n")
            lines.append("""
            if /usr/bin/pmset -g batt 2>/dev/null | /usr/bin/head -n 1 | /usr/bin/grep -q "'AC Power'"; then
            \(enableLines)
              echo "MACGUARD_CLOSED_DISPLAY=OK"
            else
              echo "MACGUARD_CLOSED_DISPLAY=NEEDS_AC"
            fi
            """)
        }

        return lines.joined(separator: "\n")
    }

    /// Executes all pending privileged 24/7 host readiness fixes (AC power policy & hardening,
    /// watchdog install/update, daemon script/helper/POSIX sync, disabling automatic macOS update reboots,
    /// and Closed-Display Mode on plugged-in MacBooks) in a single admin authorization prompt.
    public func applyAllHost24x7Readiness(
        applyACPower: Bool,
        includeAutoRestart: Bool,
        hardenStandby: Bool = false,
        hardenAutoPowerOff: Bool = false,
        hardenTTYs: Bool = false,
        hardenTCPKeepAlive: Bool = false,
        installDaemon: Bool,
        config: GuardConfig?,
        disableAutoUpdate: Bool,
        enableClosedDisplay: Bool = false,
        resyncInstalledDaemons: Bool = false,
        resyncWatchdog: Bool = false,
        resyncClamshell: Bool = false,
        resyncHelper: Bool = false,
        repairPermissionsOnly: Bool = false
    ) async throws -> Host24x7ApplyResult {
        guard applyACPower || installDaemon || disableAutoUpdate || enableClosedDisplay || resyncInstalledDaemons else {
            return Host24x7ApplyResult(
                autoUpdateDisabled: false,
                autoUpdateNeedsManualFallback: false,
                closedDisplayEnabled: false,
                closedDisplaySkippedUnplugged: false,
                pmsetExtraFallback: false,
                daemonResynced: false
            )
        }

        return try await self.runOffMain {
            var scriptSourcePath: String?
            var plistSourcePath: String?
            var defaultConfigContent: String?
            var clamshellPlistSourcePath: String?
            var helperSourcePath: String?

            let needWatchdogResources = installDaemon || (resyncInstalledDaemons && resyncWatchdog)
            if needWatchdogResources {
                scriptSourcePath = try self.requireBundledResource(filename: Self.scriptResourceName).path
                plistSourcePath = try self.requireBundledResource(filename: Self.plistResourceName).path
            }
            if installDaemon {
                if let config {
                    defaultConfigContent = config.serialize() + "\n"
                } else {
                    let defaultConfigURL = try self.requireBundledResource(filename: Self.configResourceName)
                    defaultConfigContent = (try? String(contentsOf: defaultConfigURL, encoding: .utf8))
                        ?? (GuardConfig.defaults.serialize() + "\n")
                }
            }

            let needClamshellResources = enableClosedDisplay || (resyncInstalledDaemons && resyncClamshell)
            if needClamshellResources {
                clamshellPlistSourcePath = try self.requireBundledResource(filename: Self.clamshellPlistResourceName).path
            }

            if enableClosedDisplay || (resyncInstalledDaemons && (resyncHelper || resyncClamshell)) {
                helperSourcePath = try self.requireBundledCLI().path
            } else if needWatchdogResources {
                helperSourcePath = Self.locateBundledCLI()?.path
            }

            let targetLogPath = GuardConfig.sanitizedLogFilePath(config?.logFile ?? Self.defaultLogPath)
            let script = Self.buildApplyAllHost24x7Script(
                applyACPower: applyACPower,
                includeAutoRestart: includeAutoRestart,
                hardenStandby: hardenStandby,
                hardenAutoPowerOff: hardenAutoPowerOff,
                hardenTTYs: hardenTTYs,
                hardenTCPKeepAlive: hardenTCPKeepAlive,
                installDaemon: installDaemon,
                scriptSourcePath: scriptSourcePath,
                plistSourcePath: plistSourcePath,
                helperSourcePath: helperSourcePath,
                defaultConfigContent: defaultConfigContent,
                overwriteExistingConfig: (config != nil),
                targetLogPath: targetLogPath,
                language: config?.language ?? "en",
                disableAutoUpdate: disableAutoUpdate,
                enableClosedDisplay: enableClosedDisplay,
                clamshellPlistSourcePath: clamshellPlistSourcePath,
                resyncInstalledDaemons: resyncInstalledDaemons,
                resyncWatchdog: resyncWatchdog,
                resyncClamshell: resyncClamshell,
                resyncHelper: resyncHelper,
                repairPermissionsOnly: repairPermissionsOnly
            )
            let output = try self.runPrivilegedShellScript(script)
            self.invalidateHostCaches()
            let outputLines = output
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }

            let autoUpdateOK = outputLines.contains("MACGUARD_AUTO_UPDATE=OK")
            let autoUpdateFallback = disableAutoUpdate && !autoUpdateOK
            let closedDisplayOK = outputLines.contains("MACGUARD_CLOSED_DISPLAY=OK")
            let closedDisplayNeedsAC = enableClosedDisplay && outputLines.contains("MACGUARD_CLOSED_DISPLAY=NEEDS_AC")
            let pmsetExtraFallback = applyACPower && outputLines.contains("MACGUARD_PMSET_EXTRA=FALLBACK")
            let daemonResynced = outputLines.contains("MACGUARD_DAEMON_SYNC=OK")
            return Host24x7ApplyResult(
                autoUpdateDisabled: autoUpdateOK,
                autoUpdateNeedsManualFallback: autoUpdateFallback,
                closedDisplayEnabled: closedDisplayOK,
                closedDisplaySkippedUnplugged: closedDisplayNeedsAC,
                pmsetExtraFallback: pmsetExtraFallback,
                daemonResynced: daemonResynced
            )
        }
    }

    /// Safely thins purgeable APFS local Time Machine snapshots on `/` without touching user files.
    public func thinAPFSSnapshots(reclaimBytes: UInt64 = 20_000_000_000) async throws -> String {
        try await self.runOffMain {
            let safeBytes = max(1_000_000_000, min(reclaimBytes, 500_000_000_000))
            let command = "/usr/bin/tmutil thinlocalsnapshots / \(safeBytes) 4"
            let output = try self.runPrivilegedShellScript(command)
            self.invalidateHostCaches()
            return output
        }
    }

    public func terminateUserProcess(pid: Int) async throws {
        try await self.runOffMain {
            let selfPID = Int(getpid())
            guard pid > 1, pid != selfPID, pid <= Int(pid_t.max) else {
                throw GuardActionError.invalidInput("Refusing to terminate protected or invalid PID \(pid)")
            }

            let currentUID = Int(getuid())
            guard let initialIdentity = self.readProcessIdentity(pid: pid) else {
                throw GuardActionError.executionFailed("Process (PID \(pid)) no longer exists")
            }
            guard initialIdentity.uid == currentUID else {
                throw GuardActionError.invalidInput("Only processes owned by the current user can be terminated (PID \(pid))")
            }

            let targetPID = pid_t(pid)
            if kill(targetPID, SIGTERM) != 0 {
                if errno == ESRCH {
                    return
                }
                let reason = String(cString: strerror(errno))
                throw GuardActionError.executionFailed("Failed to send SIGTERM to PID \(pid): \(reason)")
            }

            // Wait up to 1.5s for graceful exit before escalating to SIGKILL.
            for _ in 0..<15 {
                Thread.sleep(forTimeInterval: 0.1)
                if kill(targetPID, 0) != 0 && errno == ESRCH {
                    return
                }
            }

            if kill(targetPID, 0) == 0 {
                // Re-verify both UID and process start time before SIGKILL to guard against same-user PID reuse.
                if let recheckIdentity = self.readProcessIdentity(pid: pid),
                   recheckIdentity.uid == currentUID,
                   recheckIdentity.lstart == initialIdentity.lstart
                {
                    if kill(targetPID, SIGKILL) != 0 && errno != ESRCH {
                        let reason = String(cString: strerror(errno))
                        throw GuardActionError.executionFailed("Failed to send SIGKILL to PID \(pid): \(reason)")
                    }
                }
            }
        }
    }

    public func saveWebhookSettings(_ settings: WebhookSettings) async throws -> String {
        try await self.runOffMain {
            let trimmedURL = settings.url.trimmingCharacters(in: .whitespacesAndNewlines)
            let quotedWebhookDst = Self.shellQuote(Self.installedWebhookPath)

            if !settings.enabled || trimmedURL.isEmpty {
                let lines: [String] = [
                    "set -e",
                    "rm -f \(quotedWebhookDst)"
                ]
                let output = try self.runPrivilegedShellScript(lines.joined(separator: "\n"))
                self.invalidateHostCaches()
                return output
            }

            let validURL = try WebhookNotifier.validateURL(settings.url)
            let payloadContent = """
            WEBHOOK_PROVIDER=\(settings.provider.rawValue)
            WEBHOOK_URL=\(validURL.absoluteString)
            """ + "\n"

            // Stage secret in a user-private 0700 directory / 0600 file so the URL never appears in `sh -c` argv.
            let fileManager = FileManager.default
            let stagingDir = fileManager.temporaryDirectory
                .appendingPathComponent("macguard-wh-\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(
                at: stagingDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            defer {
                try? fileManager.removeItem(at: stagingDir)
            }

            let stagingFile = stagingDir.appendingPathComponent("webhook.conf")
            let created = fileManager.createFile(
                atPath: stagingFile.path,
                contents: Data(payloadContent.utf8),
                attributes: [.posixPermissions: 0o600]
            )
            guard created else {
                throw GuardActionError.executionFailed("Failed to create staging file for webhook credentials")
            }

            let script = Self.buildSaveWebhookScript(stagingFilePath: stagingFile.path)
            let output = try self.runPrivilegedShellScript(script)
            self.invalidateHostCaches()
            return output
        }
    }

    public static func validateVolumePath(_ rawPath: String) throws -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\0"),
              !trimmed.contains("\n"),
              !trimmed.contains("\r"),
              !trimmed.hasPrefix("-")
        else {
            throw GuardActionError.invalidInput("Invalid volume path")
        }
        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        guard standardized == "/" || (standardized.hasPrefix("/Volumes/") && standardized.count > "/Volumes/".count) else {
            throw GuardActionError.invalidInput("Only the root volume (/) or volumes under /Volumes/ are allowed")
        }
        return standardized
    }

    public func existingLogFileURL(logPath: String? = nil) -> URL? {
        let resolvedPath = GuardConfig.sanitizedLogFilePath(logPath ?? Self.defaultLogPath)
        let fileURL = URL(fileURLWithPath: resolvedPath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return fileURL
    }

    // MARK: - Static Parsing & Escaping Helpers

    public static func shellQuote(_ value: String) -> String {
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func appleScriptEscape(_ value: String) -> String {
        return value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
    }

    public static func parseConfig(content: String) -> GuardConfig {
        var config = GuardConfig.defaults

        for rawLine in content.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            if line.hasPrefix("export ") {
                line = String(line.dropFirst("export ".count)).trimmingCharacters(in: .whitespaces)
            }
            guard let eqIndex = line.firstIndex(of: "=") else {
                continue
            }

            let key = String(line[..<eqIndex]).trimmingCharacters(in: .whitespaces)
            let rawValue = String(line[line.index(after: eqIndex)...]).trimmingCharacters(in: .whitespaces)
            let value = Self.unquoteConfigValue(rawValue)

            switch key {
            case "FSEVENTSD_MAX_MB":
                if let parsed = Int(value), parsed >= 0 { config.fseventsdMaxMB = parsed }
            case "MDS_MAX_MB":
                if let parsed = Int(value), parsed >= 0 { config.mdsMaxMB = parsed }
            case "MDS_STORES_MAX_MB":
                if let parsed = Int(value), parsed >= 0 { config.mdsStoresMaxMB = parsed }
            case "RECHECK_DELAY_SECONDS":
                if let parsed = Int(value), parsed >= 0 { config.recheckDelaySeconds = parsed }
            case "COOLDOWN_SECONDS":
                if let parsed = Int(value), parsed >= 0 { config.cooldownSeconds = parsed }
            case "SWAP_WARN_MB":
                if let parsed = Int(value), parsed >= 0 { config.swapWarnMB = parsed }
            case "SWAP_WARN_COOLDOWN_SECONDS":
                if let parsed = Int(value), parsed >= 0 { config.swapWarnCooldownSeconds = parsed }
            case "DISK_WARN_FREE_GB":
                if let parsed = Int(value), parsed >= 0 { config.diskWarnFreeGB = parsed }
            case "ENABLE_NOTIFICATION":
                switch value.lowercased() {
                case "1", "true", "yes":
                    config.enableNotification = true
                case "0", "false", "no":
                    config.enableNotification = false
                default:
                    break
                }
            case "NOTIFY_ON_BOOT":
                switch value.lowercased() {
                case "1", "true", "yes":
                    config.notifyOnBoot = true
                case "0", "false", "no":
                    config.notifyOnBoot = false
                default:
                    break
                }
            case "LANGUAGE":
                config.language = GuardConfig.sanitizedLanguage(value)
            case "LOG_FILE":
                if !value.isEmpty { config.logFile = value }
            case "LOG_MAX_BYTES":
                if let parsed = Int(value), parsed >= 0 { config.logMaxBytes = parsed }
            default:
                break
            }
        }

        return config
    }

    public static func parseLogLine(_ line: String, idPrefix: String? = nil) -> GuardLogEntry? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("["),
              let closeBracket = trimmed.firstIndex(of: "]")
        else {
            return nil
        }

        let timestampStart = trimmed.index(after: trimmed.startIndex)
        let timestamp = String(trimmed[timestampStart..<closeBracket]).trimmingCharacters(in: .whitespaces)
        guard !timestamp.isEmpty else {
            return nil
        }

        let bodyStart = trimmed.index(after: closeBracket)
        let body = String(trimmed[bodyStart...]).trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else {
            return nil
        }

        let makeID: (String, String) -> String = { level, message in
            if let idPrefix {
                return "\(idPrefix)|\(timestamp)|\(level)|\(message)"
            }
            return "\(timestamp)|\(level)|\(message)"
        }

        if let colonIndex = body.firstIndex(of: ":") {
            let candidateLevel = String(body[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            let startsWithUpperASCII = candidateLevel.first.map { $0.isASCII && $0.isUppercase } ?? false
            let isLevelToken = startsWithUpperASCII
                && candidateLevel.count <= 16
                && candidateLevel.allSatisfy { ch in
                    ch.isASCII && (ch.isUppercase || ch.isNumber || ch == "-" || ch == "_")
                }

            if isLevelToken {
                let messageStart = body.index(after: colonIndex)
                let message = String(body[messageStart...]).trimmingCharacters(in: .whitespaces)
                return GuardLogEntry(
                    id: makeID(candidateLevel, message),
                    timestamp: timestamp,
                    level: candidateLevel,
                    message: message
                )
            }
        }

        return GuardLogEntry(
            id: makeID("INFO", body),
            timestamp: timestamp,
            level: "INFO",
            message: body
        )
    }

    public static func parseSpotlightState(output: String) -> SpotlightState {
        let lower = output.lowercased()
        if lower.contains("enabling")
            || lower.contains("disabling")
            || lower.contains("scanning")
            || lower.contains("rebuilding")
        {
            return .transitioning
        }
        if lower.contains("indexing disabled")
            || lower.contains("searching disabled")
            || lower.contains("indexing is disabled")
            || lower.contains("server is disabled")
            || lower.contains("no index")
        {
            return .disabled
        }
        if lower.contains("indexing enabled")
            || lower.contains("searching enabled")
            || lower.contains("indexing is enabled")
        {
            return .enabled
        }
        return .unknown
    }

    public static func parseSwapUsageMB(sysctlOutput: String) -> (used: Int, total: Int) {
        let nsText = sysctlOutput as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        func extractMB(using regex: NSRegularExpression?) -> Int {
            guard let match = regex?.firstMatch(in: sysctlOutput, options: [], range: fullRange),
                  match.numberOfRanges >= 2
            else {
                return 0
            }
            let valueRange = match.range(at: 1)
            guard valueRange.location != NSNotFound else {
                return 0
            }
            let token = nsText.substring(with: valueRange)
            return ByteFormatting.parseMemoryStringToMB(token)
        }

        return (
            used: extractMB(using: Self.swapUsedRegex),
            total: extractMB(using: Self.swapTotalRegex)
        )
    }

    public static func parseAutoRestart(pmsetOutput: String) -> Bool? {
        return Self.parseHostPower(pmsetOutput: pmsetOutput).autoRestartOnPowerLoss
    }

    public static func parseHostPower(
        pmsetOutput: String,
        fileVaultOutput: String? = nil,
        autoOSUpdateOutput: String? = nil,
        sleepDisabledOutput: String? = nil,
        closedDisplayGuardLoaded: Bool = false,
        remoteAccess: RemoteAccessStatus = .unknown
    ) -> HostPowerStatus {
        var inACPowerSection = false
        var autoRestart: Bool? = nil
        var acSleep: Int? = nil
        var acDiskSleep: Int? = nil
        var acWomp: Bool? = nil
        var acPowerNap: Bool? = nil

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
            let val = String(tokens[1])

            switch key {
            case "autorestart":
                if val == "1" { autoRestart = true }
                else if val == "0" { autoRestart = false }
            case "sleep":
                if let minutes = Int(val), minutes >= 0 { acSleep = minutes }
            case "disksleep":
                if let minutes = Int(val), minutes >= 0 { acDiskSleep = minutes }
            case "womp":
                if val == "1" { acWomp = true }
                else if val == "0" { acWomp = false }
            case "powernap":
                if val == "1" { acPowerNap = true }
                else if val == "0" { acPowerNap = false }
            default:
                break
            }
        }

        let fileVault = fileVaultOutput.flatMap(Self.parseFileVaultStatus)
        let autoUpdate = autoOSUpdateOutput.flatMap(Self.parseAutoOSUpdateRestart)
        let sleepDisabled = sleepDisabledOutput.map(Self.parseSleepDisabled) ?? false
        let acHardening = Self.parseACPowerHardening(pmsetOutput: pmsetOutput)

        return HostPowerStatus(
            autoRestartOnPowerLoss: autoRestart,
            acSleepMinutes: acSleep,
            acDiskSleepMinutes: acDiskSleep,
            acWakeOnNetwork: acWomp,
            acPowerNap: acPowerNap,
            fileVaultEnabled: fileVault,
            autoOSUpdateRestart: autoUpdate,
            closedDisplaySleepDisabled: sleepDisabled,
            closedDisplayGuardLoaded: closedDisplayGuardLoaded,
            acHardening: acHardening,
            remoteAccess: remoteAccess
        )
    }

    public static func parseSleepDisabled(_ output: String) -> Bool {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let lower = trimmed.lowercased()
            guard lower.contains("sleepdisabled") else { continue }
            if let eq = lower.firstIndex(of: "=") {
                let rhs = lower[lower.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                return rhs == "yes" || rhs == "1" || rhs == "true"
            }
            let tokens = lower.split(whereSeparator: \.isWhitespace)
            if tokens.count >= 2, tokens[0] == "sleepdisabled" {
                return tokens[1] == "1" || tokens[1] == "yes" || tokens[1] == "true"
            }
        }
        return false
    }

    public static func parseFileVaultStatus(_ output: String) -> Bool? {
        let lower = output.lowercased()
        if lower.contains("filevault is on") { return true }
        if lower.contains("filevault is off") { return false }
        return nil
    }

    public static func parseAutoOSUpdateRestart(_ output: String) -> Bool? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "1", "true", "yes": return true
        case "0", "false", "no": return false
        default: return nil
        }
    }

    public static func parseAPFSSnapshotCount(_ output: String) -> Int {
        var count = 0
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("com.apple.") {
                count += 1
            }
        }
        return count
    }

    // MARK: - Private Helpers

    private func resolveArtifactAudit(
        includeAudit: Bool,
        watchdogLoaded: Bool,
        clamshellLoaded: Bool,
        forceFresh: Bool,
        now: Date
    ) -> HostArtifactAudit {
        self.hostCacheLock.lock()
        let cached = self.cachedArtifactAudit
        self.hostCacheLock.unlock()

        if !includeAudit {
            return cached?.value ?? .notInstalled
        }

        if !forceFresh,
           let cached,
           now.timeIntervalSince(cached.fetchedAt) < Self.staticHostCacheTTL
        {
            return cached.value
        }

        let fresh = self.auditHostArtifacts(
            watchdogLoaded: watchdogLoaded,
            clamshellLoaded: clamshellLoaded
        )
        self.hostCacheLock.lock()
        self.cachedArtifactAudit = CachedValue(value: fresh, fetchedAt: now)
        self.hostCacheLock.unlock()
        return fresh
    }

    private func resolveSpotlightVolumes(forceFresh: Bool, now: Date) -> [SpotlightVolume] {
        if !forceFresh {
            self.hostCacheLock.lock()
            let cached = self.cachedSpotlightVolumes
            self.hostCacheLock.unlock()
            if let cached, now.timeIntervalSince(cached.fetchedAt) < Self.staticHostCacheTTL {
                return cached.value
            }
        }

        let fresh = self.readSpotlightVolumes()
        self.hostCacheLock.lock()
        self.cachedSpotlightVolumes = CachedValue(value: fresh, fetchedAt: now)
        self.hostCacheLock.unlock()
        return fresh
    }

    private func resolveAPFSLocalSnapshotCount(forceFresh: Bool, now: Date) -> Int {
        if !forceFresh {
            self.hostCacheLock.lock()
            let cached = self.cachedAPFSSnapshotCount
            self.hostCacheLock.unlock()
            if let cached, now.timeIntervalSince(cached.fetchedAt) < Self.staticHostCacheTTL {
                return cached.value
            }
        }

        let fresh = self.readAPFSLocalSnapshotCount()
        self.hostCacheLock.lock()
        self.cachedAPFSSnapshotCount = CachedValue(value: fresh, fetchedAt: now)
        self.hostCacheLock.unlock()
        return fresh
    }

    private func resolveHostPowerStatus(
        clamshellLoaded: Bool,
        forceFresh: Bool,
        now: Date
    ) -> HostPowerStatus {
        if !forceFresh {
            self.hostCacheLock.lock()
            let cached = self.cachedHostPower
            self.hostCacheLock.unlock()
            if let cached, now.timeIntervalSince(cached.fetchedAt) < Self.staticHostCacheTTL {
                // Keep live IOKit `SleepDisabled` (<0.1ms) and `clamshellLoaded` fresh even on TTL hit.
                let liveSleepDisabled = NativeProcessInspector.readSleepDisabledViaIOKit()
                    ?? cached.value.closedDisplaySleepDisabled
                if liveSleepDisabled == cached.value.closedDisplaySleepDisabled
                    && clamshellLoaded == cached.value.closedDisplayGuardLoaded
                {
                    return cached.value
                }
                return HostPowerStatus(
                    autoRestartOnPowerLoss: cached.value.autoRestartOnPowerLoss,
                    acSleepMinutes: cached.value.acSleepMinutes,
                    acDiskSleepMinutes: cached.value.acDiskSleepMinutes,
                    acWakeOnNetwork: cached.value.acWakeOnNetwork,
                    acPowerNap: cached.value.acPowerNap,
                    fileVaultEnabled: cached.value.fileVaultEnabled,
                    autoOSUpdateRestart: cached.value.autoOSUpdateRestart,
                    closedDisplaySleepDisabled: liveSleepDisabled,
                    closedDisplayGuardLoaded: clamshellLoaded,
                    acHardening: cached.value.acHardening,
                    remoteAccess: cached.value.remoteAccess
                )
            }
        }

        let fresh = self.readHostPowerStatus(clamshellLoaded: clamshellLoaded)
        self.hostCacheLock.lock()
        self.cachedHostPower = CachedValue(value: fresh, fetchedAt: now)
        self.hostCacheLock.unlock()
        return fresh
    }

    private func readHostPowerStatus(clamshellLoaded: Bool) -> HostPowerStatus {
        let pmsetResult = self.runCommand(
            executable: "/usr/bin/pmset",
            arguments: ["-g", "custom"],
            timeout: 5.0
        )
        let fvResult = self.runCommand(
            executable: "/usr/bin/fdesetup",
            arguments: ["status"],
            timeout: 4.0
        )
        let pmsetOut = pmsetResult.exitCode == 0 ? pmsetResult.stdout : ""
        let fvOut = fvResult.exitCode == 0 ? fvResult.stdout : nil
        // Zero-subprocess native readers replacing `/usr/bin/defaults read` and `/usr/sbin/ioreg`.
        let autoUpdateNative = NativeProcessInspector.readAutoOSUpdateRestartNative()
        let sleepDisabledNative = NativeProcessInspector.readSleepDisabledViaIOKit() ?? false
        let remoteAccess = self.readRemoteAccessStatus()

        let parsed = Self.parseHostPower(
            pmsetOutput: pmsetOut,
            fileVaultOutput: fvOut,
            autoOSUpdateOutput: nil,
            sleepDisabledOutput: nil,
            closedDisplayGuardLoaded: clamshellLoaded,
            remoteAccess: remoteAccess
        )
        return HostPowerStatus(
            autoRestartOnPowerLoss: parsed.autoRestartOnPowerLoss,
            acSleepMinutes: parsed.acSleepMinutes,
            acDiskSleepMinutes: parsed.acDiskSleepMinutes,
            acWakeOnNetwork: parsed.acWakeOnNetwork,
            acPowerNap: parsed.acPowerNap,
            fileVaultEnabled: parsed.fileVaultEnabled,
            autoOSUpdateRestart: autoUpdateNative,
            closedDisplaySleepDisabled: sleepDisabledNative,
            closedDisplayGuardLoaded: clamshellLoaded,
            acHardening: parsed.acHardening,
            remoteAccess: remoteAccess
        )
    }

    private func readAPFSLocalSnapshotCount() -> Int {
        let result = self.runCommand(
            executable: "/usr/bin/tmutil",
            arguments: ["listlocalsnapshots", "/"],
            timeout: 5.0
        )
        guard result.exitCode == 0 else { return 0 }
        return Self.parseAPFSSnapshotCount(result.stdout)
    }

    private func readProcessIdentity(pid: Int) -> (uid: Int, lstart: String)? {
        let result = self.runCommand(
            executable: "/bin/ps",
            arguments: ["-p", String(pid), "-o", "uid=,lstart="],
            environment: ["LC_ALL": "C"],
            timeout: 3.0
        )
        let trimmed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.exitCode == 0, !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard parts.count == 2, let uid = Int(parts[0]) else { return nil }
        let lstart = String(parts[1]).trimmingCharacters(in: .whitespaces)
        guard !lstart.isEmpty else { return nil }
        return (uid: uid, lstart: lstart)
    }

    private func readCurrentSwapUsedMB() -> Int {
        var swapUsage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swapUsage, &size, nil, 0) == 0 {
            return max(0, Int((Double(swapUsage.xsu_used) / 1_048_576.0).rounded()))
        }
        return 0
    }

    private func readRunawayProcesses(
        config: GuardConfig = .defaults,
        processSamples: [MemoryProcessSample]? = nil
    ) -> [RunawayProcess] {
        let memorySamples = processSamples ?? MemoryPressureMonitor.readProcessSamples()
        guard !memorySamples.isEmpty else {
            return []
        }

        let selfPID = Int(getpid())
        let now = Date()
        var cpuStuckRows: [RunawaySample] = []
        cpuStuckRows.reserveCapacity(memorySamples.count)

        for sample in memorySamples {
            guard sample.pid > 1, sample.pid != selfPID else {
                continue
            }
            if !Self.excludedRunawayProcessNames.contains(sample.name) {
                cpuStuckRows.append(RunawaySample(
                    pid: sample.pid,
                    uid: sample.uid,
                    cpuPercent: sample.cpuPercent,
                    memoryMB: sample.effectiveMemoryMB,
                    state: sample.state,
                    name: sample.name
                ))
            }
        }

        let cpuStuckDetected = self.evaluateRunawaySamples(cpuStuckRows, now: now)
        let pressureLevel = MemoryPressureMonitor.readKernelMemoryPressureLevel()
        let swapUsedMB = self.readCurrentSwapUsedMB()
        let memoryTotalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        let memoryAlerts = self.memoryLeakDetector.evaluate(
            samples: memorySamples,
            pressureLevel: pressureLevel,
            swapUsedMB: swapUsedMB,
            swapWarnMB: config.swapWarnMB,
            memoryTotalGB: memoryTotalGB,
            now: now
        )

        return Self.mergeRunawayProcesses(cpuStuck: cpuStuckDetected, memoryAlerts: memoryAlerts, maxResults: 5)
    }

    /// Merges CPU/stuck runaway detections with `phys_footprint` sustained high-memory alerts
    /// without duplicating PIDs or allowing auto-termination.
    public static func mergeRunawayProcesses(
        cpuStuck: [RunawayProcess],
        memoryAlerts: [MemoryLeakAlert],
        maxResults: Int = 5
    ) -> [RunawayProcess] {
        guard maxResults > 0 else { return [] }

        var byPID: [Int: RunawayProcess] = [:]
        for proc in cpuStuck {
            byPID[proc.pid] = proc
        }
        for alert in memoryAlerts {
            if let existing = byPID[alert.pid] {
                // Keep existing CPU/stuck trigger reason, but prefer the higher effective memory footprint.
                if alert.memoryMB > existing.memoryMB {
                    byPID[alert.pid] = RunawayProcess(
                        pid: existing.pid,
                        name: existing.name,
                        cpuPercent: existing.cpuPercent,
                        memoryMB: alert.memoryMB,
                        state: existing.state,
                        isCurrentUser: existing.isCurrentUser && alert.isCurrentUser,
                        reason: existing.reason
                    )
                }
            } else {
                byPID[alert.pid] = RunawayProcess(
                    pid: alert.pid,
                    name: alert.name,
                    cpuPercent: alert.cpuPercent,
                    memoryMB: alert.memoryMB,
                    state: alert.state,
                    isCurrentUser: alert.isCurrentUser,
                    reason: .sustainedHighMemory
                )
            }
        }

        let sorted = byPID.values.sorted { lhs, rhs in
            let lhsRank = Self.runawaySortPriority(lhs.reason)
            let rhsRank = Self.runawaySortPriority(rhs.reason)
            if lhsRank != rhsRank {
                return lhsRank > rhsRank
            }
            if lhs.reason == .sustainedHighMemory && rhs.reason == .sustainedHighMemory {
                if lhs.memoryMB != rhs.memoryMB {
                    return lhs.memoryMB > rhs.memoryMB
                }
            } else if lhs.cpuPercent != rhs.cpuPercent {
                return lhs.cpuPercent > rhs.cpuPercent
            }
            if lhs.memoryMB != rhs.memoryMB {
                return lhs.memoryMB > rhs.memoryMB
            }
            return lhs.pid < rhs.pid
        }

        return Array(sorted.prefix(maxResults))
    }

    private static func runawaySortPriority(_ reason: RunawayReason) -> Int {
        switch reason {
        case .stuckState: return 3
        case .sustainedHighCPU: return 2
        case .sustainedHighMemory: return 1
        }
    }

    /// Evaluates sampled processes against sustained high-CPU (>= 95%) or stuck (`U`) criteria.
    /// Requires both consecutive hits (>= 2) and at least `minSustainedSeconds` elapsed since first seen,
    /// preventing rapid manual refreshes from causing false-positive alerts.
    public func evaluateRunawaySamples(
        _ rows: [RunawaySample],
        now: Date = Date(),
        currentUID: Int = Int(getuid()),
        minSustainedSeconds: TimeInterval = 30.0
    ) -> [RunawayProcess] {
        self.runawayLock.lock()
        let previousCPU = self.highCPUTracker
        let previousStuck = self.stuckTracker
        var nextCPU: [Int: RunawayTrackEntry] = [:]
        var nextStuck: [Int: RunawayTrackEntry] = [:]
        var detected: [RunawayProcess] = []

        for row in rows {
            var cpuTriggered = false
            if row.cpuPercent >= 95.0 {
                let prev = previousCPU[row.pid]
                let firstSeen = prev?.firstSeen ?? now
                let hits = (prev?.hits ?? 0) + 1
                nextCPU[row.pid] = RunawayTrackEntry(firstSeen: firstSeen, hits: hits)
                if hits >= 2 && now.timeIntervalSince(firstSeen) >= minSustainedSeconds {
                    cpuTriggered = true
                }
            }

            var stuckTriggered = false
            let isUserStuck = row.state.first == "U"
                && row.uid >= 500
                && !Self.spotlightHelperNames.contains(row.name)
            if isUserStuck {
                let prev = previousStuck[row.pid]
                let firstSeen = prev?.firstSeen ?? now
                let hits = (prev?.hits ?? 0) + 1
                nextStuck[row.pid] = RunawayTrackEntry(firstSeen: firstSeen, hits: hits)
                if hits >= 2 && now.timeIntervalSince(firstSeen) >= minSustainedSeconds {
                    stuckTriggered = true
                }
            }

            let reason: RunawayReason?
            if cpuTriggered {
                reason = .sustainedHighCPU
            } else if stuckTriggered {
                reason = .stuckState
            } else {
                reason = nil
            }

            if let reason {
                detected.append(RunawayProcess(
                    pid: row.pid,
                    name: row.name,
                    cpuPercent: row.cpuPercent,
                    memoryMB: row.memoryMB,
                    state: row.state,
                    isCurrentUser: row.uid == currentUID,
                    reason: reason
                ))
            }
        }

        self.highCPUTracker = nextCPU
        self.stuckTracker = nextStuck
        self.runawayLock.unlock()

        detected.sort { lhs, rhs in
            if lhs.cpuPercent != rhs.cpuPercent {
                return lhs.cpuPercent > rhs.cpuPercent
            }
            if lhs.memoryMB != rhs.memoryMB {
                return lhs.memoryMB > rhs.memoryMB
            }
            return lhs.pid < rhs.pid
        }

        return Array(detected.prefix(5))
    }

    private func isSystemServiceLoaded(label: String) -> Bool {
        let result = self.runCommand(
            executable: "/bin/launchctl",
            arguments: ["print", "system/\(label)"],
            timeout: 4.0
        )
        return result.exitCode == 0
    }

    private func readDaemonMetrics(config: GuardConfig) -> [DaemonMetric] {
        // Fast path (0 subprocesses): read fresh `/var/run/macguard-watchdog/state.json`
        // written atomically by root `macguard-helper sample-daemons` within the last 360s.
        if let fresh = NativeProcessInspector.readFreshDaemonState(
            path: NativeProcessInspector.defaultStatePath,
            maxAgeSeconds: NativeProcessInspector.defaultMaxStateAgeSeconds
        ) {
            let thresholdByName: [String: Int] = [
                "fseventsd": config.fseventsdMaxMB,
                "mds": config.mdsMaxMB,
                "mds_stores": config.mdsStoresMaxMB
            ]
            return fresh.map { metric in
                DaemonMetric(
                    name: metric.name,
                    pid: metric.pid,
                    memoryMB: metric.memoryMB,
                    compressedMB: metric.compressedMB,
                    state: metric.state,
                    thresholdMB: thresholdByName[metric.name] ?? metric.thresholdMB
                )
            }
        }

        // Fallback (~25ms single targeted `/bin/ps`, zero `/usr/bin/top -l 1` or `pgrep` spawns).
        return NativeProcessInspector.sampleDaemonsViaSinglePS(config: config)
    }

    private func requireBundledCLI() throws -> URL {
        guard let url = Self.locateBundledCLI() else {
            throw GuardActionError.missingResource(Self.bundledCLIExecutableName)
        }
        return url
    }

    private func requireBundledResource(filename: String) throws -> URL {
        guard let url = self.locateBundledResource(filename: filename) else {
            throw GuardActionError.missingResource(filename)
        }
        return url
    }

    private func locateBundledResource(filename: String) -> URL? {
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

        // 1. Check packaged .app Contents/Resources directly (avoids Bundle.module trap in custom .app layouts).
        if let found = find(in: Bundle.main) {
            return found
        }

        // 2. Check SPM resource bundle copied into .app/Contents/Resources/ or .app root.
        let nestedBundleURLs: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent(Self.resourceBundleName),
            Bundle.main.bundleURL.appendingPathComponent(Self.resourceBundleName)
        ]
        for bundleURL in nestedBundleURLs {
            if let bundleURL,
               let nestedBundle = Bundle(url: bundleURL),
               let found = find(in: nestedBundle)
            {
                return found
            }
        }

        // 3. Check enclosing class bundle (frameworks / test bundles).
        if let found = find(in: Bundle(for: GuardService.self)) {
            return found
        }

        // 4. Fallback to SwiftPM synthesized Bundle.module (swift run / swift test / Xcode).
        return find(in: Bundle.module)
    }

    private func runOffMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            self.workQueue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runPrivilegedShellScript(_ shellScript: String) throws -> String {
        let escaped = Self.appleScriptEscape(shellScript)
        let appleScript = "do shell script \"\(escaped)\" with administrator privileges\n"
        // Feed AppleScript via stdin so privileged script contents are not exposed in `ps` argv.
        let result = self.runCommand(
            executable: "/usr/bin/osascript",
            arguments: ["-"],
            stdinData: Data(appleScript.utf8),
            timeout: nil
        )

        if result.exitCode == 0 {
            return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let combined = [result.stderr, result.stdout]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = combined.lowercased()

        if lower.contains("user canceled")
            || lower.contains("user cancelled")
            || combined.contains("-128")
        {
            throw GuardActionError.cancelled
        }

        throw GuardActionError.executionFailed(combined)
    }

    private func runCommand(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        stdinData: Data? = nil,
        timeout: TimeInterval? = nil
    ) -> CommandResult {
        let process = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe: Pipe? = stdinData != nil ? Pipe() : nil

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        process.standardInput = inPipe ?? FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            try? inPipe?.fileHandleForReading.close()
            try? inPipe?.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
            return CommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        if let inPipe, let stdinData {
            DispatchQueue.global(qos: .userInitiated).async {
                try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
                try? inPipe.fileHandleForWriting.close()
            }
        }

        // Concurrently drain stdout and stderr to prevent 64KB pipe buffer deadlocks.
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
        if let timeout {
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
        } else {
            exitSemaphore.wait()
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
            return CommandResult(exitCode: -124, stdout: stdout, stderr: stderr.isEmpty ? "Command timed out" : stderr)
        }
        return CommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }

    private static func unquoteConfigValue(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }

        if raw.hasPrefix("\"") {
            var result = ""
            var index = raw.index(after: raw.startIndex)
            var escaping = false
            while index < raw.endIndex {
                let ch = raw[index]
                if escaping {
                    result.append(ch)
                    escaping = false
                } else if ch == "\\" {
                    escaping = true
                } else if ch == "\"" {
                    return result
                } else {
                    result.append(ch)
                }
                index = raw.index(after: index)
            }
            return result
        }

        if raw.hasPrefix("'") {
            let afterOpen = raw.index(after: raw.startIndex)
            if let closeIndex = raw[afterOpen...].firstIndex(of: "'") {
                return String(raw[afterOpen..<closeIndex])
            }
            return String(raw[afterOpen...])
        }

        if let commentIndex = raw.firstIndex(of: "#") {
            return String(raw[..<commentIndex]).trimmingCharacters(in: .whitespaces)
        }
        return raw
    }
}
