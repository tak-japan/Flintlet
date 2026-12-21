import SwiftUI
import AppKit
import Combine

@main
struct FlintletApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine = LauncherEngine()
    private lazy var hotKeyManager: HotKeyManager = HotKeyManager { [weak self] in
        Task { @MainActor [weak self] in
            self?.panelController.toggle()
        }
    }
    private lazy var panelController: LauncherPanelController = LauncherPanelController(
        engine: engine,
        hotKeyManager: hotKeyManager
    )

    private var statusItem: NSStatusItem?
    private var toggleMenuItem: NSMenuItem?
    private var conflictMenuItem: NSMenuItem?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Dock / Cmd+Tab に出さないアクセサリ常駐にする
        NSApp.setActivationPolicy(.accessory)

        setupEditMenu()
        hotKeyManager.start()
        setupStatusItem()

        // 初回起動時はすぐパネルを開く（Ollama 未導入ガイドの見逃し防止）
        panelController.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager.stop()
    }

    /// `.accessory` + `Settings { EmptyView() }` 環境でも NSTextView / TextField の
    /// ⌘Z / ⌘X / ⌘C / ⌘V / ⌘A が確実に機能するよう最小の Edit メニューを登録する。
    private func setupEditMenu() {
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")

        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "terminal",
                accessibilityDescription: "Flintlet"
            )
        }

        let menu = NSMenu()

        let toggleItem = NSMenuItem(
            title: "Toggle Flintlet",
            action: #selector(togglePanel),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)
        self.toggleMenuItem = toggleItem

        let warnItem = NSMenuItem(
            title: "",
            action: nil,
            keyEquivalent: ""
        )
        warnItem.isEnabled = false
        warnItem.isHidden = true
        menu.addItem(warnItem)
        self.conflictMenuItem = warnItem

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        let resetPositionItem = NSMenuItem(
            title: "Reset Position",
            action: #selector(resetPanelPosition),
            keyEquivalent: ""
        )
        resetPositionItem.target = self
        menu.addItem(resetPositionItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Flintlet",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item

        Publishers.CombineLatest(hotKeyManager.$currentShortcut, hotKeyManager.$isRegistered)
            .sink { [weak self] shortcut, isRegistered in
                self?.updateStatusMenu(shortcut: shortcut, isRegistered: isRegistered)
            }
            .store(in: &cancellables)
    }

    private func updateStatusMenu(shortcut: HotKeyShortcut, isRegistered: Bool) {
        toggleMenuItem?.title = isRegistered
            ? "Toggle Flintlet (\(shortcut.displayString))"
            : "Toggle Flintlet"
        conflictMenuItem?.title = "\(shortcut.displayString) is already in use by another app"
        conflictMenuItem?.isHidden = isRegistered
    }

    @objc private func togglePanel() {
        panelController.toggle()
    }

    @objc private func openSettings() {
        engine.openSettings(tab: hotKeyManager.isRegistered ? .models : .hotkey)
        panelController.show()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
    @objc private func resetPanelPosition() {
        panelController.resetPosition()
    }
}
