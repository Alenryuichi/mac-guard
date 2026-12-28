import Darwin
import Foundation

/// Supported external dead-man's-switch heartbeat monitoring providers.
public enum HeartbeatProvider: String, Codable, Equatable, CaseIterable, Sendable {
    case healthchecks
    case uptimeKuma = "uptime_kuma"
    case custom

    public var displayName: String {
        switch self {
        case .healthchecks: return "Healthchecks.io"
        case .uptimeKuma: return "Uptime Kuma"
        case .custom: return "Custom HTTPS"
        }
    }

    public var placeholderURL: String {
        switch self {
        case .healthchecks: return "https://hc-ping.com/<uuid>"
        case .uptimeKuma: return "https://uptime.example.com/api/push/<token>"
        case .custom: return "https://monitor.example.com/heartbeat"
        }
    }
}

/// Optional external heartbeat configuration. URLs are never stored in `UserDefaults`;
/// persisted host credentials live exclusively in `/usr/local/etc/macguard-watchdog.heartbeat` (`0600 root:wheel`).
public struct HeartbeatSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var provider: HeartbeatProvider
    public var url: String

    public static let disabled = HeartbeatSettings(enabled: false, provider: .healthchecks, url: "")

    public var isConfigured: Bool {
        self.enabled && !self.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(enabled: Bool, provider: HeartbeatProvider, url: String) {
        self.enabled = enabled
        self.provider = provider
        self.url = url
    }
}

private final class HeartbeatNoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Refuse 3xx redirects to prevent HTTPS downgrade or SSRF redirect leaks.
        completionHandler(nil)
    }
}

/// Native HTTPS dead-man's-switch heartbeat client for testing external check-in URLs
/// (Healthchecks.io, Uptime Kuma Push, or any custom HTTPS endpoint).
public enum HeartbeatNotifier {
    private static let noRedirectDelegate = HeartbeatNoRedirectSessionDelegate()

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5.0
        config.timeoutIntervalForResource = 5.0
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: noRedirectDelegate, delegateQueue: nil)
    }()

    /// Validates a user-supplied heartbeat URL: rejects control characters, embedded whitespace,
    /// quotes (`"`, `'`), and backslashes (`\`), and strictly enforces `https://` with a non-empty host.
    public static func validateURL(_ raw: String) throws -> URL {
        if raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            throw GuardActionError.invalidInput("Heartbeat URL must not contain newlines or control characters")
        }

        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw GuardActionError.invalidInput("Heartbeat URL cannot be empty")
        }

        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw GuardActionError.invalidInput("Heartbeat URL must not contain whitespace")
        }

        guard !trimmed.contains("\""), !trimmed.contains("'"), !trimmed.contains("\\") else {
            throw GuardActionError.invalidInput("Heartbeat URL contains unsupported quote or backslash characters")
        }

        guard let components = URLComponents(string: trimmed),
              let initialURL = URL(string: trimmed)
        else {
            throw GuardActionError.invalidInput("Invalid Heartbeat URL format")
        }

        guard components.scheme?.lowercased() == "https" else {
            throw GuardActionError.invalidInput("Heartbeat URL must use https://")
        }

        guard let host = components.host, !host.isEmpty else {
            throw GuardActionError.invalidInput("Heartbeat URL is missing a valid host")
        }

        // Normalize uppercase scheme (e.g. HTTPS://) to lowercase https:// without re-encoding path/query.
        if trimmed.hasPrefix("https://") {
            return initialURL
        }
        let normalizedString = "https://" + trimmed.dropFirst("https://".count)
        guard let normalizedURL = URL(string: normalizedString) else {
            throw GuardActionError.invalidInput("Invalid Heartbeat URL format")
        }
        return normalizedURL
    }

    /// Builds the exact HTTPS GET ping request with a 5-second timeout.
    /// Strictly preserves the exact validated URL without appending `/fail` or `?status=down`.
    internal static func makeTestRequest(for settings: HeartbeatSettings) throws -> URLRequest {
        let url = try Self.validateURL(settings.url)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 5.0
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        request.setValue("MacGuard/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Sends a test heartbeat ping via HTTPS GET with a 5-second timeout.
    public static func sendTest(settings: HeartbeatSettings) async throws {
        try await Self.sendTest(settings: settings, session: Self.session)
    }

    internal static func sendTest(settings: HeartbeatSettings, session: URLSession) async throws {
        let request = try Self.makeTestRequest(for: settings)
        guard let url = request.url else {
            throw GuardActionError.invalidInput("Invalid Heartbeat URL format")
        }

        let response: URLResponse
        do {
            (_, response) = try await session.data(for: request)
        } catch {
            let safeMessage = Self.redactSecret(error.localizedDescription, from: url)
            throw GuardActionError.executionFailed("Heartbeat ping failed: \(safeMessage)")
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw GuardActionError.executionFailed("Heartbeat endpoint returned a non-HTTP response")
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw GuardActionError.executionFailed("Heartbeat ping failed (HTTP \(httpResponse.statusCode))")
        }
    }

    internal static func redactSecret(_ text: String, from url: URL) -> String {
        var sanitized = text.replacingOccurrences(of: url.absoluteString, with: "<redacted-url>")
        if let query = url.query, !query.isEmpty {
            sanitized = sanitized.replacingOccurrences(of: query, with: "<redacted>")
        }
        return sanitized
    }
}

private final class HeartbeatDataBox: @unchecked Sendable {
    var data = Data()
}

private struct HeartbeatCommandResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

private let heartbeatWorkQueue = DispatchQueue(
    label: "io.github.macguard.heartbeat",
    qos: .userInitiated,
    attributes: .concurrent
)

extension GuardService {
    public static let installedHeartbeatPath = "/usr/local/etc/macguard-watchdog.heartbeat"

    private static let heartbeatWatchdogScriptResourceName = "macguard-watchdog.sh"
    private static let heartbeatResourceBundleName = "MacGuard_MacGuardCore.bundle"

    /// Returns true if the root-only heartbeat secret file exists on this host (stat-only, never reads secret).
    public func isHeartbeatConfiguredOnHost() -> Bool {
        FileManager.default.fileExists(atPath: Self.installedHeartbeatPath)
    }

    internal static func serializeHeartbeatFile(provider: HeartbeatProvider, url: URL) -> String {
        """
        HEARTBEAT_PROVIDER=\(provider.rawValue)
        HEARTBEAT_URL=\(url.absoluteString)
        """ + "\n"
    }

    internal static func buildSaveHeartbeatScript(stagingFilePath: String) -> String {
        let quotedSrc = Self.shellQuote(stagingFilePath)
        let quotedHeartbeatDst = Self.shellQuote(Self.installedHeartbeatPath)

        var lines: [String] = ["set -e"]
        lines.append(contentsOf: Self.buildEnsureTraversableDirectoriesLines(
            directories: ["/usr/local/etc"],
            symlinkGuardDirectories: ["/usr/local/etc"],
            repairDirectories: ["/usr/local", "/usr/local/etc"]
        ))
        lines.append(contentsOf: [
            "if [ ! -f \(quotedSrc) ] || [ -L \(quotedSrc) ]; then echo \"Invalid staging heartbeat file\" >&2; exit 1; fi",
            "if [ -L \(quotedHeartbeatDst) ]; then echo \"Refusing symlink target: \(Self.installedHeartbeatPath)\" >&2; exit 1; fi",
            "tmp_hb=\"$(mktemp /usr/local/etc/.macguard-watchdog-heartbeat.XXXXXX)\"",
            "trap 'rm -f \"$tmp_hb\"' EXIT",
            "install -m 600 -o root -g wheel \(quotedSrc) \"$tmp_hb\"",
            "mv -f \"$tmp_hb\" \(quotedHeartbeatDst)",
            "trap - EXIT"
        ])
        return lines.joined(separator: "\n")
    }

    internal static func buildClearHeartbeatScript() -> String {
        let quotedHeartbeatDst = Self.shellQuote(Self.installedHeartbeatPath)
        let lines: [String] = [
            "set -e",
            "if [ -L '/usr/local/etc' ]; then echo \"Refusing symlink directory: /usr/local/etc\" >&2; exit 1; fi",
            "if [ -L \(quotedHeartbeatDst) ]; then echo \"Refusing symlink target: \(Self.installedHeartbeatPath)\" >&2; exit 1; fi",
            "rm -f \(quotedHeartbeatDst)"
        ]
        return lines.joined(separator: "\n")
    }

    internal static func buildTestSavedHeartbeatCommand(scriptPath: String, language: String) -> String {
        let safeLang = GuardConfig.sanitizedLanguage(language)
        return "/bin/bash \(Self.shellQuote(scriptPath)) --test-heartbeat --lang \(safeLang)"
    }

    /// Saves or clears the root-only `0600` heartbeat configuration at `/usr/local/etc/macguard-watchdog.heartbeat`.
    /// Stages credentials in a user-private `0700`/`0600` temporary file so the secret URL never appears in `sh -c` argv.
    public func saveHeartbeatSettings(_ settings: HeartbeatSettings) async throws -> String {
        try await Self.runHeartbeatOffMain {
            let trimmedURL = settings.url.trimmingCharacters(in: .whitespacesAndNewlines)

            if !settings.enabled || trimmedURL.isEmpty {
                let script = Self.buildClearHeartbeatScript()
                let output = try Self.runHeartbeatPrivilegedShellScript(script)
                self.invalidateHostCaches()
                return output
            }

            let validURL = try HeartbeatNotifier.validateURL(settings.url)
            let payloadContent = Self.serializeHeartbeatFile(provider: settings.provider, url: validURL)

            // Stage secret in a user-private 0700 directory / 0600 file so the URL never appears in `sh -c` argv.
            let fileManager = FileManager.default
            let stagingDir = fileManager.temporaryDirectory
                .appendingPathComponent("macguard-hb-\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(
                at: stagingDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            defer {
                try? fileManager.removeItem(at: stagingDir)
            }

            let stagingFile = stagingDir.appendingPathComponent("heartbeat.conf")
            let created = fileManager.createFile(
                atPath: stagingFile.path,
                contents: Data(payloadContent.utf8),
                attributes: [.posixPermissions: 0o600]
            )
            guard created else {
                throw GuardActionError.executionFailed("Failed to create staging file for heartbeat credentials")
            }

            let script = Self.buildSaveHeartbeatScript(stagingFilePath: stagingFile.path)
            let output = try Self.runHeartbeatPrivilegedShellScript(script)
            self.invalidateHostCaches()
            return output
        }
    }

    /// Removes the root-only heartbeat secret file at `/usr/local/etc/macguard-watchdog.heartbeat`.
    public func clearHeartbeatSettings() async throws -> String {
        try await self.saveHeartbeatSettings(.disabled)
    }

    /// Runs `macguard-watchdog.sh --test-heartbeat` with administrator privileges to verify the saved root-only heartbeat config.
    public func sendTestSavedHeartbeat(language: String = "en") async throws -> String {
        try await Self.runHeartbeatOffMain {
            let scriptPath = try Self.resolveHeartbeatWatchdogScriptPath()
            let command = Self.buildTestSavedHeartbeatCommand(scriptPath: scriptPath, language: language)
            return try Self.runHeartbeatPrivilegedShellScript(command)
        }
    }

    // MARK: - File-Private Helpers

    private static func resolveHeartbeatWatchdogScriptPath() throws -> String {
        if FileManager.default.fileExists(atPath: Self.installedScriptPath) {
            return Self.installedScriptPath
        }
        guard let bundled = Self.locateHeartbeatBundledResource(filename: Self.heartbeatWatchdogScriptResourceName) else {
            throw GuardActionError.missingResource(Self.heartbeatWatchdogScriptResourceName)
        }
        return bundled.path
    }

    private static func locateHeartbeatBundledResource(filename: String) -> URL? {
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

        let nestedBundleURLs: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent(Self.heartbeatResourceBundleName),
            Bundle.main.bundleURL.appendingPathComponent(Self.heartbeatResourceBundleName)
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

    private static func runHeartbeatOffMain<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            heartbeatWorkQueue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func runHeartbeatPrivilegedShellScript(_ shellScript: String) throws -> String {
        let escaped = Self.appleScriptEscape(shellScript)
        let appleScript = "do shell script \"\(escaped)\" with administrator privileges\n"
        // Feed AppleScript via stdin so privileged script contents are not exposed in `ps` argv.
        let result = Self.runHeartbeatCommand(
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

    private static func runHeartbeatCommand(
        executable: String,
        arguments: [String],
        stdinData: Data? = nil,
        timeout: TimeInterval? = nil
    ) -> HeartbeatCommandResult {
        let process = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe: Pipe? = stdinData != nil ? Pipe() : nil

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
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
            return HeartbeatCommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        if let inPipe, let stdinData {
            DispatchQueue.global(qos: .userInitiated).async {
                try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
                try? inPipe.fileHandleForWriting.close()
            }
        }

        // Concurrently drain stdout and stderr to prevent 64KB pipe buffer deadlocks.
        let group = DispatchGroup()
        let stdoutBox = HeartbeatDataBox()
        let stderrBox = HeartbeatDataBox()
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
            return HeartbeatCommandResult(exitCode: -124, stdout: stdout, stderr: stderr.isEmpty ? "Command timed out" : stderr)
        }
        return HeartbeatCommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }
}
