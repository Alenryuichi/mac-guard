import Foundation
import XCTest
@testable import MacGuardCore

final class HostDiagnosticsTests: XCTestCase {
    // MARK: - Security Posture Parsers

    func testParseSIPStatus() {
        XCTAssertEqual(HostDiagnostics.parseSIPStatus("System Integrity Protection status: enabled.\n"), true)
        XCTAssertEqual(HostDiagnostics.parseSIPStatus("System Integrity Protection status: enabled (Apple Internal).\n"), true)
        XCTAssertEqual(HostDiagnostics.parseSIPStatus("System Integrity Protection status: disabled.\n"), false)
        XCTAssertEqual(
            HostDiagnostics.parseSIPStatus(
                """
                System Integrity Protection status: unknown (Custom Configuration).

                Configuration:
                \tApple Internal: disabled
                \tKext Signing: disabled
                """
            ),
            nil
        )
        XCTAssertNil(HostDiagnostics.parseSIPStatus(""))
        XCTAssertNil(HostDiagnostics.parseSIPStatus("unexpected output"))
    }

    func testParseGatekeeperStatus() {
        XCTAssertEqual(HostDiagnostics.parseGatekeeperStatus("assessments enabled\n"), true)
        XCTAssertEqual(HostDiagnostics.parseGatekeeperStatus("assessments disabled\n"), false)
        XCTAssertEqual(HostDiagnostics.parseGatekeeperStatus("Assessments Enabled"), true)
        XCTAssertNil(HostDiagnostics.parseGatekeeperStatus(""))
        XCTAssertNil(HostDiagnostics.parseGatekeeperStatus("spctl: permission denied"))
    }

    func testParseFirewallStatus() {
        XCTAssertEqual(HostDiagnostics.parseFirewallStatus("Firewall is enabled. (State = 1)\n"), true)
        XCTAssertEqual(HostDiagnostics.parseFirewallStatus("Firewall is enabled. (State = 2)\n"), true)
        XCTAssertEqual(HostDiagnostics.parseFirewallStatus("Firewall is disabled. (State = 0)\n"), false)
        XCTAssertNil(HostDiagnostics.parseFirewallStatus(""))
        XCTAssertNil(HostDiagnostics.parseFirewallStatus("unrecognized firewall output"))
    }

    // MARK: - Exit Code Mapper & --exit-zero

    func testExitCodeMappingAndExitZero() {
        XCTAssertEqual(HostDiagnostics.exitCode(for: .healthy), 0)
        XCTAssertEqual(HostDiagnostics.exitCode(for: .warning), 10)
        XCTAssertEqual(HostDiagnostics.exitCode(for: .critical), 11)
        XCTAssertEqual(CLIExitCode.internalError.rawValue, 1)
        XCTAssertEqual(CLIExitCode.usageError.rawValue, 2)

        XCTAssertEqual(HostDiagnostics.effectiveExitCode(for: 0, exitZero: false), 0)
        XCTAssertEqual(HostDiagnostics.effectiveExitCode(for: 10, exitZero: false), 10)
        XCTAssertEqual(HostDiagnostics.effectiveExitCode(for: 11, exitZero: false), 11)
        XCTAssertEqual(HostDiagnostics.effectiveExitCode(for: 0, exitZero: true), 0)
        XCTAssertEqual(HostDiagnostics.effectiveExitCode(for: 10, exitZero: true), 0)
        XCTAssertEqual(HostDiagnostics.effectiveExitCode(for: 11, exitZero: true), 0)
        // Usage (2) and internal (1) errors are never masked by --exit-zero.
        XCTAssertEqual(HostDiagnostics.effectiveExitCode(for: 2, exitZero: true), 2)
        XCTAssertEqual(HostDiagnostics.effectiveExitCode(for: 1, exitZero: true), 1)
    }

    // MARK: - Damerau-Levenshtein & Closest Match

    func testDamerauLevenshteinAndClosestMatch() {
        XCTAssertEqual(HostDiagnostics.damerauLevenshteinDistance("status", "status"), 0)
        XCTAssertEqual(HostDiagnostics.damerauLevenshteinDistance("stauts", "status"), 1) // transposition
        XCTAssertEqual(HostDiagnostics.damerauLevenshteinDistance("--josn", "--json"), 1) // transposition
        XCTAssertEqual(HostDiagnostics.damerauLevenshteinDistance("--prety", "--pretty"), 1) // deletion
        XCTAssertEqual(HostDiagnostics.damerauLevenshteinDistance("docotr", "doctor"), 1)

        XCTAssertEqual(
            HostDiagnostics.closestMatch(for: "stauts", in: HostDiagnostics.knownSubcommands),
            "status"
        )
        XCTAssertEqual(
            HostDiagnostics.closestMatch(for: "--josn", in: HostDiagnostics.validOptions(for: "status")),
            "--json"
        )
        XCTAssertEqual(
            HostDiagnostics.closestMatch(for: "overlalHealth", in: HostDiagnostics.statusOutputFields),
            "overallHealth"
        )
        XCTAssertEqual(
            HostDiagnostics.closestMatch(for: "overallhealth", in: HostDiagnostics.statusOutputFields),
            "overallHealth"
        )
        XCTAssertNil(
            HostDiagnostics.closestMatch(for: "completely-unrelated", in: HostDiagnostics.knownSubcommands)
        )
    }

    // MARK: - CLI Argument Parser, MACGUARD_OUTPUT=json, --human, --fields, --exit-zero, schema

    func testParseCLIArguments() {
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status"]),
            .success(.status(CLIOutputOptions(json: false)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "--json"]),
            .success(.status(CLIOutputOptions(json: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["--json", "status"]),
            .success(.status(CLIOutputOptions(json: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "--pretty"]),
            .success(.status(CLIOutputOptions(json: true, pretty: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "--json", "--pretty", "--exit-zero"]),
            .success(.status(CLIOutputOptions(json: true, pretty: true, exitZero: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["doctor"]),
            .success(.doctor(CLIOutputOptions(json: false)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["doctor", "--json", "--exit-zero"]),
            .success(.doctor(CLIOutputOptions(json: true, exitZero: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["--version"]),
            .success(.version(CLIOutputOptions(json: false)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["-v"]),
            .success(.version(CLIOutputOptions(json: false)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["version", "--json"]),
            .success(.version(CLIOutputOptions(json: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["--version", "--json"]),
            .success(.version(CLIOutputOptions(json: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["--json", "-v"]),
            .success(.version(CLIOutputOptions(json: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["schema"]),
            .success(.schema(target: nil, pretty: false))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["schema", "doctor", "--pretty"]),
            .success(.schema(target: "doctor", pretty: true))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["schema", "status", "--json"]),
            .success(.schema(target: "status", pretty: false))
        )
        XCTAssertEqual(HostDiagnostics.parseCLIArguments(["--help"]), .success(.help))
        XCTAssertEqual(HostDiagnostics.parseCLIArguments(["-h"]), .success(.help))
        XCTAssertEqual(HostDiagnostics.parseCLIArguments(["status", "--help"]), .success(.help))

        // --fields space-separated and equals-separated forms
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "--fields", "overallHealth,exitCode,overallHealth"]),
            .success(.status(CLIOutputOptions(json: true, fields: ["overallHealth", "exitCode"])))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["doctor", "--fields=overallHealth,readinessSummary"]),
            .success(.doctor(CLIOutputOptions(json: true, fields: ["overallHealth", "readinessSummary"])))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["version", "--fields=cliVersion,schemaVersion"]),
            .success(.version(CLIOutputOptions(json: true, fields: ["cliVersion", "schemaVersion"])))
        )

        // MACGUARD_OUTPUT=json env var and --human override
        let jsonEnv = ["MACGUARD_OUTPUT": "json"]
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status"], environment: jsonEnv),
            .success(.status(CLIOutputOptions(json: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["doctor"], environment: jsonEnv),
            .success(.doctor(CLIOutputOptions(json: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["version"], environment: jsonEnv),
            .success(.version(CLIOutputOptions(json: true)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "--human"], environment: jsonEnv),
            .success(.status(CLIOutputOptions(json: false)))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["version", "--human"], environment: jsonEnv),
            .success(.version(CLIOutputOptions(json: false)))
        )

        // Error cases
        XCTAssertEqual(HostDiagnostics.parseCLIArguments([]), .failure(.missingCommand))
        XCTAssertEqual(HostDiagnostics.parseCLIArguments(["--json"]), .failure(.missingCommand))
        XCTAssertEqual(HostDiagnostics.parseCLIArguments(["restart"]), .failure(.unknownCommand("restart")))
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "--fix"]),
            .failure(.unknownOption("--fix", command: "status"))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "extra"]),
            .failure(.unexpectedArgument("extra", command: "status"))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["schema", "bogus"]),
            .failure(.unknownSchemaTarget("bogus"))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "--fields"]),
            .failure(.missingOptionValue("--fields", command: "status"))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "--fields="]),
            .failure(.missingOptionValue("--fields", command: "status"))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "--fields", "overallHealth,bogusField"]),
            .failure(.unknownField("bogusField", command: "status", validFields: HostDiagnostics.statusOutputFields))
        )
        XCTAssertEqual(
            HostDiagnostics.parseCLIArguments(["status", "--human", "--json"]),
            .failure(.conflictingOptions("--human", "--json", command: "status"))
        )
    }

    func testIsJSONModeRequested() {
        XCTAssertFalse(HostDiagnostics.isJSONModeRequested(arguments: ["status"]))
        XCTAssertTrue(HostDiagnostics.isJSONModeRequested(arguments: ["status", "--json"]))
        XCTAssertTrue(HostDiagnostics.isJSONModeRequested(arguments: ["status", "--pretty"]))
        XCTAssertTrue(HostDiagnostics.isJSONModeRequested(arguments: ["status", "--fields", "ok"]))
        XCTAssertTrue(HostDiagnostics.isJSONModeRequested(arguments: ["status", "--fields=ok"]))
        XCTAssertTrue(HostDiagnostics.isJSONModeRequested(arguments: ["schema", "bogus"]))
        XCTAssertTrue(HostDiagnostics.isJSONModeRequested(arguments: ["status", "--bogus"], environment: ["MACGUARD_OUTPUT": "json"]))
        XCTAssertFalse(HostDiagnostics.isJSONModeRequested(arguments: ["status", "--human", "--bogus"], environment: ["MACGUARD_OUTPUT": "json"]))
    }

    // MARK: - Structured Error Envelopes

    func testErrorEnvelopeSuggestionsAndCompactJSON() throws {
        let cmdEnvelope = HostDiagnostics.errorEnvelope(for: .unknownCommand("stauts"))
        XCTAssertFalse(cmdEnvelope.ok)
        XCTAssertEqual(cmdEnvelope.schemaVersion, 1)
        XCTAssertEqual(cmdEnvelope.error.code, "ERR_UNKNOWN_COMMAND")
        XCTAssertEqual(cmdEnvelope.error.category, "usage")
        XCTAssertFalse(cmdEnvelope.error.retryable)
        XCTAssertTrue(cmdEnvelope.error.hint?.contains("Did you mean 'status'?") == true)
        XCTAssertEqual(cmdEnvelope.error.nextCommand, "macguard schema status")

        let optEnvelope = HostDiagnostics.errorEnvelope(for: .unknownOption("--josn", command: "doctor"))
        XCTAssertEqual(optEnvelope.command, "doctor")
        XCTAssertEqual(optEnvelope.error.code, "ERR_UNKNOWN_OPTION")
        XCTAssertEqual(optEnvelope.error.param, "--josn")
        XCTAssertTrue(optEnvelope.error.hint?.contains("Did you mean '--json'?") == true)
        XCTAssertEqual(optEnvelope.error.nextCommand, "macguard schema doctor")

        let fieldEnvelope = HostDiagnostics.errorEnvelope(
            for: .unknownField("overlalHealth", command: "status", validFields: HostDiagnostics.statusOutputFields)
        )
        XCTAssertEqual(fieldEnvelope.command, "status")
        XCTAssertEqual(fieldEnvelope.error.code, "ERR_UNKNOWN_FIELD")
        XCTAssertEqual(fieldEnvelope.error.param, "--fields")
        XCTAssertTrue(fieldEnvelope.error.hint?.contains("Did you mean 'overallHealth'?") == true)
        XCTAssertTrue(fieldEnvelope.error.hint?.contains("Valid fields:") == true)
        XCTAssertEqual(fieldEnvelope.error.nextCommand, "macguard schema status")

        let encoded = try HostDiagnostics.encodeJSON(fieldEnvelope)
        XCTAssertFalse(encoded.contains("\n"))
        XCTAssertFalse(encoded.contains("USAGE:"))
        let decoded = try JSONDecoder().decode(CLIErrorEnvelope.self, from: Data(encoded.utf8))
        XCTAssertEqual(decoded, fieldEnvelope)

        // Internal error envelope
        let internalEnv = HostDiagnostics.internalErrorEnvelope(command: "status", message: "boom")
        XCTAssertEqual(internalEnv.error.code, "ERR_INTERNAL")
        XCTAssertEqual(internalEnv.error.category, "internal")
        XCTAssertFalse(internalEnv.error.retryable)

        // Untrusted ANSI / Tag chars in unknown option never leak into hint or nextCommand
        let poisonedOpt = "\u{1B}[31m--evil\u{E0041}\u{1B}[0m"
        let poisonedEnv = HostDiagnostics.errorEnvelope(for: .unknownOption(poisonedOpt, command: "status"))
        XCTAssertFalse(poisonedEnv.error.message.contains("\u{1B}"))
        XCTAssertFalse(poisonedEnv.error.message.contains("\u{E0041}"))
        XCTAssertFalse(poisonedEnv.error.hint?.contains("evil") == true)
        XCTAssertFalse(poisonedEnv.error.nextCommand?.contains("evil") == true)
    }

    // MARK: - Semver Version & Offline Schema Subcommand

    func testVersionReportAndSemver() throws {
        XCTAssertEqual(HostDiagnostics.cliVersion, "1.2.0")
        XCTAssertEqual(HostDiagnostics.cliVersionText, "MacGuard CLI 1.2.0")

        let versionReport = HostDiagnostics.buildVersionReport()
        XCTAssertTrue(versionReport.ok)
        XCTAssertEqual(versionReport.schemaVersion, 1)
        XCTAssertEqual(versionReport.command, "version")
        XCTAssertEqual(versionReport.cliVersion, "1.2.0")

        let compact = try HostDiagnostics.encodeJSON(versionReport)
        XCTAssertFalse(compact.contains("\n"))
        let decoded = try JSONDecoder().decode(CLIVersionReport.self, from: Data(compact.utf8))
        XCTAssertEqual(decoded, versionReport)

        let projected = try HostDiagnostics.encodeJSON(versionReport, fields: ["cliVersion", "schemaVersion"])
        let projectedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(projected.utf8)) as? [String: Any])
        XCTAssertEqual(Set(projectedObj.keys), Set(["cliVersion", "schemaVersion"]))
        XCTAssertEqual(projectedObj["cliVersion"] as? String, "1.2.0")
    }

    func testSchemaReportAndSingleSourceOfTruthFields() throws {
        let fullSchema = HostDiagnostics.buildSchemaReport()
        XCTAssertTrue(fullSchema.ok)
        XCTAssertEqual(fullSchema.schemaVersion, 1)
        XCTAssertEqual(fullSchema.command, "schema")
        XCTAssertEqual(fullSchema.cliVersion, "1.2.0")
        XCTAssertEqual(fullSchema.commands.map(\.name), ["status", "doctor", "version", "schema"])

        for spec in fullSchema.commands {
            XCTAssertEqual(spec.riskTier, "read")
            XCTAssertTrue(spec.idempotent)
            XCTAssertFalse(spec.examples.isEmpty)
            XCTAssertFalse(spec.outputFields.isEmpty)
        }

        let doctorSchema = HostDiagnostics.buildSchemaReport(target: "doctor")
        XCTAssertEqual(doctorSchema.commands.count, 1)
        let doctorSpec = try XCTUnwrap(doctorSchema.commands.first)
        XCTAssertEqual(doctorSpec.name, "doctor")
        XCTAssertTrue(doctorSpec.exitCodes["10"]?.contains("valid JSON") == true)
        XCTAssertTrue(doctorSpec.exitCodes["11"]?.contains("valid JSON") == true)

        let compact = try HostDiagnostics.encodeJSON(fullSchema)
        XCTAssertFalse(compact.contains("\n"))
        let decoded = try JSONDecoder().decode(CLISchemaReport.self, from: Data(compact.utf8))
        XCTAssertEqual(decoded, fullSchema)

        // Verify schema outputFields stay 100% aligned with actual encoded JSON keys.
        let schemaJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(compact.utf8)) as? [String: Any])
        XCTAssertEqual(Set(schemaJSON.keys), Set(HostDiagnostics.schemaOutputFields))

        let versionCompact = try HostDiagnostics.encodeJSON(HostDiagnostics.buildVersionReport())
        let versionJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(versionCompact.utf8)) as? [String: Any])
        XCTAssertEqual(Set(versionJSON.keys), Set(HostDiagnostics.versionOutputFields))
    }

    // MARK: - Status Report, Compact JSON, Float Rounding & --fields Projection

    func testStatusReportHealthyJSONAndFormatting() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_767_000_000)
        let rootDisk = DiskSpaceMetrics(
            name: "Macintosh HD",
            mountPath: "/",
            freeGB: 180.5,
            totalGB: 500.0,
            importantFreeGB: 195.0,
            isSystemVolume: true
        )
        let metrics = SystemMetrics(
            cpuPercent: 18.4,
            cpuUserPercent: 12.1,
            cpuSystemPercent: 6.3,
            memoryUsedGB: 14.2,
            memoryTotalGB: 32.0,
            swapUsedMB: 512,
            swapTotalMB: 2048,
            uploadBytesPerSec: 12_500,
            downloadBytesPerSec: 256_000,
            rootDisk: rootDisk,
            volumes: [rootDisk],
            battery: .none,
            uptimeSeconds: 93_600,
            thermalState: .nominal
        )
        let power = HostPowerStatus(
            autoRestartOnPowerLoss: true,
            acSleepMinutes: 0,
            acDiskSleepMinutes: 0,
            acWakeOnNetwork: true,
            acPowerNap: false,
            fileVaultEnabled: true,
            autoOSUpdateRestart: false
        )
        let snapshot = GuardStatusSnapshot(
            timestamp: fixedDate,
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [
                DaemonMetric(name: "fseventsd", pid: 101, memoryMB: 180, compressedMB: 12, state: "sleeping", thresholdMB: 4096),
                DaemonMetric(name: "mds", pid: 102, memoryMB: 120, compressedMB: 4, state: "sleeping", thresholdMB: 2048),
                DaemonMetric(name: "mds_stores", pid: 103, memoryMB: 220, compressedMB: 8, state: "sleeping", thresholdMB: 2048)
            ],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults,
            hostPower: power,
            webhookConfiguredOnHost: true,
            apfsLocalSnapshotCount: 2
        )

        let report = HostDiagnostics.buildStatusReport(
            snapshot: snapshot,
            metrics: metrics,
            hostname: "studio-host",
            heartbeatConfigured: true
        )

        XCTAssertTrue(report.ok)
        XCTAssertEqual(report.schemaVersion, 1)
        XCTAssertEqual(report.command, "status")
        XCTAssertEqual(report.cliVersion, "1.2.0")
        XCTAssertEqual(report.hostname, "studio-host")
        XCTAssertEqual(report.overallHealth, .healthy)
        XCTAssertEqual(report.exitCode, 0)
        XCTAssertTrue(report.warnings.isEmpty)
        XCTAssertTrue(report.watchdog.webhookConfigured)
        XCTAssertTrue(report.watchdog.heartbeatConfigured)

        // Default encodeJSON is single-line compact JSON.
        let defaultCompactJSON = try HostDiagnostics.encodeJSON(report)
        let prettyJSON = try HostDiagnostics.encodeJSON(report, prettyPrinted: true)
        XCTAssertFalse(defaultCompactJSON.contains("\n"))
        XCTAssertTrue(prettyJSON.contains("\n"))

        // Verify schema outputFields align with actual encoded keys.
        let rawObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(defaultCompactJSON.utf8)) as? [String: Any])
        XCTAssertEqual(Set(rawObj.keys), Set(HostDiagnostics.statusOutputFields))

        let decoded = try JSONDecoder().decode(CLIStatusReport.self, from: Data(defaultCompactJSON.utf8))
        XCTAssertEqual(decoded, report)

        // --fields projection keeps only requested keys and rejects unknown keys.
        let projected = try HostDiagnostics.encodeJSON(
            report,
            prettyPrinted: false,
            fields: ["overallHealth", "exitCode", "memoryPressure"]
        )
        XCTAssertFalse(projected.contains("\n"))
        let projectedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(projected.utf8)) as? [String: Any])
        XCTAssertEqual(Set(projectedObj.keys), Set(["overallHealth", "exitCode", "memoryPressure"]))
        XCTAssertEqual(projectedObj["overallHealth"] as? String, "healthy")
        XCTAssertEqual(projectedObj["exitCode"] as? Int, 0)

        XCTAssertThrowsError(
            try HostDiagnostics.encodeJSON(report, fields: ["overlalHealth"])
        ) { error in
            guard case CLIParseError.unknownField(let field, let command, _) = error else {
                return XCTFail("Expected CLIParseError.unknownField, got \(error)")
            }
            XCTAssertEqual(field, "overlalHealth")
            XCTAssertEqual(command, "status")
        }

        let human = HostDiagnostics.formatStatusHuman(report)
        XCTAssertTrue(human.contains("MacGuard Status — studio-host [HEALTHY]"))
        XCTAssertTrue(human.contains("CPU:"))
        XCTAssertTrue(human.contains("Watchdog:"))
        XCTAssertTrue(human.contains("Webhook: configured"))
        XCTAssertTrue(human.contains("Heartbeat: configured"))
        XCTAssertFalse(human.contains("\u{001B}["))
    }

    func testFloatRoundingEliminatesLongPrecisionNoise() throws {
        let noisyDisk = DiskSpaceMetrics(
            name: "Macintosh HD",
            mountPath: "/",
            freeGB: 180.56789123456789,
            totalGB: 499.96317491234567,
            importantFreeGB: 195.12345678901234,
            isSystemVolume: true
        )
        let noisyBattery = BatteryMetrics(
            hasBattery: true,
            chargePercent: 95,
            isPluggedIn: true,
            isCharging: false,
            temperatureC: 31.45678901234567,
            fullChargeDurationSeconds: 120
        )
        let noisyMetrics = SystemMetrics(
            cpuPercent: 54.385964912280706,
            cpuUserPercent: 32.142857142857146,
            cpuSystemPercent: 22.24310776942356,
            memoryUsedGB: 14.234567891234567,
            memoryTotalGB: 31.999999999999996,
            swapUsedMB: 128,
            swapTotalMB: 2048,
            uploadBytesPerSec: 12_500.678912345678,
            downloadBytesPerSec: 256_000.987654321098,
            rootDisk: noisyDisk,
            volumes: [noisyDisk],
            battery: noisyBattery,
            uptimeSeconds: 93_600.123456789012,
            thermalState: .nominal
        )
        let snapshot = GuardStatusSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_767_000_000),
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [],
            runawayProcesses: [
                RunawayProcess(
                    pid: 4242,
                    name: "build-worker",
                    cpuPercent: 98.76543210987654,
                    memoryMB: 1024,
                    state: "running",
                    isCurrentUser: true,
                    reason: .sustainedHighCPU
                )
            ],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults
        )

        let report = HostDiagnostics.buildStatusReport(
            snapshot: snapshot,
            metrics: noisyMetrics,
            hostname: "studio-host",
            memoryPressure: .warn
        )

        XCTAssertEqual(report.metrics.cpuPercent, 54.4)
        XCTAssertEqual(report.metrics.cpuUserPercent, 32.1)
        XCTAssertEqual(report.metrics.cpuSystemPercent, 22.2)
        XCTAssertEqual(report.metrics.memoryUsedGB, 14.23)
        XCTAssertEqual(report.metrics.memoryTotalGB, 32.0)
        XCTAssertEqual(report.metrics.rootDisk.freeGB, 180.57)
        XCTAssertEqual(report.metrics.rootDisk.totalGB, 499.96)
        XCTAssertEqual(report.metrics.rootDisk.importantFreeGB, 195.12)
        XCTAssertEqual(report.metrics.uploadBytesPerSec, 12_500.7)
        XCTAssertEqual(report.metrics.downloadBytesPerSec, 256_001.0)
        XCTAssertEqual(report.metrics.uptimeSeconds, 93_600.1)
        XCTAssertEqual(report.metrics.battery.temperatureC, 31.5)
        XCTAssertEqual(report.runawayProcesses.first?.cpuPercent, 98.8)

        // Ensure warnings[] includes runaway process and elevated memory pressure.
        let warningIDs = Set(report.warnings.map(\.id))
        XCTAssertTrue(warningIDs.contains("runaway_processes"))
        XCTAssertTrue(warningIDs.contains("memory_pressure"))

        let json = try HostDiagnostics.encodeJSON(report)
        XCTAssertFalse(json.contains("54.3859649"))
        XCTAssertFalse(json.contains("180.567891"))
        XCTAssertFalse(json.contains("31.456789"))
        XCTAssertTrue(json.contains("\"cpuPercent\":54.4"))
        XCTAssertTrue(json.contains("\"freeGB\":180.57"))

        // Projected JSON via JSONSerialization must also preserve clean rounded floats without 15-digit noise.
        let projectedMetrics = try HostDiagnostics.encodeJSON(report, fields: ["metrics"])
        XCTAssertFalse(projectedMetrics.contains("54.39999"))
        XCTAssertFalse(projectedMetrics.contains("180.56999"))
        XCTAssertTrue(projectedMetrics.contains("\"cpuPercent\":54.4"))
        XCTAssertTrue(projectedMetrics.contains("\"freeGB\":180.57"))
        XCTAssertTrue(projectedMetrics.contains("\"temperatureC\":31.5"))
    }

    // MARK: - Doctor Report, Readiness, Hints, Warnings, Security Boundary & Secret Redaction

    func testDoctorReportHealthyIgnoresFileVaultAndSecurityPosture() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_767_000_000)
        let rootDisk = DiskSpaceMetrics(mountPath: "/", freeGB: 120.0, totalGB: 500.0, isSystemVolume: true)
        let metrics = SystemMetrics(
            cpuPercent: 5.0,
            cpuUserPercent: 3.0,
            cpuSystemPercent: 2.0,
            memoryUsedGB: 8.0,
            memoryTotalGB: 32.0,
            swapUsedMB: 0,
            swapTotalMB: 0,
            uploadBytesPerSec: 0,
            downloadBytesPerSec: 0,
            rootDisk: rootDisk,
            volumes: [rootDisk],
            battery: .none,
            uptimeSeconds: 3600,
            thermalState: .nominal
        )
        let power = HostPowerStatus(
            autoRestartOnPowerLoss: true,
            acSleepMinutes: 0,
            acDiskSleepMinutes: 0,
            acWakeOnNetwork: true,
            acPowerNap: false,
            fileVaultEnabled: true,
            autoOSUpdateRestart: false
        )
        let snapshot = GuardStatusSnapshot(
            timestamp: fixedDate,
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [
                DaemonMetric(name: "fseventsd", pid: 10, memoryMB: 100, compressedMB: 0, state: "sleeping", thresholdMB: 4096)
            ],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults,
            hostPower: power,
            webhookConfiguredOnHost: false,
            apfsLocalSnapshotCount: 0
        )
        let posture = HostSecurityPosture(sipEnabled: true, gatekeeperEnabled: true, firewallEnabled: false)
        let artifacts = [
            CLIDaemonArtifact(id: "watchdog_plist", path: GuardService.installedPlistPath, exists: true, isSymlink: false, isSecret: false, permissionsOctal: "0644"),
            CLIDaemonArtifact(id: "watchdog_webhook", path: GuardService.installedWebhookPath, exists: false, isSymlink: false, isSecret: true, permissionsOctal: nil),
            CLIDaemonArtifact(id: "watchdog_heartbeat", path: HostDiagnostics.installedHeartbeatPath, exists: false, isSymlink: false, isSecret: true, permissionsOctal: nil)
        ]

        let report = HostDiagnostics.buildDoctorReport(
            snapshot: snapshot,
            metrics: metrics,
            securityPosture: posture,
            daemonArtifacts: artifacts,
            hostname: "mini-24x7"
        )

        // FileVault is strictly informational (.info) and must never degrade health or passed/total.
        XCTAssertTrue(report.ok)
        XCTAssertEqual(report.command, "doctor")
        XCTAssertEqual(report.cliVersion, "1.2.0")
        XCTAssertEqual(report.overallHealth, .healthy)
        XCTAssertEqual(report.exitCode, 0)
        XCTAssertTrue(report.warnings.isEmpty)
        XCTAssertEqual(report.readinessSummary.passed, report.readinessSummary.total)
        let fvCheck = try XCTUnwrap(report.readinessChecks.first(where: { $0.id == "filevault" }))
        XCTAssertTrue(fvCheck.informational)
        XCTAssertEqual(fvCheck.status, .info)
        XCTAssertNil(fvCheck.hint)
        XCTAssertTrue(report.readinessChecks.allSatisfy { $0.hint == nil })

        let compact = try HostDiagnostics.encodeJSON(report)
        XCTAssertFalse(compact.contains("\n"))
        let rawObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(compact.utf8)) as? [String: Any])
        XCTAssertEqual(Set(rawObj.keys), Set(HostDiagnostics.doctorOutputFields))

        let decoded = try JSONDecoder().decode(CLIDoctorReport.self, from: Data(compact.utf8))
        XCTAssertEqual(decoded, report)

        let human = HostDiagnostics.formatDoctorHuman(report)
        XCTAssertTrue(human.contains("MacGuard Doctor — mini-24x7 [HEALTHY]"))
        XCTAssertTrue(human.contains("SIP:        enabled"))
        XCTAssertTrue(human.contains("Firewall:   disabled"))
        XCTAssertTrue(human.contains("(secret redacted)"))
        XCTAssertFalse(human.contains("\u{001B}["))
    }

    func testDoctorReportCriticalProvidesHintsAndWarnings() throws {
        let rootDisk = DiskSpaceMetrics(mountPath: "/", freeGB: 100.0, totalGB: 500.0, isSystemVolume: true)
        let battery = BatteryMetrics(
            hasBattery: true,
            chargePercent: 95,
            isPluggedIn: true,
            isCharging: false,
            temperatureC: 31.0,
            fullChargeDurationSeconds: 0
        )
        let metrics = SystemMetrics(
            cpuPercent: 10,
            cpuUserPercent: 6,
            cpuSystemPercent: 4,
            memoryUsedGB: 10,
            memoryTotalGB: 32,
            swapUsedMB: 0,
            swapTotalMB: 0,
            uploadBytesPerSec: 0,
            downloadBytesPerSec: 0,
            rootDisk: rootDisk,
            volumes: [rootDisk],
            battery: battery
        )
        let power = HostPowerStatus(
            autoRestartOnPowerLoss: nil,
            acSleepMinutes: 15,
            acDiskSleepMinutes: 0,
            acWakeOnNetwork: true,
            fileVaultEnabled: true,
            autoOSUpdateRestart: false,
            closedDisplaySleepDisabled: true,
            closedDisplayGuardLoaded: false
        )
        let snapshot = GuardStatusSnapshot(
            timestamp: Date(),
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults,
            hostPower: power
        )

        let report = HostDiagnostics.buildDoctorReport(
            snapshot: snapshot,
            metrics: metrics,
            securityPosture: .unknown,
            daemonArtifacts: [],
            hostname: "macbook-host",
            memoryPressure: .critical
        )

        XCTAssertEqual(report.overallHealth, .critical)
        XCTAssertEqual(report.exitCode, 11)
        let clamshellCheck = try XCTUnwrap(report.readinessChecks.first(where: { $0.id == "closed_display" }))
        XCTAssertEqual(clamshellCheck.status, .fail)
        XCTAssertNotNil(clamshellCheck.hint)
        XCTAssertTrue(clamshellCheck.hint?.contains("disablesleep 0") == true)

        let acCheck = try XCTUnwrap(report.readinessChecks.first(where: { $0.id == "ac_power" }))
        XCTAssertEqual(acCheck.status, .warn)
        XCTAssertNotNil(acCheck.hint)

        let warningIDs = Set(report.warnings.map(\.id))
        XCTAssertTrue(warningIDs.contains("closed_display"))
        XCTAssertTrue(warningIDs.contains("ac_power"))
        XCTAssertTrue(warningIDs.contains("memory_pressure"))
        XCTAssertEqual(report.warnings.first(where: { $0.id == "closed_display" })?.severity, .fail)
    }

    // MARK: - P2 Untrusted OS String Sanitization (IPI Defense)

    func testSanitizeUntrustedStringIPIDefense() {
        // ANSI CSI sequence stripped
        XCTAssertEqual(
            HostDiagnostics.sanitizeUntrustedString("\u{1B}[31mRED\u{1B}[0m-host"),
            "RED-host"
        )
        // ANSI OSC sequence terminated by BEL and by ST (ESC \)
        XCTAssertEqual(
            HostDiagnostics.sanitizeUntrustedString("\u{1B}]0;evil title\u{07}safe-host"),
            "safe-host"
        )
        XCTAssertEqual(
            HostDiagnostics.sanitizeUntrustedString("\u{1B}]8;;https://evil.example\u{1B}\\click\u{1B}]8;;\u{1B}\\"),
            "click"
        )
        // C0 / DEL / C1 stripped and \r/\n/\t normalized to single space
        XCTAssertEqual(
            HostDiagnostics.sanitizeUntrustedString("line1\r\nline2\tline3\u{00}\u{07}\u{7F}\u{85}\u{9B}end"),
            "line1 line2 line3end"
        )
        // Unicode BiDi overrides & isolates stripped
        XCTAssertEqual(
            HostDiagnostics.sanitizeUntrustedString("proc\u{202E}gpj.exe\u{202C}\u{2066}iso\u{2069}"),
            "procgpj.exeiso"
        )
        // Unicode Tag hidden characters (U+E0000...U+E007F) stripped
        XCTAssertEqual(
            HostDiagnostics.sanitizeUntrustedString("clean\u{E0000}\u{E0041}\u{E0042}\u{E007F}-name"),
            "clean-name"
        )
        // Length capped to maxLength
        let longInput = String(repeating: "a", count: 200)
        XCTAssertEqual(HostDiagnostics.sanitizeUntrustedString(longInput, maxLength: 128).count, 128)
        XCTAssertEqual(HostDiagnostics.sanitizeUntrustedString(longInput, maxLength: 16).count, 16)
    }

    func testReportsSanitizeUntrustedOSStrings() throws {
        let poisonedVolume = DiskSpaceMetrics(
            name: "\u{1B}[31mBuild\u{202E}Drive\u{E0041}\u{1B}[0m",
            mountPath: "/Volumes/Build\n\u{1B}]0;title\u{07}\u{E0041}Disk",
            freeGB: 100.0,
            totalGB: 500.0,
            isSystemVolume: false
        )
        let metrics = SystemMetrics(
            cpuPercent: 10,
            cpuUserPercent: 6,
            cpuSystemPercent: 4,
            memoryUsedGB: 10,
            memoryTotalGB: 32,
            swapUsedMB: 0,
            swapTotalMB: 0,
            uploadBytesPerSec: 0,
            downloadBytesPerSec: 0,
            rootDisk: poisonedVolume,
            volumes: [poisonedVolume],
            battery: .none
        )
        let snapshot = GuardStatusSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_767_000_000),
            daemonInstalled: true,
            daemonLoaded: true,
            daemons: [],
            runawayProcesses: [
                RunawayProcess(
                    pid: 99,
                    name: "\u{1B}[33mevil\u{202E}\u{E0041}\nproc\u{1B}[0m",
                    cpuPercent: 95.0,
                    memoryMB: 256,
                    state: "running",
                    isCurrentUser: true,
                    reason: .sustainedHighCPU
                )
            ],
            spotlightVolumes: [],
            recentLogs: [],
            config: .defaults
        )
        let consumers = [
            MemoryAttributionEntry(
                pid: 88,
                name: "helper\u{202E}\u{E0041}\u{2066}app\u{2069}",
                memoryMB: 2048,
                isCurrentUser: true
            )
        ]

        let statusReport = HostDiagnostics.buildStatusReport(
            snapshot: snapshot,
            metrics: metrics,
            hostname: "\u{1B}]0;pwn\u{07}studio\u{202E}\u{E0041}\nhost",
            topMemoryConsumers: consumers
        )

        XCTAssertEqual(statusReport.hostname, "studio host")
        XCTAssertEqual(statusReport.runawayProcesses.first?.name, "evil proc")
        XCTAssertEqual(statusReport.topMemoryConsumers.first?.name, "helperapp")
        XCTAssertEqual(statusReport.metrics.volumes.first?.name, "BuildDrive")
        XCTAssertEqual(statusReport.metrics.volumes.first?.mountPath, "/Volumes/Build Disk")

        let statusJSON = try HostDiagnostics.encodeJSON(statusReport)
        XCTAssertFalse(statusJSON.contains("\u{1B}"))
        XCTAssertFalse(statusJSON.contains("\u{202E}"))
        XCTAssertFalse(statusJSON.contains("\u{2066}"))
        XCTAssertFalse(statusJSON.contains("\u{E0041}"))

        let doctorReport = HostDiagnostics.buildDoctorReport(
            snapshot: snapshot,
            metrics: metrics,
            securityPosture: .unknown,
            daemonArtifacts: [],
            hostname: "\u{1B}[31mmini\u{E0041}\u{1B}[0m"
        )
        XCTAssertEqual(doctorReport.hostname, "mini")
        let doctorJSON = try HostDiagnostics.encodeJSON(doctorReport)
        XCTAssertFalse(doctorJSON.contains("\u{1B}"))
        XCTAssertFalse(doctorJSON.contains("\u{E0041}"))
    }

    // MARK: - Secret Metadata Inspection & Live Sampling

    func testInspectPathMetadataDoesNotReadSecretContents() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macguard-cli-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let secretToken = "https://hooks.example.invalid/SUPER-SECRET-TOKEN-99999"
        let secretFile = tmpDir.appendingPathComponent("macguard-watchdog.webhook")
        try Data("WEBHOOK_URL=\(secretToken)\n".utf8).write(to: secretFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secretFile.path)

        let artifact = HostDiagnostics.inspectPathMetadata(
            id: "watchdog_webhook",
            path: secretFile.path,
            isSecret: true
        )
        XCTAssertTrue(artifact.exists)
        XCTAssertFalse(artifact.isSymlink)
        XCTAssertTrue(artifact.isSecret)
        XCTAssertEqual(artifact.permissionsOctal, "0600")

        let encoded = try HostDiagnostics.encodeJSON(artifact, prettyPrinted: false)
        XCTAssertFalse(encoded.contains(secretToken))
        XCTAssertFalse(encoded.contains("SUPER-SECRET-TOKEN"))

        let symlinkPath = tmpDir.appendingPathComponent("symlink-test")
        try FileManager.default.createSymbolicLink(atPath: symlinkPath.path, withDestinationPath: secretFile.path)
        let symlinkArtifact = HostDiagnostics.inspectPathMetadata(
            id: "symlink_test",
            path: symlinkPath.path,
            isSecret: false
        )
        XCTAssertTrue(symlinkArtifact.exists)
        XCTAssertTrue(symlinkArtifact.isSymlink)
    }

    func testSampleMetricsForCLIReturnsFiniteValues() {
        let metrics = HostDiagnostics.sampleMetricsForCLI(intervalSeconds: 0.15)
        XCTAssertGreaterThan(metrics.memoryTotalGB, 0)
        XCTAssertGreaterThanOrEqual(metrics.cpuPercent, 0)
        XCTAssertLessThanOrEqual(metrics.cpuPercent, 100)
        XCTAssertGreaterThan(metrics.rootDisk.totalGB, 0)
    }

    func testInspectDaemonArtifactsIncludesMacGuardHelperInsteadOfLegacyClamshellScript() {
        let artifacts = HostDiagnostics.inspectDaemonArtifacts()
        let ids = artifacts.map(\.id)
        XCTAssertTrue(ids.contains("macguard_helper"))
        XCTAssertFalse(ids.contains("clamshell_script"))
        XCTAssertEqual(
            artifacts.first(where: { $0.id == "macguard_helper" })?.path,
            GuardService.installedHelperPath
        )
    }
}
