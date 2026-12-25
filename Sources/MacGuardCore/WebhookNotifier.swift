import Foundation

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Refuse 3xx redirects to prevent HTTPS downgrade or SSRF redirect with POST body.
        completionHandler(nil)
    }
}

/// Remote HTTPS Webhook alert client supporting Feishu/Lark, Slack, Discord, and Generic JSON endpoints.
public enum WebhookNotifier {
    private static let noRedirectDelegate = NoRedirectSessionDelegate()

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8.0
        config.timeoutIntervalForResource = 8.0
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: noRedirectDelegate, delegateQueue: nil)
    }()

    /// Validates a user-supplied webhook URL: trims spaces, rejects control characters and
    /// embedded whitespace, and strictly enforces `https://` with a non-empty host.
    public static func validateURL(_ raw: String) throws -> URL {
        if raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            throw GuardActionError.invalidInput("Webhook URL must not contain newlines or control characters")
        }

        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw GuardActionError.invalidInput("Webhook URL cannot be empty")
        }

        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw GuardActionError.invalidInput("Webhook URL must not contain whitespace")
        }

        guard !trimmed.contains("\""), !trimmed.contains("\\") else {
            throw GuardActionError.invalidInput("Webhook URL contains unsupported quote or backslash characters")
        }

        guard let components = URLComponents(string: trimmed),
              let url = URL(string: trimmed)
        else {
            throw GuardActionError.invalidInput("Invalid Webhook URL format")
        }

        guard components.scheme?.lowercased() == "https" else {
            throw GuardActionError.invalidInput("Webhook URL must use https://")
        }

        guard let host = components.host, !host.isEmpty else {
            throw GuardActionError.invalidInput("Webhook URL is missing a valid host")
        }

        return url
    }

    /// Builds the provider-specific JSON payload for a remote alert.
    public static func buildPayload(
        provider: WebhookProvider,
        title: String,
        message: String,
        hostName: String
    ) throws -> Data {
        let payloadObject: [String: Any]
        switch provider {
        case .feishu:
            payloadObject = [
                "msg_type": "text",
                "content": [
                    "text": "[MacGuard · \(hostName)] \(title)\n\(message)"
                ]
            ]
        case .slack:
            payloadObject = [
                "text": "*[MacGuard · \(hostName)] \(title)*\n\(message)"
            ]
        case .discord:
            payloadObject = [
                "content": "**[MacGuard · \(hostName)] \(title)**\n\(message)"
            ]
        case .generic:
            let formatter = ISO8601DateFormatter()
            payloadObject = [
                "source": "MacGuard",
                "host": hostName,
                "title": title,
                "message": message,
                "timestamp": formatter.string(from: Date())
            ]
        }

        do {
            return try JSONSerialization.data(withJSONObject: payloadObject, options: [])
        } catch {
            throw GuardActionError.executionFailed("Failed to serialize webhook JSON payload: \(error.localizedDescription)")
        }
    }

    /// Sends a webhook notification via HTTPS POST (`application/json`) with an 8-second timeout.
    public static func send(settings: WebhookSettings, title: String, message: String) async throws {
        let url = try Self.validateURL(settings.url)
        let rawHost = ProcessInfo.processInfo.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostName = rawHost.isEmpty ? "Mac" : rawHost
        let body = try Self.buildPayload(
            provider: settings.provider,
            title: title,
            message: message,
            hostName: hostName
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8.0
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("MacGuard/1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch {
            throw GuardActionError.executionFailed("Webhook delivery failed: \(error.localizedDescription)")
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw GuardActionError.executionFailed("Webhook returned a non-HTTP response")
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let preview = String(decoding: data.prefix(200), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if preview.isEmpty {
                throw GuardActionError.executionFailed("Webhook request failed (HTTP \(httpResponse.statusCode))")
            }
            throw GuardActionError.executionFailed("Webhook request failed (HTTP \(httpResponse.statusCode)): \(preview)")
        }
    }
}
