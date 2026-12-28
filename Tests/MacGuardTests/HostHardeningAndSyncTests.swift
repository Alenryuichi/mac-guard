import Darwin
import Foundation
import XCTest
@testable import MacGuardCore

final class HostHardeningAndSyncTests: XCTestCase {
    // MARK: - Helpers

    private struct TempHostFixture {
        let root: URL
        let libexecDir: URL
        let etcDir: URL
        let launchDaemonsDir: URL
        let bundledDir: URL
        let installedPaths: HostArtifactAuditPaths
        let bundledPaths: BundledDaemonArtifactPaths

        func cleanup() {
            try? FileManager.default.removeItem(at: self.root)
        }
    }

    private func makeFixture() throws -> TempHostFixture {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("macguard-sync-test-\(UUID().uuidString)", isDirectory: true)
        let libexecDir = root.appendingPathComponent("usr/local/libexec", isDirectory: true)
        let etcDir = root.appendingPathComponent("usr/local/etc", isDirectory: true)
        let launchDaemonsDir = root.appendingPathComponent("Library/LaunchDaemons", isDirectory: true)
        let bundledDir = root.appendingPathComponent("Bundled", isDirectory: true)

        for dir in [libexecDir, etcDir, launchDaemonsDir, bundledDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        }

        let bundledWdScript = bundledDir.appendingPathComponent("macguard-watchdog.sh")
        let bundledWdPlist = bundledDir.appendingPathComponent("io.github.macguard.watchdog.plist")
        let bundledHelper = bundledDir.appendingPathComponent("macguard-cli")
        let bundledCsPlist = bundledDir.appendingPathComponent("io.github.macguard.clamshell.plist")

        try "#!/bin/bash\necho watchdog-v1.2.0\n".write(to: bundledWdScript, atomically: true, encoding: .utf8)
        try "<plist>watchdog-v1.2.0</plist>\n".write(to: bundledWdPlist, atomically: true, encoding: .utf8)
        try "helper-binary-v1.2.0\n".write(to: bundledHelper, atomically: true, encoding: .utf8)
        try "<plist>clamshell-v1.2.0</plist>\n".write(to: bundledCsPlist, atomically: true, encoding: .utf8)

        let installedPaths = HostArtifactAuditPaths(
            libexecDirectory: libexecDir.path,
            etcDirectory: etcDir.path,
            watchdogScriptPath: libexecDir.appendingPathComponent("macguard-watchdog.sh").path,
            watchdogPlistPath: launchDaemonsDir.appendingPathComponent("io.github.macguard.watchdog.plist").path,
            watchdogConfigPath: etcDir.appendingPathComponent("macguard-watchdog.conf").path,
            watchdogWebhookPath: etcDir.appendingPathComponent("macguard-watchdog.webhook").path,
            watchdogHeartbeatPath: etcDir.appendingPathComponent("macguard-watchdog.heartbeat").path,
            helperBinaryPath: libexecDir.appendingPathComponent("macguard-helper").path,
            clamshellScriptPath: libexecDir.appendingPathComponent("macguard-clamshell.sh").path,
            clamshellPlistPath: launchDaemonsDir.appendingPathComponent("io.github.macguard.clamshell.plist").path
        )

        let bundledPaths = BundledDaemonArtifactPaths(
            watchdogScriptPath: bundledWdScript.path,
            watchdogPlistPath: bundledWdPlist.path,
            helperBinaryPath: bundledHelper.path,
            clamshellScriptPath: nil,
            clamshellPlistPath: bundledCsPlist.path
        )

        return TempHostFixture(
            root: root,
            libexecDir: libexecDir,
            etcDir: etcDir,
            launchDaemonsDir: launchDaemonsDir,
            bundledDir: bundledDir,
            installedPaths: installedPaths,
            bundledPaths: bundledPaths
        )
    }

    private func writeFile(_ content: String, to path: String, mode: Int) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) {
            try fm.removeItem(atPath: path)
        }
        try content.write(toFile: path, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    private func copyBundled(_ src: String?, to dst: String, mode: Int) throws {
        let sourcePath = try XCTUnwrap(src)
        let content = try String(contentsOfFile: sourcePath, encoding: .utf8)
        try self.writeFile(content, to: dst, mode: mode)
    }

    private func assertPassesBashSyntax(_ script: String, label: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-n"]
        let inPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = inPipe
        process.standardError = errPipe
        try process.run()
        inPipe.fileHandleForWriting.write(Data(script.utf8))
        inPipe.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        let stderr = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, "\(label) failed bash -n: \(stderr)")
    }

    // MARK: - Feature #1: SHA-256 & POSIX Audit Tests

    func testSHA256HexKnownVectorAndSymlinkRefusal() throws {
        XCTAssertEqual(
            GuardService.sha256Hex(data: Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )

        let fixture = try self.makeFixture()
        defer { fixture.cleanup() }

        let targetPath = fixture.root.appendingPathComponent("real.txt").path
        let symlinkPath = fixture.root.appendingPathComponent("link.txt").path
        try self.writeFile("abc", to: targetPath, mode: 0o644)
        try FileManager.default.createSymbolicLink(atPath: symlinkPath, withDestinationPath: targetPath)

        XCTAssertEqual(
            GuardService.sha256Hex(regularFileAtPath: targetPath),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        // O_NOFOLLOW must refuse symlinks.
        XCTAssertNil(GuardService.sha256Hex(regularFileAtPath: symlinkPath))
    }

    func testRootlessUserWithNoDaemonInstalledIsNeverPenalized() throws {
        let fixture = try self.makeFixture()
        defer { fixture.cleanup() }

        // Even if /usr/local/libexec does not exist or has unrelated permissions, rootless users
        // who never installed MacGuard must get .notInstalled with zero warnings/anomalies.
        try FileManager.default.removeItem(at: fixture.libexecDir)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.etcDir.path)

        let audit = GuardService.auditHostArtifacts(
            installedPaths: fixture.installedPaths,
            bundledPaths: fixture.bundledPaths,
            watchdogLoaded: false,
            clamshellLoaded: false,
            expectedUID: getuid(),
            expectedGID: getgid()
        )

        XCTAssertEqual(audit.state, .notInstalled)
        XCTAssertFalse(audit.watchdogInstalled)
        XCTAssertFalse(audit.clamshellInstalled)
        XCTAssertFalse(audit.needsSync)
        XCTAssertFalse(audit.hasPermissionAnomaly)
        XCTAssertFalse(audit.needsAttention)
        XCTAssertTrue(audit.driftedArtifacts.isEmpty)
        XCTAssertTrue(audit.permissionAnomalies.isEmpty)
    }

    func testInstalledWatchdogInSyncWithCleanSecretsAndHomebrewGroupWritableDir() throws {
        let fixture = try self.makeFixture()
        defer { fixture.cleanup() }

        // Homebrew-style 0775 directory is traversable and not world-writable -> must pass cleanly.
        try FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: fixture.libexecDir.path)
        try self.copyBundled(fixture.bundledPaths.watchdogScriptPath, to: fixture.installedPaths.watchdogScriptPath, mode: 0o755)
        try self.copyBundled(fixture.bundledPaths.watchdogPlistPath, to: fixture.installedPaths.watchdogPlistPath, mode: 0o644)
        try self.copyBundled(fixture.bundledPaths.helperBinaryPath, to: fixture.installedPaths.helperBinaryPath, mode: 0o755)
        try self.writeFile("FSEVENTSD_MAX_MB=4096\n", to: fixture.installedPaths.watchdogConfigPath, mode: 0o644)
        try self.writeFile("WEBHOOK_URL=https://example.invalid/secret\n", to: fixture.installedPaths.watchdogWebhookPath, mode: 0o600)
        try self.writeFile("HEARTBEAT_URL=https://hc-ping.com/secret\n", to: fixture.installedPaths.watchdogHeartbeatPath, mode: 0o600)

        let audit = GuardService.auditHostArtifacts(
            installedPaths: fixture.installedPaths,
            bundledPaths: fixture.bundledPaths,
            watchdogLoaded: true,
            clamshellLoaded: false,
            expectedUID: getuid(),
            expectedGID: getgid()
        )

        XCTAssertEqual(audit.state, .inSync)
        XCTAssertTrue(audit.watchdogInstalled)
        XCTAssertFalse(audit.clamshellInstalled)
        XCTAssertFalse(audit.needsSync)
        XCTAssertFalse(audit.helperNeedsSync)
        XCTAssertFalse(audit.hasPermissionAnomaly)
        XCTAssertFalse(audit.needsAttention)
        XCTAssertTrue(audit.driftedArtifacts.isEmpty)
        XCTAssertTrue(audit.permissionAnomalies.isEmpty)
    }

    func testNormalVersionDriftSetsNeedsSyncAndNeverFalseAlarmsPermissionAnomaly() throws {
        let fixture = try self.makeFixture()
        defer { fixture.cleanup() }

        try self.writeFile("#!/bin/bash\necho watchdog-v1.0.0\n", to: fixture.installedPaths.watchdogScriptPath, mode: 0o755)
        try self.copyBundled(fixture.bundledPaths.watchdogPlistPath, to: fixture.installedPaths.watchdogPlistPath, mode: 0o644)
        try self.copyBundled(fixture.bundledPaths.helperBinaryPath, to: fixture.installedPaths.helperBinaryPath, mode: 0o755)

        let audit = GuardService.auditHostArtifacts(
            installedPaths: fixture.installedPaths,
            bundledPaths: fixture.bundledPaths,
            watchdogLoaded: true,
            clamshellLoaded: false,
            expectedUID: getuid(),
            expectedGID: getgid()
        )

        XCTAssertEqual(audit.state, .needsSync)
        XCTAssertTrue(audit.watchdogInstalled)
        XCTAssertTrue(audit.watchdogNeedsSync)
        XCTAssertFalse(audit.clamshellInstalled)
        XCTAssertFalse(audit.clamshellNeedsSync)
        XCTAssertFalse(audit.helperNeedsSync)
        XCTAssertTrue(audit.needsSync)
        XCTAssertFalse(audit.hasPermissionAnomaly)
        XCTAssertTrue(audit.permissionAnomalies.isEmpty)
        XCTAssertEqual(audit.driftedArtifacts.count, 1)
        XCTAssertEqual(audit.driftedArtifacts.first?.kind, .watchdogScript)
        XCTAssertNotEqual(audit.driftedArtifacts.first?.bundledSHA256, audit.driftedArtifacts.first?.installedSHA256)
    }

    func testClamshellCheckedOnlyWhenInstalledAndDetectsLegacyScriptAndHelperDrift() throws {
        let fixture = try self.makeFixture()
        defer { fixture.cleanup() }

        // Watchdog is up-to-date, helper is outdated, and legacy macguard-clamshell.sh is still present before upgrade.
        try self.copyBundled(fixture.bundledPaths.watchdogScriptPath, to: fixture.installedPaths.watchdogScriptPath, mode: 0o755)
        try self.copyBundled(fixture.bundledPaths.watchdogPlistPath, to: fixture.installedPaths.watchdogPlistPath, mode: 0o644)
        try self.writeFile("helper-binary-v1.1.0\n", to: fixture.installedPaths.helperBinaryPath, mode: 0o755)
        try self.writeFile("#!/bin/bash\necho clamshell-v1.1.0\n", to: fixture.installedPaths.clamshellScriptPath, mode: 0o755)
        try self.copyBundled(fixture.bundledPaths.clamshellPlistPath, to: fixture.installedPaths.clamshellPlistPath, mode: 0o644)

        let audit = GuardService.auditHostArtifacts(
            installedPaths: fixture.installedPaths,
            bundledPaths: fixture.bundledPaths,
            watchdogLoaded: true,
            clamshellLoaded: true,
            expectedUID: getuid(),
            expectedGID: getgid()
        )

        XCTAssertEqual(audit.state, .needsSync)
        XCTAssertTrue(audit.watchdogInstalled)
        XCTAssertFalse(audit.watchdogNeedsSync)
        XCTAssertTrue(audit.clamshellInstalled)
        XCTAssertTrue(audit.clamshellNeedsSync)
        XCTAssertTrue(audit.helperNeedsSync)
        XCTAssertTrue(audit.needsSync)
        XCTAssertFalse(audit.hasPermissionAnomaly)
        XCTAssertEqual(Set(audit.driftedArtifacts.map(\.kind)), Set([.helperBinary, .clamshellScript]))
    }

    func testPOSIXAuditFlagsSymlinksOnDirectoriesAndInstalledFiles() throws {
        let fixture = try self.makeFixture()
        defer { fixture.cleanup() }

        let decoyDir = fixture.root.appendingPathComponent("decoy-libexec", isDirectory: true)
        try FileManager.default.createDirectory(at: decoyDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.removeItem(at: fixture.libexecDir)
        try FileManager.default.createSymbolicLink(atPath: fixture.libexecDir.path, withDestinationPath: decoyDir.path)

        let realPlist = fixture.root.appendingPathComponent("decoy.plist").path
        try self.writeFile("<plist/>", to: realPlist, mode: 0o644)
        try FileManager.default.createSymbolicLink(atPath: fixture.installedPaths.watchdogPlistPath, withDestinationPath: realPlist)

        let realWebhook = fixture.root.appendingPathComponent("decoy.webhook").path
        try self.writeFile("WEBHOOK_URL=https://example.invalid/hook\n", to: realWebhook, mode: 0o600)
        try FileManager.default.createSymbolicLink(atPath: fixture.installedPaths.watchdogWebhookPath, withDestinationPath: realWebhook)

        let audit = GuardService.auditHostArtifacts(
            installedPaths: fixture.installedPaths,
            bundledPaths: fixture.bundledPaths,
            watchdogLoaded: true,
            clamshellLoaded: false,
            expectedUID: getuid(),
            expectedGID: getgid()
        )

        XCTAssertEqual(audit.state, .permissionAnomaly)
        XCTAssertTrue(audit.hasPermissionAnomaly)
        let symlinkKinds = Set(
            audit.permissionAnomalies
                .filter { $0.anomaly == .symlinkRefused }
                .map(\.kind)
        )
        XCTAssertTrue(symlinkKinds.contains(.libexecDirectory))
        XCTAssertTrue(symlinkKinds.contains(.watchdogPlist))
        XCTAssertTrue(symlinkKinds.contains(.watchdogWebhook))
    }

    func testPOSIXAuditFlags0700NonTraversableDirectoryAndWorldWritableDirectory() throws {
        let fixture = try self.makeFixture()
        defer { fixture.cleanup() }

        try self.copyBundled(fixture.bundledPaths.watchdogScriptPath, to: fixture.installedPaths.watchdogScriptPath, mode: 0o755)
        try self.copyBundled(fixture.bundledPaths.watchdogPlistPath, to: fixture.installedPaths.watchdogPlistPath, mode: 0o644)

        // Simulate v1.0.0 bug: /usr/local/libexec is 0700, /usr/local/etc is world-writable 0777.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.libexecDir.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: fixture.etcDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.libexecDir.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.etcDir.path)
        }

        let audit = GuardService.auditHostArtifacts(
            installedPaths: fixture.installedPaths,
            bundledPaths: fixture.bundledPaths,
            watchdogLoaded: true,
            clamshellLoaded: false,
            expectedUID: getuid(),
            expectedGID: getgid()
        )

        XCTAssertEqual(audit.state, .permissionAnomaly)
        XCTAssertTrue(audit.permissionAnomalies.contains {
            $0.kind == .libexecDirectory && $0.anomaly == .directoryNotTraversable
        })
        XCTAssertTrue(audit.permissionAnomalies.contains {
            $0.kind == .etcDirectory && $0.anomaly == .invalidPermissions
        })
    }

    func testPOSIXAuditEnforcesRootWheelOwnershipAndStrict0600ForSecretsWithoutReadingContent() throws {
        let fixture = try self.makeFixture()
        defer { fixture.cleanup() }

        try self.copyBundled(fixture.bundledPaths.watchdogScriptPath, to: fixture.installedPaths.watchdogScriptPath, mode: 0o755)
        try self.copyBundled(fixture.bundledPaths.watchdogPlistPath, to: fixture.installedPaths.watchdogPlistPath, mode: 0o644)
        // Permissive .webhook (0644) and unreadable .heartbeat (0000) to prove metadata-only lstat check.
        try self.writeFile("WEBHOOK_URL=https://example.invalid/never-read\n", to: fixture.installedPaths.watchdogWebhookPath, mode: 0o644)
        try self.writeFile("HEARTBEAT_URL=https://example.invalid/never-read\n", to: fixture.installedPaths.watchdogHeartbeatPath, mode: 0o000)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.installedPaths.watchdogHeartbeatPath)
        }

        // First test mode violations with current user UID/GID.
        let modeAudit = GuardService.auditHostArtifacts(
            installedPaths: fixture.installedPaths,
            bundledPaths: fixture.bundledPaths,
            watchdogLoaded: true,
            clamshellLoaded: false,
            expectedUID: getuid(),
            expectedGID: getgid()
        )
        XCTAssertEqual(modeAudit.state, .permissionAnomaly)
        XCTAssertTrue(modeAudit.permissionAnomalies.contains {
            $0.kind == .watchdogWebhook && $0.anomaly == .invalidPermissions
        })
        XCTAssertTrue(modeAudit.permissionAnomalies.contains {
            $0.kind == .watchdogHeartbeat && $0.anomaly == .invalidPermissions
        })

        // Next verify root:wheel (0:0) ownership check catches non-root owned temp files.
        if getuid() != 0 {
            let ownerAudit = GuardService.auditHostArtifacts(
                installedPaths: fixture.installedPaths,
                bundledPaths: fixture.bundledPaths,
                watchdogLoaded: true,
                clamshellLoaded: false,
                expectedUID: 0,
                expectedGID: 0
            )
            XCTAssertEqual(ownerAudit.state, .permissionAnomaly)
            XCTAssertTrue(ownerAudit.permissionAnomalies.contains {
                $0.kind == .watchdogScript && $0.anomaly == .invalidOwnership
            })
            XCTAssertTrue(ownerAudit.permissionAnomalies.contains {
                $0.kind == .watchdogWebhook && $0.anomaly == .invalidOwnership
            })
        }
    }

    // MARK: - Feature #1: Resync Script Builder Tests

    func testBuildResyncInstalledDaemonsScriptSkippedEmitsSkippedMarker() throws {
        let lines = GuardService.buildResyncInstalledDaemonsScriptLines(
            syncWatchdog: false,
            watchdogScriptSourcePath: nil,
            watchdogPlistSourcePath: nil,
            syncClamshell: false,
            clamshellPlistSourcePath: nil,
            syncHelper: false,
            helperSourcePath: nil
        )
        XCTAssertEqual(lines, ["echo \"MACGUARD_DAEMON_SYNC=SKIPPED\""])
        try self.assertPassesBashSyntax((["set -e"] + lines).joined(separator: "\n"), label: "resync-skipped")
    }

    func testBuildResyncInstalledDaemonsScriptEnforcesTraversableDirsAtomicMvKickstartAndNeverTouchesSecrets() throws {
        let script = GuardService.buildResyncInstalledDaemonsScript(
            syncWatchdog: true,
            watchdogScriptSourcePath: "/Applications/MacGuard.app/Contents/Resources/macguard-watchdog.sh",
            watchdogPlistSourcePath: "/Applications/MacGuard.app/Contents/Resources/io.github.macguard.watchdog.plist",
            syncClamshell: true,
            clamshellPlistSourcePath: "/Applications/MacGuard.app/Contents/Resources/io.github.macguard.clamshell.plist",
            syncHelper: true,
            helperSourcePath: "/Applications/MacGuard.app/Contents/MacOS/macguard-cli",
            targetLogPath: GuardService.defaultLogPath
        )

        let umask022 = try XCTUnwrap(script.range(of: "umask 022"))
        let symlinkGuard = try XCTUnwrap(script.range(of: "Refusing symlink directory"))
        let mkdirRange = try XCTUnwrap(script.range(of: "mkdir -p "))
        let chmodRange = try XCTUnwrap(script.range(of: "chmod a+rX "))
        let umask077 = try XCTUnwrap(script.range(of: "umask 077"))
        let mktempRange = try XCTUnwrap(script.range(of: "mktemp "))
        let mvRange = try XCTUnwrap(script.range(of: "mv -f "))

        XCTAssertLessThan(umask022.lowerBound, symlinkGuard.lowerBound)
        XCTAssertLessThan(symlinkGuard.lowerBound, mkdirRange.lowerBound)
        XCTAssertLessThan(mkdirRange.lowerBound, chmodRange.lowerBound)
        XCTAssertLessThan(chmodRange.lowerBound, umask077.lowerBound)
        XCTAssertLessThan(umask077.lowerBound, mktempRange.lowerBound)
        XCTAssertLessThan(mktempRange.lowerBound, mvRange.lowerBound)

        // Atomically syncs macguard-helper, removes obsolete macguard-clamshell.sh, kickstarts loaded daemons.
        XCTAssertTrue(script.contains("install -m 755 -o root -g wheel '/Applications/MacGuard.app/Contents/MacOS/macguard-cli' \"$tmp_helper\""))
        XCTAssertTrue(script.contains("mv -f \"$tmp_helper\" '/usr/local/libexec/macguard-helper'"))
        XCTAssertTrue(script.contains("rm -f '/usr/local/libexec/macguard-clamshell.sh'"))
        XCTAssertTrue(script.contains("/bin/launchctl print 'system/io.github.macguard.watchdog'"))
        XCTAssertTrue(script.contains("/bin/launchctl kickstart -k 'system/io.github.macguard.watchdog'"))
        XCTAssertTrue(script.contains("/bin/launchctl print 'system/io.github.macguard.clamshell'"))
        XCTAssertTrue(script.contains("/bin/launchctl kickstart -k 'system/io.github.macguard.clamshell'"))
        XCTAssertTrue(script.contains("MACGUARD_DAEMON_SYNC=OK"))

        // Must NEVER touch .webhook, .heartbeat, or user policy .conf.
        XCTAssertFalse(script.contains("macguard-watchdog.webhook"))
        XCTAssertFalse(script.contains("macguard-watchdog.heartbeat"))
        XCTAssertFalse(script.contains("macguard-watchdog.conf"))

        try self.assertPassesBashSyntax(script, label: "resync-watchdog-and-clamshell")
    }

    func testBuildResyncRepairPermissionsClearsWorldWritableDirsAndHardensSecretMetadata() throws {
        let repairScript = GuardService.buildResyncInstalledDaemonsScript(
            syncWatchdog: false,
            watchdogScriptSourcePath: nil,
            watchdogPlistSourcePath: nil,
            syncClamshell: false,
            repairPermissionsOnly: true
        )

        XCTAssertTrue(repairScript.contains("chmod o-w \"$d\""))
        XCTAssertTrue(repairScript.contains("'/usr/local/libexec' '/usr/local/etc'"))
        XCTAssertTrue(repairScript.contains("'/usr/local/etc/macguard-watchdog.webhook' '/usr/local/etc/macguard-watchdog.heartbeat'"))
        XCTAssertTrue(repairScript.contains("chown root:wheel \"$p\" && chmod 600 \"$p\""))
        XCTAssertTrue(repairScript.contains("MACGUARD_DAEMON_SYNC=OK"))
        // Must only adjust POSIX metadata on regular non-symlink secret files — never read/write/delete contents.
        XCTAssertFalse(repairScript.contains("cat "))
        XCTAssertFalse(repairScript.contains("rm -f '/usr/local/etc/macguard-watchdog.webhook'"))
        XCTAssertFalse(repairScript.contains("rm -f '/usr/local/etc/macguard-watchdog.heartbeat'"))

        try self.assertPassesBashSyntax(repairScript, label: "resync-repair-permissions-only")
    }

    // MARK: - Feature #4: AC Power Hardening Parser & Script Builder Tests

    func testParseACPowerHardeningIgnoresBatteryAndUnsupportedKeys() {
        let appleSiliconPmset = """
        Battery Power:
         standby              1
         autopoweroff         1
         ttyskeepawake        0
         tcpkeepalive         0
         powernap             0
         sleep                1
        AC Power:
         standby              1
         ttyskeepawake        1
         tcpkeepalive         1
         powernap             1
         sleep                0
         disksleep            0
         womp                 1
        """

        let status = GuardService.parseACPowerHardening(pmsetOutput: appleSiliconPmset)
        XCTAssertEqual(status.standby, true)
        XCTAssertNil(status.autoPowerOff) // Unsupported on Apple Silicon -> nil, never penalized.
        XCTAssertEqual(status.ttysKeepAwake, true)
        XCTAssertEqual(status.tcpKeepAlive, true)
        XCTAssertEqual(status.powerNap, true)
        XCTAssertTrue(status.needsStandbyHardening)
        XCTAssertFalse(status.needsAutoPowerOffHardening)
        XCTAssertFalse(status.needsTTYsKeepAwakeHardening)
        XCTAssertFalse(status.needsTCPKeepAliveHardening)
        XCTAssertFalse(status.isHardenedFor24x7)
        XCTAssertTrue(status.hasAnySupportedSetting)
    }

    func testParseACPowerHardeningOptimizedIntelAndUnknownEmptyOutput() {
        let optimizedIntel = """
        Battery Power:
         standby              1
         autopoweroff         1
         ttyskeepawake        0
         tcpkeepalive         0
        AC Power:
         standby              0
         autopoweroff         0
         ttyskeepawake        1
         tcpkeepalive         1
         powernap             0
        """
        let intelStatus = GuardService.parseACPowerHardening(pmsetOutput: optimizedIntel)
        XCTAssertEqual(intelStatus.standby, false)
        XCTAssertEqual(intelStatus.autoPowerOff, false)
        XCTAssertEqual(intelStatus.ttysKeepAwake, true)
        XCTAssertEqual(intelStatus.tcpKeepAlive, true)
        XCTAssertEqual(intelStatus.powerNap, false)
        XCTAssertTrue(intelStatus.isHardenedFor24x7)

        let intelNeedsFixes = """
        AC Power:
         standby              0
         autopoweroff         1
         ttyskeepawake        0
         tcpkeepalive         0
        """
        let needsFixes = GuardService.parseACPowerHardening(pmsetOutput: intelNeedsFixes)
        XCTAssertFalse(needsFixes.needsStandbyHardening)
        XCTAssertTrue(needsFixes.needsAutoPowerOffHardening)
        XCTAssertTrue(needsFixes.needsTTYsKeepAwakeHardening)
        XCTAssertTrue(needsFixes.needsTCPKeepAliveHardening)
        XCTAssertFalse(needsFixes.isHardenedFor24x7)

        let empty = GuardService.parseACPowerHardening(pmsetOutput: "")
        XCTAssertEqual(empty, .unknown)
        XCTAssertTrue(empty.isHardenedFor24x7) // Unsupported/unknown keys are never penalized.
        XCTAssertFalse(empty.hasAnySupportedSetting)
    }

    func testBuildHardenedACPowerScriptStrictlyUsesPmsetCAndSupportsPerFlagFallback() throws {
        let fullScript = GuardService.buildHardenedACPowerScript(
            includeAutoRestart: true,
            hardenStandby: true,
            hardenAutoPowerOff: true,
            hardenTTYs: true,
            hardenTCPKeepAlive: true
        )

        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c sleep 0 disksleep 0 womp 1"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c autorestart 1"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c standby 0 2>/dev/null || macguard_pmset_extra_ok=0"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c autopoweroff 0 2>/dev/null || macguard_pmset_extra_ok=0"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c ttyskeepawake 1 2>/dev/null || macguard_pmset_extra_ok=0"))
        XCTAssertTrue(fullScript.contains("/usr/bin/pmset -c tcpkeepalive 1 2>/dev/null || macguard_pmset_extra_ok=0"))
        XCTAssertTrue(fullScript.contains("MACGUARD_PMSET_EXTRA=OK"))
        XCTAssertTrue(fullScript.contains("MACGUARD_PMSET_EXTRA=FALLBACK"))

        // Hard safety redlines: NEVER pmset -a, NEVER pmset -b, NEVER displaysleep.
        XCTAssertFalse(fullScript.contains("pmset -a"))
        XCTAssertFalse(fullScript.contains("pmset -b"))
        XCTAssertFalse(fullScript.contains("displaysleep"))

        try self.assertPassesBashSyntax(fullScript, label: "hardened-ac-power-full")

        let baselineOnly = GuardService.buildHardenedACPowerScript(
            includeAutoRestart: false,
            hardenStandby: false,
            hardenAutoPowerOff: false,
            hardenTTYs: false,
            hardenTCPKeepAlive: false
        )
        XCTAssertTrue(baselineOnly.contains("/usr/bin/pmset -c sleep 0 disksleep 0 womp 1"))
        XCTAssertFalse(baselineOnly.contains("autorestart"))
        XCTAssertFalse(baselineOnly.contains("standby"))
        XCTAssertFalse(baselineOnly.contains("pmset -a"))
        XCTAssertFalse(baselineOnly.contains("pmset -b"))
        XCTAssertFalse(baselineOnly.contains("displaysleep"))
        XCTAssertTrue(baselineOnly.contains("MACGUARD_PMSET_EXTRA=OK"))

        try self.assertPassesBashSyntax(baselineOnly, label: "hardened-ac-power-baseline")
    }

    // MARK: - Feature #4: Read-Only Remote Access Audit Tests

    func testParseLaunchctlServiceEnabledTriState() {
        XCTAssertEqual(
            GuardService.parseLaunchctlServiceEnabled(
                exitCode: 0,
                stdout: "system/com.openssh.sshd = {\n\ttype = LaunchDaemon\n\tstate = not running\n}",
                stderr: ""
            ),
            true
        )
        XCTAssertEqual(
            GuardService.parseLaunchctlServiceEnabled(
                exitCode: 113,
                stdout: "",
                stderr: "Bad request.\nCould not find service \"com.openssh.sshd\" in domain for system\n"
            ),
            false
        )
        XCTAssertEqual(
            GuardService.parseLaunchctlServiceEnabled(
                exitCode: 1,
                stdout: "",
                stderr: "Could not find service \"com.apple.screensharing\" in domain for system"
            ),
            false
        )
        // Timeout or unexpected failure returns nil (indeterminate).
        XCTAssertNil(
            GuardService.parseLaunchctlServiceEnabled(
                exitCode: -124,
                stdout: "",
                stderr: "Command timed out"
            )
        )
        XCTAssertNil(
            GuardService.parseLaunchctlServiceEnabled(
                exitCode: -1,
                stdout: "",
                stderr: "Failed to spawn launchctl"
            )
        )
    }

    func testLiveReadOnlyAuditsExecuteSafely() {
        let service = GuardService.shared
        let acHardening = service.readACPowerHardeningStatus()
        let remoteAccess = service.readRemoteAccessStatus()
        let hostAudit = service.auditHostArtifacts()

        // Smoke assertions verifying Codable round-trip on live snapshots.
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertNoThrow(try decoder.decode(ACPowerHardeningStatus.self, from: try encoder.encode(acHardening)))
        XCTAssertNoThrow(try decoder.decode(RemoteAccessStatus.self, from: try encoder.encode(remoteAccess)))
        XCTAssertNoThrow(try decoder.decode(HostArtifactAudit.self, from: try encoder.encode(hostAudit)))
    }
}
