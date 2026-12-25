import AppKit
import SwiftUI

final class MacGuardAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Self.installEditMenuForAccessoryApp()
    }

    /// Accessory apps with only a MenuBarExtra lack a default Edit menu in `NSApp.mainMenu`,
    /// which prevents standard ⌘V / ⌘C / ⌘X / ⌘A shortcuts inside SwiftUI SecureField/TextField.
    private static func installEditMenuForAccessoryApp() {
        let mainMenu = NSApp.mainMenu ?? NSMenu()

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

@main
struct MacGuardApp: App {
    @NSApplicationDelegateAdaptor(MacGuardAppDelegate.self) private var appDelegate
    @StateObject private var viewModel = GuardViewModel()

    var body: some Scene {
        MenuBarExtra {
            PopoverContentView(viewModel: self.viewModel)
        } label: {
            MenuBarLabelView(viewModel: self.viewModel)
        }
        .menuBarExtraStyle(.window)
    }
}
