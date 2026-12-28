import AppKit
import Combine
import MacGuardCore
import SwiftUI

/// Pure AppKit `NSStatusItem` + truly lazy `NSPopover` controller.
///
/// Replaces SwiftUI `MenuBarExtra` to eliminate idle SwiftUI hosting/layout overhead:
/// - Status bar badge uses cached `@2x` bitmaps from `MenuBarBadgeRenderer` (zero per-tick CoreText redraws).
/// - Button title writes are strictly deduplicated against `lastRenderedTitle`.
/// - When the popover is closed, `popover.contentViewController` is `nil` (zero SwiftUI view tree in RAM).
@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private static let popoverSize = NSSize(width: 340, height: 540)
    private static let titleFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private static let titleAttributes: [NSAttributedString.Key: Any] = [
        .font: titleFont
    ]

    private let viewModel: GuardViewModel
    private let statusItem: NSStatusItem
    private let popover: NSPopover

    private var cancellables: Set<AnyCancellable> = []
    private var appearanceObservation: NSKeyValueObservation?
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?

    private var lastRenderedHealth: GuardHealth?
    private var lastRenderedIsDark: Bool?
    private var lastRenderedTitle: String?
    private var lastClosedUptime: TimeInterval = 0

    init(viewModel: GuardViewModel) {
        self.viewModel = viewModel
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        self.configurePopover()
        self.configureStatusItemButton()
        self.bindDisplayState()
    }

    /// Releases event monitors, KVO observations, Combine subscriptions, popover hosting controller,
    /// and removes the status item cleanly on app termination.
    func teardown() {
        self.removeEventMonitors()
        self.appearanceObservation?.invalidate()
        self.appearanceObservation = nil
        self.cancellables.removeAll()

        if self.popover.isShown {
            self.popover.close()
        }
        self.popover.contentViewController = nil
        NSStatusBar.system.removeStatusItem(self.statusItem)
    }

    // MARK: - Setup

    private func configurePopover() {
        self.popover.behavior = .transient
        self.popover.animates = true
        self.popover.contentSize = Self.popoverSize
        self.popover.delegate = self
        // Strictly lazy: zero SwiftUI view tree allocated while closed.
        self.popover.contentViewController = nil
    }

    private func configureStatusItemButton() {
        guard let button = self.statusItem.button else { return }
        button.target = self
        button.action = #selector(self.togglePopover(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseUp])
        button.font = Self.titleFont
        button.imagePosition = .imageLeading
        button.toolTip = "MacGuard 24/7"

        self.appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.handleAppearanceChange()
            }
        }
    }

    private func bindDisplayState() {
        // Apply initial state immediately so the status bar renders cleanly at launch.
        self.applyDisplayState(self.viewModel.menuBarDisplayState)

        self.viewModel.menuBarDisplayStatePublisher
            .removeDuplicates()
            .sink { [weak self] state in
                self?.applyDisplayState(state)
            }
            .store(in: &self.cancellables)
    }

    // MARK: - Deduplicated Rendering

    private func applyDisplayState(_ state: MenuBarDisplayState) {
        guard let button = self.statusItem.button else { return }
        let isDark = Self.isDarkAppearance(button.effectiveAppearance)

        if state.health != self.lastRenderedHealth || isDark != self.lastRenderedIsDark {
            button.image = MenuBarBadgeRenderer.image(for: state.health, isDark: isDark)
            self.lastRenderedHealth = state.health
            self.lastRenderedIsDark = isDark
        }

        if state.summaryText != self.lastRenderedTitle {
            if state.summaryText.isEmpty {
                button.attributedTitle = NSAttributedString(string: "")
                button.imagePosition = .imageOnly
            } else {
                button.imagePosition = .imageLeading
                button.attributedTitle = NSAttributedString(
                    string: " " + state.summaryText,
                    attributes: Self.titleAttributes
                )
            }
            self.lastRenderedTitle = state.summaryText
        }
    }

    private func handleAppearanceChange() {
        guard let button = self.statusItem.button else { return }
        let isDark = Self.isDarkAppearance(button.effectiveAppearance)
        guard isDark != self.lastRenderedIsDark else { return }

        let health = self.lastRenderedHealth ?? self.viewModel.menuBarDisplayState.health
        button.image = MenuBarBadgeRenderer.image(for: health, isDark: isDark)
        self.lastRenderedHealth = health
        self.lastRenderedIsDark = isDark
    }

    private static func isDarkAppearance(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    // MARK: - Lazy Popover Lifecycle

    @objc
    private func togglePopover(_ sender: Any?) {
        if self.popover.isShown {
            self.closePopover(sender)
            return
        }
        // Guard against NSPopover.Behavior.transient dismissing on mouseDown right before our action fires.
        if ProcessInfo.processInfo.systemUptime - self.lastClosedUptime < 0.15 {
            return
        }
        self.openPopover()
    }

    func showPopover() {
        if !self.popover.isShown {
            self.openPopover()
        }
    }

    private func openPopover() {
        guard let button = self.statusItem.button else { return }

        let hostingController = NSHostingController(
            rootView: PopoverContentView(viewModel: self.viewModel)
        )
        hostingController.preferredContentSize = Self.popoverSize
        hostingController.view.frame = NSRect(origin: .zero, size: Self.popoverSize)

        self.popover.contentSize = Self.popoverSize
        self.popover.contentViewController = hostingController
        self.viewModel.setPopoverOpen(true)

        self.popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Activate accessory app + make popover window key so Edit menu shortcuts
        // (⌘V / ⌘C / ⌘X / ⌘A) work reliably in Settings SecureField inputs.
        NSApp.activate(ignoringOtherApps: true)
        self.popover.contentViewController?.view.window?.makeKey()

        self.installEventMonitors()
    }

    private func closePopover(_ sender: Any? = nil) {
        self.removeEventMonitors()
        if self.popover.isShown {
            self.popover.performClose(sender)
        }
    }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        self.lastClosedUptime = ProcessInfo.processInfo.systemUptime
        self.removeEventMonitors()
        self.viewModel.setPopoverOpen(false)
        // Immediately release SwiftUI view hierarchy so idle memory drops when closed.
        self.popover.contentViewController = nil
    }

    // MARK: - Click-Outside & Escape Monitors (Active ONLY While Popover Is Open)

    private func installEventMonitors() {
        self.removeEventMonitors()

        self.globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover()
            }
        }

        self.localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor [weak self] in
                    self?.closePopover()
                }
                return nil
            }
            return event
        }
    }

    private func removeEventMonitors() {
        if let monitor = self.globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            self.globalMouseMonitor = nil
        }
        if let monitor = self.localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            self.localKeyMonitor = nil
        }
    }
}
