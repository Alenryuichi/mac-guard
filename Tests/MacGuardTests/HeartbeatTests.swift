import Foundation
import XCTest
@testable import MacGuardCore

private final class MockHeartbeatURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var recordedRequests: [URLRequest] = []

    static func setHandler(_ newHandler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        self.lock.lock()
        self.recordedRequests = []
        self.handler = newHandler
        self.lock.unlock()
    }

    static func reset() {
        self.lock.lock()
        self.recordedRequests = []
        self.handler = nil
        self.lock.unlock()
    }

    static func capturedRequests() -> [URLRequest] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.recordedRequests
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(self.request)
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler else {
            self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try currentHandler(self.request)
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        } catch {
            self.client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class HeartbeatTests: XCTestCase {
    override func tearDown() {
        MockHeartbeatURLProtocol.reset()
        super.tearDown()
    }

    // MARK: - Models

    func testHeartbeatProviderMetadataAndSettingsState() {
        XCTAssertEqual(HeartbeatProvider.allCases, [.healthchecks, .uptimeKuma, .custom])
        XCTAssertEqual(HeartbeatProvider.healthchecks.displayName, "Healthchecks.io")
        XCTAssertEqual(HeartbeatProvider.uptimeKuma.displayName, "Uptime Kuma")
        XCTAssertEqual(HeartbeatProvider.custom.displayName, "Custom HTTPS")
        XCTAssertEqual(HeartbeatProvider.healthchecks.rawValue, "healthchecks")
        XCTAssertEqual(HeartbeatProvider.uptimeKuma.rawValue, "uptime_kuma")
        XCTAssertEqual(HeartbeatProvider.custom.rawValue, "custom")

        XCTAssertFalse(HeartbeatSettings.disabled.isConfigured)
        XCTAssertFalse(HeartbeatSettings(enabled: true, provider: .healthchecks, url: "   ").isConfigured)
        XCTAssertFalse(HeartbeatSettings(enabled: false, provider: .custom, url: "https://hc-ping.com/abc").isConfigured)
        XCTAssertTrue(HeartbeatSettings(enabled: true, provider: .uptimeKuma, url: "https://status.example.com/api/push/tok").isConfigured)
        XCTAssertEqual(GuardService.installedHeartbeatPath, "/usr/local/etc/macguard-watchdog.heartbeat")
    }

    // MARK: - Strict HTTPS URL Validation

    func testValidateHeartbeatURLAcceptsValidHTTPS() throws {
        let hc = try HeartbeatNotifier.validateURL("https://hc-ping.com/01234567-89ab-cdef-0123-456789abcdef")
        XCTAssertEqual(hc.absoluteString, "https://hc-ping.com/01234567-89ab-cdef-0123-456789abcdef")

        let trimmed = try HeartbeatNotifier.validateURL("  https://hc-ping.com/abc-123  ")
        XCTAssertEqual(trimmed.absoluteString, "https://hc-ping.com/abc-123")

        let upperScheme = try HeartbeatNotifier.validateURL("HTTPS://hc-ping.com/UPPER-UUID")
        XCTAssertEqual(upperScheme.absoluteString, "https://hc-ping.com/UPPER-UUID")

        let uptimeKuma = try HeartbeatNotifier.validateURL("https://uptime.example.com:8443/api/push/AbCdEf1234?status=up&msg=OK&ping=")
        XCTAssertEqual(uptimeKuma.absoluteString, "https://uptime.example.com:8443/api/push/AbCdEf1234?status=up&msg=OK&ping=")
    }

    func testValidateHeartbeatURLRejectsUnsafeInputs() {
        let invalidInputs = [
            "",
            "   ",
            "http://hc-ping.com/01234567",
            "ftp://example.com/heartbeat",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "https://",
            "https:///missing-host/path",
            "https://:443/path",
            "https://?status=up",
            "https://#fragment",
            "https://hc-ping.com/abc def",
            "https://hc-ping.com/abc\tdef",
            "https://hc-ping.com/abc\nurl = \"https://evil.test\"",
            "https://hc-ping.com/abc\r\n",
            "https://hc-ping.com/abc\0",
            "https://hc-ping.com/abc\"--output",
            "https://hc-ping.com/abc'inject",
            "https://hc-ping.com/abc\\escape",
            "https://hc-ping.com/abc\u{0007}"
        ]

        for candidate in invalidInputs {
            XCTAssertThrowsError(try HeartbeatNotifier.validateURL(candidate), "Expected rejection for: \(candidate)") { error in
                guard case GuardActionError.invalidInput = error else {
                    XCTFail("Expected GuardActionError.invalidInput for \(candidate), got \(error)")
                    return
                }
            }
        }
    }

    // MARK: - Request Building & Native URLSession Delivery

    func testMakeTestRequestPreservesExactURLWithoutSuffixMutation() throws {
        let cases: [(HeartbeatProvider, String)] = [
            (.healthchecks, "https://hc-ping.com/11111111-2222-3333-4444-555555555555"),
            (.uptimeKuma, "https://uptime.example.com/api/push/token123?status=up&msg=OK&ping="),
            (.custom, "https://monitor.example.com/v1/checkin/mac-mini")
        ]

        for (provider, rawURL) in cases {
            let settings = HeartbeatSettings(enabled: true, provider: provider, url: rawURL)
            let request = try HeartbeatNotifier.makeTestRequest(for: settings)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.timeoutInterval, 5.0)
            XCTAssertEqual(request.url?.absoluteString, rawURL)
            XCTAssertFalse(request.url?.absoluteString.contains("/fail") ?? true)
            XCTAssertFalse(request.url?.absoluteString.contains("status=down") ?? true)
            XCTAssertFalse(request.httpShouldHandleCookies)
        }
    }

    func testSendTestUsesNativeSessionAndRedactsErrors() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockHeartbeatURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        let secretURL = "https://monitor.example.com/api/push/super-secret-token-999?status=up&msg=OK"
        let settings = HeartbeatSettings(enabled: true, provider: .custom, url: secretURL)

        MockHeartbeatURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, Data("OK".utf8))
        }

        try await HeartbeatNotifier.sendTest(settings: settings, session: mockSession)
        let captured = MockHeartbeatURLProtocol.capturedRequests()
        XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(captured[0].httpMethod, "GET")
        XCTAssertEqual(captured[0].url?.absoluteString, secretURL)

        // Non-2xx response must throw executionFailed without echoing URL/token.
        MockHeartbeatURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 503,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, Data("Down for \(secretURL)".utf8))
        }

        do {
            try await HeartbeatNotifier.sendTest(settings: settings, session: mockSession)
            XCTFail("Expected HTTP 503 failure")
        } catch let GuardActionError.executionFailed(message) {
            XCTAssertTrue(message.contains("503"))
            XCTAssertFalse(message.contains("super-secret-token-999"))
        }

        // Transport error containing the secret URL must be redacted.
        MockHeartbeatURLProtocol.setHandler { _ in
            throw NSError(
                domain: NSURLErrorDomain,
                code: NSURLErrorTimedOut,
                userInfo: [NSLocalizedDescriptionKey: "Timed out requesting \(secretURL)"]
            )
        }

        do {
            try await HeartbeatNotifier.sendTest(settings: settings, session: mockSession)
            XCTFail("Expected timeout failure")
        } catch let GuardActionError.executionFailed(message) {
            XCTAssertFalse(message.contains("super-secret-token-999"))
            XCTAssertTrue(message.contains("<redacted-url>"))
        }
    }

    // MARK: - Privileged Script Builders

    func testBuildSaveAndClearHeartbeatScriptsPassSyntaxAndSecurityInvariants() throws {
        let saveScript = GuardService.buildSaveHeartbeatScript(stagingFilePath: "/tmp/macguard-hb-test/heartbeat.conf")
        let clearScript = GuardService.buildClearHeartbeatScript()

        // Verify traversable directory creation precedes umask 077 and mktemp.
        let umask022Range = try XCTUnwrap(saveScript.range(of: "umask 022"))
        let mkdirRange = try XCTUnwrap(saveScript.range(of: "mkdir -p "))
        let chmodRange = try XCTUnwrap(saveScript.range(of: "chmod a+rX "))
        let umask077Range = try XCTUnwrap(saveScript.range(of: "umask 077"))
        let mktempRange = try XCTUnwrap(saveScript.range(of: "mktemp /usr/local/etc/.macguard-watchdog-heartbeat.XXXXXX"))

        XCTAssertLessThan(umask022Range.lowerBound, mkdirRange.lowerBound)
        XCTAssertLessThan(mkdirRange.lowerBound, chmodRange.lowerBound)
        XCTAssertLessThan(chmodRange.lowerBound, umask077Range.lowerBound)
        XCTAssertLessThan(umask077Range.lowerBound, mktempRange.lowerBound)

        XCTAssertTrue(saveScript.contains("Refusing symlink directory"))
        XCTAssertTrue(saveScript.contains("Invalid staging heartbeat file"))
        XCTAssertTrue(saveScript.contains("Refusing symlink target: /usr/local/etc/macguard-watchdog.heartbeat"))
        XCTAssertTrue(saveScript.contains("install -m 600 -o root -g wheel"))
        XCTAssertTrue(saveScript.contains("mv -f \"$tmp_hb\" '/usr/local/etc/macguard-watchdog.heartbeat'"))

        XCTAssertTrue(clearScript.contains("Refusing symlink directory: /usr/local/etc"))
        XCTAssertTrue(clearScript.contains("Refusing symlink target: /usr/local/etc/macguard-watchdog.heartbeat"))
        XCTAssertTrue(clearScript.contains("rm -f '/usr/local/etc/macguard-watchdog.heartbeat'"))

        let testCmd = GuardService.buildTestSavedHeartbeatCommand(
            scriptPath: "/usr/local/libexec/macguard-watchdog.sh",
            language: "zh-Hans"
        )
        XCTAssertEqual(testCmd, "/bin/bash '/usr/local/libexec/macguard-watchdog.sh' --test-heartbeat --lang zh")

        let serialized = GuardService.serializeHeartbeatFile(
            provider: .uptimeKuma,
            url: try XCTUnwrap(URL(string: "https://uptime.example.com/api/push/tok?status=up"))
        )
        XCTAssertEqual(
            serialized,
            "HEARTBEAT_PROVIDER=uptime_kuma\nHEARTBEAT_URL=https://uptime.example.com/api/push/tok?status=up\n"
        )

        for (label, script) in [("saveHeartbeat", saveScript), ("clearHeartbeat", clearScript)] {
            let syntaxCheck = Process()
            syntaxCheck.executableURL = URL(fileURLWithPath: "/bin/bash")
            syntaxCheck.arguments = ["-n"]
            let inPipe = Pipe()
            syntaxCheck.standardInput = inPipe
            try syntaxCheck.run()
            inPipe.fileHandleForWriting.write(Data(script.utf8))
            inPipe.fileHandleForWriting.closeFile()
            syntaxCheck.waitUntilExit()
            XCTAssertEqual(syntaxCheck.terminationStatus, 0, "\(label) failed bash -n")
        }
    }

    // MARK: - Watchdog Script Integration & Security Audit

    func testWatchdogScriptHeartbeatInvariantsAndCLI() throws {
        let scriptURL = try XCTUnwrap(
            Bundle.module.url(forResource: "macguard-watchdog", withExtension: "sh", subdirectory: "Resources")
                ?? Bundle.module.url(forResource: "macguard-watchdog", withExtension: "sh"),
            "Missing bundled macguard-watchdog.sh"
        )

        // 1. Bash 3.2 syntax check.
        let syntax = Process()
        syntax.executableURL = URL(fileURLWithPath: "/bin/bash")
        syntax.arguments = ["-n", scriptURL.path]
        try syntax.run()
        syntax.waitUntilExit()
        XCTAssertEqual(syntax.terminationStatus, 0, "macguard-watchdog.sh failed bash -n")

        // 2. Security invariants on script source.
        let content = try String(contentsOf: scriptURL, encoding: .utf8)
        XCTAssertTrue(content.contains(#"HEARTBEAT_FILE="/usr/local/etc/macguard-watchdog.heartbeat""#))
        XCTAssertTrue(content.contains("load_heartbeat_safely()"))
        XCTAssertTrue(content.contains("--test-heartbeat"))
        XCTAssertTrue(content.contains("--proto =https --proto-redir =https --globoff"))
        XCTAssertTrue(content.contains("--connect-timeout 3 --max-time 5"))
        XCTAssertTrue(content.contains(#"--config /dev/fd/3 3< <(printf 'url = "%s"\n' "$HEARTBEAT_URL")"#))
        XCTAssertTrue(content.contains("send_heartbeat"))
        XCTAssertFalse(content.contains("$HEARTBEAT_URL/fail"))
        XCTAssertFalse(content.contains("status=down"))

        // 3. --help advertises --test-heartbeat.
        let helpResult = try self.runBash(scriptPath: scriptURL.path, arguments: ["--help"])
        XCTAssertEqual(helpResult.exitCode, 0)
        XCTAssertTrue(helpResult.stdout.contains("--test-heartbeat"))

        // 4. --test-heartbeat refuses non-root cleanly in both EN and ZH.
        if getuid() != 0 {
            let enResult = try self.runBash(scriptPath: scriptURL.path, arguments: ["--test-heartbeat", "--lang", "en"])
            XCTAssertEqual(enResult.exitCode, 1)
            XCTAssertTrue(enResult.stderr.contains("Administrator privileges are required"))

            let zhResult = try self.runBash(scriptPath: scriptURL.path, arguments: ["--test-heartbeat", "--lang", "zh"])
            XCTAssertEqual(zhResult.exitCode, 1)
            XCTAssertTrue(zhResult.stderr.contains("需要管理员权限"))
        }
    }

    private func runBash(
        scriptPath: String,
        arguments: [String]
    ) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptPath] + arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            exitCode: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }
}
