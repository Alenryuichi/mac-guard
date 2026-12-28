import AppKit
import MacGuardCore
import SwiftUI

// MARK: - Unified Braun 24|7 Industrial Palette

extension Color {
    /// Signature Braun/Apple LED emerald used exclusively for healthy/active states.
    static let macGuardEmerald = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.58, alpha: 1.0)
        }
        return NSColor(calibratedRed: 0.07, green: 0.66, blue: 0.42, alpha: 1.0)
    })

    /// Refined neutral ink for normal-state bars and active hardware controls (avoids blue/green clash).
    static let macGuardInk = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedRed: 0.88, green: 0.90, blue: 0.94, alpha: 1.0)
        }
        return NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.21, alpha: 1.0)
    })

    /// High-contrast foreground paired with `macGuardInk` pills/segments.
    static let macGuardInkInverse = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.12, alpha: 1.0)
        }
        return NSColor.white
    })
}

/// Miniature Braun 24|7 mechanical split-flap emblem echoing the app's Dock/Finder icon.
struct Braun247MiniBadge: View {
    let ledColor: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(self.colorScheme == .dark ? Color.white.opacity(0.78) : Color(white: 0.20))

                RoundedRectangle(cornerRadius: 3.2, style: .continuous)
                    .fill(Color(red: 0.09, green: 0.10, blue: 0.12))
                    .padding(1.4)

                // Twin flip-card numerals separated by vertical divider + horizontal hinge seam
                HStack(spacing: 0) {
                    Text("24")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                    Rectangle()
                        .fill(Color.white.opacity(0.32))
                        .frame(width: 0.8)
                        .padding(.vertical, 2.5)
                    Text("7")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .frame(width: 10)
                }
                .padding(.horizontal, 2)

                Rectangle()
                    .fill(Color.black.opacity(0.45))
                    .frame(height: 0.65)
                    .padding(.horizontal, 2)
            }
            .frame(width: 28, height: 18)

            Circle()
                .fill(self.ledColor)
                .frame(width: 3.8, height: 3.8)
                .overlay(
                    Circle()
                        .strokeBorder(Color.black.opacity(0.25), lineWidth: 0.4)
                )
                .offset(x: 1.2, y: -1.2)
        }
    }
}

struct PopoverContentView: View {
    @ObservedObject var viewModel: GuardViewModel

    private var l10n: L10n {
        self.viewModel.l10n
    }

    var body: some View {
        Group {
            if self.viewModel.showingSettings {
                SettingsSubView(viewModel: self.viewModel)
            } else {
                self.dashboardView
            }
        }
        // Strict fixed size keeps NSPopover geometry rock-solid when banners appear/dismiss
        // or when switching to Preferences. NSPopover already provides native vibrancy material,
        // so we use a single subtle tint instead of stacking a second `.regularMaterial` blur.
        .frame(width: 340, height: 540)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.28))
    }

    private var dashboardView: some View {
        VStack(spacing: 0) {
            self.headerBar
            self.tabSwitcherBar
            Divider().opacity(0.6)

            // Pinned above ScrollView so busy/success/error feedback is always visible regardless of scroll offset.
            if self.hasActiveBanner {
                self.activeBanner
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                Divider().opacity(0.45)
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 10) {
                    if self.viewModel.selectedTab == .overview {
                        self.systemMetricsCard
                        if !self.viewModel.guardStatus.runawayProcesses.isEmpty {
                            self.runawayProcessesCard
                        }
                        self.keepAwakeQuickCard
                        self.watchdogCard
                        self.recentLogsCard
                    } else {
                        self.hostReadinessCard
                        self.storageAndSnapshotsCard
                        self.spotlightCard
                    }
                }
                .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var tabSwitcherBar: some View {
        HStack(spacing: 4) {
            self.tabButton(tab: .overview, title: self.l10n.tabOverview, showDot: false)
            self.tabButton(
                tab: .host,
                title: self.l10n.tabHost,
                showDot: self.viewModel.hostTabNeedsAttention
            )
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func tabButton(tab: DashboardTab, title: String, showDot: Bool) -> some View {
        let isSelected = (self.viewModel.selectedTab == tab)
        return Button {
            self.viewModel.selectedTab = tab
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                if showDot {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5, height: 5)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4.5)
            .background(
                isSelected ? Color(nsColor: .controlBackgroundColor).opacity(0.95) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Inline Confirmation Card

    private func confirmDisableSystemSpotlightCard(volume: SpotlightVolume) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                Text(self.l10n.confirmDisableSystemSpotlightTitle)
                    .font(.system(size: 11.5, weight: .semibold))
            }

            Text(self.l10n.confirmDisableSystemSpotlightBody(volume: volume))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button(self.l10n.cancelButton) {
                    self.viewModel.cancelDisableSystemSpotlight()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button(self.l10n.disableAnywayButton) {
                    Task { await self.viewModel.confirmDisableSystemSpotlight() }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
                .disabled(self.viewModel.isBusy)
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.75)
        )
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Braun247MiniBadge(ledColor: self.headerStatusColor)

            Text("MacGuard")
                .font(.system(size: 13.5, weight: .semibold))

            self.healthStatusCapsule

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                HeaderIconButton(
                    systemName: "arrow.clockwise",
                    help: self.l10n.refreshHelp,
                    isSpinning: self.viewModel.isRefreshingGuard,
                    isDisabled: self.viewModel.isBusy || self.viewModel.isRefreshingGuard
                ) {
                    Task {
                        await self.viewModel.refreshGuardNow(full: true, isHostTabVisible: true, forceFresh: true)
                    }
                }

                HeaderIconButton(
                    systemName: "gearshape",
                    help: self.l10n.settingsHelp,
                    isDisabled: false
                ) {
                    self.viewModel.showingSettings = true
                }

                HeaderIconButton(
                    systemName: "power",
                    help: self.l10n.quitHelp,
                    isDisabled: false
                ) {
                    self.viewModel.stopMonitoring()
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var headerStatusColor: Color {
        switch self.viewModel.overallHealth {
        case .healthy: return .macGuardEmerald
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private var healthStatusCapsule: some View {
        let presentation = self.statusBadgePresentation
        return HStack(spacing: 4) {
            Circle()
                .fill(presentation.color)
                .frame(width: 6, height: 6)
            Text(presentation.title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(presentation.color)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(presentation.color.opacity(0.18), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(presentation.color.opacity(0.32), lineWidth: 0.5)
        )
    }

    private var statusBadgePresentation: (title: String, color: Color) {
        if !self.viewModel.hasLoadedGuardStatus {
            return (self.l10n.statusChecking, .secondary)
        }
        let health = self.viewModel.overallHealth
        if health == .critical {
            let hasCriticalDaemon = self.viewModel.guardStatus.daemons.contains(where: { $0.health == .critical })
            return (
                hasCriticalDaemon ? self.l10n.statusCleanupNeeded : self.l10n.statusDiskCritical,
                .red
            )
        }
        if !self.viewModel.guardStatus.daemonInstalled {
            return (self.l10n.statusDaemonNotInstalled, .orange)
        }
        if !self.viewModel.guardStatus.daemonLoaded {
            return (self.l10n.statusDaemonStopped, .orange)
        }
        if health == .warning {
            return (self.l10n.statusAttention, .orange)
        }
        return (self.l10n.statusProtected, .macGuardEmerald)
    }

    // MARK: - Feedback Banner

    private var hasActiveBanner: Bool {
        self.viewModel.isBusy || self.viewModel.bannerMessage != nil
    }

    @ViewBuilder
    private var activeBanner: some View {
        if self.viewModel.isBusy {
            FeedbackBannerView(
                message: self.viewModel.busyMessage ?? self.l10n.busyFallback,
                style: .busy,
                onDismiss: nil
            )
        } else if let banner = self.viewModel.bannerMessage {
            FeedbackBannerView(
                message: banner.text,
                style: banner.isError ? .error : .success,
                onDismiss: { self.viewModel.dismissBanner() }
            )
        }
    }

    // MARK: - System Metrics Card

    private var systemMetricsCard: some View {
        let metrics = self.viewModel.metrics
        let config = self.viewModel.guardStatus.config
        let isSwapHigh = config.swapWarnMB > 0 && metrics.swapUsedMB >= config.swapWarnMB

        let diskWarnGB = config.diskWarnFreeGB
        let diskCriticalGB = min(Double(diskWarnGB), Double(max(10, diskWarnGB / 2)))
        let sampledVolumes = metrics.volumes.filter { $0.totalGB > 0 }
        let highlightedDisk = sampledVolumes.min(by: { $0.freeGB < $1.freeGB }) ?? metrics.rootDisk
        let hasDiskSample = highlightedDisk.totalGB > 0
        let isDiskCritical = diskWarnGB > 0 && hasDiskSample && highlightedDisk.freeGB < diskCriticalGB
        let isDiskWarn = !isDiskCritical && diskWarnGB > 0 && hasDiskSample && highlightedDisk.freeGB < Double(diskWarnGB)
        let diskColor: Color = isDiskCritical ? .red : (isDiskWarn ? .orange : .secondary)

        let uptimeText = self.l10n.uptimeLabel(metrics.uptimeSeconds)
        let thermalBadge: (text: String, color: Color)? = {
            guard let label = self.l10n.thermalBadgeText(metrics.thermalState) else { return nil }
            let color: Color = (metrics.thermalState == .critical) ? .red : .orange
            return (label, color)
        }()

        return SectionCard(
            title: self.l10n.systemSectionTitle,
            trailingBadge: thermalBadge,
            trailingPlaque: uptimeText.isEmpty ? nil : (text: uptimeText, help: self.l10n.uptimeTooltip(metrics.uptimeSeconds))
        ) {
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    // CPU
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("CPU")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(metrics.cpuPercent.rounded()))%")
                                .font(.system(size: 18, weight: .semibold))
                                .monospacedDigit()
                        }

                        ThinProgressBar(
                            ratio: min(1, max(0, metrics.cpuPercent / 100.0)),
                            color: self.cpuBarColor(metrics.cpuPercent)
                        )

                        Text(self.l10n.cpuBreakdown(user: metrics.cpuUserPercent, system: metrics.cpuSystemPercent))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Divider()
                        .frame(height: 46)
                        .opacity(0.45)

                    // Memory
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(self.l10n.memoryTitle)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(metrics.memoryPercent.rounded()))%")
                                .font(.system(size: 18, weight: .semibold))
                                .monospacedDigit()
                        }

                        ThinProgressBar(
                            ratio: min(1, max(0, metrics.memoryPercent / 100.0)),
                            color: self.memoryBarColor(percent: metrics.memoryPercent, swapHigh: isSwapHigh)
                        )

                        Text(self.memoryUsageSummary(metrics))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider().opacity(0.45)

                // Swap + System Disk Free
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: isSwapHigh ? "exclamationmark.triangle.fill" : "memorychip")
                            .font(.system(size: 10))
                            .foregroundStyle(isSwapHigh ? .orange : .secondary)
                        Text("Swap \(ByteFormatting.formatMB(metrics.swapUsedMB))")
                            .font(.system(size: 11, weight: isSwapHigh ? .semibold : .regular))
                            .foregroundStyle(isSwapHigh ? .orange : .secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Image(systemName: (isDiskCritical || isDiskWarn) ? "exclamationmark.triangle.fill" : "internaldrive")
                            .font(.system(size: 10))
                            .foregroundStyle(diskColor)
                        Text(self.l10n.diskFreeLabel(disk: highlightedDisk, hasSample: hasDiskSample))
                            .font(.system(size: 11, weight: (isDiskCritical || isDiskWarn) ? .semibold : .regular))
                            .foregroundStyle(diskColor)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .help(self.l10n.diskTooltip(disk: highlightedDisk))
                }

                // Live Network Throughput
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                        Text(self.l10n.networkTitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 9) {
                        HStack(spacing: 2) {
                            Text("↑")
                                .foregroundStyle(.secondary)
                            Text(ByteFormatting.formatSpeed(metrics.uploadBytesPerSec, compact: false))
                        }
                        HStack(spacing: 2) {
                            Text("↓")
                                .foregroundStyle(.secondary)
                            Text(ByteFormatting.formatSpeed(metrics.downloadBytesPerSec, compact: false))
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                    .lineLimit(1)
                }

                // Conditional Battery Health Row (MacBooks only)
                if metrics.battery.hasBattery {
                    Divider().opacity(0.45)
                    self.batteryHealthRow(metrics.battery)
                }
            }
        }
    }

    private func batteryHealthRow(_ battery: BatteryMetrics) -> some View {
        let hasAlert = battery.isOverheated || battery.isProlongedFullCharge
        let iconColor: Color = {
            if hasAlert || battery.chargePercent <= 15 { return .orange }
            if battery.isCharging { return .macGuardEmerald }
            return .secondary
        }()

        return HStack(spacing: 5) {
            Image(systemName: self.batterySymbolName(battery))
                .font(.system(size: 11))
                .foregroundStyle(iconColor)

            Text("\(battery.chargePercent)%")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hasAlert ? .orange : .primary)
                .monospacedDigit()

            Text(self.l10n.batteryStateText(battery))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if let temp = battery.temperatureC {
                Text("·")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(String(format: "%.1f°C", temp))
                    .font(.system(size: 10.5, weight: battery.isOverheated ? .semibold : .regular))
                    .foregroundStyle(battery.isOverheated ? .orange : .secondary)
                    .monospacedDigit()
            }

            Spacer(minLength: 2)

            if battery.isOverheated {
                Text(self.l10n.batteryOverheatedTag)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Color.orange.opacity(0.15), in: Capsule())
            } else if battery.isProlongedFullCharge {
                Text(self.l10n.batteryFullChargeTag)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Color.orange.opacity(0.15), in: Capsule())
            }
        }
        .padding(.horizontal, hasAlert ? 6 : 0)
        .padding(.vertical, hasAlert ? 4 : 0)
        .background(
            hasAlert ? Color.orange.opacity(0.10) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .help(hasAlert ? self.l10n.batteryAlertTooltip(battery) : "")
    }

    private func batterySymbolName(_ battery: BatteryMetrics) -> String {
        if battery.isCharging {
            return "battery.100.bolt"
        }
        switch battery.chargePercent {
        case 88...100: return "battery.100"
        case 63..<88: return "battery.75"
        case 38..<63: return "battery.50"
        case 13..<38: return "battery.25"
        default: return "battery.0"
        }
    }

    private func memoryUsageSummary(_ metrics: SystemMetrics) -> String {
        guard metrics.memoryTotalGB > 0 else { return "-- / -- GB" }
        return String(format: "%.1f / %.0f GB", metrics.memoryUsedGB, metrics.memoryTotalGB)
    }

    private func cpuBarColor(_ percent: Double) -> Color {
        if percent >= 90 { return .red }
        if percent >= 75 { return .orange }
        return .macGuardInk
    }

    private func memoryBarColor(percent: Double, swapHigh: Bool) -> Color {
        if percent >= 92 { return .red }
        if percent >= 80 || swapHigh { return .orange }
        return .macGuardInk
    }

    // MARK: - Keep Awake Quick Bar

    private var keepAwakeQuickCard: some View {
        let isActive = self.viewModel.isKeepingAwake
        let mode = self.viewModel.keepAwakeMode
        let battery = self.viewModel.metrics.battery
        let power = self.viewModel.guardStatus.hostPower
        let closedDisplayOn = power.closedDisplaySleepDisabled
        let closedDisplayGuarded = power.closedDisplayGuardLoaded
        let isLowBatteryPaused = (mode == .always)
            && !isActive
            && battery.hasBattery
            && !battery.isPluggedIn
            && battery.chargePercent < self.viewModel.stopAwakeBelowBattery

        let statusColor: Color = isActive ? .macGuardEmerald : (isLowBatteryPaused ? .orange : .secondary)
        let cardHighlighted = isActive || closedDisplayOn

        return VStack(spacing: 7.5) {
            HStack(spacing: 8) {
                Image(systemName: isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isActive ? Color.macGuardEmerald : Color.secondary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(self.l10n.keepAwakeTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(
                        self.l10n.keepAwakeStatusSummary(
                            mode: mode,
                            isKeepingAwake: isActive,
                            allowDisplaySleep: self.viewModel.allowDisplaySleep,
                            stopBelowBattery: self.viewModel.stopAwakeBelowBattery,
                            battery: battery
                        )
                    )
                    .font(.system(size: 10))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    ForEach(KeepAwakeMode.allCases, id: \.self) { option in
                        let isSelected = (mode == option)
                        Button {
                            self.viewModel.setKeepAwakeMode(option)
                        } label: {
                            Text(self.l10n.keepAwakeShortSegment(option))
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? Color.macGuardInkInverse : Color.secondary)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 3.5)
                                .background(
                                    isSelected ? Color.macGuardInk : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            }

            if battery.hasBattery {
                Divider().opacity(0.45)

                let closedDisplaySubtitle: String = {
                    if closedDisplayOn {
                        return closedDisplayGuarded
                            ? self.l10n.closedDisplayActiveGuardedSummary
                            : self.l10n.closedDisplayActiveUnguardedSummary
                    }
                    return battery.isPluggedIn
                        ? self.l10n.closedDisplayOffPluggedSummary
                        : self.l10n.closedDisplayOffBatterySummary
                }()
                let closedDisplayColor: Color = {
                    if closedDisplayOn {
                        return closedDisplayGuarded ? .macGuardEmerald : .orange
                    }
                    return .secondary
                }()

                HStack(spacing: 8) {
                    Image(systemName: closedDisplayOn ? "laptopcomputer.slash" : "laptopcomputer")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(closedDisplayOn ? closedDisplayColor : Color.secondary)
                        .frame(width: 18)

                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(self.l10n.closedDisplayTitle)
                                .font(.system(size: 11.5, weight: .semibold))
                            if closedDisplayOn {
                                Text(closedDisplayGuarded ? self.l10n.closedDisplayActiveTag : self.l10n.closedDisplayUnguardedTag)
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(closedDisplayColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(closedDisplayColor.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(closedDisplaySubtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(closedDisplayColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)

                    Toggle(
                        "",
                        isOn: Binding(
                            get: { closedDisplayOn },
                            set: { newValue in
                                guard newValue != closedDisplayOn else { return }
                                Task {
                                    await self.viewModel.toggleClosedDisplayMode(newValue)
                                }
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.macGuardEmerald)
                    .controlSize(.mini)
                    .disabled(
                        self.viewModel.isBusy
                            || !self.viewModel.hasLoadedGuardStatus
                            || (!closedDisplayOn && !battery.isPluggedIn)
                    )
                }
                .help(self.l10n.closedDisplaySettingsHint)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.75),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    cardHighlighted ? Color.macGuardEmerald.opacity(0.28) : Color.primary.opacity(0.08),
                    lineWidth: cardHighlighted ? 0.75 : 0.5
                )
        )
    }

    // MARK: - Runaway Processes Alert Card (Only shown when non-empty)

    private var runawayProcessesCard: some View {
        let processes = self.viewModel.guardStatus.runawayProcesses

        return SectionCard(
            title: self.l10n.runawaySectionTitle,
            trailingBadge: (text: self.l10n.runawayCountBadge(processes.count), color: .orange),
            borderColor: Color.orange.opacity(0.32)
        ) {
            VStack(spacing: 7) {
                ForEach(processes) { proc in
                    RunawayProcessRow(
                        process: proc,
                        l10n: self.l10n,
                        isBusy: self.viewModel.isBusy
                    ) {
                        Task {
                            await self.viewModel.terminateRunawayProcess(proc)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Watchdog Card

    private var watchdogCard: some View {
        let snapshot = self.viewModel.guardStatus
        let isDaemonActive = snapshot.daemonInstalled && snapshot.daemonLoaded
        let needsDaemonUpdate = snapshot.daemonNeedsUpdate || snapshot.legacyDaemonDetected
        let hasCriticalDaemon = snapshot.daemons.contains(where: { $0.health == .critical })
        let items = snapshot.daemons.isEmpty ? Self.placeholderDaemons(config: snapshot.config) : snapshot.daemons

        return SectionCard(
            title: self.l10n.watchdogSectionTitle,
            trailingText: isDaemonActive ? self.l10n.watchdogEvery5Min : self.l10n.watchdogInactive,
            trailingBadge: (isDaemonActive && needsDaemonUpdate)
                ? (text: self.l10n.daemonUpdateAvailableBadge, color: .orange)
                : nil
        ) {
            VStack(spacing: 8) {
                VStack(spacing: 7) {
                    ForEach(items) { daemon in
                        DaemonMetricRow(
                            daemon: daemon,
                            isPlaceholder: !self.viewModel.hasLoadedGuardStatus,
                            l10n: self.l10n
                        )
                    }
                }

                Divider().opacity(0.45)

                HStack(spacing: 8) {
                    if !isDaemonActive || needsDaemonUpdate {
                        Button {
                            Task { await self.viewModel.installDaemon() }
                        } label: {
                            Label(
                                isDaemonActive ? self.l10n.updateDaemonButton : self.l10n.installDaemonButton,
                                systemImage: isDaemonActive ? "arrow.triangle.2.circlepath" : "shield.checkered"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.macGuardEmerald)
                        .controlSize(.small)
                        .disabled(self.viewModel.isBusy || !self.viewModel.hasLoadedGuardStatus)

                        Button {
                            Task { await self.viewModel.runCleanupNow() }
                        } label: {
                            Text(self.l10n.runCleanupButton)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(self.viewModel.isBusy)
                    } else {
                        if hasCriticalDaemon {
                            Button {
                                Task { await self.viewModel.runCleanupNow() }
                            } label: {
                                Label(self.l10n.runCleanupButton, systemImage: "bolt.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.small)
                            .disabled(self.viewModel.isBusy)
                        } else {
                            Button {
                                Task { await self.viewModel.runCleanupNow() }
                            } label: {
                                Label(self.l10n.runCleanupButton, systemImage: "sparkles")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(self.viewModel.isBusy)
                        }

                        Button {
                            self.viewModel.openLogFile()
                        } label: {
                            Label(self.l10n.openLogButton, systemImage: "doc.text")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private static func placeholderDaemons(config: GuardConfig) -> [DaemonMetric] {
        [
            DaemonMetric(name: "fseventsd", pid: nil, memoryMB: 0, compressedMB: 0, state: "sleeping", thresholdMB: config.fseventsdMaxMB),
            DaemonMetric(name: "mds", pid: nil, memoryMB: 0, compressedMB: 0, state: "sleeping", thresholdMB: config.mdsMaxMB),
            DaemonMetric(name: "mds_stores", pid: nil, memoryMB: 0, compressedMB: 0, state: "sleeping", thresholdMB: config.mdsStoresMaxMB)
        ]
    }

    // MARK: - 24/7 Host Readiness Card

    private var hostReadinessCard: some View {
        let power = self.viewModel.guardStatus.hostPower
        let audit = self.viewModel.guardStatus.artifactAudit
        let progress = self.viewModel.hostReadinessProgress
        let allReady = progress.total > 0 && progress.passed == progress.total
        let acPowerOK = (
            power.acSleepMinutes == 0
                && power.acDiskSleepMinutes == 0
                && power.acWakeOnNetwork == true
                && power.acHardening.isHardenedFor24x7
        )
        let daemonOK = self.viewModel.guardStatus.daemonInstalled && self.viewModel.guardStatus.daemonLoaded
        let loginOK = self.viewModel.launchAtLogin

        let badge: (text: String, color: Color)? = {
            guard self.viewModel.hasLoadedGuardStatus, progress.total > 0 else { return nil }
            if allReady {
                return (self.l10n.hostReadyBadge, .macGuardEmerald)
            }
            return ("\(progress.passed)/\(progress.total)", .orange)
        }()

        return SectionCard(
            title: self.l10n.hostReadinessTitle,
            trailingBadge: badge
        ) {
            VStack(alignment: .leading, spacing: 7) {
                self.readinessRow(
                    title: self.l10n.readinessACPowerLabel,
                    detail: self.l10n.readinessACPowerDetail(power),
                    isOK: acPowerOK
                )

                if let autoRestart = power.autoRestartOnPowerLoss {
                    self.readinessRow(
                        title: self.l10n.readinessAutoRestartLabel,
                        detail: self.l10n.hostAutoRestartStatus(autoRestart),
                        isOK: autoRestart
                    )
                }

                let watchdogActionTitle: String? = {
                    if !daemonOK { return self.l10n.readinessInstallWatchdogAction }
                    if !loginOK { return self.l10n.readinessEnableLoginItemAction }
                    return nil
                }()
                let watchdogAction: (() -> Void)? = {
                    if !daemonOK {
                        return { Task { await self.viewModel.installDaemon() } }
                    }
                    if !loginOK {
                        return { self.viewModel.toggleLaunchAtLogin(true) }
                    }
                    return nil
                }()

                self.readinessRow(
                    title: self.l10n.readinessWatchdogLabel,
                    detail: self.l10n.readinessWatchdogDetail(daemonOK: daemonOK, loginOK: loginOK),
                    status: (daemonOK && loginOK) ? .ok : .warning,
                    actionTitle: watchdogActionTitle,
                    actionDisabled: self.viewModel.isBusy || !self.viewModel.hasLoadedGuardStatus,
                    action: watchdogAction
                )

                if audit.state != .notInstalled && audit.needsAttention {
                    self.readinessRow(
                        title: self.l10n.readinessArtifactAuditLabel,
                        detail: self.l10n.readinessArtifactAuditDetail(audit),
                        status: .warning,
                        actionTitle: audit.hasPermissionAnomaly
                            ? self.l10n.repairDaemonPermissionsButton
                            : self.l10n.syncDaemonButton,
                        actionDisabled: self.viewModel.isBusy || !self.viewModel.hasLoadedGuardStatus,
                        action: {
                            Task { await self.viewModel.resyncInstalledDaemons() }
                        }
                    )
                }

                if let autoUpdate = power.autoOSUpdateRestart {
                    self.readinessRow(
                        title: self.l10n.readinessAutoUpdateLabel,
                        detail: autoUpdate ? self.l10n.readinessAutoUpdateOn : self.l10n.readinessAutoUpdateOff,
                        status: autoUpdate ? .warning : .ok,
                        actionTitle: autoUpdate ? self.l10n.disableAutoUpdateButton : nil,
                        actionHelp: autoUpdate ? self.l10n.disableAutoUpdateHelp : nil,
                        actionDisabled: self.viewModel.isBusy,
                        action: autoUpdate ? { Task { await self.viewModel.disableAutoOSUpdateRestart() } } : nil,
                        secondaryIconName: autoUpdate ? "arrow.up.forward.square" : nil,
                        secondaryHelp: autoUpdate ? self.l10n.openAutoUpdateSettingsHelp : nil,
                        secondaryAction: autoUpdate ? { self.viewModel.openSoftwareUpdateSettings() } : nil
                    )
                }

                if self.viewModel.metrics.battery.hasBattery {
                    let closedOn = power.closedDisplaySleepDisabled
                    let guarded = power.closedDisplayGuardLoaded
                    let pluggedIn = self.viewModel.metrics.battery.isPluggedIn
                    let closedOK = closedOn && guarded
                    let closedStatus: ReadinessRowStatus = closedOK ? .ok : .warning
                    let closedDetail: String = {
                        if closedOn {
                            return guarded
                                ? self.l10n.closedDisplayActiveGuardedSummary
                                : self.l10n.closedDisplayActiveUnguardedSummary
                        }
                        return pluggedIn
                            ? self.l10n.closedDisplayOffPluggedSummary
                            : self.l10n.closedDisplayOffBatterySummary
                    }()
                    self.readinessRow(
                        title: self.l10n.closedDisplayReadinessTitle,
                        detail: closedDetail,
                        status: closedStatus,
                        actionTitle: closedOn ? self.l10n.closedDisplayDisableButton : self.l10n.closedDisplayEnableButton,
                        actionHelp: self.l10n.closedDisplaySettingsHint,
                        actionDisabled: self.viewModel.isBusy
                            || !self.viewModel.hasLoadedGuardStatus
                            || (!closedOn && !pluggedIn),
                        action: {
                            Task { await self.viewModel.toggleClosedDisplayMode(!closedOn) }
                        }
                    )
                }

                if let fileVault = power.fileVaultEnabled {
                    let isLaptop = self.viewModel.metrics.battery.hasBattery
                    let fvDetail = fileVault
                        ? (isLaptop ? self.l10n.readinessFileVaultOnLaptop : self.l10n.readinessFileVaultOnDesktop)
                        : self.l10n.readinessFileVaultOff
                    self.readinessRow(
                        title: self.l10n.readinessFileVaultLabel,
                        detail: fvDetail,
                        status: fileVault ? .info : .ok
                    )
                }

                if power.remoteAccess.sshRemoteLoginEnabled != nil || power.remoteAccess.screenSharingEnabled != nil {
                    self.readinessRow(
                        title: self.l10n.readinessRemoteAccessLabel,
                        detail: self.l10n.readinessRemoteAccessDetail(power.remoteAccess),
                        status: .info
                    )
                }

                let closedDisplayOK = power.closedDisplaySleepDisabled && power.closedDisplayGuardLoaded
                let canApplyClosedDisplay = self.viewModel.metrics.battery.hasBattery
                    && self.viewModel.metrics.battery.isPluggedIn
                    && !closedDisplayOK

                let needsAnyHostAction = !power.isACPowerOptimizedFor24x7
                    || !daemonOK
                    || !loginOK
                    || self.viewModel.guardStatus.daemonNeedsUpdate
                    || self.viewModel.guardStatus.legacyDaemonDetected
                    || (audit.state != .notInstalled && audit.needsAttention)
                    || (power.autoOSUpdateRestart == true)
                    || canApplyClosedDisplay

                if self.viewModel.hasLoadedGuardStatus && needsAnyHostAction {
                    Divider().opacity(0.45)

                    Button {
                        Task { await self.viewModel.applyAllHost24x7Settings() }
                    } label: {
                        Label(self.l10n.applyAllHostSettingsButton, systemImage: "bolt.shield")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.macGuardEmerald)
                    .controlSize(.small)
                    .disabled(self.viewModel.isBusy)
                    .help(self.l10n.applyAllHostSettingsHelp)
                }
            }
        }
    }

    private enum ReadinessRowStatus {
        case ok
        case warning
        case info
    }

    private func readinessRow(
        title: String,
        detail: String,
        isOK: Bool
    ) -> some View {
        self.readinessRow(title: title, detail: detail, status: isOK ? .ok : .warning)
    }

    private func readinessRow(
        title: String,
        detail: String,
        status: ReadinessRowStatus,
        actionTitle: String? = nil,
        actionHelp: String? = nil,
        actionDisabled: Bool = false,
        action: (() -> Void)? = nil,
        secondaryIconName: String? = nil,
        secondaryHelp: String? = nil,
        secondaryAction: (() -> Void)? = nil
    ) -> some View {
        let iconName: String = {
            switch status {
            case .ok: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.circle.fill"
            case .info: return "info.circle.fill"
            }
        }()
        let iconColor: Color = {
            switch status {
            case .ok: return .macGuardEmerald
            case .warning: return .orange
            case .info: return .secondary
            }
        }()
        let detailColor: Color = (status == .warning) ? .orange : .secondary

        return HStack(alignment: .top, spacing: 7) {
            Image(systemName: iconName)
                .font(.system(size: 11))
                .foregroundStyle(iconColor)
                .padding(.top, 1.5)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                Text(detail)
                    .font(.system(size: 9.5))
                    .foregroundStyle(detailColor)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if actionTitle != nil || secondaryIconName != nil {
                HStack(spacing: 4) {
                    if let actionTitle, let action {
                        Button(actionTitle, action: action)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(actionDisabled)
                            .help(actionHelp ?? "")
                    }
                    if let secondaryIconName, let secondaryAction {
                        Button(action: secondaryAction) {
                            Image(systemName: secondaryIconName)
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help(secondaryHelp ?? "")
                    }
                }
                .padding(.top, 1)
            }
        }
    }

    // MARK: - Storage & APFS Snapshots Card

    private var storageAndSnapshotsCard: some View {
        let volumes = self.viewModel.metrics.volumes.isEmpty
            ? [self.viewModel.metrics.rootDisk]
            : self.viewModel.metrics.volumes
        let warnGB = self.viewModel.guardStatus.config.diskWarnFreeGB
        let criticalGB = min(Double(warnGB), Double(max(10, warnGB / 2)))
        let snapshotCount = self.viewModel.guardStatus.apfsLocalSnapshotCount
        let purgeableGB = self.viewModel.metrics.rootDisk.purgeableGapGB
        let canThin = snapshotCount > 0 || purgeableGB >= 5.0

        return SectionCard(
            title: self.l10n.storageAndSnapshotsTitle,
            trailingText: warnGB > 0 ? "< \(warnGB) GB" : nil
        ) {
            VStack(spacing: 8) {
                ForEach(volumes) { volume in
                    let hasSample = volume.totalGB > 0
                    let isCritical = warnGB > 0 && hasSample && volume.freeGB < criticalGB
                    let isWarn = !isCritical && warnGB > 0 && hasSample && volume.freeGB < Double(warnGB)
                    let barColor: Color = isCritical ? .red : (isWarn ? .orange : .macGuardInk)

                    VStack(spacing: 3.5) {
                        HStack(spacing: 6) {
                            Image(systemName: volume.isSystemVolume ? "internaldrive" : "externaldrive")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 14)

                            Text(volume.name)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer(minLength: 4)

                            Text(
                                hasSample
                                    ? "\(ByteFormatting.formatGB(volume.freeGB)) / \(ByteFormatting.formatGB(volume.totalGB))"
                                    : "--"
                            )
                            .font(.system(size: 10, weight: (isCritical || isWarn) ? .semibold : .regular))
                            .foregroundStyle(isCritical ? .red : (isWarn ? .orange : .secondary))
                            .monospacedDigit()
                        }

                        ThinProgressBar(
                            ratio: hasSample ? (volume.usedPercent / 100.0) : 0,
                            color: barColor
                        )
                    }
                    .help(self.l10n.diskTooltip(disk: volume))
                }

                Divider().opacity(0.45)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(self.l10n.apfsSnapshotsLabel)
                            .font(.system(size: 11, weight: .medium))
                        Text(self.l10n.apfsSnapshotsSummary(count: snapshotCount, purgeableGB: purgeableGB))
                            .font(.system(size: 9.5))
                            .foregroundStyle(snapshotCount > 0 ? .orange : .secondary)
                            .monospacedDigit()
                    }

                    Spacer(minLength: 4)

                    if canThin {
                        Button(self.l10n.thinSnapshotsButton) {
                            Task { await self.viewModel.thinAPFSSnapshots() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(self.viewModel.isBusy)
                        .help(self.l10n.thinSnapshotsHelp)
                    }
                }
            }
        }
    }

    // MARK: - Spotlight Card

    private var spotlightCard: some View {
        let volumes = self.viewModel.guardStatus.spotlightVolumes

        return SectionCard(title: self.l10n.spotlightSectionTitle) {
            if !self.viewModel.hasLoadedGuardStatus {
                Text(self.l10n.spotlightLoading)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if volumes.isEmpty {
                Text(self.l10n.spotlightEmpty)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(spacing: 6) {
                    ForEach(volumes) { volume in
                        VStack(spacing: 6) {
                            SpotlightVolumeRow(
                                volume: volume,
                                l10n: self.l10n,
                                isDisabled: self.viewModel.isBusy
                                    || volume.state == .transitioning
                                    || volume.state == .unknown
                            ) { newValue in
                                Task {
                                    await self.viewModel.toggleSpotlight(volume: volume, enabled: newValue)
                                }
                            }

                            if self.viewModel.pendingDisableSystemVolume?.path == volume.path {
                                self.confirmDisableSystemSpotlightCard(volume: volume)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Recent Logs Card

    private var recentLogsCard: some View {
        let entries = Array(self.viewModel.guardStatus.recentLogs.prefix(4))

        return SectionCard(
            title: self.l10n.recentLogsSectionTitle,
            trailingActionTitle: self.l10n.fullLogActionTitle,
            trailingAction: { self.viewModel.openLogFile() }
        ) {
            if entries.isEmpty {
                Text(self.l10n.recentLogsEmpty)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(entries) { entry in
                        LogEntryRow(entry: entry)
                    }
                }
            }
        }
    }
}

// MARK: - Shared Components

struct SectionCard<Content: View>: View {
    let title: String
    var trailingText: String? = nil
    var trailingBadge: (text: String, color: Color)? = nil
    var trailingPlaque: (text: String, help: String)? = nil
    var trailingActionTitle: String? = nil
    var trailingAction: (() -> Void)? = nil
    var borderColor: Color? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(self.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if let trailingText = self.trailingText {
                    Text(trailingText)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                if let plaque = self.trailingPlaque {
                    HStack(spacing: 4.5) {
                        Circle()
                            .fill(Color.macGuardEmerald)
                            .frame(width: 4.5, height: 4.5)
                        Text(plaque.text)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                    )
                    .help(plaque.help)
                }

                if let badge = self.trailingBadge {
                    Text(badge.text)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(badge.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(badge.color.opacity(0.13), in: Capsule())
                }

                if let actionTitle = self.trailingActionTitle, let action = self.trailingAction {
                    Button(actionTitle, action: action)
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            self.content()
        }
        .padding(10)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.75),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    self.borderColor ?? Color.primary.opacity(0.08),
                    lineWidth: self.borderColor != nil ? 0.75 : 0.5
                )
        )
    }
}

struct ThinProgressBar: View {
    let ratio: Double
    let color: Color

    private var quantizedRatio: Double {
        let clamped = min(1.0, max(0.0, self.ratio))
        return (clamped * 100.0).rounded() / 100.0
    }

    var body: some View {
        let progress = self.quantizedRatio
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.08))
            Rectangle()
                .fill(self.color)
                .scaleEffect(x: progress, y: 1.0, anchor: .leading)
                .animation(.easeOut(duration: 0.25), value: progress)
        }
        .clipShape(Capsule())
        .frame(height: 4)
    }
}

struct HeaderIconButton: View {
    let systemName: String
    let help: String
    var isSpinning: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: self.action) {
            ZStack {
                if self.isSpinning {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: self.systemName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(self.isDisabled ? Color.secondary.opacity(0.45) : Color.secondary)
                }
            }
            .frame(width: 24, height: 24)
            .background(
                self.isHovered && !self.isDisabled
                    ? Color.primary.opacity(0.08)
                    : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(self.isDisabled)
        .help(self.help)
        .onHover { hovering in
            self.isHovered = hovering
        }
    }
}

struct FeedbackBannerView: View {
    enum Style {
        case busy
        case success
        case error
    }

    let message: String
    let style: Style
    let onDismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 7) {
            switch self.style {
            case .busy:
                ProgressView()
                    .controlSize(.mini)
            case .success:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.macGuardEmerald)
            case .error:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            Text(self.message)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(self.textColor)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let onDismiss = self.onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(self.backgroundColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(self.borderColor, lineWidth: 0.5)
        )
    }

    private var textColor: Color {
        switch self.style {
        case .busy: return .primary
        case .success: return .primary
        case .error: return .red
        }
    }

    private var backgroundColor: Color {
        switch self.style {
        case .busy: return Color.primary.opacity(0.06)
        case .success: return Color.macGuardEmerald.opacity(0.12)
        case .error: return Color.red.opacity(0.12)
        }
    }

    private var borderColor: Color {
        switch self.style {
        case .busy: return Color.primary.opacity(0.14)
        case .success: return Color.macGuardEmerald.opacity(0.25)
        case .error: return Color.red.opacity(0.28)
        }
    }
}

private struct RunawayProcessRow: View {
    let process: RunawayProcess
    let l10n: L10n
    let isBusy: Bool
    let onTerminate: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(self.process.name)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(self.l10n.runawayReasonTag(self.process.reason))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(self.reasonColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(self.reasonColor.opacity(0.14), in: Capsule())
                }

                Text(
                    "PID \(self.process.pid) · CPU \(Int(self.process.cpuPercent.rounded()))% · \(ByteFormatting.formatMB(self.process.memoryMB))"
                )
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            if self.process.isCurrentUser {
                Button(role: .destructive, action: self.onTerminate) {
                    Text(self.l10n.endProcessButton)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(self.isBusy)
            } else {
                Text(self.l10n.systemOwnerTag)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }
        }
    }

    private var reasonColor: Color {
        switch self.process.reason {
        case .stuckState: return .red
        case .sustainedHighCPU: return .orange
        case .sustainedHighMemory: return .orange
        }
    }
}

private struct DaemonMetricRow: View {
    let daemon: DaemonMetric
    let isPlaceholder: Bool
    let l10n: L10n

    private var shouldShowBar: Bool {
        !self.isPlaceholder && (self.daemon.health != .healthy || self.daemon.ratio >= 0.25)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(self.dotColor)
                    .frame(width: 5.5, height: 5.5)

                Text(self.daemon.name)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(self.footprintText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                if self.shouldShowBar || self.isPlaceholder || !self.daemon.isRunning {
                    Text(self.statusTag.text)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(self.statusTag.color)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(self.statusTag.color.opacity(0.13), in: Capsule())
                }
            }

            if self.shouldShowBar {
                ThinProgressBar(
                    ratio: self.daemon.ratio,
                    color: self.barColor
                )
            }
        }
    }

    private var dotColor: Color {
        if self.isPlaceholder || !self.daemon.isRunning { return .secondary.opacity(0.5) }
        switch self.daemon.health {
        case .healthy: return .macGuardEmerald
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private var footprintText: String {
        if self.isPlaceholder {
            return "-- / \(ByteFormatting.formatMB(self.daemon.thresholdMB))"
        }
        if !self.daemon.isRunning {
            return "\(self.l10n.daemonStatusIdle) / \(ByteFormatting.formatMB(self.daemon.thresholdMB))"
        }
        return "\(ByteFormatting.formatMB(self.daemon.memoryMB)) / \(ByteFormatting.formatMB(self.daemon.thresholdMB))"
    }

    private var statusTag: (text: String, color: Color) {
        if self.isPlaceholder {
            return (self.l10n.daemonStatusChecking, .secondary)
        }
        if self.daemon.isStuck {
            return (self.l10n.daemonStatusStuck, .red)
        }
        if self.daemon.isOverThreshold {
            return (self.l10n.daemonStatusOver, .red)
        }
        if self.daemon.isNearThreshold {
            return (self.l10n.daemonStatusHigh, .orange)
        }
        if !self.daemon.isRunning {
            return (self.l10n.daemonStatusIdle, .secondary)
        }
        return (self.l10n.daemonStatusOK, .macGuardEmerald)
    }

    private var barColor: Color {
        switch self.daemon.health {
        case .healthy: return .macGuardInk
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

private struct SpotlightVolumeRow: View {
    let volume: SpotlightVolume
    let l10n: L10n
    let isDisabled: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: self.volume.isSystemVolume ? "internaldrive" : "externaldrive")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 15)

            HStack(spacing: 4) {
                Text(self.volume.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if self.volume.isSystemVolume {
                    Text("/")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 4)

            Text(self.l10n.spotlightStateTitle(self.volume.state))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(self.stateColor)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 1.5)
                .background(self.stateColor.opacity(0.12), in: Capsule())

            Toggle(
                "",
                isOn: Binding(
                    get: { self.volume.state == .enabled },
                    set: { newValue in
                        guard newValue != (self.volume.state == .enabled) else { return }
                        self.onToggle(newValue)
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(.macGuardEmerald)
            .controlSize(.mini)
            .disabled(self.isDisabled)
        }
    }

    private var stateColor: Color {
        switch self.volume.state {
        case .enabled: return .macGuardEmerald
        case .disabled: return .secondary
        case .transitioning: return .orange
        case .unknown: return .secondary
        }
    }
}

private struct LogEntryRow: View {
    let entry: GuardLogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Circle()
                .fill(self.levelColor)
                .frame(width: 5, height: 5)
                .padding(.top, 4.5)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(self.compactTimestamp)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    if !self.entry.level.isEmpty {
                        Text(self.entry.level)
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(self.levelColor)
                    }
                }

                Text(self.entry.message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.primary.opacity(0.88))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var compactTimestamp: String {
        let ts = self.entry.timestamp.trimmingCharacters(in: .whitespaces)
        if ts.count >= 16 {
            let start = ts.index(ts.startIndex, offsetBy: 5)
            let end = ts.index(ts.startIndex, offsetBy: 16)
            return String(ts[start..<end])
        }
        return ts
    }

    private var levelColor: Color {
        switch self.entry.level.uppercased() {
        case "ERROR": return .red
        case "WARN": return .orange
        case "ACTION", "DONE", "NOTIFY": return .macGuardEmerald
        default: return .secondary
        }
    }
}
