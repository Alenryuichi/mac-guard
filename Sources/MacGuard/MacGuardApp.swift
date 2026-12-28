import AppKit

@MainActor
final class MacGuardAppDelegate: NSObject, NSApplicationDelegate {
    private var viewModel: GuardViewModel?
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Self.installEditMenuForAccessoryApp()

        let vm = GuardViewModel()
        self.viewModel = vm
        self.statusBarController = StatusBarController(viewModel: vm)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        self.statusBarController?.showPopover()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        self.statusBarController?.teardown()
        self.statusBarController = nil
        self.viewModel?.stopMonitoring()
        self.viewModel = nil
    }

    /// Accessory apps with only an `NSStatusItem` + `NSPopover` lack a default Edit menu in
    /// `NSApp.mainMenu`, which prevents standard ⌘V / ⌘C / ⌘X / ⌘A shortcuts inside SwiftUI
    /// `SecureField` / `TextField` controls.
    private static func installEditMenuForAccessoryApp() {
        let mainMenu = NSMenu()

        // First item is the application menu; second item is Edit so shortcuts resolve cleanly.
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit MacGuard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }
}

/// Pure AppKit entry point — avoids SwiftUI `Settings { EmptyView() }` scene which causes
/// macOS to open a blank "MacGuard Settings" window on launch/reopen or ⌘,.
@main
enum MacGuardAppEntry {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = MacGuardAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
