import Foundation
import MacGuardCore

public enum AppLanguage: String, CaseIterable, Codable, Sendable {
    case system
    case en
    case zhHans

    public func displayName(in l10n: L10n) -> String {
        switch self {
        case .system:
            return l10n.tr("跟随系统", "Follow System")
        case .en:
            return "English"
        case .zhHans:
            return "简体中文"
        }
    }
}

public struct L10n: Equatable, Sendable {
    public let language: AppLanguage
    public let isChinese: Bool

    public init(language: AppLanguage) {
        self.language = language
        switch language {
        case .system:
            self.isChinese = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
        case .zhHans:
            self.isChinese = true
        case .en:
            self.isChinese = false
        }
    }

    public func tr(_ zh: String, _ en: String) -> String {
        self.isChinese ? zh : en
    }

    // MARK: - Common / Header

    public var tabOverview: String { self.tr("概览", "Overview") }
    public var tabHost: String { self.tr("24×7 主机", "24×7 Host") }
    public var refreshHelp: String { self.tr("立即刷新状态", "Refresh status") }
    public var settingsHelp: String { self.tr("偏好设置", "Preferences") }
    public var quitHelp: String { self.tr("退出 MacGuard", "Quit MacGuard") }
    public var backButton: String { self.tr("返回", "Back") }
    public var preferencesTitle: String { self.tr("偏好设置", "Preferences") }
    public var unsavedBadge: String { self.tr("未保存", "Unsaved") }
    public var cancelButton: String { self.tr("取消", "Cancel") }
    public var busyFallback: String { self.tr("正在执行操作…", "Working…") }

    // MARK: - Health Status Badges

    public var statusChecking: String { self.tr("检测中", "Checking") }
    public var statusCleanupNeeded: String { self.tr("需要清理", "Cleanup Needed") }
    public var statusDiskCritical: String { self.tr("磁盘告急", "Low Disk") }
    public var statusDaemonNotInstalled: String { self.tr("守护未安装", "Not Installed") }
    public var statusDaemonStopped: String { self.tr("守护未运行", "Stopped") }
    public var statusAttention: String { self.tr("需关注", "Attention") }
    public var statusProtected: String { self.tr("守护中", "Protected") }

    // MARK: - System Metrics

    public var systemSectionTitle: String { self.tr("系统性能", "System") }
    public var memoryTitle: String { self.tr("内存", "Memory") }
    public var networkTitle: String { self.tr("网络", "Network") }
    public var diskLabel: String { self.tr("磁盘", "Disk") }

    public func uptimeLabel(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "" }
        return ByteFormatting.formatUptime(seconds, isChinese: self.isChinese)
    }

    public func uptimeTooltip(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "" }
        let formatted = ByteFormatting.formatUptime(seconds, isChinese: self.isChinese)
        return self.tr("系统已连续运行 \(formatted)", "System continuous uptime: \(formatted)")
    }

    public func thermalBadgeText(_ state: ThermalPressure) -> String? {
        switch state {
        case .nominal, .fair: return nil
        case .serious: return self.tr("发热降频", "Throttling")
        case .critical: return self.tr("严重过热", "Overheating")
        }
    }

    public func cpuBreakdown(user: Double, system: Double) -> String {
        if self.isChinese {
            return String(format: "用户 %.0f%% · 系统 %.0f%%", user, system)
        }
        return String(format: "User %.0f%% · Sys %.0f%%", user, system)
    }

    public func diskFreeLabel(disk: DiskSpaceMetrics, hasSample: Bool) -> String {
        let formatted = hasSample ? ByteFormatting.formatGB(disk.freeGB) : "--"
        if !disk.isSystemVolume && !disk.name.isEmpty {
            return "\(disk.name) \(formatted)"
        }
        return "\(self.diskLabel) \(formatted)"
    }

    public func diskTooltip(disk: DiskSpaceMetrics) -> String {
        guard disk.totalGB > 0 else {
            return self.tr("磁盘空间采样中", "Sampling disk space")
        }
        let free = ByteFormatting.formatGB(disk.freeGB)
        let total = ByteFormatting.formatGB(disk.totalGB)
        let label = disk.isSystemVolume
            ? self.tr("系统盘 (/)", "Root disk (/)")
            : "\(disk.name) (\(disk.mountPath))"
        var summary = self.tr(
            "\(label) 真实可用 \(free) / 共 \(total)（与后台巡检口径一致）",
            "\(label) real free: \(free) of \(total) (aligned with daemon checks)"
        )
        if let important = disk.importantFreeGB, abs(important - disk.freeGB) >= 1.0 {
            let finderFree = ByteFormatting.formatGB(important)
            summary += self.tr(
                "\n含可清除缓存（Finder 口径）：约 \(finderFree)",
                "\nIncluding purgeable space (Finder): ~\(finderFree)"
            )
        }
        return summary
    }

    // MARK: - Battery Health

    public func batteryStateText(_ battery: BatteryMetrics) -> String {
        if battery.isCharging {
            return self.tr("充电中", "Charging")
        }
        if battery.isPluggedIn {
            return self.tr("已插电", "Plugged In")
        }
        return self.tr("电池供电", "On Battery")
    }

    public var batteryOverheatedTag: String { self.tr("温度偏高", "Warm") }
    public var batteryFullChargeTag: String { self.tr("长期满电", "Full >24h") }

    public func batteryAlertTooltip(_ battery: BatteryMetrics) -> String {
        var notes: [String] = []
        if battery.isOverheated, let temp = battery.temperatureC {
            let formatted = String(format: "%.1f°C", temp)
            notes.append(self.tr(
                "电池温度偏高（\(formatted)），建议检查散热与负载",
                "Battery temperature is elevated (\(formatted)); check thermals and load"
            ))
        }
        if battery.isProlongedFullCharge {
            let hours = max(24, battery.fullChargeDurationSeconds / 3600)
            notes.append(self.tr(
                "已连续插电满电超过 \(hours) 小时，建议偶尔放电或开启充电上限",
                "Plugged in at full charge for \(hours)h+; consider battery charge limiting"
            ))
        }
        return notes.joined(separator: "\n")
    }

    // MARK: - Keep Awake

    public var keepAwakeTitle: String { self.tr("防休眠", "Keep Awake") }
    public var closedDisplayTitle: String { self.tr("合盖防休眠", "Closed-Display") }
    public var closedDisplayReadinessTitle: String { self.tr("合盖防休眠（无外接屏）", "Closed-Display Mode") }
    public var closedDisplayActiveTag: String { self.tr("已开启", "On") }
    public var closedDisplayUnguardedTag: String { self.tr("无安全守护", "Unguarded") }
    public var closedDisplayActiveGuardedSummary: String {
        self.tr("无外接屏合盖不休眠 · 拔电/过热自动恢复", "Lid-shut awake · Auto-safe on unplug/overheat")
    }
    public var closedDisplayActiveUnguardedSummary: String {
        self.tr("系统已禁用休眠，未运行安全守护（防装包风险）", "Sleep disabled externally without bag-safety guard")
    }
    public var closedDisplayOffPluggedSummary: String {
        self.tr("无外接屏合盖不断连（仅插电 · 15s 自动保护）", "Stay awake lid-shut (AC only · 15s safety guard)")
    }
    public var closedDisplayOffBatterySummary: String {
        self.tr("请先连接电源再开启（防装包过热）", "Connect AC power to enable (prevents bag overheat)")
    }
    public var closedDisplaySettingsHint: String {
        self.tr(
            "无外接显示器合盖保持在线（pmset disablesleep）；拔电、低电量掉电或过热 15 秒内自动恢复休眠（需管理员授权）",
            "Keep MacBook awake with lid shut and no external display (pmset disablesleep). Auto-restores sleep within 15s on unplug, low battery drain, or overheating (requires admin)."
        )
    }
    public var closedDisplayEnableButton: String { self.tr("开启", "Enable") }
    public var closedDisplayDisableButton: String { self.tr("关闭", "Disable") }
    public var closedDisplayRequiresACError: String {
        self.tr("合盖防休眠仅支持插电开启，请先连接电源（避免装包过热）", "Connect AC power before enabling Closed-Display Mode (prevents bag overheating)")
    }
    public func busyTogglingClosedDisplay(enabled: Bool) -> String {
        if enabled {
            return self.tr("正在开启合盖防休眠并启动安全守护…", "Enabling Closed-Display Mode & safety guard…")
        }
        return self.tr("正在关闭合盖防休眠并恢复系统休眠…", "Disabling Closed-Display Mode & restoring sleep…")
    }
    public func successToggledClosedDisplay(enabled: Bool) -> String {
        if enabled {
            return self.tr("合盖防休眠已开启（拔电或过热 15 秒内自动恢复休眠）", "Closed-Display Mode enabled (auto-restores sleep on unplug/overheat)")
        }
        return self.tr("合盖防休眠已关闭，已恢复正常合盖休眠", "Closed-Display Mode disabled; normal lid-close sleep restored")
    }

    public func keepAwakeShortSegment(_ mode: KeepAwakeMode) -> String {
        switch mode {
        case .off: return self.tr("关", "Off")
        case .acOnly: return self.tr("仅插电", "AC")
        case .always: return self.tr("常开", "Always")
        }
    }

    public func keepAwakePickerLabel(_ mode: KeepAwakeMode) -> String {
        switch mode {
        case .off: return self.tr("关闭", "Off")
        case .acOnly: return self.tr("仅插电时防休眠", "AC Power Only")
        case .always: return self.tr("始终防休眠", "Always")
        }
    }

    public func keepAwakeStatusSummary(
        mode: KeepAwakeMode,
        isKeepingAwake: Bool,
        allowDisplaySleep: Bool,
        stopBelowBattery: Int,
        battery: BatteryMetrics
    ) -> String {
        switch mode {
        case .off:
            return self.tr("已关闭", "Off")
        case .acOnly:
            if isKeepingAwake {
                let displayHint = allowDisplaySleep
                    ? self.tr("可息屏", "Display sleep")
                    : self.tr("常亮", "Display on")
                return self.tr("已防休眠（仅插电·\(displayHint)）", "Active (AC · \(displayHint))")
            }
            if battery.hasBattery && !battery.isPluggedIn {
                return self.tr("待机（未插电）", "Standby (On battery)")
            }
            return self.tr("待机中", "Standby")
        case .always:
            if isKeepingAwake {
                let displayHint = allowDisplaySleep
                    ? self.tr("可息屏", "Display sleep")
                    : self.tr("常亮", "Display on")
                return self.tr("已防休眠（常开·\(displayHint)）", "Active (Always · \(displayHint))")
            }
            if battery.hasBattery && !battery.isPluggedIn && battery.chargePercent < stopBelowBattery {
                return self.tr(
                    "低电量已暂停（<\(stopBelowBattery)%）",
                    "Paused (Battery <\(stopBelowBattery)%)"
                )
            }
            return self.tr("待机中", "Standby")
        }
    }

    // MARK: - Runaway Processes

    public var runawaySectionTitle: String { self.tr("异常进程预警", "Runaway Processes") }
    public var endProcessButton: String { self.tr("结束", "End") }
    public var systemOwnerTag: String { self.tr("系统", "System") }

    public func runawayCountBadge(_ count: Int) -> String {
        self.tr("\(count) 个", "\(count)")
    }

    public func runawayReasonTag(_ reason: RunawayReason) -> String {
        switch reason {
        case .sustainedHighCPU:
            return self.tr("高 CPU", "High CPU")
        case .stuckState:
            return self.tr("卡死", "Stuck")
        case .sustainedHighMemory:
            return self.tr("高内存", "High Mem")
        }
    }

    // MARK: - Watchdog Card

    public var watchdogSectionTitle: String { self.tr("守护进程监控", "Daemon Watchdog") }
    public var watchdogEvery5Min: String { self.tr("每 5 分钟静默巡检", "Every 5 min") }
    public var watchdogInactive: String { self.tr("未启用自动守护", "Daemon inactive") }
    public var installDaemonButton: String { self.tr("安装后台守护", "Install Watchdog") }
    public var updateDaemonButton: String { self.tr("更新后台守护", "Update Watchdog") }
    public var daemonUpdateAvailableBadge: String { self.tr("可更新", "Update") }
    public var runCleanupButton: String { self.tr("立即清理", "Clean Now") }
    public var openLogButton: String { self.tr("打开日志", "Open Log") }

    public var daemonStatusChecking: String { self.tr("检测中", "Checking") }
    public var daemonStatusStuck: String { self.tr("卡死", "Stuck") }
    public var daemonStatusOver: String { self.tr("超标", "Over") }
    public var daemonStatusHigh: String { self.tr("偏高", "High") }
    public var daemonStatusIdle: String { self.tr("未运行", "Idle") }
    public var daemonStatusOK: String { self.tr("正常", "OK") }

    // MARK: - Spotlight Card

    public var spotlightSectionTitle: String { self.tr("Spotlight 磁盘索引", "Spotlight Indexing") }
    public var spotlightLoading: String { self.tr("正在读取本地磁盘卷…", "Scanning local volumes…") }
    public var spotlightEmpty: String { self.tr("未检测到本地挂载磁盘卷", "No local mounted volumes found") }

    public func spotlightStateTitle(_ state: SpotlightState) -> String {
        switch state {
        case .enabled: return self.tr("已开启", "On")
        case .disabled: return self.tr("已关闭", "Off")
        case .transitioning: return self.tr("切换中", "Updating")
        case .unknown: return self.tr("未知", "Unknown")
        }
    }

    public var confirmDisableSystemSpotlightTitle: String {
        self.tr("确认关闭系统盘 Spotlight 索引？", "Disable Spotlight on System Volume?")
    }

    public func confirmDisableSystemSpotlightBody(volume: SpotlightVolume) -> String {
        self.tr(
            "关闭「\(volume.name) (\(volume.path))」后，⌘+空格 搜 App 与系统文档将不可用。通常只建议关闭外置代码盘。",
            "Disabling indexing on \"\(volume.name) (\(volume.path))\" breaks ⌘+Space search for apps and system files. Usually only external drives should be disabled."
        )
    }

    public var disableAnywayButton: String { self.tr("仍然关闭", "Disable Anyway") }

    // MARK: - Recent Logs Card

    public var recentLogsSectionTitle: String { self.tr("最近守护记录", "Recent Activity") }
    public var fullLogActionTitle: String { self.tr("完整日志 ›", "Full Log ›") }
    public var recentLogsEmpty: String {
        self.tr(
            "每 5 分钟静默巡检，清理或告警后将在这里显示并推送通知",
            "Checks silently every 5 minutes. Cleanup events and alerts will appear here."
        )
    }

    // MARK: - Settings Sections

    public var displayAndLanguageTitle: String { self.tr("显示与语言", "Display & Language") }
    public var languageLabel: String { self.tr("界面语言", "Language") }
    public var menuBarCPULabel: String { self.tr("菜单栏显示 CPU", "Show CPU in Menu Bar") }
    public var menuBarMemoryLabel: String { self.tr("菜单栏显示内存", "Show Memory in Menu Bar") }
    public var menuBarNetworkLabel: String { self.tr("菜单栏显示网速", "Show Network Speed") }

    public var keepAwakeAndHostTitle: String { self.tr("防休眠与主机电源", "Keep Awake & 24/7 Host") }
    public var keepAwakeModeLabel: String { self.tr("防休眠模式", "Keep Awake Mode") }
    public var allowDisplaySleepLabel: String { self.tr("允许息屏省电", "Allow Display Sleep") }
    public var stopBelowBatteryLabel: String { self.tr("低电量自动解除", "Pause Below Battery") }
    public var autoRestartPowerLossLabel: String { self.tr("断电/崩溃后自动重启", "Auto-Restart on Power Loss") }
    public var autoRestartPowerLossHint: String {
        self.tr("24/7 主机模式（pmset autorestart，需管理员授权）", "24/7 Host (pmset autorestart, requires admin)")
    }
    public var autoRestartDesktopOnlyHint: String {
        self.tr("仅支持台式 Mac（Mac mini / Studio / iMac / Mac Pro）", "Desktop Macs only (Mac mini / Studio / iMac / Mac Pro)")
    }

    public func hostAutoRestartStatus(_ enabled: Bool?) -> String {
        switch enabled {
        case .some(true): return self.tr("已开启", "Enabled")
        case .some(false): return self.tr("已关闭", "Disabled")
        case .none: return self.tr("不支持", "Unsupported")
        }
    }

    public var policySectionTitle: String { self.tr("自动清理策略", "Watchdog Policy") }
    public var fseventsdThresholdLabel: String { self.tr("fseventsd 阈值", "fseventsd Limit") }
    public var mdsThresholdLabel: String { self.tr("mds 阈值", "mds Limit") }
    public var mdsStoresThresholdLabel: String { self.tr("mds_stores 阈值", "mds_stores Limit") }
    public var swapWarnLabel: String { self.tr("整机 Swap 预警", "Swap Warning") }
    public var diskWarnLabel: String { self.tr("系统盘空间红线", "Low Disk Warning") }
    public var cooldownLabel: String { self.tr("单进程冷却期", "Restart Cooldown") }
    public var enableNotificationLabel: String { self.tr("清理与预警桌面通知", "Desktop Notifications") }
    public var notifyOnBootLabel: String { self.tr("异常重启 / 开机告警", "Notify on Reboot / Boot") }
    public var saveAndApplyButton: String { self.tr("保存并应用", "Save & Apply") }
    public var resetChangesButton: String { self.tr("还原", "Reset") }
    public var daemonNotInstalledPolicyHint: String {
        self.tr(
            "后台守护尚未安装，策略与远程告警需先安装守护才会自动巡检生效。",
            "Background watchdog is not installed yet. Install it below so policy & remote alerts run automatically."
        )
    }

    public func formatCooldown(_ seconds: Int) -> String {
        if seconds % 60 == 0 {
            let mins = seconds / 60
            return self.tr("\(mins) 分钟", "\(mins) min")
        }
        return self.tr("\(seconds) 秒", "\(seconds)s")
    }

    public var webhookSectionTitle: String { self.tr("远程告警", "Webhook Alerts") }
    public var webhookConfiguredBadge: String { self.tr("已配置 (0600)", "Configured (0600)") }
    public var webhookNotConfiguredBadge: String { self.tr("未配置", "Not Configured") }
    public var webhookProviderLabel: String { self.tr("推送渠道", "Provider") }
    public var webhookURLLabel: String { self.tr("Webhook URL", "Webhook URL") }
    public var webhookURLPlaceholder: String { self.tr("输入 HTTPS Webhook 地址…", "Paste HTTPS webhook URL…") }
    public var webhookSecurityHint: String {
        self.tr(
            "仅写入 root 0600 受保护配置文件，不保存在明文偏好设置中",
            "Saved in a root-only 0600 config file; never persisted in plaintext preferences."
        )
    }
    public var saveWebhookButton: String { self.tr("保存 Webhook", "Save Webhook") }
    public var testWebhookButton: String { self.tr("测试发送", "Send Test") }
    public var clearWebhookButton: String { self.tr("清除", "Clear") }
    public var pasteButton: String { self.tr("粘贴", "Paste") }
    public var pasteWebhookHelp: String { self.tr("从剪贴板粘贴 HTTPS Webhook 地址", "Paste HTTPS webhook URL from clipboard") }
    public var clipboardEmptyError: String { self.tr("剪贴板为空，请先复制 Webhook 地址", "Clipboard is empty. Copy a webhook URL first.") }
    public var testSavedWebhookHelp: String {
        self.tr("测试宿主机已保存的 0600 Webhook（需管理员授权）", "Test the saved host webhook in 0600 config (requires admin)")
    }

    public var heartbeatSubsectionTitle: String { self.tr("外部心跳保活", "Dead-Man's Switch Heartbeat") }
    public var heartbeatOptionalBadge: String { self.tr("可选", "Optional") }
    public var heartbeatProviderLabel: String { self.tr("心跳服务", "Service") }
    public var heartbeatSecurityHint: String {
        self.tr(
            "守护每 5 分钟上报一次，建议外部宽限期 ≥ 15 分钟；仅存 root 0600 文件",
            "Pings every 5 min (recommend ≥ 15m grace period). Stored in root-only 0600 file."
        )
    }
    public var saveHeartbeatButton: String { self.tr("保存心跳", "Save Heartbeat") }
    public var testHeartbeatButton: String { self.tr("测试心跳", "Test") }
    public var clearHeartbeatButton: String { self.tr("清除", "Clear") }
    public var pasteHeartbeatHelp: String { self.tr("从剪贴板粘贴 HTTPS 心跳地址", "Paste HTTPS heartbeat URL from clipboard") }
    public var testSavedHeartbeatHelp: String {
        self.tr("测试宿主机已保存的 0600 心跳地址（需管理员授权）", "Test the saved host heartbeat in 0600 config (requires admin)")
    }
    public var heartbeatEmptyURLError: String {
        self.tr("请先输入有效的 HTTPS 心跳地址", "Please enter a valid HTTPS heartbeat URL first")
    }
    public var busySavingHeartbeat: String { self.tr("正在保存外部心跳配置…", "Saving heartbeat configuration…") }
    public var successSavedHeartbeat: String {
        self.tr("外部心跳已保存至受保护配置文件 (0600)", "Heartbeat saved to protected config (0600)")
    }
    public var busyClearingHeartbeat: String { self.tr("正在清除宿主机心跳配置…", "Clearing host heartbeat configuration…") }
    public var successClearedHeartbeat: String { self.tr("已清除宿主机心跳配置", "Host heartbeat configuration cleared") }
    public var busyTestingHeartbeat: String { self.tr("正在发送测试心跳…", "Sending test heartbeat ping…") }
    public var successTestedHeartbeat: String {
        self.tr("测试心跳上报成功", "Test heartbeat ping succeeded")
    }

    public var daemonServiceTitle: String { self.tr("守护服务管理", "Daemon Service") }
    public var daemonInstalledLoaded: String { self.tr("已加载", "Loaded") }
    public var daemonInstalledNotLoaded: String { self.tr("已安装未加载", "Installed (Idle)") }
    public var daemonNotInstalled: String { self.tr("未安装", "Not Installed") }
    public var daemonNeedsUpdateHint: String {
        self.tr("检测到内置守护脚本已更新，建议点击「安装 / 更新守护」同步到宿主机。", "Bundled watchdog script was updated. Click Install / Update to sync.")
    }
    public var legacyDaemonMigrationHint: String {
        self.tr("检测到旧版守护进程，点击「安装 / 更新守护」将自动清理旧版并迁移至新版。", "Legacy watchdog detected. Click Install / Update to migrate cleanly.")
    }
    public var installOrUpdateDaemonButton: String { self.tr("安装 / 更新守护", "Install / Update") }
    public var uninstallDaemonButton: String { self.tr("卸载守护", "Uninstall") }
    public var testNotificationButton: String { self.tr("测试通知", "Test Notification") }
    public var openFullLogButton: String { self.tr("打开完整日志", "Open Full Log") }

    public var spotlightSettingsTitle: String { self.tr("Spotlight 索引与缓存", "Spotlight Indexing & Cache") }
    public var spotlightSettingsHint: String {
        self.tr(
            "建议关闭外置代码盘/构建盘的索引，可大幅降低 fseventsd 与 mds 内存风暴。",
            "Disabling Spotlight on external code/build drives sharply reduces fseventsd & mds memory storms."
        )
    }
    public var systemVolumeTag: String { self.tr("系统盘", "System") }
    public var externalVolumeTag: String { self.tr("外置盘", "External") }
    public var eraseCacheButton: String { self.tr("清理缓存", "Erase") }
    public var rebuildIndexButton: String { self.tr("重建索引", "Rebuild") }

    public func eraseCacheHelp(path: String, enabled: Bool) -> String {
        if enabled {
            return self.tr(
                "执行 mdutil -E 清空并重建 \(path) 的 Spotlight 索引",
                "Run mdutil -E to erase and rebuild the Spotlight index on \(path)"
            )
        }
        return self.tr(
            "执行 mdutil -E 清理 \(path) 残留的索引缓存",
            "Run mdutil -E to purge stale Spotlight index cache on \(path)"
        )
    }

    public var confirmEraseSystemSpotlightTitle: String {
        self.tr("确认重建系统盘 Spotlight 索引？", "Rebuild System Spotlight Index?")
    }

    public func confirmEraseSystemSpotlightBody(volume: SpotlightVolume) -> String {
        self.tr(
            "执行 mdutil -E 将清空「\(volume.name) (\(volume.path))」现有索引，并在开启状态时触发后台重新扫描（期间 CPU 占用会短暂升高）。",
            "Running mdutil -E clears the existing index on \"\(volume.name) (\(volume.path))\" and triggers a background re-index if enabled (temporary CPU usage)."
        )
    }

    public var rebuildAnywayButton: String { self.tr("确认执行", "Proceed") }

    public var generalSectionTitle: String { self.tr("常规", "General") }
    public var launchAtLoginLabel: String { self.tr("开机自动启动", "Launch at Login") }
    public var configFilePrefix: String { self.tr("配置文件：", "Config: ") }
    public var logFilePrefix: String { self.tr("日志文件：", "Log: ") }

    // MARK: - ViewModel Action Feedback

    public var busyInstallingDaemon: String { self.tr("正在安装并启动后台守护…", "Installing and starting watchdog…") }
    public var successInstalledDaemon: String {
        self.tr("后台守护已安装，每 5 分钟静默巡检", "Watchdog installed; checking silently every 5 min")
    }
    public var busyUninstallingDaemon: String { self.tr("正在卸载后台守护…", "Uninstalling watchdog…") }
    public var successUninstalledDaemon: String { self.tr("后台守护已卸载", "Watchdog uninstalled") }
    public var busyRunningCleanup: String { self.tr("正在巡检并清理超标守护进程…", "Checking and cleaning overgrown daemons…") }
    public var successRanCleanup: String { self.tr("守护进程巡检与清理已完成", "Daemon inspection and cleanup completed") }
    public var busySavingConfig: String { self.tr("正在保存清理策略…", "Saving watchdog policy…") }
    public var successSavedConfig: String {
        self.tr("清理策略已保存，下一次巡检自动生效", "Policy saved; active on the next check cycle")
    }
    public var busySendingNotification: String { self.tr("正在发送测试通知…", "Sending test notification…") }
    public var successSentNotification: String {
        self.tr("测试通知已发送，请查看系统右上角通知", "Test notification sent; check Notification Center")
    }
    public var testNotificationTitle: String { self.tr("MacGuard 自动守护", "MacGuard Watchdog") }
    public var testNotificationSubtitle: String { self.tr("通知通道正常", "Notifications Active") }
    public var testNotificationBody: String {
        self.tr(
            "后台自动清理完成或触发系统预警时，会在这里提醒你。",
            "MacGuard will notify you here after automatic daemon cleanup or host alerts."
        )
    }
    public var logFileNotFoundNotice: String {
        self.tr(
            "暂无日志文件，请先安装后台守护或执行一次「立即清理」",
            "No log file yet. Install the watchdog or run Clean Now first."
        )
    }

    public func busyTogglingSpotlight(volumeName: String, enabled: Bool) -> String {
        if enabled {
            return self.tr("正在开启「\(volumeName)」Spotlight 索引…", "Enabling Spotlight on \"\(volumeName)\"…")
        }
        return self.tr("正在关闭「\(volumeName)」Spotlight 索引…", "Disabling Spotlight on \"\(volumeName)\"…")
    }

    public func successToggledSpotlight(volumeName: String, enabled: Bool) -> String {
        if enabled {
            return self.tr("已开启「\(volumeName)」Spotlight 索引", "Spotlight enabled on \"\(volumeName)\"")
        }
        return self.tr("已关闭「\(volumeName)」Spotlight 索引", "Spotlight disabled on \"\(volumeName)\"")
    }

    public func busyErasingSpotlight(volumeName: String) -> String {
        self.tr("正在清理「\(volumeName)」索引缓存…", "Erasing Spotlight index on \"\(volumeName)\"…")
    }

    public func successErasedSpotlight(volumeName: String) -> String {
        self.tr("已触发「\(volumeName)」Spotlight 索引缓存清理", "Triggered Spotlight index erase on \"\(volumeName)\"")
    }

    public func busyTogglingAutoRestart(enabled: Bool) -> String {
        if enabled {
            return self.tr("正在开启断电后自动重启…", "Enabling auto-restart on power loss…")
        }
        return self.tr("正在关闭断电后自动重启…", "Disabling auto-restart on power loss…")
    }

    public func successToggledAutoRestart(enabled: Bool) -> String {
        if enabled {
            return self.tr("已开启断电/崩溃后自动重启", "Auto-restart on power loss enabled")
        }
        return self.tr("已关闭断电/崩溃后自动重启", "Auto-restart on power loss disabled")
    }

    public func busyTerminatingProcess(name: String, pid: Int) -> String {
        self.tr("正在结束进程 \(name) (PID \(pid))…", "Terminating \(name) (PID \(pid))…")
    }

    public func successTerminatedProcess(name: String, pid: Int) -> String {
        self.tr("已请求结束进程 \(name) (PID \(pid))", "Sent terminate signal to \(name) (PID \(pid))")
    }

    public var webhookEmptyURLError: String {
        self.tr("请先输入有效的 HTTPS Webhook 地址", "Please enter a valid HTTPS webhook URL first")
    }
    public var busySavingWebhook: String { self.tr("正在保存 Webhook 告警配置…", "Saving webhook alert configuration…") }
    public var successSavedWebhook: String {
        self.tr("Webhook 已保存至受保护配置文件 (0600)", "Webhook saved to protected config (0600)")
    }
    public var busyClearingWebhook: String { self.tr("正在清除宿主机 Webhook 配置…", "Clearing host webhook configuration…") }
    public var successClearedWebhook: String { self.tr("已清除宿主机 Webhook 配置", "Host webhook configuration cleared") }
    public var busySendingTestWebhook: String { self.tr("正在发送测试 Webhook 告警…", "Sending test webhook alert…") }
    public var successSentTestWebhook: String {
        self.tr("测试 Webhook 已发送成功", "Test webhook alert delivered successfully")
    }
    public var webhookTestTitle: String { self.tr("MacGuard 测试告警", "MacGuard Test Alert") }
    public var webhookTestMessage: String {
        self.tr(
            "这是一条来自 MacGuard 的远程告警连通性测试消息。",
            "This is a connectivity test alert from MacGuard."
        )
    }

    public var launchAtLoginEnabled: String { self.tr("已开启开机自动启动", "Launch at login enabled") }
    public var launchAtLoginDisabled: String { self.tr("已关闭开机自动启动", "Launch at login disabled") }
    public var launchAtLoginNeedsApproval: String {
        self.tr("需要在「系统设置 → 登录项」中允许 MacGuard 自启", "Approve MacGuard in System Settings → Login Items")
    }
    public var launchAtLoginNeedsInstall: String {
        self.tr(
            "开机自启尚未生效，请先安装到 /Applications/MacGuard.app",
            "Install to /Applications/MacGuard.app to enable launch at login"
        )
    }
    public var launchAtLoginDevUnsupported: String {
        self.tr(
            "开发态不支持开机自启，请先打包安装 MacGuard.app",
            "Launch at login requires packaged /Applications/MacGuard.app"
        )
    }

    public var launchAtLoginFailedPrefix: String { self.tr("开机自启设置失败：", "Failed to update launch at login: ") }

    public func launchAtLoginFailed(_ detail: String) -> String {
        self.tr("开机自启设置失败：\(detail)", "Failed to update launch at login: \(detail)")
    }

    // MARK: - 24/7 Host Readiness & Storage

    public var hostReadinessTitle: String { self.tr("7×24 主机就绪度", "24×7 Host Readiness") }
    public var hostReadyBadge: String { self.tr("就绪", "Ready") }
    public var readinessACPowerLabel: String { self.tr("插电电源策略", "AC Power Policy") }
    public var readinessACPowerOK: String { self.tr("永不休眠 · 网络唤醒", "Never sleep · Wake on LAN") }
    public var readinessAutoRestartLabel: String { self.tr("断电自动重启", "Power-Loss Auto-Restart") }
    public var readinessWatchdogLabel: String { self.tr("后台守护与开机自启", "Watchdog & Login Item") }
    public var readinessFileVaultLabel: String { self.tr("FileVault 磁盘加密", "FileVault Encryption") }
    public var readinessFileVaultOnLaptop: String {
        self.tr("已开启（意外重启需手动解锁，笔记本建议保留）", "On (manual unlock after reboot; keep on for laptops)")
    }
    public var readinessFileVaultOnDesktop: String {
        self.tr("已开启（无人重启将停在解锁屏）", "On (blocks unattended reboot)")
    }
    public var readinessFileVaultOff: String {
        self.tr("已关闭（支持无人值守重启）", "Off (unattended reboot OK)")
    }
    public var readinessAutoUpdateLabel: String { self.tr("系统自动更新重启", "Auto macOS Update Reboots") }
    public var readinessAutoUpdateOn: String {
        self.tr("已开启（可能半夜自动重启）", "On (may reboot overnight)")
    }
    public var readinessAutoUpdateOff: String { self.tr("手动确认", "Manual") }
    public var openSystemSettingsButton: String { self.tr("打开设置", "Settings") }
    public var readinessInstallWatchdogAction: String { self.tr("安装守护", "Install") }
    public var readinessEnableLoginItemAction: String { self.tr("开启自启", "Enable") }
    public var disableAutoUpdateButton: String { self.tr("关闭", "Disable") }
    public var disableAutoUpdateHelp: String {
        self.tr(
            "通过管理员授权关闭自动安装 macOS 更新（保留更新检测与安全补丁）；也可在「软件更新 → 自动更新 ⓘ」手动关闭「安装 macOS 更新」",
            "Disable automatic macOS update installation with admin privileges (keeps update checks & security patches). Manual path: Software Update → Automatic Updates (i) → Install macOS updates."
        )
    }
    public var openAutoUpdateSettingsHelp: String {
        self.tr(
            "打开「系统设置 → 通用 → 软件更新」，点击「自动更新 ⓘ」可手动关闭「安装 macOS 更新」",
            "Open System Settings → General → Software Update, click (i) next to Automatic Updates to toggle Install macOS updates."
        )
    }
    public var busyDisablingAutoUpdate: String {
        self.tr("正在关闭系统自动安装重启…", "Disabling automatic macOS update reboots…")
    }
    public var successDisabledAutoUpdate: String {
        self.tr("已关闭系统自动更新重启（仍保留更新检测与安全补丁）", "Auto macOS update reboots disabled (checks & security patches kept)")
    }
    public var autoUpdateManualFallbackGuide: String {
        self.tr(
            "无法自动修改（可能受系统或 MDM 限制），已打开软件更新：请点「自动更新 ⓘ」关闭「安装 macOS 更新」",
            "Could not update automatically (macOS/MDM restricted). Opened Software Update: click (i) next to Automatic Updates and turn off Install macOS updates."
        )
    }
    public var readinessUnknown: String { self.tr("未检测到", "Unknown") }
    public var optimizeACPowerButton: String { self.tr("一键应用 7×24 插电策略", "Apply 24×7 AC Power Policy") }
    public var optimizeACPowerHelp: String {
        self.tr("仅修改插电模式 pmset -c sleep 0 disksleep 0 womp 1（不影响电池续航）", "Applies AC-only pmset -c sleep 0 disksleep 0 womp 1 without changing battery settings")
    }
    public var busyOptimizingACPower: String { self.tr("正在应用 7×24 插电电源策略…", "Applying 24×7 AC power policy…") }
    public var successOptimizedACPower: String { self.tr("已应用 7×24 插电防休眠策略", "24×7 AC power policy applied") }
    public var applyAllHostSettingsButton: String {
        self.tr("一键应用全部 7×24 配置", "Apply All 24×7 Settings")
    }
    public var applyAllHostSettingsHelp: String {
        self.tr(
            "一次授权自动完成全部未就绪项：插电防休眠与深度待机加固、安装/同步后台守护与权限修复、开启开机自启、关闭系统自动更新重启，以及插电 MacBook 的合盖防休眠与 15 秒安全守护（不修改 FileVault 或远程共享服务）",
            "Applies all pending 24×7 items in one step: AC power hardening, watchdog install/sync & POSIX repair, launch at login, disabling auto macOS update reboots, and Closed-Display Mode with 15s safety guard on plugged-in MacBooks (never alters FileVault or remote sharing services)."
        )
    }
    public var busyApplyingAllHostSettings: String {
        self.tr("正在一键应用全部 7×24 主机配置…", "Applying all 24×7 host settings…")
    }
    public var successAppliedAllHostSettings: String {
        self.tr("已一键完成全部 7×24 主机配置", "All 24×7 host settings applied")
    }
    public var applyAllPmsetFallbackBanner: String {
        self.tr(
            "核心 7×24 配置已生效（部分可选 pmset 扩展项当前机型不支持，已自动跳过）",
            "Core 24×7 settings applied (some optional pmset keys are unsupported on this Mac and were skipped)."
        )
    }
    public var applyAllClosedDisplayNeedsACBanner: String {
        self.tr(
            "其余 7×24 配置已完成；合盖防休眠需连接电源后开启（防装包过热）",
            "Other 24×7 settings applied; connect AC power to enable Closed-Display Mode (bag-safe)."
        )
    }
    public var applyAllAutoUpdateFallbackBanner: String {
        self.tr(
            "电源与守护已就绪；自动更新受系统/MDM 限制，已打开软件更新：请点「自动更新 ⓘ」关闭「安装 macOS 更新」",
            "Power & watchdog applied; auto-update was restricted by macOS/MDM. Opened Software Update: click (i) next to Automatic Updates and turn off Install macOS updates."
        )
    }
    public var applyAllLoginApprovalBanner: String {
        self.tr(
            "其余配置已完成，请在「系统设置 → 登录项」中允许 MacGuard 开机自启",
            "Other settings applied; approve MacGuard in System Settings → Login Items."
        )
    }

    public var readinessArtifactAuditLabel: String { self.tr("守护脚本同步与权限", "Daemon Sync & Audit") }
    public var syncDaemonButton: String { self.tr("同步", "Sync") }
    public var repairDaemonPermissionsButton: String { self.tr("修复", "Repair") }
    public var busySyncingDaemons: String { self.tr("正在同步守护脚本并校验权限…", "Syncing daemon scripts & verifying permissions…") }
    public var successSyncedDaemons: String { self.tr("守护脚本同步与权限校验已完成", "Daemon scripts synced & permissions verified") }

    public func readinessArtifactAuditDetail(_ audit: HostArtifactAudit) -> String {
        if audit.hasPermissionAnomaly {
            let count = audit.permissionAnomalies.count
            return self.tr(
                "检测到 \(count) 项目录/文件权限或软链异常，建议修复",
                "\(count) POSIX permission/ownership/symlink anomaly detected"
            )
        }
        let count = max(1, audit.driftedArtifacts.count)
        return self.tr(
            "检测到 \(count) 项守护脚本版本更新，建议一键同步",
            "\(count) installed daemon file(s) differ from bundled version"
        )
    }

    public var readinessRemoteAccessLabel: String { self.tr("远程访问（只读状态）", "Remote Access (Info)") }

    public func readinessRemoteAccessDetail(_ remote: RemoteAccessStatus) -> String {
        func stateLabel(_ value: Bool?) -> String {
            switch value {
            case .some(true): return self.tr("已开", "On")
            case .some(false): return self.tr("已关", "Off")
            case .none: return self.tr("未知", "Unknown")
            }
        }
        let ssh = stateLabel(remote.sshRemoteLoginEnabled)
        let vnc = stateLabel(remote.screenSharingEnabled)
        return self.tr("SSH \(ssh) · 屏幕共享 \(vnc)", "SSH \(ssh) · Screen Sharing \(vnc)")
    }

    public func readinessACPowerDetail(_ power: HostPowerStatus) -> String {
        var issues: [String] = []
        if let sleep = power.acSleepMinutes, sleep > 0 {
            issues.append(self.tr("\(sleep) 分钟后休眠", "Sleeps after \(sleep)m"))
        }
        if let disk = power.acDiskSleepMinutes, disk > 0 {
            issues.append(self.tr("硬盘 \(disk) 分钟休眠", "Disk sleep \(disk)m"))
        }
        if power.acWakeOnNetwork == false {
            issues.append(self.tr("网络唤醒已关", "Wake on LAN off"))
        }
        if power.acHardening.needsStandbyHardening {
            issues.append(self.tr("深度待机已开", "Standby on"))
        }
        if power.acHardening.needsAutoPowerOffHardening {
            issues.append(self.tr("自动断电已开", "AutoPowerOff on"))
        }
        if power.acHardening.needsTTYsKeepAwakeHardening {
            issues.append(self.tr("SSH 防休眠已关", "TTY awake off"))
        }
        if power.acHardening.needsTCPKeepAliveHardening {
            issues.append(self.tr("TCP 保活已关", "TCP keepalive off"))
        }
        if issues.isEmpty {
            return power.acSleepMinutes == nil ? self.readinessUnknown : self.readinessACPowerOK
        }
        return issues.joined(separator: " · ")
    }

    public func readinessWatchdogDetail(daemonOK: Bool, loginOK: Bool) -> String {
        if daemonOK && loginOK {
            return self.tr("守护运行中 · 已开机自启", "Watchdog active · Auto-launch on")
        }
        if daemonOK {
            return self.tr("守护运行中 · 未开登录自启", "Watchdog active · Login item off")
        }
        if loginOK {
            return self.tr("守护未就绪 · 已开登录自启", "Watchdog inactive · Login item on")
        }
        return self.tr("守护与自启均未开启", "Watchdog & login item inactive")
    }

    public var storageAndSnapshotsTitle: String { self.tr("磁盘空间与 APFS 快照", "Storage & APFS Snapshots") }
    public var apfsSnapshotsLabel: String { self.tr("APFS 本地快照", "APFS Local Snapshots") }
    public var thinSnapshotsButton: String { self.tr("瘦身快照", "Thin Snapshots") }
    public var thinSnapshotsHelp: String {
        self.tr("执行 tmutil thinlocalsnapshots 释放可清除快照空间，不删用户文件", "Run tmutil thinlocalsnapshots to safely reclaim purgeable snapshots")
    }
    public var busyThinningSnapshots: String { self.tr("正在安全瘦身 APFS 本地快照…", "Thinning APFS local snapshots…") }
    public var successThinnedSnapshots: String { self.tr("APFS 本地快照瘦身完成", "APFS local snapshots thinned") }

    public func apfsSnapshotsSummary(count: Int, purgeableGB: Double) -> String {
        let countText = self.tr("\(count) 个快照", count == 1 ? "1 snapshot" : "\(count) snapshots")
        if purgeableGB >= 1.0 {
            let formatted = ByteFormatting.formatGB(purgeableGB)
            return self.tr("\(countText) · 约 \(formatted) 可清除", "\(countText) · ~\(formatted) purgeable")
        }
        return countText
    }
}
