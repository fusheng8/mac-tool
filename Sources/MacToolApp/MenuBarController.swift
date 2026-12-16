import AppKit
import Foundation

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private var finderEnabled: Bool?
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let store: ProfileStore
    private let detector: DisplayDetector
    private let automation: AutomationController
    private let disconnect: SoftDisconnectController
    private let recovery: RecoveryManager
    private let statuses: RuntimeStatusStore
    private let clipboard: ClipboardHistoryController
    private let openArchive: (URL) -> Void
    private let compress: ([URL]) -> Void
    private let onOpenPortManagement: () -> Void
    private let onCheckForUpdates: () -> Void
    private let onConfigurationChanged: () -> Void
    private let loginItems = LoginItemController()
    private var settingsWindowController: SettingsWindowController?

    init(
        store: ProfileStore,
        detector: DisplayDetector,
        automation: AutomationController,
        disconnect: SoftDisconnectController,
        recovery: RecoveryManager,
        statuses: RuntimeStatusStore,
        clipboard: ClipboardHistoryController,
        openArchive: @escaping (URL) -> Void,
        compress: @escaping ([URL]) -> Void,
        onOpenPortManagement: @escaping () -> Void = {},
        onCheckForUpdates: @escaping () -> Void = {},
        onConfigurationChanged: @escaping () -> Void = {}
    ) {
        self.store = store
        self.detector = detector
        self.automation = automation
        self.disconnect = disconnect
        self.recovery = recovery
        self.statuses = statuses
        self.clipboard = clipboard
        self.openArchive = openArchive
        self.compress = compress
        self.onOpenPortManagement = onOpenPortManagement
        self.onCheckForUpdates = onCheckForUpdates
        self.onConfigurationChanged = onConfigurationChanged
        super.init()
        clipboard.onResume = { [weak self] in self?.settingsWindowController?.recordingDidChange(); self?.rebuildMenu() }
        NotificationCenter.default.addObserver(self, selector: #selector(updateSummary),
            name: .clipboardHistoryDidChange, object: nil)
        configureStatusButton()
        rebuildMenu()
    }

    @objc private func updateSummary() {
        statusItem.menu?.items.first?.title = statusSummary()
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateSummary()
        SystemCapabilities.finderExtensionStatus { [weak self] enabled in
            self?.finderEnabled = enabled
            self?.updateSummary()
        }
    }

    func rebuildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        let summary = actionItem(statusSummary(), #selector(openStatus), nil)
        summary.toolTip = "查看需要处理的项目"
        menu.addItem(summary)
        menu.addItem(.separator())

        let history = actionItem("打开剪贴板历史", #selector(openClipboardHistory), nil)
        history.image = MacAssistantUI.symbol("clock.arrow.circlepath")
        menu.addItem(history)
        menu.addAction("压缩与解压任务") { ArchiveTaskCenter.shared.show() }
        if store.clipboard.enabled && store.backgroundTasksAllowed {
            let paused = store.clipboard.recordingPaused
            let pause = actionItem(paused ? "恢复剪贴板记录" : "暂停剪贴板记录", #selector(toggleRecording), nil)
            pause.image = MacAssistantUI.symbol(paused ? "play.circle" : "pause.circle")
            menu.addItem(pause)
            if !paused {
                let timed = NSMenu()
                for minutes in [5, 30, 60] {
                    timed.addAction("\(minutes) 分钟") { [weak self] in
                        guard let self else { return }
                        do {
                            try self.store.updateConfig {
                                $0.clipboard.recordingPaused = true
                                $0.clipboard.pauseUntil = Date().addingTimeInterval(Double(minutes * 60))
                            }
                            self.clipboard.updateConfiguration()
                            self.settingsWindowController?.recordingDidChange()
                            self.rebuildMenu()
                        } catch { MacDialog.message("无法暂停记录", error.localizedDescription) }
                    }
                }
                menu.addItem(withTitle: "临时暂停", action: nil, keyEquivalent: "").submenu = timed
            }
        }
        menu.addItem(.separator())
        for route in ControlCenterRoute.allCases {
            if route == .preferences { menu.addItem(.separator()) }
            let item = actionItem(route == .overview ? "打开 Mac助手" : route.title, #selector(openSettingsPage(_:)), route)
            item.image = MacAssistantUI.symbol(route.symbolName)
            menu.addItem(item)
        }
        let loginItem = actionItem("开机自启", #selector(toggleLoginItem), nil)
        loginItem.state = loginItems.isEnabled ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(actionItem("检查更新", #selector(checkForUpdates), nil))
        menu.addItem(.separator())
        menu.addItem(quitItem())
        statusItem.menu = menu
    }

    func refreshAfterDisplayChange() {
        rebuildMenu()
        if settingsWindowController?.window?.isVisible == true {
            settingsWindowController?.refreshAfterDisplayChange()
        }
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        statusItem.length = NSStatusItem.squareLength
        button.title = ""
        button.image = statusIcon()
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel("Mac助手")
    }

    private func statusIcon() -> NSImage? {
        MacAssistantUI.monogram(width: 21, template: true)
    }

    private func statusSummary() -> String {
        let clipboardText = "剪贴板 " + (clipboard.recordingStatus == "正在记录" ? "\(clipboard.history.count) 条" : clipboard.recordingStatus)
        let finderText = !store.contextMenu.enabled ? "右键菜单关闭" : store.lastFinderSyncError != nil ? "Finder 配置同步失败" : finderEnabled == true ? "右键菜单已启用" : finderEnabled == false ? "Finder 扩展未启用" : "Finder 待确认"
        let pendingText = store.pendingReconnects.isEmpty ? nil : "\(store.pendingReconnects.count) 个显示器等待恢复"
        return ([clipboardText, finderText] + [pendingText].compactMap { $0 }).joined(separator: " · ")
    }

    private func actionItem(_ title: String, _ selector: Selector, _ representedObject: Any?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.representedObject = representedObject
        return item
    }

    @objc private func openStatus() {
        if !store.pendingReconnects.isEmpty { openSettings(page: .displays) }
        else if store.lastFinderSyncError != nil || (store.contextMenu.enabled && finderEnabled == false) { openSettings(page: .finder) }
        else if !store.backgroundTasksAllowed { openSettings(page: .preferences) }
        else if clipboard.recordingStatus != "正在记录" { openSettings(page: .clipboard) }
        else { openSettings(page: .overview) }
    }

    @objc private func toggleRecording() {
        do {
            try store.updateConfig {
                $0.clipboard.pauseUntil = nil
                $0.clipboard.recordingPaused.toggle()
            }
            clipboard.updateConfiguration()
            settingsWindowController?.recordingDidChange()
            rebuildMenu()
            if let button = statusItem.button { MacMotion.pulse(button, scale: 0.88) }
        } catch {
            showAlert(title: "无法更新剪贴板记录", message: error.localizedDescription)
        }
    }

    private func quitItem() -> NSMenuItem {
        let item = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.target = NSApp
        return item
    }

    @objc private func openSettingsPage(_ sender: NSMenuItem) {
        let page = sender.representedObject as? ControlCenterRoute ?? .displays
        openSettings(page: page)
    }

    func openSettingsWindow() {
        openSystemOverview()
    }

    func openSystemOverview() {
        openSettings(page: .overview)
    }

    func openDisplaySettings() {
        openSettings(page: .displays)
    }

    func openPortManagement() {
        openSettings(page: .ports)
    }

    func openApplicationUninstaller() {
        openSettings(page: .uninstall)
    }

    func openArchiveSettings() {
        openSettings(page: .archive)
    }

    @objc private func openClipboardHistory() {
        clipboard.showHistoryPanel()
    }

    func openSettings(page: ControlCenterRoute, port: Int? = nil, tool: DeveloperTool? = nil) {
        if page == .ports {
            onOpenPortManagement()
        }
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(
                store: store,
                detector: detector,
                disconnect: disconnect,
                recovery: recovery,
                statuses: statuses,
                clipboardController: clipboard,
                openArchive: openArchive,
                compress: compress
            ) { [weak self] in
                self?.onCheckForUpdates()
            } onSave: { [weak self] in
                self?.store.reload()
                self?.clipboard.updateConfiguration()
                self?.onConfigurationChanged()
                self?.rebuildMenu()
            } onClose: {}
        }
        settingsWindowController?.selectPage(page)
        if let port { settingsWindowController?.findPort(port) }
        if let tool { settingsWindowController?.openDeveloperTool(tool) }
        if settingsWindowController?.window?.isVisible != true && settingsWindowController?.window?.isMiniaturized != true {
            settingsWindowController?.window?.center()
        }
        settingsWindowController?.showWindow(nil)
        settingsWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func toggleLoginItem() {
        do {
            try loginItems.setEnabled(!loginItems.isEnabled)
        } catch {
            showAlert(title: "登录启动设置失败", message: error.localizedDescription)
        }
        rebuildMenu()
    }

    @objc private func checkForUpdates() {
        onCheckForUpdates()
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
