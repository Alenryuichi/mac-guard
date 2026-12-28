import Foundation
import MacGuardCore

@main
struct MacGuardCLI {
    static func main() {
        let rawArguments = Array(CommandLine.arguments.dropFirst())
        let environment = ProcessInfo.processInfo.environment

        switch HostDiagnostics.parseCLIArguments(rawArguments, environment: environment) {
        case .success(let command):
            Self.execute(command)
        case .failure(let error):
            let jsonMode = HostDiagnostics.isJSONModeRequested(arguments: rawArguments, environment: environment)
            Self.emitParseError(error, jsonMode: jsonMode)
            exit(CLIExitCode.usageError.rawValue)
        }
    }

    private static func execute(_ command: CLICommand) {
        switch command {
        case .help:
            Self.writeStdout("\(HostDiagnostics.usageText())\n")
            exit(CLIExitCode.healthy.rawValue)

        case .version(let options):
            if options.json {
                let report = HostDiagnostics.buildVersionReport()
                Self.emitJSONReport(report, commandName: "version", options: options)
            } else {
                Self.writeStdout("\(HostDiagnostics.cliVersionText)\n")
            }
            exit(CLIExitCode.healthy.rawValue)

        case .schema(let target, let pretty):
            let report = HostDiagnostics.buildSchemaReport(target: target)
            Self.emitJSONReport(
                report,
                commandName: "schema",
                options: CLIOutputOptions(json: true, pretty: pretty)
            )
            exit(CLIExitCode.healthy.rawValue)

        case .status(let options):
            let report = HostDiagnostics.collectStatusReport()
            if options.json {
                Self.emitJSONReport(report, commandName: "status", options: options)
            } else {
                Self.writeStdout("\(HostDiagnostics.formatStatusHuman(report))\n")
            }
            exit(HostDiagnostics.effectiveExitCode(for: report.exitCode, exitZero: options.exitZero))

        case .doctor(let options):
            let report = HostDiagnostics.collectDoctorReport()
            if options.json {
                Self.emitJSONReport(report, commandName: "doctor", options: options)
            } else {
                Self.writeStdout("\(HostDiagnostics.formatDoctorHuman(report))\n")
            }
            exit(HostDiagnostics.effectiveExitCode(for: report.exitCode, exitZero: options.exitZero))
        }
    }

    private static func emitJSONReport<T: Encodable>(
        _ report: T,
        commandName: String,
        options: CLIOutputOptions
    ) {
        do {
            let encoded = try HostDiagnostics.encodeJSON(
                report,
                prettyPrinted: options.pretty,
                fields: options.fields
            )
            Self.writeStdout("\(encoded)\n")
        } catch let parseError as CLIParseError {
            Self.emitParseError(parseError, jsonMode: true)
            exit(CLIExitCode.usageError.rawValue)
        } catch {
            Self.emitInternalError(
                commandName: commandName,
                message: "Failed to encode \(commandName) JSON: \(error.localizedDescription)",
                jsonMode: true
            )
            exit(CLIExitCode.internalError.rawValue)
        }
    }

    private static func emitParseError(_ error: CLIParseError, jsonMode: Bool) {
        if jsonMode {
            let envelope = HostDiagnostics.errorEnvelope(for: error)
            if let encoded = try? HostDiagnostics.encodeJSON(envelope, prettyPrinted: false) {
                Self.writeStderr("\(encoded)\n")
            } else {
                Self.writeStderr("{\"ok\":false,\"schemaVersion\":\(HostDiagnostics.schemaVersion),\"command\":\"macguard\",\"error\":{\"code\":\"\(error.errorCode)\",\"category\":\"usage\",\"retryable\":false,\"message\":\"CLI usage error.\"}}\n")
            }
        } else {
            let envelope = HostDiagnostics.errorEnvelope(for: error)
            let hintLine = envelope.error.hint.map { "\nHint: \($0)" } ?? ""
            Self.writeStderr("Error: \(error.localizedDescription)\(hintLine)\n\n\(HostDiagnostics.usageText())\n")
        }
    }

    private static func emitInternalError(commandName: String, message: String, jsonMode: Bool) {
        if jsonMode {
            let envelope = HostDiagnostics.internalErrorEnvelope(command: commandName, message: message)
            if let encoded = try? HostDiagnostics.encodeJSON(envelope, prettyPrinted: false) {
                Self.writeStderr("\(encoded)\n")
            } else {
                Self.writeStderr("{\"ok\":false,\"schemaVersion\":\(HostDiagnostics.schemaVersion),\"command\":\"\(commandName)\",\"error\":{\"code\":\"ERR_INTERNAL\",\"category\":\"internal\",\"retryable\":false,\"message\":\"Internal CLI error.\"}}\n")
            }
        } else {
            Self.writeStderr("Error: \(message)\n")
        }
    }

    private static func writeStdout(_ text: String) {
        if let data = text.data(using: .utf8) {
            FileHandle.standardOutput.write(data)
        }
    }

    private static func writeStderr(_ text: String) {
        if let data = text.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}
