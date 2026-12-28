import AppKit
import Combine
import Foundation
import MacGuardCore
import ServiceManagement

private final class BackgroundSampler: @unchecked Sendable {
    private let metricsQueue = DispatchQueue(label: "io.github.macguard.metrics", qos: .utility)
    private let snapshotQueue = DispatchQueue(label: "io.github.macguard.snapshot", qos: .utility)
    private var collector: SystemMetricsCollector?

    func sampleMetrics() async -> SystemMetrics {
        await withCheckedContinuation { continuation in
            self.metricsQueue.async {
                if self.collector == nil {
                    self.collector = SystemMetricsCollector()
                }
                let sample = self.collector?.sample() ?? .zero
                continuation.resume(returning: sample)
            }
        }
    }

    func collectGuardSnapshot(includeSpotlightAndLogs: Bool) async -> GuardStatusSnapshot {
        await withCheckedContinuation { continuation in
            self.snapshotQueue.async {
                let snapshot = GuardService.shared.collectSnapshot(includeSpotlightAndLogs: includeSpotlightAndLogs)
                continuation.resume(returning: snapshot)
            }
        }
    }
}

private final class CancellationBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [String: Task<Void, Never>] = [:]

    func store(_ task: Task<Void, Never>, forKey key: String) {
        self.lock.lock()
        let previous = self.tasks[key]
        self.tasks[key] = task
        self.lock.unlock()
        previous?.cancel()
    }

    func cancel(forKey key: String) {
        self.lock.lock()
        let task = self.tasks.removeValue(forKey: key)
        self.lock.unlock()
        task?.cancel()
    }

    func cancelAll() {
        self.lock.lock()
        let all = self.tasks.values
        self.tasks.removeAll()
        self.lock.unlock()
        for task in all {
            task.cancel()
        }
    }

    deinit {
        self.cancelAll()
    }
}

public enum DashboardTab: String, CaseIterable, Sendable {
    case overview
    case host
}

@MainActor
public final class GuardViewModel: ObservableObject {
    private enum DefaultsKey {
        static let language = "MacGuard.appLanguage"
        static let showCPU = "MacGuard.showCPUInMenuBar"
        static let showMemory = "MacGuard.showMemoryInMenuBar"
        static let showNetwork = "MacGuard.showNetworkInMenuBar"
        static let keepAwakeMode = "MacGuard.keepAwakeMode"
        static let allowDisplaySleep = "MacGuard.allowDisplaySleep"
        static let stopAwakeBelowBattery = "MacGuard.stopAwakeBelowBattery"
        static let webhookProvider = "MacGuard.webhookProvider"
        static let heartbeatProvider = "MacGuard.heartbeatProvider"
    }

    @Published public var metrics: SystemMetrics = .zero
    @Published public var guardStatus: GuardStatusSnapshot = .empty
    @Published public var editingConfig: GuardConfig = .defaults
    @Published public var isBusy: Bool = false
    @Published public var busyMessage: String? = nil
    @Published public var bannerMessage: (text: String, isError: Bool)? = nil
    @Published public var selectedTab: DashboardTab = .overview
    @Published public var showingSettings: Bool = false {
        didSet {
            if self.showingSettings {
                if !self.hasUnsavedConfigChanges {
                    self.editingConfig = self.guardStatus.config
                }
                // Ensure text/secure inputs inside MenuBarExtra receive focus and ⌘V shortcuts.
                NSApp.activate(ignoringOtherApps: true)
            }
            self.pendingDisableSystemVolume = nil
            self.pendingEraseSystemVolume = nil
        }
    }
    @Published public var launchAtLogin: Bool = false
    @Published public var isRefreshingGuard: Bool = false
    @Published public private(set) var hasLoadedGuardStatus: Bool = false
    @Published public var pendingDisableSystemVolume: SpotlightVolume? = nil
    @Published public var pendingEraseSystemVolume: SpotlightVolume? = nil

    // MARK: - Localization

    @Published public var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(self.language.rawValue, forKey: DefaultsKey.language)
        }
    }

    public var l10n: L10n {
        L10n(language: self.language)
    }

    public var effectiveDaemonLanguage: String {
        self.l10n.isChinese ? "zh" : "en"
    }

    // MARK: - Menu Bar Display Preferences

    @Published public var showCPUInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(self.showCPUInMenuBar, forKey: DefaultsKey.showCPU)
        }
    }

    @Published public var showMemoryInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(self.showMemoryInMenuBar, forKey: DefaultsKey.showMemory)
        }
    }

    @Published public var showNetworkInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(self.showNetworkInMenuBar, forKey: DefaultsKey.showNetwork)
        }
    }

    // MARK: - Keep Awake State & Preferences

    @Published public var keepAwakeMode: KeepAwakeMode {
        didSet {
            UserDefaults.standard.set(self.keepAwakeMode.rawValue, forKey: DefaultsKey.keepAwakeMode)
            self.syncKeepAwake()
        }
    }

    @Published public var allowDisplaySleep: Bool {
        didSet {
            UserDefaults.standard.set(self.allowDisplaySleep, forKey: DefaultsKey.allowDisplaySleep)
            self.syncKeepAwake()
        }
    }

    @Published public var stopAwakeBelowBattery: Int {
        didSet {
            UserDefaults.standard.set(self.stopAwakeBelowBattery, forKey: DefaultsKey.stopAwakeBelowBattery)
            self.syncKeepAwake()
        }
    }

    @Published public private(set) var isKeepingAwake: Bool = false

    // MARK: - Webhook Editing State (URL intentionally never persisted to UserDefaults)

    @Published public var webhookProvider: WebhookProvider {
        didSet {
            UserDefaults.standard.set(self.webhookProvider.rawValue, forKey: DefaultsKey.webhookProvider)
        }
    }

    @Published public var webhookURLInput: String = ""

    // MARK: - Heartbeat Editing State (URL intentionally never persisted to UserDefaults)

    @Published public var heartbeatProvider: HeartbeatProvider {
        didSet {
            UserDefaults.standard.set(self.heartbeatProvider.rawValue, forKey: DefaultsKey.heartbeatProvider)
        }
    }

    @Published public var heartbeatURLInput: String = ""

    private let sampler = BackgroundSampler()
    private let tasks = CancellationBag()
    private let keepAwake = KeepAwakeController()
    private var isMonitoringStarted = false
    private var isPopoverOpen = false
    private var pendingRefreshFull: Bool? = nil

    public var overallHealth: GuardHealth {
        guard self.hasLoadedGuardStatus else { return .healthy }
        let rootDiskFree: Double? = self.metrics.rootDisk.totalGB > 0 ? self.metrics.rootDisk.freeGB : nil
        let volumeFreeGBs = self.metrics.volumes.filter { $0.totalGB > 0 }.map(\.freeGB)
        return self.guardStatus.overallHealth(
            swapUsedMB: self.metrics.swapUsedMB,
            rootDiskFreeGB: rootDiskFree,
            volumeFreeGBs: volumeFreeGBs
        )
    }

    public var hostReadinessProgress: (passed: Int, total: Int) {
        guard self.hasLoadedGuardStatus else { return (0, 0) }
        let power = self.guardStatus.hostPower
        var total = 0
        var passed = 0

        // 1. AC Power sleep/disksleep/womp + supported AC hardening flags
        total += 1
        if power.acSleepMinutes == 0
            && power.acDiskSleepMinutes == 0
            && power.acWakeOnNetwork == true
            && power.acHardening.isHardenedFor24x7
        {
            passed += 1
        }
        // 2. Desktop Auto-Restart (only counted when hardware supports it)
        if let autoRestart = power.autoRestartOnPowerLoss {
            total += 1
            if autoRestart { passed += 1 }
        }
        // 3. Background Watchdog + Launch at Login
        total += 1
        if self.guardStatus.daemonInstalled && self.guardStatus.daemonLoaded && self.launchAtLogin {
            passed += 1
        }
        // 3b. Installed Daemon Script Sync & POSIX Audit (only counted when installed & attention needed)
        if self.guardStatus.artifactAudit.state != .notInstalled && self.guardStatus.artifactAudit.needsAttention {
            total += 1
        }
        // 4. Auto macOS update reboot check (FileVault is shown as informational only, never penalized)
        if let autoUpdate = power.autoOSUpdateRestart {
            total += 1
            if !autoUpdate { passed += 1 }
        }
        // 5. Closed-Display Mode with safety guard (MacBooks only)
        if self.metrics.battery.hasBattery {
            total += 1
            if power.closedDisplaySleepDisabled && power.closedDisplayGuardLoaded {
                passed += 1
            }
        }
        return (passed, total)
    }

    public var hostTabNeedsAttention: Bool {
        guard self.hasLoadedGuardStatus else { return false }
        let progress = self.hostReadinessProgress
        if progress.total > 0 && progress.passed < progress.total {
            return true
        }
        let warnGB = self.guardStatus.config.diskWarnFreeGB
        if warnGB > 0 && self.metrics.volumes.contains(where: { $0.totalGB > 0 && $0.freeGB < Double(warnGB) }) {
            return true
        }
        return false
    }

    public var hasUnsavedConfigChanges: Bool {
        self.hasLoadedGuardStatus && !self.editingConfig.hasSamePolicy(as: self.guardStatus.config)
    }

    public func resetEditingConfig() {
        self.editingConfig = self.guardStatus.config
    }

    public init() {
        let defaults = UserDefaults.standard
        if let rawLang = defaults.string(forKey: DefaultsKey.language),
           let savedLang = AppLanguage(rawValue: rawLang)
        {
            self.language = savedLang
        } else {
            self.language = .system
        }

        self.showCPUInMenuBar = defaults.object(forKey: DefaultsKey.showCPU) as? Bool ?? true
        self.showMemoryInMenuBar = defaults.object(forKey: DefaultsKey.showMemory) as? Bool ?? false
        self.showNetworkInMenuBar = defaults.object(forKey: DefaultsKey.showNetwork) as? Bool ?? true

        if let rawMode = defaults.string(forKey: DefaultsKey.keepAwakeMode),
           let savedMode = KeepAwakeMode(rawValue: rawMode)
        {
            self.keepAwakeMode = savedMode
        } else {
            self.keepAwakeMode = .acOnly
        }
        self.allowDisplaySleep = defaults.object(forKey: DefaultsKey.allowDisplaySleep) as? Bool ?? true
        let savedBatteryFloor = defaults.object(forKey: DefaultsKey.stopAwakeBelowBattery) as? Int ?? 20
        self.stopAwakeBelowBattery = min(80, max(5, savedBatteryFloor))

        if let rawProvider = defaults.string(forKey: DefaultsKey.webhookProvider),
           let savedProvider = WebhookProvider(rawValue: rawProvider)
        {
            self.webhookProvider = savedProvider
        } else {
            self.webhookProvider = .feishu
        }

        if let rawHBProvider = defaults.string(forKey: DefaultsKey.heartbeatProvider),
           let savedHBProvider = HeartbeatProvider(rawValue: rawHBProvider)
        {
            self.heartbeatProvider = savedHBProvider
        } else {
            self.heartbeatProvider = .healthchecks
        }

        self.launchAtLogin = Self.readLaunchAtLoginState()
        self.startMonitoring()
    }

    public func startMonitoring() {
        guard !self.isMonitoringStarted else { return }
        self.isMonitoringStarted = true

        let metricsLoop = Task { [weak self] in
            while !Task.isCancelled {
                let shouldContinue = await self?.pollMetricsOnce() ?? false
                if !shouldContinue || Task.isCancelled { break }
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    break
                }
            }
        }
        self.tasks.store(metricsLoop, forKey: "metrics")

        let guardLoop = Task { [weak self] in
            var firstPass = true
            while !Task.isCancelled {
                guard let intervalSeconds = await self?.pollGuardOnce(initial: firstPass) else { break }
                firstPass = false
                if Task.isCancelled { break }
                do {
                    try await Task.sleep(for: .seconds(intervalSeconds))
                } catch {
                    break
                }
            }
        }
        self.tasks.store(guardLoop, forKey: "guard")

        let terminateObserver = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.willTerminateNotification) {
                self?.stopMonitoring()
                break
            }
        }
        self.tasks.store(terminateObserver, forKey: "terminate")
    }

    private func pollMetricsOnce() async -> Bool {
        let sample = await self.sampler.sampleMetrics()
        guard !Task.isCancelled else { return false }
        self.metrics = sample
        self.syncKeepAwake()
        return true
    }

    private func pollGuardOnce(initial: Bool) async -> Int {
        let full = initial || self.isPopoverOpen
        await self.refreshGuardNow(full: full)
        return self.isPopoverOpen ? 15 : 60
    }

    public func setPopoverOpen(_ open: Bool) {
        self.isPopoverOpen = open
        if !open {
            self.pendingDisableSystemVolume = nil
            self.pendingEraseSystemVolume = nil
        } else {
            if self.showingSettings {
                NSApp.activate(ignoringOtherApps: true)
            }
            Task { [weak self] in
                await self?.refreshGuardNow(full: true)
            }
        }
    }

    public func stopMonitoring() {
        self.isMonitoringStarted = false
        self.tasks.cancelAll()
        self.keepAwake.releaseAll()
        self.isKeepingAwake = false
    }

    // MARK: - Keep Awake Actions

    public func setKeepAwakeMode(_ mode: KeepAwakeMode) {
        self.keepAwakeMode = mode
    }

    public func cycleKeepAwakeMode() {
        let next: KeepAwakeMode
        switch self.keepAwakeMode {
        case .off: next = .acOnly
        case .acOnly: next = .always
        case .always: next = .off
        }
        self.setKeepAwakeMode(next)
    }

    private func syncKeepAwake() {
        self.isKeepingAwake = self.keepAwake.apply(
            mode: self.keepAwakeMode,
            allowDisplaySleep: self.allowDisplaySleep,
            stopBelowBatteryPercent: self.stopAwakeBelowBattery,
            battery: self.metrics.battery
        )
    }

    // MARK: - Guard Snapshot Refresh

    public func refreshGuardNow(full: Bool = true) async {
        if self.isRefreshingGuard {
            self.pendingRefreshFull = (self.pendingRefreshFull ?? false) || full
            return
        }

        self.isRefreshingGuard = true
        defer { self.isRefreshingGuard = false }

        var nextFull: Bool? = full
        while let runFull = nextFull {
            self.pendingRefreshFull = nil
            let fetched = await self.sampler.collectGuardSnapshot(includeSpotlightAndLogs: runFull)
            guard !Task.isCancelled else { return }

            let merged: GuardStatusSnapshot
            if runFull || !self.hasLoadedGuardStatus {
                merged = fetched
            } else {
                merged = GuardStatusSnapshot(
                    timestamp: fetched.timestamp,
                    daemonInstalled: fetched.daemonInstalled,
                    daemonLoaded: fetched.daemonLoaded,
                    daemonNeedsUpdate: fetched.daemonNeedsUpdate,
                    legacyDaemonDetected: fetched.legacyDaemonDetected,
                    daemons: fetched.daemons,
                    runawayProcesses: fetched.runawayProcesses,
                    spotlightVolumes: self.guardStatus.spotlightVolumes,
                    recentLogs: self.guardStatus.recentLogs,
                    config: fetched.config,
                    hostPower: self.guardStatus.hostPower,
                    webhookConfiguredOnHost: fetched.webhookConfiguredOnHost,
                    heartbeatConfiguredOnHost: fetched.heartbeatConfiguredOnHost,
                    apfsLocalSnapshotCount: self.guardStatus.apfsLocalSnapshotCount,
                    artifactAudit: fetched.artifactAudit
                )
            }

            let isEditingDirty = self.hasLoadedGuardStatus && !self.editingConfig.hasSamePolicy(as: self.guardStatus.config)
            self.guardStatus = merged
            self.hasLoadedGuardStatus = true
            self.launchAtLogin = Self.readLaunchAtLoginState()

            if !isEditingDirty {
                self.editingConfig = merged.config
            }

            nextFull = self.pendingRefreshFull
        }
    }

    // MARK: - Watchdog & Host Actions

    public func installDaemon() async {
        let l10n = self.l10n
        let configToApply: GuardConfig?
        if self.hasLoadedGuardStatus {
            var updated = self.editingConfig
            updated.language = self.effectiveDaemonLanguage
            configToApply = updated
        } else {
            configToApply = nil
        }
        await self.performAction(
            busyMessage: l10n.busyInstallingDaemon,
            successFallback: l10n.successInstalledDaemon
        ) {
            try await GuardService.shared.installOrUpdateDaemon(config: configToApply, runNow: true)
        }
    }

    public func uninstallDaemon() async {
        let l10n = self.l10n
        await self.performAction(
            busyMessage: l10n.busyUninstallingDaemon,
            successFallback: l10n.successUninstalledDaemon
        ) {
            try await GuardService.shared.uninstallDaemon()
        }
    }

    public func runCleanupNow() async {
        let l10n = self.l10n
        let daemonLang = self.effectiveDaemonLanguage
        await self.performAction(
            busyMessage: l10n.busyRunningCleanup,
            successFallback: l10n.successRanCleanup
        ) {
            try await GuardService.shared.runCleanupNow(language: daemonLang)
        }
    }

    public func saveConfig() async {
        let l10n = self.l10n
        var configToSave = self.editingConfig
        configToSave.language = self.effectiveDaemonLanguage
        await self.performAction(
            busyMessage: l10n.busySavingConfig,
            successFallback: l10n.successSavedConfig
        ) {
            try await GuardService.shared.saveConfig(configToSave)
        }
    }

    public func toggleAutoRestartOnPowerLoss(_ enabled: Bool) async {
        let l10n = self.l10n
        await self.performAction(
            busyMessage: l10n.busyTogglingAutoRestart(enabled: enabled),
            successFallback: l10n.successToggledAutoRestart(enabled: enabled)
        ) {
            try await GuardService.shared.setAutoRestartOnPowerLoss(enabled: enabled)
        }
    }

    public func toggleClosedDisplayMode(_ enabled: Bool) async {
        let l10n = self.l10n
        if enabled && self.metrics.battery.hasBattery && !self.metrics.battery.isPluggedIn {
            self.showBanner(l10n.closedDisplayRequiresACError, isError: true)
            return
        }
        let logPath = self.guardStatus.config.logFile
        await self.performAction(
            busyMessage: l10n.busyTogglingClosedDisplay(enabled: enabled),
            successFallback: l10n.successToggledClosedDisplay(enabled: enabled)
        ) {
            try await GuardService.shared.setClosedDisplayMode(enabled: enabled, logPath: logPath)
        }
    }

    public func applyHost24x7ACPowerProfile() async {
        let l10n = self.l10n
        let power = self.guardStatus.hostPower
        let includeAutoRestart = power.autoRestartOnPowerLoss != nil
        await self.performAction(
            busyMessage: l10n.busyOptimizingACPower,
            successFallback: l10n.successOptimizedACPower
        ) {
            try await GuardService.shared.applyHost24x7ACPowerProfile(
                includeAutoRestart: includeAutoRestart,
                hardenStandby: power.acHardening.needsStandbyHardening,
                hardenAutoPowerOff: power.acHardening.needsAutoPowerOffHardening,
                hardenTTYs: power.acHardening.needsTTYsKeepAwakeHardening,
                hardenTCPKeepAlive: power.acHardening.needsTCPKeepAliveHardening
            )
        }
    }

    public func resyncInstalledDaemons() async {
        let l10n = self.l10n
        let audit = self.guardStatus.artifactAudit
        guard audit.state != .notInstalled && audit.needsAttention else { return }
        let logPath = self.guardStatus.config.logFile
        await self.performAction(
            busyMessage: l10n.busySyncingDaemons,
            successFallback: l10n.successSyncedDaemons
        ) {
            try await GuardService.shared.resyncInstalledDaemons(
                syncWatchdog: audit.watchdogNeedsSync,
                syncClamshell: audit.clamshellNeedsSync,
                repairPermissionsOnly: audit.hasPermissionAnomaly,
                logPath: logPath
            )
        }
    }

    /// Applies all pending actionable 24/7 host readiness items (AC power & hardening, Watchdog,
    /// Daemon Script Sync / POSIX repair, Auto macOS Update Reboots, Closed-Display Mode on
    /// plugged-in MacBooks, and Launch at Login) in a single user action & single admin prompt.
    public func applyAllHost24x7Settings() async {
        guard !self.isBusy, self.hasLoadedGuardStatus else { return }
        let l10n = self.l10n
        let snapshot = self.guardStatus
        let power = snapshot.hostPower
        let audit = snapshot.artifactAudit
        let battery = self.metrics.battery

        let needACPower = !power.isACPowerOptimizedFor24x7
        let includeAutoRestart = (power.autoRestartOnPowerLoss != nil)
        let needDaemon = !snapshot.daemonInstalled
            || !snapshot.daemonLoaded
            || snapshot.daemonNeedsUpdate
            || snapshot.legacyDaemonDetected
        let needResync = audit.state != .notInstalled && audit.needsAttention
        let needDisableAutoUpdate = (power.autoOSUpdateRestart == true)
        let needLoginItem = !self.launchAtLogin
        let closedDisplayOK = power.closedDisplaySleepDisabled && power.closedDisplayGuardLoaded
        let needClosedDisplay = battery.hasBattery && !closedDisplayOK
        let canEnableClosedDisplay = needClosedDisplay && battery.isPluggedIn
        let closedDisplayBlockedByBattery = needClosedDisplay && !battery.isPluggedIn

        guard needACPower || needDaemon || needResync || needDisableAutoUpdate || canEnableClosedDisplay || needLoginItem else {
            if closedDisplayBlockedByBattery {
                self.showBanner(l10n.closedDisplayRequiresACError, isError: true)
            }
            return
        }

        // If only Login Item is missing (and no privileged action can run), register directly without admin prompt.
        if !needACPower && !needDaemon && !needResync && !needDisableAutoUpdate && !canEnableClosedDisplay && needLoginItem {
            self.toggleLaunchAtLogin(true)
            return
        }

        self.isBusy = true
        self.busyMessage = l10n.busyApplyingAllHostSettings

        var configToApply: GuardConfig? = nil
        if needDaemon {
            var updated = self.editingConfig
            updated.language = self.effectiveDaemonLanguage
            configToApply = updated
        }

        var pendingBanner: (text: String, isError: Bool, duration: Int)?
        var shouldOpenSoftwareUpdate = false
        var shouldOpenLoginItems = false
        var shouldRefresh = false

        do {
            let result = try await GuardService.shared.applyAllHost24x7Readiness(
                applyACPower: needACPower,
                includeAutoRestart: includeAutoRestart,
                hardenStandby: power.acHardening.needsStandbyHardening,
                hardenAutoPowerOff: power.acHardening.needsAutoPowerOffHardening,
                hardenTTYs: power.acHardening.needsTTYsKeepAwakeHardening,
                hardenTCPKeepAlive: power.acHardening.needsTCPKeepAliveHardening,
                installDaemon: needDaemon,
                config: configToApply,
                disableAutoUpdate: needDisableAutoUpdate,
                enableClosedDisplay: canEnableClosedDisplay,
                resyncInstalledDaemons: needResync,
                resyncWatchdog: audit.watchdogNeedsSync,
                resyncClamshell: audit.clamshellNeedsSync,
                repairPermissionsOnly: audit.hasPermissionAnomaly
            )
            shouldRefresh = true

            var loginItemNeedsApproval = false
            var loginItemError: String? = nil
            if needLoginItem {
                do {
                    try SMAppService.mainApp.register()
                    let status = SMAppService.mainApp.status
                    self.launchAtLogin = (status == .enabled)
                    if status == .requiresApproval {
                        loginItemNeedsApproval = true
                        shouldOpenLoginItems = true
                    } else if status != .enabled {
                        loginItemError = l10n.launchAtLoginNeedsInstall
                    }
                } catch {
                    self.launchAtLogin = Self.readLaunchAtLoginState()
                    loginItemError = l10n.launchAtLoginFailed(error.localizedDescription)
                }
            }

            if result.autoUpdateNeedsManualFallback {
                shouldOpenSoftwareUpdate = true
                pendingBanner = (text: l10n.applyAllAutoUpdateFallbackBanner, isError: true, duration: 9)
            } else if loginItemNeedsApproval {
                pendingBanner = (text: l10n.applyAllLoginApprovalBanner, isError: true, duration: 7)
            } else if let loginItemError {
                pendingBanner = (text: loginItemError, isError: true, duration: 6)
            } else if closedDisplayBlockedByBattery || result.closedDisplaySkippedUnplugged {
                pendingBanner = (text: l10n.applyAllClosedDisplayNeedsACBanner, isError: false, duration: 6)
            } else if result.pmsetExtraFallback {
                pendingBanner = (text: l10n.applyAllPmsetFallbackBanner, isError: false, duration: 6)
            } else {
                pendingBanner = (text: l10n.successAppliedAllHostSettings, isError: false, duration: 4)
            }
        } catch GuardActionError.cancelled {
            pendingBanner = nil
        } catch let error as GuardActionError {
            pendingBanner = (text: error.localizedDescription, isError: true, duration: 6)
        } catch {
            pendingBanner = (text: error.localizedDescription, isError: true, duration: 6)
        }

        self.isBusy = false
        self.busyMessage = nil

        if let pendingBanner {
            self.showBanner(pendingBanner.text, isError: pendingBanner.isError, durationSeconds: pendingBanner.duration)
        }
        if shouldOpenSoftwareUpdate {
            self.openSoftwareUpdateSettings()
        } else if shouldOpenLoginItems {
            SMAppService.openSystemSettingsLoginItems()
        }
        if shouldRefresh {
            await self.refreshGuardNow(full: true)
        }
    }

    public func thinAPFSSnapshots() async {
        let l10n = self.l10n
        await self.performAction(
            busyMessage: l10n.busyThinningSnapshots,
            successFallback: l10n.successThinnedSnapshots
        ) {
            try await GuardService.shared.thinAPFSSnapshots()
        }
    }

    public func terminateRunawayProcess(_ proc: RunawayProcess) async {
        let l10n = self.l10n
        await self.performAction(
            busyMessage: l10n.busyTerminatingProcess(name: proc.name, pid: proc.pid),
            successFallback: l10n.successTerminatedProcess(name: proc.name, pid: proc.pid)
        ) {
            try await GuardService.shared.terminateUserProcess(pid: proc.pid)
            return ""
        }
    }

    public func sendTestNotification() async {
        guard !self.isBusy else { return }
        let l10n = self.l10n
        self.isBusy = true
        self.busyMessage = l10n.busySendingNotification
        defer {
            self.isBusy = false
            self.busyMessage = nil
        }

        do {
            try await GuardService.shared.sendTestNotification(
                title: l10n.testNotificationTitle,
                subtitle: l10n.testNotificationSubtitle,
                body: l10n.testNotificationBody
            )
            self.showBanner(l10n.successSentNotification, isError: false)
        } catch GuardActionError.cancelled {
            return
        } catch {
            self.showBanner(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Webhook Actions

    public func pasteWebhookURLFromClipboard() {
        NSApp.activate(ignoringOtherApps: true)
        guard let pasted = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !pasted.isEmpty
        else {
            self.showBanner(self.l10n.clipboardEmptyError, isError: true)
            return
        }
        self.webhookURLInput = pasted
    }

    public func saveWebhook() async {
        guard !self.isBusy else { return }
        let l10n = self.l10n
        let raw = self.webhookURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            self.showBanner(l10n.webhookEmptyURLError, isError: true)
            return
        }

        let validatedURL: URL
        do {
            validatedURL = try WebhookNotifier.validateURL(raw)
        } catch {
            self.showBanner(error.localizedDescription, isError: true)
            return
        }

        let settings = WebhookSettings(
            enabled: true,
            provider: self.webhookProvider,
            url: validatedURL.absoluteString
        )

        let succeeded = await self.performAction(
            busyMessage: l10n.busySavingWebhook,
            successFallback: l10n.successSavedWebhook
        ) {
            try await GuardService.shared.saveWebhookSettings(settings)
        }

        if succeeded {
            self.webhookURLInput = ""
        }
    }

    public func clearWebhook() async {
        if !self.guardStatus.webhookConfiguredOnHost {
            self.webhookURLInput = ""
            return
        }
        let l10n = self.l10n
        let succeeded = await self.performAction(
            busyMessage: l10n.busyClearingWebhook,
            successFallback: l10n.successClearedWebhook
        ) {
            try await GuardService.shared.saveWebhookSettings(.disabled)
        }

        if succeeded {
            self.webhookURLInput = ""
        }
    }

    public func sendTestWebhook() async {
        guard !self.isBusy else { return }
        let l10n = self.l10n
        let raw = self.webhookURLInput.trimmingCharacters(in: .whitespacesAndNewlines)

        // If the input field is empty but a 0600 host webhook is already saved, test it via the watchdog script.
        if raw.isEmpty {
            guard self.guardStatus.webhookConfiguredOnHost else {
                self.showBanner(l10n.webhookEmptyURLError, isError: true)
                return
            }
            let daemonLang = self.effectiveDaemonLanguage
            await self.performAction(
                busyMessage: l10n.busySendingTestWebhook,
                successFallback: l10n.successSentTestWebhook
            ) {
                try await GuardService.shared.sendTestSavedWebhook(language: daemonLang)
            }
            return
        }

        let validatedURL: URL
        do {
            validatedURL = try WebhookNotifier.validateURL(raw)
        } catch {
            self.showBanner(error.localizedDescription, isError: true)
            return
        }

        let settings = WebhookSettings(
            enabled: true,
            provider: self.webhookProvider,
            url: validatedURL.absoluteString
        )

        self.isBusy = true
        self.busyMessage = l10n.busySendingTestWebhook
        defer {
            self.isBusy = false
            self.busyMessage = nil
        }

        do {
            try await WebhookNotifier.send(
                settings: settings,
                title: l10n.webhookTestTitle,
                message: l10n.webhookTestMessage
            )
            self.showBanner(l10n.successSentTestWebhook, isError: false)
        } catch GuardActionError.cancelled {
            return
        } catch {
            self.showBanner(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Heartbeat Actions

    public func pasteHeartbeatURLFromClipboard() {
        NSApp.activate(ignoringOtherApps: true)
        guard let pasted = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !pasted.isEmpty
        else {
            self.showBanner(self.l10n.clipboardEmptyError, isError: true)
            return
        }
        self.heartbeatURLInput = pasted
    }

    public func saveHeartbeat() async {
        guard !self.isBusy else { return }
        let l10n = self.l10n
        let raw = self.heartbeatURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            self.showBanner(l10n.heartbeatEmptyURLError, isError: true)
            return
        }

        let validatedURL: URL
        do {
            validatedURL = try HeartbeatNotifier.validateURL(raw)
        } catch {
            self.showBanner(error.localizedDescription, isError: true)
            return
        }

        let settings = HeartbeatSettings(
            enabled: true,
            provider: self.heartbeatProvider,
            url: validatedURL.absoluteString
        )

        let succeeded = await self.performAction(
            busyMessage: l10n.busySavingHeartbeat,
            successFallback: l10n.successSavedHeartbeat
        ) {
            try await GuardService.shared.saveHeartbeatSettings(settings)
        }

        if succeeded {
            self.heartbeatURLInput = ""
        }
    }

    public func clearHeartbeat() async {
        if !self.guardStatus.heartbeatConfiguredOnHost {
            self.heartbeatURLInput = ""
            return
        }
        let l10n = self.l10n
        let succeeded = await self.performAction(
            busyMessage: l10n.busyClearingHeartbeat,
            successFallback: l10n.successClearedHeartbeat
        ) {
            try await GuardService.shared.clearHeartbeatSettings()
        }

        if succeeded {
            self.heartbeatURLInput = ""
        }
    }

    public func sendTestHeartbeat() async {
        guard !self.isBusy else { return }
        let l10n = self.l10n
        let raw = self.heartbeatURLInput.trimmingCharacters(in: .whitespacesAndNewlines)

        // If input field is empty and a 0600 host heartbeat is already saved, test it via the watchdog script.
        if raw.isEmpty {
            guard self.guardStatus.heartbeatConfiguredOnHost else {
                self.showBanner(l10n.heartbeatEmptyURLError, isError: true)
                return
            }
            let daemonLang = self.effectiveDaemonLanguage
            await self.performAction(
                busyMessage: l10n.busyTestingHeartbeat,
                successFallback: l10n.successTestedHeartbeat
            ) {
                try await GuardService.shared.sendTestSavedHeartbeat(language: daemonLang)
            }
            return
        }

        let validatedURL: URL
        do {
            validatedURL = try HeartbeatNotifier.validateURL(raw)
        } catch {
            self.showBanner(error.localizedDescription, isError: true)
            return
        }

        let settings = HeartbeatSettings(
            enabled: true,
            provider: self.heartbeatProvider,
            url: validatedURL.absoluteString
        )

        self.isBusy = true
        self.busyMessage = l10n.busyTestingHeartbeat
        defer {
            self.isBusy = false
            self.busyMessage = nil
        }

        do {
            try await HeartbeatNotifier.sendTest(settings: settings)
            self.showBanner(l10n.successTestedHeartbeat, isError: false)
        } catch GuardActionError.cancelled {
            return
        } catch {
            self.showBanner(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Spotlight Actions

    public func toggleSpotlight(volume: SpotlightVolume, enabled: Bool) async {
        guard !self.isBusy else { return }
        self.pendingEraseSystemVolume = nil

        if !enabled && volume.isSystemVolume {
            self.pendingDisableSystemVolume = volume
            return
        }

        await self.executeToggleSpotlight(volume: volume, enabled: enabled)
    }

    public func confirmDisableSystemSpotlight() async {
        guard let volume = self.pendingDisableSystemVolume else { return }
        self.pendingDisableSystemVolume = nil
        await self.executeToggleSpotlight(volume: volume, enabled: false)
    }

    public func cancelDisableSystemSpotlight() {
        self.pendingDisableSystemVolume = nil
    }

    private func executeToggleSpotlight(volume: SpotlightVolume, enabled: Bool) async {
        let l10n = self.l10n
        await self.performAction(
            busyMessage: l10n.busyTogglingSpotlight(volumeName: volume.name, enabled: enabled),
            successFallback: l10n.successToggledSpotlight(volumeName: volume.name, enabled: enabled)
        ) {
            try await GuardService.shared.setSpotlight(enabled: enabled, forVolumePath: volume.path)
        }
    }

    public func eraseSpotlight(volume: SpotlightVolume) async {
        guard !self.isBusy else { return }
        self.pendingDisableSystemVolume = nil

        if volume.isSystemVolume {
            self.pendingEraseSystemVolume = volume
            return
        }

        await self.executeEraseSpotlight(volume: volume)
    }

    public func confirmEraseSystemSpotlight() async {
        guard let volume = self.pendingEraseSystemVolume else { return }
        self.pendingEraseSystemVolume = nil
        await self.executeEraseSpotlight(volume: volume)
    }

    public func cancelEraseSystemSpotlight() {
        self.pendingEraseSystemVolume = nil
    }

    private func executeEraseSpotlight(volume: SpotlightVolume) async {
        let l10n = self.l10n
        await self.performAction(
            busyMessage: l10n.busyErasingSpotlight(volumeName: volume.name),
            successFallback: l10n.successErasedSpotlight(volumeName: volume.name)
        ) {
            try await GuardService.shared.eraseSpotlightIndex(forVolumePath: volume.path)
        }
    }

    public func openSoftwareUpdateSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    public func disableAutoOSUpdateRestart() async {
        guard !self.isBusy else { return }
        let l10n = self.l10n
        self.isBusy = true
        self.busyMessage = l10n.busyDisablingAutoUpdate

        var pendingBanner: (text: String, isError: Bool, duration: Int)?
        var shouldOpenSettings = false
        var shouldRefresh = false

        do {
            _ = try await GuardService.shared.setAutoOSUpdateRestart(enabled: false)
            pendingBanner = (text: l10n.successDisabledAutoUpdate, isError: false, duration: 4)
            shouldRefresh = true
        } catch GuardActionError.cancelled {
            pendingBanner = nil
        } catch {
            pendingBanner = (text: l10n.autoUpdateManualFallbackGuide, isError: true, duration: 9)
            shouldOpenSettings = true
            shouldRefresh = true
        }

        self.isBusy = false
        self.busyMessage = nil

        if let pendingBanner {
            self.showBanner(pendingBanner.text, isError: pendingBanner.isError, durationSeconds: pendingBanner.duration)
        }
        if shouldOpenSettings {
            self.openSoftwareUpdateSettings()
        }
        if shouldRefresh {
            await self.refreshGuardNow(full: true)
        }
    }

    public func openLogFile() {
        guard let fileURL = GuardService.shared.existingLogFileURL(logPath: self.guardStatus.config.logFile) else {
            self.showBanner(self.l10n.logFileNotFoundNotice, isError: false)
            return
        }
        NSWorkspace.shared.open(fileURL)
    }

    // MARK: - Launch at Login

    public func toggleLaunchAtLogin(_ enabled: Bool) {
        let l10n = self.l10n
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            let status = SMAppService.mainApp.status
            self.launchAtLogin = (status == .enabled)
            if enabled {
                switch status {
                case .enabled:
                    self.showBanner(l10n.launchAtLoginEnabled, isError: false)
                case .requiresApproval:
                    self.showBanner(l10n.launchAtLoginNeedsApproval, isError: true)
                    SMAppService.openSystemSettingsLoginItems()
                default:
                    self.showBanner(l10n.launchAtLoginNeedsInstall, isError: true)
                }
            } else {
                self.showBanner(l10n.launchAtLoginDisabled, isError: false)
            }
        } catch {
            self.launchAtLogin = Self.readLaunchAtLoginState()
            let isPackagedApp = Bundle.main.bundleURL.pathExtension == "app"
            if !isPackagedApp {
                self.showBanner(l10n.launchAtLoginDevUnsupported, isError: true)
            } else {
                self.showBanner(l10n.launchAtLoginFailed(error.localizedDescription), isError: true)
            }
        }
    }

    public func dismissBanner() {
        self.tasks.cancel(forKey: "banner")
        self.bannerMessage = nil
    }

    // MARK: - Action Execution Helper

    @discardableResult
    private func performAction(
        busyMessage: String,
        successFallback: String,
        operation: () async throws -> String
    ) async -> Bool {
        guard !self.isBusy else { return false }
        self.isBusy = true
        self.busyMessage = busyMessage

        var pendingBanner: (text: String, isError: Bool)?
        var shouldRefresh = false

        do {
            let rawOutput = try await operation()
            let message = Self.conciseSuccessMessage(from: rawOutput, fallback: successFallback)
            pendingBanner = (text: message, isError: false)
            shouldRefresh = true
        } catch GuardActionError.cancelled {
            pendingBanner = nil
        } catch let error as GuardActionError {
            pendingBanner = (text: error.localizedDescription, isError: true)
        } catch {
            pendingBanner = (text: error.localizedDescription, isError: true)
        }

        self.isBusy = false
        self.busyMessage = nil

        if let pendingBanner {
            self.showBanner(pendingBanner.text, isError: pendingBanner.isError)
        }

        if shouldRefresh {
            await self.refreshGuardNow(full: true)
        }

        return shouldRefresh
    }

    private func showBanner(_ text: String, isError: Bool, durationSeconds: Int? = nil) {
        self.bannerMessage = (text: text, isError: isError)
        let delaySeconds = durationSeconds ?? (isError ? 6 : 4)
        let dismissTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delaySeconds))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.bannerMessage = nil
        }
        self.tasks.store(dismissTask, forKey: "banner")
    }

    private static func readLaunchAtLoginState() -> Bool {
        SMAppService.mainApp.status == .enabled
    }

    private static func conciseSuccessMessage(from rawOutput: String, fallback: String) -> String {
        let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let lines = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if lines.count == 1, let onlyLine = lines.first, onlyLine.count <= 120 {
            return onlyLine
        }
        return fallback
    }
}
