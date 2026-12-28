import MacGuardCore
import SwiftUI

struct SettingsSubView: View {
    @ObservedObject var viewModel: GuardViewModel

    private static let fseventsdOptionsMB = [2048, 4096, 6144, 8192, 16384]
    private static let mdsOptionsMB = [1024, 2048, 4096, 8192]
    private static let mdsStoresOptionsMB = [1024, 2048, 4096, 8192]
    private static let swapWarnOptionsMB = [16384, 24576, 32768, 49152]
    private static let diskWarnOptionsGB = [15, 25, 40, 60]
    private static let cooldownOptionsSec = [900, 1800, 3600]
    private static let batteryFloorOptionsPct = [15, 20, 30]

    private var l10n: L10n {
        self.viewModel.l10n
    }

    var body: some View {
        VStack(spacing: 0) {
            self.headerBar
            Divider().opacity(0.6)

            // Pinned above ScrollView so busy/success/error feedback is always visible regardless of scroll offset.
            if let banner = self.activeBanner {
                banner
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                Divider().opacity(0.45)
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 10) {
                    self.displayAndLanguageCard
                    self.keepAwakeAndHostCard
                    self.policyCard
                    self.webhookCard
                    self.daemonServiceCard
                    self.spotlightManagementCard
                    self.generalCard
                }
                .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button {
                self.viewModel.showingSettings = false
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text(self.l10n.backButton)
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Text(self.l10n.preferencesTitle)
                .font(.system(size: 13, weight: .semibold))

            Spacer()

            if self.viewModel.hasUnsavedConfigChanges {
                Text(self.l10n.unsavedBadge)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.14), in: Capsule())
            } else {
                // Visual balance with leading back button
                Color.clear
                    .frame(width: 42, height: 1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var activeBanner: AnyView? {
        if self.viewModel.isBusy {
            return AnyView(
                FeedbackBannerView(
                    message: self.viewModel.busyMessage ?? self.l10n.busyFallback,
                    style: .busy,
                    onDismiss: nil
                )
            )
        }
        if let banner = self.viewModel.bannerMessage {
            return AnyView(
                FeedbackBannerView(
                    message: banner.text,
                    style: banner.isError ? .error : .success,
                    onDismiss: { self.viewModel.dismissBanner() }
                )
            )
        }
        return nil
    }

    // MARK: - 1. Display & Language

    private var displayAndLanguageCard: some View {
        SectionCard(title: self.l10n.displayAndLanguageTitle) {
            VStack(spacing: 7) {
                HStack {
                    Text(self.l10n.languageLabel)
                        .font(.system(size: 11.5))
                    Spacer()
                    Picker("", selection: self.$viewModel.language) {
                        ForEach(AppLanguage.allCases, id: \.self) { lang in
                            Text(lang.displayName(in: self.l10n)).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(width: 124, alignment: .trailing)
                }

                Divider().opacity(0.45)

                self.switchRow(self.l10n.menuBarCPULabel, isOn: self.$viewModel.showCPUInMenuBar)
                self.switchRow(self.l10n.menuBarMemoryLabel, isOn: self.$viewModel.showMemoryInMenuBar)
                self.switchRow(self.l10n.menuBarNetworkLabel, isOn: self.$viewModel.showNetworkInMenuBar)
            }
        }
    }

    // MARK: - 2. Keep Awake & 24/7 Host Power

    private var keepAwakeAndHostCard: some View {
        let autoRestart = self.viewModel.guardStatus.hostPower.autoRestartOnPowerLoss
        let autoRestartColor: Color = (autoRestart == true) ? .macGuardEmerald : .secondary

        return SectionCard(title: self.l10n.keepAwakeAndHostTitle) {
            VStack(spacing: 7) {
                HStack {
                    Text(self.l10n.keepAwakeModeLabel)
                        .font(.system(size: 11.5))
                    Spacer()
                    Picker("", selection: self.$viewModel.keepAwakeMode) {
                        ForEach(KeepAwakeMode.allCases, id: \.self) { mode in
                            Text(self.l10n.keepAwakePickerLabel(mode)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(width: 132, alignment: .trailing)
                }

                self.switchRow(self.l10n.allowDisplaySleepLabel, isOn: self.$viewModel.allowDisplaySleep)

                if self.viewModel.metrics.battery.hasBattery {
                    self.percentPickerRow(
                        title: self.l10n.stopBelowBatteryLabel,
                        selection: self.$viewModel.stopAwakeBelowBattery,
                        presets: Self.batteryFloorOptionsPct
                    )

                    Divider().opacity(0.45)

                    let closedOn = self.viewModel.guardStatus.hostPower.closedDisplaySleepDisabled
                    let guarded = self.viewModel.guardStatus.hostPower.closedDisplayGuardLoaded
                    let pluggedIn = self.viewModel.metrics.battery.isPluggedIn
                    let closedBadgeColor: Color = closedOn ? (guarded ? .macGuardEmerald : .orange) : .secondary

                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(self.l10n.closedDisplayTitle)
                                    .font(.system(size: 11.5))
                                    .lineLimit(1)
                                if closedOn {
                                    Text(guarded ? self.l10n.closedDisplayActiveTag : self.l10n.closedDisplayUnguardedTag)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(closedBadgeColor)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(closedBadgeColor.opacity(0.13), in: Capsule())
                                }
                            }
                            Text(self.l10n.closedDisplaySettingsHint)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 4)

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { closedOn },
                                set: { newValue in
                                    guard newValue != closedOn else { return }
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
                                || (!closedOn && !pluggedIn)
                        )
                    }
                }

                Divider().opacity(0.45)

                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(self.l10n.autoRestartPowerLossLabel)
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                            Text(self.l10n.hostAutoRestartStatus(autoRestart))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(autoRestartColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(autoRestartColor.opacity(0.13), in: Capsule())
                        }
                        Text(autoRestart == nil ? self.l10n.autoRestartDesktopOnlyHint : self.l10n.autoRestartPowerLossHint)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    Toggle(
                        "",
                        isOn: Binding(
                            get: { autoRestart == true },
                            set: { newValue in
                                guard newValue != (autoRestart == true) else { return }
                                Task {
                                    await self.viewModel.toggleAutoRestartOnPowerLoss(newValue)
                                }
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.macGuardEmerald)
                    .controlSize(.mini)
                    .disabled(self.viewModel.isBusy || !self.viewModel.hasLoadedGuardStatus || autoRestart == nil)
                }
            }
        }
    }

    // MARK: - 3. Watchdog Auto-Cleanup Policy

    private var policyCard: some View {
        SectionCard(title: self.l10n.policySectionTitle) {
            VStack(spacing: 7) {
                self.mbPickerRow(
                    title: self.l10n.fseventsdThresholdLabel,
                    selection: self.$viewModel.editingConfig.fseventsdMaxMB,
                    presets: Self.fseventsdOptionsMB
                )
                self.mbPickerRow(
                    title: self.l10n.mdsThresholdLabel,
                    selection: self.$viewModel.editingConfig.mdsMaxMB,
                    presets: Self.mdsOptionsMB
                )
                self.mbPickerRow(
                    title: self.l10n.mdsStoresThresholdLabel,
                    selection: self.$viewModel.editingConfig.mdsStoresMaxMB,
                    presets: Self.mdsStoresOptionsMB
                )
                self.mbPickerRow(
                    title: self.l10n.swapWarnLabel,
                    selection: self.$viewModel.editingConfig.swapWarnMB,
                    presets: Self.swapWarnOptionsMB
                )
                self.gbPickerRow(
                    title: self.l10n.diskWarnLabel,
                    selection: self.$viewModel.editingConfig.diskWarnFreeGB,
                    presets: Self.diskWarnOptionsGB
                )
                self.cooldownPickerRow(
                    title: self.l10n.cooldownLabel,
                    selection: self.$viewModel.editingConfig.cooldownSeconds,
                    presets: Self.cooldownOptionsSec
                )

                Divider().opacity(0.45)

                self.switchRow(
                    self.l10n.enableNotificationLabel,
                    isOn: self.$viewModel.editingConfig.enableNotification
                )
                self.switchRow(
                    self.l10n.notifyOnBootLabel,
                    isOn: self.$viewModel.editingConfig.notifyOnBoot
                )

                if self.viewModel.hasLoadedGuardStatus && !self.viewModel.guardStatus.daemonInstalled {
                    Text(self.l10n.daemonNotInstalledPolicyHint)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 6) {
                    if self.viewModel.hasUnsavedConfigChanges {
                        Button(self.l10n.resetChangesButton) {
                            self.viewModel.resetEditingConfig()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(self.viewModel.isBusy)
                    }

                    Button {
                        Task { await self.viewModel.saveConfig() }
                    } label: {
                        Text(self.l10n.saveAndApplyButton)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.macGuardEmerald)
                    .controlSize(.small)
                    .disabled(self.viewModel.isBusy || !self.viewModel.hasUnsavedConfigChanges)
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - 4. Webhook Remote Alerts

    private var webhookCard: some View {
        let configured = self.viewModel.guardStatus.webhookConfiguredOnHost
        let hasURLInput = !self.viewModel.webhookURLInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty

        return SectionCard(
            title: self.l10n.webhookSectionTitle,
            trailingBadge: configured
                ? (text: self.l10n.webhookConfiguredBadge, color: .macGuardEmerald)
                : (text: self.l10n.webhookNotConfiguredBadge, color: .secondary)
        ) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(self.l10n.webhookProviderLabel)
                        .font(.system(size: 11.5))
                    Spacer()
                    Picker("", selection: self.$viewModel.webhookProvider) {
                        ForEach(WebhookProvider.allCases, id: \.self) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(width: 132, alignment: .trailing)
                }

                HStack(spacing: 5) {
                    SecureField(self.l10n.webhookURLPlaceholder, text: self.$viewModel.webhookURLInput)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.system(size: 11))

                    Button {
                        self.viewModel.pasteWebhookURLFromClipboard()
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(self.viewModel.isBusy)
                    .help(self.l10n.pasteWebhookHelp)
                }

                Text(self.l10n.webhookSecurityHint)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Button {
                        Task { await self.viewModel.saveWebhook() }
                    } label: {
                        Text(self.l10n.saveWebhookButton)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.macGuardEmerald)
                    .controlSize(.small)
                    .disabled(self.viewModel.isBusy || !hasURLInput)

                    Button {
                        Task { await self.viewModel.sendTestWebhook() }
                    } label: {
                        Text(self.l10n.testWebhookButton)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(self.viewModel.isBusy || (!hasURLInput && !configured))
                    .help(!hasURLInput && configured ? self.l10n.testSavedWebhookHelp : "")

                    Button(role: .destructive) {
                        Task { await self.viewModel.clearWebhook() }
                    } label: {
                        Text(self.l10n.clearWebhookButton)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(self.viewModel.isBusy || (!configured && !hasURLInput))
                }

                Divider().opacity(0.45)
                    .padding(.vertical, 2)

                self.heartbeatSubsection
            }
        }
    }

    private var heartbeatSubsection: some View {
        let configured = self.viewModel.guardStatus.heartbeatConfiguredOnHost
        let hasURLInput = !self.viewModel.heartbeatURLInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        let badgeColor: Color = configured ? .macGuardEmerald : .secondary

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(self.l10n.heartbeatSubsectionTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(configured ? self.l10n.webhookConfiguredBadge : self.l10n.heartbeatOptionalBadge)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(badgeColor.opacity(0.13), in: Capsule())
            }

            HStack {
                Text(self.l10n.heartbeatProviderLabel)
                    .font(.system(size: 11.5))
                Spacer()
                Picker("", selection: self.$viewModel.heartbeatProvider) {
                    ForEach(HeartbeatProvider.allCases, id: \.self) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 132, alignment: .trailing)
            }

            HStack(spacing: 5) {
                SecureField(
                    self.viewModel.heartbeatProvider.placeholderURL,
                    text: self.$viewModel.heartbeatURLInput
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.system(size: 11))

                Button {
                    self.viewModel.pasteHeartbeatURLFromClipboard()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(self.viewModel.isBusy)
                .help(self.l10n.pasteHeartbeatHelp)
            }

            Text(self.l10n.heartbeatSecurityHint)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Button {
                    Task { await self.viewModel.saveHeartbeat() }
                } label: {
                    Text(self.l10n.saveHeartbeatButton)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.macGuardEmerald)
                .controlSize(.small)
                .disabled(self.viewModel.isBusy || !hasURLInput)

                Button {
                    Task { await self.viewModel.sendTestHeartbeat() }
                } label: {
                    Text(self.l10n.testHeartbeatButton)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(self.viewModel.isBusy || (!hasURLInput && !configured))
                .help(!hasURLInput && configured ? self.l10n.testSavedHeartbeatHelp : "")

                Button(role: .destructive) {
                    Task { await self.viewModel.clearHeartbeat() }
                } label: {
                    Text(self.l10n.clearHeartbeatButton)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(self.viewModel.isBusy || (!configured && !hasURLInput))
            }
        }
    }

    // MARK: - 5. Daemon Service Management

    private var daemonServiceCard: some View {
        let snapshot = self.viewModel.guardStatus
        let isInstalled = snapshot.daemonInstalled
        let isLoaded = snapshot.daemonLoaded
        let needsUpdate = snapshot.daemonNeedsUpdate || snapshot.legacyDaemonDetected
        let statusHint = isInstalled
            ? (isLoaded ? self.l10n.daemonInstalledLoaded : self.l10n.daemonInstalledNotLoaded)
            : self.l10n.daemonNotInstalled

        return SectionCard(
            title: self.l10n.daemonServiceTitle,
            trailingText: statusHint,
            trailingBadge: needsUpdate
                ? (text: self.l10n.daemonUpdateAvailableBadge, color: .orange)
                : nil
        ) {
            VStack(alignment: .leading, spacing: 7) {
                if snapshot.legacyDaemonDetected {
                    Text(self.l10n.legacyDaemonMigrationHint)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if snapshot.daemonNeedsUpdate {
                    Text(self.l10n.daemonNeedsUpdateHint)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 7) {
                    if !isInstalled || !isLoaded || needsUpdate {
                        Button {
                            Task { await self.viewModel.installDaemon() }
                        } label: {
                            Text(self.l10n.installOrUpdateDaemonButton)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.macGuardEmerald)
                        .controlSize(.small)
                        .disabled(self.viewModel.isBusy || !self.viewModel.hasLoadedGuardStatus)
                    } else {
                        Button {
                            Task { await self.viewModel.installDaemon() }
                        } label: {
                            Text(self.l10n.installOrUpdateDaemonButton)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(self.viewModel.isBusy || !self.viewModel.hasLoadedGuardStatus)
                    }

                    Button(role: .destructive) {
                        Task { await self.viewModel.uninstallDaemon() }
                    } label: {
                        Text(self.l10n.uninstallDaemonButton)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(self.viewModel.isBusy || (!isInstalled && !snapshot.legacyDaemonDetected))
                }

                HStack(spacing: 7) {
                    Button {
                        Task { await self.viewModel.sendTestNotification() }
                    } label: {
                        Text(self.l10n.testNotificationButton)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(self.viewModel.isBusy)

                    Button {
                        self.viewModel.openLogFile()
                    } label: {
                        Text(self.l10n.openFullLogButton)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - 6. Spotlight Indexing & Cache Management

    private var spotlightManagementCard: some View {
        let volumes = self.viewModel.guardStatus.spotlightVolumes

        return SectionCard(title: self.l10n.spotlightSettingsTitle) {
            VStack(alignment: .leading, spacing: 8) {
                Text(self.l10n.spotlightSettingsHint)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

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
                    VStack(spacing: 8) {
                        ForEach(volumes) { volume in
                            VStack(spacing: 6) {
                                self.spotlightVolumeConfigRow(volume)

                                if self.viewModel.pendingDisableSystemVolume?.path == volume.path {
                                    self.inlineConfirmBox(
                                        title: self.l10n.confirmDisableSystemSpotlightTitle,
                                        body: self.l10n.confirmDisableSystemSpotlightBody(volume: volume),
                                        confirmTitle: self.l10n.disableAnywayButton,
                                        onCancel: { self.viewModel.cancelDisableSystemSpotlight() },
                                        onConfirm: {
                                            Task { await self.viewModel.confirmDisableSystemSpotlight() }
                                        }
                                    )
                                } else if self.viewModel.pendingEraseSystemVolume?.path == volume.path {
                                    self.inlineConfirmBox(
                                        title: self.l10n.confirmEraseSystemSpotlightTitle,
                                        body: self.l10n.confirmEraseSystemSpotlightBody(volume: volume),
                                        confirmTitle: self.l10n.rebuildAnywayButton,
                                        onCancel: { self.viewModel.cancelEraseSystemSpotlight() },
                                        onConfirm: {
                                            Task { await self.viewModel.confirmEraseSystemSpotlight() }
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func spotlightVolumeConfigRow(_ volume: SpotlightVolume) -> some View {
        let stateColor: Color = {
            switch volume.state {
            case .enabled: return .macGuardEmerald
            case .disabled: return .secondary
            case .transitioning: return .orange
            case .unknown: return .secondary
            }
        }()
        let toggleDisabled = self.viewModel.isBusy
            || volume.state == .transitioning
            || volume.state == .unknown
        let isEnabled = (volume.state == .enabled)

        return HStack(spacing: 7) {
            Image(systemName: volume.isSystemVolume ? "internaldrive" : "externaldrive")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 15)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    Text(volume.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(volume.isSystemVolume ? self.l10n.systemVolumeTag : self.l10n.externalVolumeTag)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                HStack(spacing: 4) {
                    Text(volume.path)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text("·")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)

                    Text(self.l10n.spotlightStateTitle(volume.state))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(stateColor)
                }
            }

            Spacer(minLength: 4)

            Button(isEnabled ? self.l10n.rebuildIndexButton : self.l10n.eraseCacheButton) {
                Task {
                    await self.viewModel.eraseSpotlight(volume: volume)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(self.viewModel.isBusy)
            .help(self.l10n.eraseCacheHelp(path: volume.path, enabled: isEnabled))

            Toggle(
                "",
                isOn: Binding(
                    get: { isEnabled },
                    set: { newValue in
                        guard newValue != isEnabled else { return }
                        Task {
                            await self.viewModel.toggleSpotlight(volume: volume, enabled: newValue)
                        }
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(.macGuardEmerald)
            .controlSize(.mini)
            .disabled(toggleDisabled)
        }
    }

    private func inlineConfirmBox(
        title: String,
        body: String,
        confirmTitle: String,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }

            Text(body)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button(self.l10n.cancelButton, action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                Spacer()

                Button(confirmTitle, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.mini)
                    .disabled(self.viewModel.isBusy)
            }
        }
        .padding(8)
        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.75)
        )
    }

    // MARK: - 7. General

    private var generalCard: some View {
        SectionCard(title: self.l10n.generalSectionTitle) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(self.l10n.launchAtLoginLabel)
                        .font(.system(size: 11.5))
                    Spacer()
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { self.viewModel.launchAtLogin },
                            set: { newValue in
                                self.viewModel.toggleLaunchAtLogin(newValue)
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.macGuardEmerald)
                    .controlSize(.mini)
                }

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(self.l10n.configFilePrefix)\(GuardService.installedConfigPath)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(self.l10n.logFilePrefix)\(GuardService.defaultLogPath)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Webhook: \(GuardService.installedWebhookPath)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Heartbeat: \(GuardService.installedHeartbeatPath)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    // MARK: - Row Helpers

    private func switchRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11.5))
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.macGuardEmerald)
                .controlSize(.mini)
        }
    }

    private func mbPickerRow(title: String, selection: Binding<Int>, presets: [Int]) -> some View {
        let options = Self.mergedOptions(presets: presets, current: selection.wrappedValue)
        return HStack {
            Text(title)
                .font(.system(size: 11.5))
            Spacer()
            Picker("", selection: selection) {
                ForEach(options, id: \.self) { mb in
                    Text(Self.formatThresholdMB(mb)).tag(mb)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 96, alignment: .trailing)
        }
    }

    private func gbPickerRow(title: String, selection: Binding<Int>, presets: [Int]) -> some View {
        let options = Self.mergedOptions(presets: presets, current: selection.wrappedValue)
        return HStack {
            Text(title)
                .font(.system(size: 11.5))
            Spacer()
            Picker("", selection: selection) {
                ForEach(options, id: \.self) { gb in
                    Text("\(gb) GB").tag(gb)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 96, alignment: .trailing)
        }
    }

    private func percentPickerRow(title: String, selection: Binding<Int>, presets: [Int]) -> some View {
        let options = Self.mergedOptions(presets: presets, current: selection.wrappedValue)
        return HStack {
            Text(title)
                .font(.system(size: 11.5))
            Spacer()
            Picker("", selection: selection) {
                ForEach(options, id: \.self) { pct in
                    Text("\(pct)%").tag(pct)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 96, alignment: .trailing)
        }
    }

    private func cooldownPickerRow(title: String, selection: Binding<Int>, presets: [Int]) -> some View {
        let options = Self.mergedOptions(presets: presets, current: selection.wrappedValue)
        return HStack {
            Text(title)
                .font(.system(size: 11.5))
            Spacer()
            Picker("", selection: selection) {
                ForEach(options, id: \.self) { seconds in
                    Text(self.l10n.formatCooldown(seconds)).tag(seconds)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 96, alignment: .trailing)
        }
    }

    private static func mergedOptions(presets: [Int], current: Int) -> [Int] {
        if presets.contains(current) {
            return presets
        }
        return (presets + [current]).sorted()
    }

    private static func formatThresholdMB(_ mb: Int) -> String {
        if mb % 1024 == 0 {
            return "\(mb / 1024) GB"
        }
        return ByteFormatting.formatMB(mb)
    }
}
