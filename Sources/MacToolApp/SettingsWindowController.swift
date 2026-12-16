import AppKit
import ApplicationServices
import CoreGraphics
import CoreServices
import Foundation
import MacToolCore
import UniformTypeIdentifiers

final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private enum Layout {
        static let sidebarWidth: CGFloat = 410
        static let sidebarHorizontalInset: CGFloat = 14
    }

    enum GeneralSettingsAction: Int {
        case checkForUpdates
        case exportConfig
        case importConfig
        case restoreHistory
        case iCloudBackup
        case iCloudSync
        case retryClipboardKey
        case clearUndecryptableClipboard
    }

    enum PermissionAction: Int {
        case accessibility
        case automation
        case finderExtension
        case fullDiskAccess
        case refresh
        case copyDiagnostics
        case exportDiagnostics
        case displayRecovery
        case finderExtensionTest
    }

    enum DDCQuickSetting: Int, CaseIterable {
        case brightness
        case contrast
        case volume

        var title: String {
            switch self {
            case .brightness: return "亮度"
            case .contrast: return "对比度"
            case .volume: return "音量"
            }
        }

        var detail: String {
            switch self {
            case .brightness: return "VCP 0x10，常见外接显示器支持。"
            case .contrast: return "VCP 0x12，部分显示器会禁用该项。"
            case .volume: return "VCP 0x62，仅带音频输出的显示器可用。"
            }
        }

        var vcpCode: String {
            switch self {
            case .brightness: return "0x10"
            case .contrast: return "0x12"
            case .volume: return "0x62"
            }
        }

        var defaultValue: Int {
            switch self {
            case .brightness, .contrast: return 50
            case .volume: return 30
            }
        }
    }

    struct DisplayModeOption {
        let mode: CGDisplayMode
        let title: String
        let isCurrent: Bool
        let isHiDPI: Bool
    }

    struct PendingDisplayModeConfirmation {
        let displayID: CGDirectDisplayID
        let previousMode: CGDisplayMode
        let previousTitle: String
        let appliedTitle: String
    }

    let store: ProfileStore
    let detector: DisplayDetector
    let disconnect: SoftDisconnectController
    let recovery: RecoveryManager
    let statuses: RuntimeStatusStore
    let clipboardController: ClipboardHistoryController
    let ddc = DDCController()
    let ddcQueue = DispatchQueue(label: "app.mac-tool.ddc", qos: .userInitiated)
    let ddcWriteThrottleInterval: TimeInterval = 0.12
    let onSave: () -> Void
    private let onClose: () -> Void
    let onCheckForUpdates: () -> Void

    var profiles: [DisplayProfile]
    var scannedDisplays: [DisplaySnapshot] = []
    var selectedDisplayIndex = 0
    var selectedSettingsPage: ControlCenterRoute = .overview
    var isReloadingUI = false

    private let displayTabsStack = NSStackView()
    let contentStack = NSStackView()
    let pageTitleLabel = NSTextField(labelWithString: "")
    private let sidebarSearchField = MacSearchField()
    private let searchDismiss = MacClickableSurface()
    private let pageMark = NSImageView()
    private let pageSummary = NSStackView()
    private weak var sidebarSurface: NSView?
    let overview = MacOverviewView()
    private let navigation = MacPillSelector(["概览", "端口", "工具", "开发者工具", "活动"])
    private weak var pageArea: NSView?
    let provider = SystemInfoProvider()
    let processes = ActiveProcessSampler()
    var latestSnapshot: SystemInfoSnapshot?
    var sampleGeneration = 0
    private let sidebarNoResultsLabel = MacAssistantUI.caption("未找到相关功能", size: 12)
    let refreshDisplaysButton = MacIconButton(symbolName: "arrow.clockwise")
    private let sidebarItems = ControlCenterRoute.allCases.map { route in
        (route, SidebarNavItem(title: route.title, symbolName: route.symbolName))
    }
    private var highlightedRoute: ControlCenterRoute?
    private let headerActions = NSStackView()
    private let scrollView = NSScrollView()
    var forceFinderCheck = false
    private weak var permissionsBox: NSView?
    private weak var clipboardTile: MacActionTile?
    private var arrangement = ToolArrangement.load() { didSet { arrangement.save() } }
    private let openArchive: (URL) -> Void
    private let compress: ([URL]) -> Void
    let titleLabel = NSTextField(labelWithString: "")
    let closeDisplaySwitch = MacSwitchControl()
    var changingDisplay = false
    let clipboardEnabledSwitch = MacSwitchControl()
    let clipboardPausedSwitch = MacSwitchControl()
    let clipboardExcludePasswordManagersSwitch = MacSwitchControl()
    let clipboardRetentionDaysControl = MacNumberControl()
    let clipboardPollIntervalControl = MacNumberControl()
    let clipboardStructuredPreviewLimitControl = MacNumberControl()
    let clipboardExcludedAppsField = MacSearchField()
    let contextMenuEnabledSwitch = MacSwitchControl()
    let archiveStripMacMetadataSwitch = MacSwitchControl()
    let archiveDefaultOpenerSwitch = MacSwitchControl()
    let archiveAutoCloseExtractionProgressSwitch = MacSwitchControl()
    let archiveCompressionLevelControl = MacNumberControl()
    let displayAutoReconnectSwitch = MacSwitchControl()
    let displayReconnectDelayControl = MacNumberControl()
    let displayConfirmCloseSwitch = MacSwitchControl()
    let displayExternalOnlySwitch = MacSwitchControl()
    var archiveFormatSwitches: [ArchiveFormat: MacSwitchControl] = [:]
    let maxHistoryCountControl = MacNumberControl()
    func findPort(_ port: Int) { portManagementView.find(port: port) }
    private lazy var developerTools = DeveloperToolsView()
    func openDeveloperTool(_ tool: DeveloperTool) {
        selectPage(.developer)
        developerTools.open(tool)
    }
    private lazy var portManagementView = PortManagementView()
    private lazy var applicationUninstallerView = ApplicationUninstallerView()
    let resolutionPopup = MacSelectControl()
    var displayModeOptions: [DisplayModeOption] = []
    weak var resolutionStatusLabel: NSTextField?
    var pendingDisplayModeConfirmation: PendingDisplayModeConfirmation?
    var displayModeConfirmationTimer: Timer?
    var ddcSliders: [DDCQuickSetting: MacSliderControl] = [:]
    var ddcValueLabels: [DDCQuickSetting: NSTextField] = [:]
    var pendingDDCWriteWorkItems: [DDCQuickSetting: DispatchWorkItem] = [:]
    var ddcReadRequestIDs: [DDCQuickSetting: UUID] = [:]
    var ddcWriteRequestIDs: [DDCQuickSetting: UUID] = [:]
    var pendingDDCWriteValues: [DDCQuickSetting: Int] = [:]
    var ddcWriteInFlight: Set<DDCQuickSetting> = []
    var ddcLastWriteTimes: [DDCQuickSetting: Date] = [:]
    private var pendingDisplayStateRefreshWorkItem: DispatchWorkItem?
    weak var ddcStatusLabel: NSTextField?
    var systemOverviewTimer: Timer?
    var screensAsleep = false
    let systemOverviewQueue = DispatchQueue(label: "com.fusheng.mac-tool.system-overview", qos: .utility)
    var isSystemOverviewSampling = false
    var previousSystemProcessorTicks: SystemProcessorTicks?
    var systemBasicInfoValueLabels: [String: NSTextField] = [:]
    weak var systemCPUChartView: SystemMetricChartView?
    weak var systemLoadChartView: SystemMetricChartView?
    weak var systemMemoryChartView: SystemMetricChartView?
    weak var systemDiskChartView: SystemMetricChartView?
    var hotKeyRecorder: HotKeyRecorderView!
    let clipboardHotKeyEnabledSwitch = MacSwitchControl()
    var clipboardShortcutSwitches: [ClipboardShortcut: MacSwitchControl] = [:]
    var clipboardShortcutRecorders: [ClipboardShortcut: HotKeyRecorderView] = [:]

    init(
        store: ProfileStore,
        detector: DisplayDetector,
        disconnect: SoftDisconnectController,
        recovery: RecoveryManager,
        statuses: RuntimeStatusStore,
        clipboardController: ClipboardHistoryController,
        openArchive: @escaping (URL) -> Void,
        compress: @escaping ([URL]) -> Void,
        onCheckForUpdates: @escaping () -> Void = {},
        onSave: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.detector = detector
        self.disconnect = disconnect
        self.recovery = recovery
        self.statuses = statuses
        self.clipboardController = clipboardController
        self.openArchive = openArchive
        self.compress = compress
        self.onCheckForUpdates = onCheckForUpdates
        self.onSave = onSave
        self.onClose = onClose
        self.profiles = store.profiles

        let window = ControlCenterWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Mac助手"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 930, height: 608)
        super.init(window: window)
        window.delegate = self
        window.onToggleSidebar = { [weak self] in self?.toggleSidebar() }
        window.onToolShortcut = { [weak self] i in
            guard let self, self.selectedSettingsPage == .tools, self.arrangement.visible.indices.contains(i) else { return false }
            self.openTool(self.arrangement.visible[i])
            return true
        }
        overview.quickActions.target = self
        overview.quickActions.action = #selector(toolMenu(_:))
        window.onSearch = { [weak self] local in self?.focusSearch(local: local) }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screenPowerChanged(_:)),
                name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(historyDidChange),
            name: .clipboardHistoryDidChange, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(permissionGuideDidComplete(_:)),
            name: .permissionGuideDidComplete,
            object: nil
        )

        hotKeyRecorder = HotKeyRecorderView(hotKey: store.clipboard.hotKey)
        hotKeyRecorder.onChange = { [weak self] hotKey in
            self?.saveClipboardConfig(hotKey: hotKey)
        }
        configureClipboardShortcutControls()
        configureMaxHistoryControls()
        configureClipboardRetentionControls()
        configureClipboardPollIntervalControl()
        configureClipboardStructuredPreviewLimitControl()
        configureDisplayReconnectDelayControl()
        resolutionPopup.widthAnchor.constraint(equalToConstant: 268).isActive = true
        configureArchiveCompressionLevelControl()
        buildUI()
        reloadCurrentPage()
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    isolated deinit {
        stopSystemOverviewTimer()
        pendingDisplayStateRefreshWorkItem?.cancel()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func selectPage(_ page: ControlCenterRoute) {
        highlightedRoute = nil
        updateSidebarSelection()
        let port = page == .ports ? ControlCenterRoute.portNumber(sidebarSearchField.text) : nil
        if !sidebarSearchField.text.isEmpty { sidebarSearchField.text = "" }
        window?.makeFirstResponder(nil)
        if sidebarSurface?.isHidden == false { toggleSidebar() }
        if selectedSettingsPage != page {
            if selectedSettingsPage == .developer { developerTools.dismissTool() }
            let previous = navigation.selection
            selectedSettingsPage = page
            if page == .displays { refreshDisplays() } else { reloadCurrentPage() }
            window?.layoutIfNeeded()
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            let direction: CGFloat = previous == navigation.selection ? 0 : previous < navigation.selection ? 1 : -1
            MacMotion.appear(page == .overview ? overview : scrollView, x: 12 * direction, y: direction == 0 ? 7 : 0)
        } else if page == .ports {
            portManagementView.refresh()
        }
        if let port { portManagementView.find(port: port) }
    }

    private func focusSearch(local: Bool) {
        if local, selectedSettingsPage == .ports { portManagementView.focusSearch() }
        else if local, selectedSettingsPage == .developer { developerTools.focusSearch() }
        else if local, selectedSettingsPage == .uninstall { applicationUninstallerView.focusSearch() }
        else {
            if sidebarSurface?.isHidden == true { toggleSidebar() }
            sidebarSearchField.focusForEditing(selectAll: true)
        }
    }

    func recordingDidChange() {
        if selectedSettingsPage == .clipboard { loadClipboardControls() }
        historyDidChange()
    }

    @objc private func historyDidChange() {
        if let tile = clipboardTile { tile.setDetail("⌘\(tile.tag + 1)  ·  " + clipboardSummary) }
        updateOverviewIssues()
    }

    func refreshAfterDisplayChange() {
        profiles = store.profiles
        refreshDisplays()
    }

    func windowWillClose(_ notification: Notification) {
        if selectedSettingsPage == .developer { developerTools.dismissTool() }
        stopSystemOverviewTimer()
        pendingDisplayStateRefreshWorkItem?.cancel()
        cancelPendingDDCWrites()
        if pendingDisplayModeConfirmation != nil {
            restorePendingDisplayMode(reason: "设置窗口关闭")
        }
        onClose()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        updateSystemOverviewTimer()
    }

    @objc private func permissionGuideDidComplete(_ notification: Notification) {
        guard selectedSettingsPage == .preferences else { return }
        forceFinderCheck = true
        reloadCurrentPage()
    }

    private func configureMaxHistoryControls() {
        maxHistoryCountControl.minValue = 10
        maxHistoryCountControl.maxValue = 10000
        maxHistoryCountControl.increment = 10
        maxHistoryCountControl.onChange = { [weak self] _ in
            self?.saveClipboardConfig()
        }
    }

    private func configureClipboardShortcutControls() {
        clipboardHotKeyEnabledSwitch.target = self
        clipboardHotKeyEnabledSwitch.action = #selector(clipboardHotKeyEnabledChanged)

        for shortcut in ClipboardShortcut.allCases {
            let binding = store.clipboard.shortcuts.binding(for: shortcut)
            let enabledSwitch = MacSwitchControl()
            enabledSwitch.target = self
            enabledSwitch.action = #selector(clipboardShortcutEnabledChanged(_:))

            let recorder = HotKeyRecorderView(hotKey: binding.hotKey)
            recorder.allowsModifierless = true
            recorder.onChange = { [weak self] hotKey in
                self?.saveClipboardShortcut(shortcut, hotKey: hotKey)
            }

            clipboardShortcutSwitches[shortcut] = enabledSwitch
            clipboardShortcutRecorders[shortcut] = recorder
        }
    }

    private func configureClipboardRetentionControls() {
        clipboardRetentionDaysControl.minValue = 0
        clipboardRetentionDaysControl.maxValue = 365
        clipboardRetentionDaysControl.increment = 1
        clipboardRetentionDaysControl.onChange = { [weak self] _ in
            self?.saveClipboardConfig()
        }
        clipboardExcludedAppsField.placeholder = "排除的 Bundle ID"
        clipboardExcludedAppsField.showsSearchIcon = false
        clipboardExcludedAppsField.widthAnchor.constraint(equalToConstant: 268).isActive = true
        clipboardExcludedAppsField.onChange = { [weak self] _ in
            guard let self, !self.isReloadingUI else { return }
            self.saveClipboardConfig()
        }
    }

    private func configureClipboardPollIntervalControl() {
        clipboardPollIntervalControl.minValue = 200
        clipboardPollIntervalControl.maxValue = 10_000
        clipboardPollIntervalControl.increment = 100
        clipboardPollIntervalControl.onChange = { [weak self] _ in
            self?.saveClipboardConfig()
        }
    }

    private func configureClipboardStructuredPreviewLimitControl() {
        clipboardStructuredPreviewLimitControl.minValue = 16
        clipboardStructuredPreviewLimitControl.maxValue = 4096
        clipboardStructuredPreviewLimitControl.increment = 64
        clipboardStructuredPreviewLimitControl.onChange = { [weak self] _ in
            self?.saveClipboardConfig()
        }
    }

    private func configureDisplayReconnectDelayControl() {
        displayReconnectDelayControl.minValue = 5
        displayReconnectDelayControl.maxValue = 3600
        displayReconnectDelayControl.increment = 5
        displayReconnectDelayControl.onChange = { [weak self] _ in
            _ = self?.saveSelectedProfile()
        }
    }

    private func configureArchiveCompressionLevelControl() {
        archiveCompressionLevelControl.minValue = 0
        archiveCompressionLevelControl.maxValue = 9
        archiveCompressionLevelControl.increment = 1
        archiveCompressionLevelControl.onChange = { [weak self] _ in
            self?.saveArchiveOptions()
        }
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        window?.backgroundColor = .clear
        window?.isOpaque = false

        let backdrop = NSVisualEffectView()
        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        let tint = LayerBackedView(backgroundColor: MacAssistantUI.Color.graphite.withAlphaComponent(0.81))
        for view in [backdrop, tint] {
            contentView.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                view.topAnchor.constraint(equalTo: contentView.topAnchor),
                view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])
        }
        let header = buildNavigation()
        let sidebar = MacGlassSurface(buildSidebar(), placement: .panel, radius: 20)
        sidebarSurface = sidebar
        sidebar.isHidden = true
        let main = buildMainArea()
        pageArea = main
        let leading = main.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
        searchDismiss.translatesAutoresizingMaskIntoConstraints = false
        searchDismiss.isHidden = true
        searchDismiss.activate = { [weak self] in self?.toggleSidebar() }
        searchDismiss.wantsLayer = true
        searchDismiss.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.12).cgColor
        overview.translatesAutoresizingMaskIntoConstraints = false
        [overview, main, header, searchDismiss, sidebar].forEach { contentView.addSubview($0) }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            header.topAnchor.constraint(equalTo: contentView.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 64),
            overview.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            overview.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            overview.topAnchor.constraint(equalTo: header.bottomAnchor),
            overview.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            searchDismiss.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            searchDismiss.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            searchDismiss.topAnchor.constraint(equalTo: contentView.topAnchor),
            searchDismiss.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            sidebar.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            sidebar.topAnchor.constraint(equalTo: header.bottomAnchor),
            sidebar.heightAnchor.constraint(equalToConstant: 504),
            leading,
            main.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            main.topAnchor.constraint(equalTo: header.bottomAnchor),
            main.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
    }

    private func buildNavigation() -> NSView {
        let header = LayerBackedView()
        let mark = NSImageView(image: MacAssistantUI.monogram(width: 36, template: true))
        mark.contentTintColor = .labelColor
        let brand = NSStackView(views: [mark, MacAssistantUI.title("Mac助手", size: 17)])
        brand.spacing = 12
        let tabs = MacGlassSurface(navigation, placement: .action, radius: 17)
        navigation.onSelect = { [weak self] index in
            let pages: [ControlCenterRoute] = [.overview, .ports, .tools, .developer, .activity]
            self?.selectPage(pages[index])
        }
        let search = MacIconButton(symbolName: "magnifyingglass")
        let settings = MacIconButton(symbolName: "gearshape")
        search.toolTip = "搜索功能或端口号  ⌘K"
        settings.toolTip = "偏好设置"
        search.action = #selector(searchPages)
        settings.action = #selector(openPreferences)
        for button in [search, settings] {
            button.style = .subtle
            button.target = self
            button.tintColor = .labelColor
        }
        let actions = NSStackView(views: [search, settings])
        actions.spacing = 16
        for view in [brand, tabs, actions] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
            view.centerYAnchor.constraint(equalTo: header.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            brand.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 110),
            tabs.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            tabs.widthAnchor.constraint(equalToConstant: 450),
            tabs.heightAnchor.constraint(equalToConstant: 34),
            actions.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -30)
        ])
        return header
    }

    @objc private func searchPages() { focusSearch(local: false) }
    @objc private func openPreferences() { selectPage(.preferences) }

    @objc private func toggleSidebar() {
        guard let sidebar = sidebarSurface else { return }
        let hide = !sidebar.isHidden
        if hide {
            if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: sidebar) {
                window?.makeFirstResponder(nil)
            }
            sidebarSearchField.text = ""
        }
        sidebar.isHidden = hide
        searchDismiss.isHidden = hide
        if !hide { sidebarSearchField.focusForEditing(selectAll: true) }
        window?.layoutIfNeeded()
        if !hide {
            MacMotion.appear(searchDismiss, duration: 0.15)
            MacMotion.appear(sidebar, y: -9)
        }
    }

    private func buildSidebar() -> NSView {
        let sidebar = LayerBackedView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.widthAnchor.constraint(equalToConstant: Layout.sidebarWidth).isActive = true

        sidebarSearchField.placeholder = "功能或端口号   ⌘K"
        sidebarSearchField.setAccessibilityLabel("搜索功能或输入端口号")
        sidebarSearchField.onChange = { [weak self] _ in
            self?.updateSidebarSearchResults()
        }
        sidebarSearchField.onKeyCommand = { [weak self] event in
            self?.handleSidebarSearchKeyCommand(event) ?? false
        }
        sidebarNoResultsLabel.alignment = .center
        sidebarNoResultsLabel.isHidden = true
        sidebarNoResultsLabel.setAccessibilityLabel("未找到相关功能")

        let stack = NSStackView(views: [sidebarSearchField])
        sidebar.addSubview(stack)
        for (route, button) in sidebarItems {
            button.target = self
            button.action = #selector(selectSidebarPage(_:))
            if route == .preferences {
                sidebar.addSubview(button)
                NSLayoutConstraint.activate([
                    button.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
                    button.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
                    button.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -16)
                ])
            } else {
                stack.addArrangedSubview(button)
                button.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                if route == .overview { stack.setCustomSpacing(16, after: button) }
            }
        }
        stack.setCustomSpacing(14, after: sidebarSearchField)
        stack.addArrangedSubview(sidebarNoResultsLabel)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.distribution = .fill
        stack.spacing = 3
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: Layout.sidebarHorizontalInset),
            stack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -Layout.sidebarHorizontalInset),
            stack.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 12),
            sidebarSearchField.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        updateSidebarSelection()
        updateSidebarSearchResults()
        return sidebar
    }

    private func buildMainArea() -> NSView {
        let main = LayerBackedView()
        main.translatesAutoresizingMaskIntoConstraints = false

        let header = buildHeader()
        let scrollView = buildScrollView()
        main.addSubview(header)
        main.addSubview(scrollView)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: main.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: main.trailingAnchor),
            header.topAnchor.constraint(equalTo: main.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 78),

            scrollView.leadingAnchor.constraint(equalTo: main.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: main.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: main.bottomAnchor)
        ])

        return main
    }

    private func buildHeader() -> NSView {
        let header = LayerBackedView()

        displayTabsStack.orientation = .horizontal
        displayTabsStack.alignment = .centerY
        displayTabsStack.distribution = .fillEqually
        displayTabsStack.spacing = 4
        displayTabsStack.translatesAutoresizingMaskIntoConstraints = false

        pageMark.translatesAutoresizingMaskIntoConstraints = false
        pageMark.contentTintColor = MacAssistantUI.Color.accent
        header.addSubview(pageMark)
        pageTitleLabel.font = .systemFont(ofSize: 28, weight: .bold)
        pageTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(pageTitleLabel)
        pageSummary.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(pageSummary)

        refreshDisplaysButton.style = .subtle
        refreshDisplaysButton.target = self
        refreshDisplaysButton.action = #selector(refreshDisplaysAction)
        refreshDisplaysButton.toolTip = "刷新显示器"
        headerActions.orientation = .horizontal
        headerActions.spacing = 10
        headerActions.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerActions)
        let separator = MacAssistantUI.separator()
        header.addSubview(separator)
        NSLayoutConstraint.activate([
            pageMark.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 42),
            pageMark.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            pageMark.widthAnchor.constraint(equalToConstant: 30),
            pageMark.heightAnchor.constraint(equalToConstant: 30),
            pageTitleLabel.leadingAnchor.constraint(equalTo: pageMark.trailingAnchor, constant: 14),
            pageTitleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            pageSummary.leadingAnchor.constraint(equalTo: pageTitleLabel.trailingAnchor, constant: 14),
            pageSummary.centerYAnchor.constraint(equalTo: pageTitleLabel.centerYAnchor),
            headerActions.leadingAnchor.constraint(greaterThanOrEqualTo: pageSummary.trailingAnchor, constant: 16),
            headerActions.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -42),
            headerActions.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 42),
            separator.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -42),
            separator.bottomAnchor.constraint(equalTo: header.bottomAnchor)
        ])

        updateHeader()
        return header
    }

    private func buildScrollView() -> NSScrollView {
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .centerX
        contentStack.spacing = 22
        contentStack.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 22, right: 0)
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let documentView = FlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(contentStack)
        scrollView.documentView = documentView

        NSLayoutConstraint.activate([
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            documentView.heightAnchor.constraint(greaterThanOrEqualTo: contentStack.heightAnchor),

            contentStack.centerXAnchor.constraint(equalTo: documentView.centerXAnchor),
            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: documentView.widthAnchor, constant: -48)
        ])
        return scrollView
    }

    func refreshDisplays() {
        let previouslySelectedDisplay = scannedDisplays.indices.contains(selectedDisplayIndex)
            ? scannedDisplays[selectedDisplayIndex]
            : nil
        let liveDisplays = detector.onlineDisplays()
        store.rememberDisplays(liveDisplays)
        scannedDisplays = mergedDisplayList(liveDisplays: liveDisplays)
        if let previouslySelectedDisplay,
           let updatedIndex = scannedDisplays.firstIndex(where: {
               $0.hasSameStableIdentity(as: previouslySelectedDisplay)
           }) {
            selectedDisplayIndex = updatedIndex
        } else {
            selectedDisplayIndex = min(selectedDisplayIndex, max(0, scannedDisplays.count - 1))
        }
        if selectedSettingsPage == .tools || selectedSettingsPage == .displays { reloadCurrentPage() }
    }

    func refreshDisplaysAfterStateChange() {
        refreshDisplays()

        pendingDisplayStateRefreshWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.refreshDisplays()
        }
        pendingDisplayStateRefreshWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: workItem)
    }

    private func mergedDisplayList(liveDisplays: [DisplaySnapshot]) -> [DisplaySnapshot] {
        var displays = liveDisplays.filter { !$0.isVirtualPlaceholder }
        let cachedDisplays = (store.lastSeenDisplays + store.pendingReconnects.map(\.displaySnapshot))
            .filter { !$0.isVirtualPlaceholder }
        for cached in cachedDisplays where !displays.contains(where: { sameDisplay($0, cached) }) {
            var display = cached
            display.isActive = false
            displays.append(display)
        }
        return DisplayIdentityReconciler.reconcile(displays).displays.sorted { lhs, rhs in
            if lhs.isActive != rhs.isActive {
                return lhs.isActive
            }
            if lhs.isBuiltIn != rhs.isBuiltIn {
                return !lhs.isBuiltIn
            }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    private func sameDisplay(_ lhs: DisplaySnapshot, _ rhs: DisplaySnapshot) -> Bool {
        lhs.hasSameStableIdentity(as: rhs)
    }

    private func addContent(_ view: NSView) {
        contentStack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        if view is PortManagementView || view is ApplicationUninstallerView || view is DeveloperToolsView {
            view.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor, constant: -28).isActive = true
        }
    }

    private func updateOverviewIssues() {
        let count = [!store.pendingReconnects.isEmpty, store.lastFinderSyncError != nil,
                     clipboardController.recordingStatus != "正在记录"].filter { $0 }.count
        overview.quickActions.title = count == 0 ? "常用操作  ⌄" : "\(count) 项提醒  ⌄"
    }

    func reloadCurrentPage() {
        updateOverviewIssues()
        updateSidebarSelection()
        updateHeader()
        let home = selectedSettingsPage == .overview
        overview.isHidden = !home
        pageArea?.isHidden = home
        navigation.selection = home ? 0 : selectedSettingsPage == .ports ? 1 : selectedSettingsPage == .developer ? 3 : selectedSettingsPage == .activity ? 4 : selectedSettingsPage == .preferences ? -1 : 2
        systemBasicInfoValueLabels.removeAll()
        switch selectedSettingsPage {
        case .overview, .tools, .activity, .developer:
            contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            if selectedSettingsPage == .developer {
                addContent(developerTools)
            } else if selectedSettingsPage == .tools {
                addContent(quickActions())
            } else if selectedSettingsPage == .activity {
                addContent(systemChartsSection())
                addContent(systemBasicInfoSection())
                if let latestSnapshot { updateSystemBasicInfoLabels(latestSnapshot) }
            }
        case .preferences:
            reloadGeneralSettings()
        case .displays:
            rebuildDisplayTabs()
            reloadSelectedDisplay()
        case .clipboard:
            reloadClipboardSettings()
        case .archive:
            reloadArchiveSettings()
        case .finder:
            reloadContextMenuSettings()
        case .ports:
            reloadPortManagementSettings()
        case .uninstall:
            reloadApplicationUninstallerSettings()
        }
        updateSystemOverviewTimer()
    }

    private func updateHeader() {
        pageTitleLabel.stringValue = selectedSettingsPage.title
        pageMark.image = MacAssistantUI.symbol(selectedSettingsPage.symbolName, pointSize: 22)
        pageSummary.arrangedSubviews.forEach { $0.removeFromSuperview() }
        headerActions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func add(_ title: String, _ symbol: String, _ action: Selector, primary: Bool = false) {
            let button = MacTextButton(title: title, symbolName: symbol, role: primary ? .primary : .neutral)
            button.target = self
            button.action = action
            headerActions.addArrangedSubview(button.glassAction())
        }
        switch selectedSettingsPage {
        case .overview, .activity: break
        case .developer:
            headerActions.addArrangedSubview(developerTools.actions)
        case .tools:
            add("管理", "slider.horizontal.3", #selector(toolMenu(_:)))
            add("剪贴板设置", "gearshape", #selector(openClipboardPreferences))
            add("打开压缩包", "folder", #selector(chooseArchive))
            add("新建压缩包", "plus", #selector(createArchive))
        case .displays:
            headerActions.addArrangedSubview(MacGlassSurface(refreshDisplaysButton, placement: .action, radius: 16))
        case .clipboard:
            add("打开历史", "clock.arrow.circlepath", #selector(showHistory), primary: true)
        case .archive:
            add("任务", "list.bullet", #selector(showTasks))
            add("新建压缩包", "plus", #selector(createArchive))
            add("打开压缩包", "folder", #selector(chooseArchive), primary: true)
        case .finder:
            add("检查扩展权限", "lock.shield", #selector(showPermissions))
        case .preferences:
            add("权限与诊断", "lock.shield", #selector(showPermissions))
        case .ports:
            pageSummary.addArrangedSubview(portManagementView.summary)
            headerActions.addArrangedSubview(portManagementView.pageActions)
        case .uninstall:
            headerActions.addArrangedSubview(applicationUninstallerView.pageActions)
        }
    }

    @objc private func openClipboardPreferences() { selectPage(.clipboard) }
    @objc private func showHistory() { clipboardController.showHistoryPanel() }

    @objc private func showPermissions() {
        selectPage(.preferences)
        window?.layoutIfNeeded()
        if let permissions = permissionsBox, let document = scrollView.documentView {
            let y = permissions.convert(permissions.bounds, to: document).minY
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, y - 16)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    @objc private func showTasks() { ArchiveTaskCenter.shared.show() }
    @objc private func createArchive() { chooseFiles(compressing: true) }
    @objc private func chooseArchive() { chooseFiles(compressing: false) }

    private func chooseFiles(compressing: Bool) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = compressing
        panel.allowsMultipleSelection = compressing
        panel.prompt = compressing ? "下一步" : "打开"
        panel.message = compressing ? "选择要压缩的文件或文件夹" : "选择要预览或解压的压缩包"
        if !compressing {
            let extensions = ArchiveFormat.allCases.compactMap { $0.archiveExtension.split(separator: ".").last.map(String.init) }
            panel.allowedContentTypes = (extensions + ["tgz", "tbz", "tbz2", "txz", "gzip", "001"]).compactMap { UTType(filenameExtension: $0) }
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let first = panel.urls.first else { return }
            if compressing { self?.compress(panel.urls) } else { self?.openArchive(first) }
        }
    }

    private func updateSidebarSelection() {
        for (route, item) in sidebarItems {
            let tint = MacAssistantUI.Color.accentText
            item.setSelected(route == (highlightedRoute ?? selectedSettingsPage), accentColor: tint)
        }
    }

    private func updateSidebarSearchResults() {
        let matches = ControlCenterRoute.matches(sidebarSearchField.text)
        for (route, item) in sidebarItems { item.isHidden = !matches.contains(route) }
        sidebarNoResultsLabel.isHidden = !matches.isEmpty
        highlightedRoute = sidebarSearchField.text.isEmpty ? nil : matches.first
        updateSidebarSelection()
    }

    private func handleSidebarSearchKeyCommand(_ event: NSEvent) -> Bool {
        let routes = ControlCenterRoute.matches(sidebarSearchField.text)
        switch event.keyCode {
        case 125, 126:
            guard let index = routes.firstIndex(of: highlightedRoute ?? selectedSettingsPage) else { return true }
            highlightedRoute = routes[(index + (event.keyCode == 125 ? 1 : -1) + routes.count) % routes.count]
            updateSidebarSelection()
        case 36, 76:
            if let route = highlightedRoute ?? routes.first {
                let query = sidebarSearchField.text.trimmingCharacters(in:.whitespacesAndNewlines)
                if route == .developer, !query.isEmpty, query != route.title, let tool = DeveloperTool.search(query).first {
                    openDeveloperTool(tool)
                } else { selectPage(route) }
            }
        case 53:
            sidebarSearchField.text = ""
            highlightedRoute = nil
            updateSidebarSelection()
            window?.makeFirstResponder(nil)
            if sidebarSurface?.isHidden == false { toggleSidebar() }
        default: return false
        }
        return true
    }

    func rebuildDisplayTabs() {
        displayTabsStack.arrangedSubviews.forEach { view in
            displayTabsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for (index, display) in scannedDisplays.enumerated() {
            let title = display.isBuiltIn ? "内置显示屏" : (display.displayName.isEmpty ? "外接显示器" : display.displayName)
            let subtype = display.isBuiltIn ? "MacBook" : "外接"
            let subtitle = display.isActive ? subtype : "已关闭"
            displayTabsStack.addArrangedSubview(displayTabButton(
                title: title,
                subtitle: subtitle,
                symbolName: display.isBuiltIn ? "laptopcomputer" : "display",
                index: index,
                selected: index == selectedDisplayIndex
            ))
        }
    }

    private func displayTabButton(title: String, subtitle: String, symbolName: String, index: Int, selected: Bool) -> MacSegmentButton {
        let button = MacSegmentButton(title: title)
        button.selected = selected
        button.target = self
        button.action = #selector(selectDisplayTab(_:))
        button.tag = index
        button.toolTip = subtitle
        return button
    }

    private func displaySelector() -> NSView {
        let wrap = LayerBackedView(
            backgroundColor: MacAssistantUI.Color.sidebar,
            cornerRadius: 17
        )
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.heightAnchor.constraint(equalToConstant: 34).isActive = true

        displayTabsStack.removeFromSuperview()
        wrap.addSubview(displayTabsStack)
        NSLayoutConstraint.activate([
            displayTabsStack.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 3),
            displayTabsStack.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -3),
            displayTabsStack.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 3),
            displayTabsStack.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -3)
        ])
        return wrap
    }

    func reloadSelectedDisplay() {
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        guard scannedDisplays.indices.contains(selectedDisplayIndex) else {
            addContent(emptyState())
            return
        }

        let display = scannedDisplays[selectedDisplayIndex]
        let profile = existingProfile(for: display) ?? makeProfile(for: display)

        isReloadingUI = true
        defer { isReloadingUI = false }

        titleLabel.stringValue = ""
        if scannedDisplays.count > 1 { addContent(displaySelector()) }
        let adjustments = resolutionControlRows(display: display) + ddcQuickControlRows(display: display)
        let controls = section(title: "\(suggestedProfileName(for: display)) · \(display.isActive ? "在线" : "离线")", rows: adjustments)
        let safety = settingsSection(display: display)
        for view in display.isActive ? [controls, safety] : [safety, controls] {
            addContent(view)
        }
        addContent(displayDetailsSection(display: display, profile: profile))
        loadControls(profile: profile, display: display)
    }

    private var clipboardSummary: String {
        let config = store.clipboard
        let state = clipboardController.recordingStatus
        let shortcut = config.hotKeyEnabled && config.enabled ? " · \(config.hotKey.displayText)" : ""
        return "\(state) · \(clipboardController.history.count) 条\(shortcut)"
    }

    private func openTool(_ route: ControlCenterRoute) {
        arrangement.record(route)
        if route == .clipboard { showHistory(); return }
        selectPage(route)
        if route == .ports { portManagementView.focusSearch() }
    }

    @objc private func toolMenu(_ sender: MacTextButton) {
        let menu = NSMenu()
        if !store.pendingReconnects.isEmpty {
            menu.addAction("恢复显示器…") { [weak self] in self?.selectPage(.displays) }
        }
        if store.lastFinderSyncError != nil {
            menu.addAction("重试 Finder 配置同步") { [weak self] in
                guard let self else { return }
                do { try self.store.saveConfig() } catch { self.showAlert(title: "保存失败", message: error.localizedDescription) }
                self.selectPage(.finder)
            }
        }
        if clipboardController.recordingStatus != "正在记录" {
            menu.addAction("剪贴板 · " + clipboardController.recordingStatus) { [weak self] in self?.selectPage(.clipboard) }
        }
        for route in arrangement.recent where !arrangement.hidden.contains(route) {
            menu.addAction("最近使用 · " + route.title) { [weak self] in self?.openTool(route) }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        for route in arrangement.order {
            let hide = !arrangement.hidden.contains(route)
            if selectedSettingsPage == .overview {
                if hide { menu.addAction(route.title) { [weak self] in self?.openTool(route) } }
            } else {
                menu.addAction((hide ? "隐藏 " : "显示 ") + route.title) { [weak self] in
                    guard let self else { return }
                    if hide { self.arrangement.hidden.insert(route) } else { self.arrangement.hidden.remove(route) }
                    self.reloadCurrentPage()
                }
            }
        }
        if selectedSettingsPage == .tools {
            menu.addAction("恢复默认排列") { [weak self] in self?.arrangement = ToolArrangement(); self?.reloadCurrentPage() }
        } else {
            menu.addAction("开发者工具") { [weak self] in self?.selectPage(.developer) }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    private func quickActions() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        let external = scannedDisplays.filter { !$0.isBuiltIn && $0.isActive }.count
        let pending = store.pendingReconnects.count
        let displayDetail = pending > 0 ? "\(pending) 台等待恢复" : external > 0 ? "\(external) 台外接显示器 · 亮度与分辨率" : "分辨率与连接"
        let details: [(ControlCenterRoute, String)] = [
            (.clipboard, clipboardSummary),
            (.ports, "按端口、应用或 PID 查找进程"),
            (.archive, "压缩选项、文件关联与快捷操作"),
            (.displays, displayDetail),
            (.finder, store.contextMenu.enabled ? "编辑 Finder 操作与顺序" : "右键菜单已关闭"),
            (.uninstall, "检查应用大小与关联文件")
        ]
        stack.spacing = 0
        let visible = arrangement.visible
        if visible.isEmpty { stack.addArrangedSubview(MacAssistantUI.caption("工具已隐藏，可从「管理」恢复。", size: 13)) }
        for (index, route) in visible.enumerated() {
            let detail = details.first { $0.0 == route }?.1 ?? ""
            let pinned = arrangement.pinned.contains(route)
            let title = route == .clipboard ? "剪贴板历史" : route.title
            let tile = MacActionTile(title: title, detail: "⌘\(index + 1)  ·  " + detail, symbol: pinned ? "pin.fill" : route.symbolName)
            tile.tag = index
            if route == .clipboard { clipboardTile = tile }
            tile.onActivate = { [weak self] in self?.openTool(route) }
            tile.onReorder = { [weak self] target in
                guard let self, visible.indices.contains(target.tag) else { return }
                self.arrangement.move(route, to: visible[target.tag])
                self.reloadCurrentPage()
            }
            tile.contextActions = { [weak self] in
                let menu = NSMenu()
                menu.addAction(pinned ? "取消置顶" : "置顶") { [weak self] in
                    guard let self else { return }
                    if pinned { self.arrangement.pinned.remove(route) } else { self.arrangement.pinned.insert(route) }
                    self.reloadCurrentPage()
                }
                menu.addAction("隐藏") { [weak self] in self?.arrangement.hidden.insert(route); self?.reloadCurrentPage() }
                menu.addAction(route == .clipboard ? "剪贴板设置" : "打开" + route.title) { [weak self] in self?.selectPage(route) }
                if route == .clipboard { menu.addAction("打开历史") { [weak self] in self?.showHistory() } }
                if route == .archive {
                    menu.addAction("打开压缩包") { [weak self] in self?.chooseArchive() }
                    menu.addAction("新建压缩包") { [weak self] in self?.createArchive() }
                }
                return menu
            }
            if index > 0 {
                let divider = MacAssistantUI.separator()
                stack.addArrangedSubview(divider)
                divider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(tile)
            tile.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return section(title: "", rows: [stack])
    }

    private func reloadClipboardSettings() {
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        loadClipboardControls()
        addContent(clipboardSection())
        addContent(clipboardPrivacySection())
        addContent(clipboardStorageSection())
        addContent(clipboardShortcutSection())
    }

    private func reloadArchiveSettings() {
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        archiveFormatSwitches.removeAll()
        addContent(archiveOptionsSection())
        addContent(archiveFormatsSection())
        addContent(archiveContextMenuSection())
    }

    func reloadGeneralSettings() {
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        addContent(versionSection())
        addContent(configManagementSection())
        addContent(iCloudSettingsSection())
        let permissions = permissionsSection()
        permissionsBox = permissions
        addContent(permissions)
        addContent(diagnosticsSection())
        addContent(permissionHintSection())
    }

    func reloadContextMenuSettings() {
        let focused = window?.firstResponder as? NSControl
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        loadContextMenuControls()
        addContent(contextMenuGeneralSection())
        addContent(contextMenuItemsSection())
        // Reordering rebuilds the rows. Keep keyboard focus on the moved item.
        guard let focused, let identifier = focused.identifier else { return }
        func matchingControls(in view: NSView) -> [NSControl] {
            if let control = view as? NSControl, control.identifier == identifier, control.isEnabled {
                return [control]
            }
            return view.subviews.flatMap { matchingControls(in: $0) }
        }
        let controls = matchingControls(in: contentStack)
        if let next = controls.first(where: { $0.action == focused.action }) ?? controls.first {
            window?.layoutIfNeeded()
            window?.makeFirstResponder(next)
            next.scrollToVisible(next.bounds)
        }
    }

    private func reloadPortManagementSettings() {
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        addContent(portManagementView)
        portManagementView.refresh()
    }

    private func reloadApplicationUninstallerSettings() {
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        addContent(applicationUninstallerView)
        applicationUninstallerView.refreshIfNeeded()
    }

    private func loadClipboardControls() {
        isReloadingUI = true
        defer { isReloadingUI = false }
        clipboardEnabledSwitch.state = store.clipboard.enabled ? .on : .off
        clipboardPausedSwitch.state = store.clipboard.recordingPaused ? .on : .off
        clipboardExcludePasswordManagersSwitch.state = store.clipboard.excludeKnownPasswordManagers ? .on : .off
        clipboardHotKeyEnabledSwitch.state = store.clipboard.hotKeyEnabled ? .on : .off
        hotKeyRecorder.setHotKey(store.clipboard.hotKey)
        hotKeyRecorder.isRecorderEnabled = store.clipboard.hotKeyEnabled
        for shortcut in ClipboardShortcut.allCases {
            let binding = store.clipboard.shortcuts.binding(for: shortcut)
            clipboardShortcutSwitches[shortcut]?.state = binding.enabled ? .on : .off
            clipboardShortcutRecorders[shortcut]?.setHotKey(binding.hotKey)
            clipboardShortcutRecorders[shortcut]?.isRecorderEnabled = binding.enabled
        }
        maxHistoryCountControl.value = store.clipboard.maxHistoryCount
        clipboardRetentionDaysControl.value = store.clipboard.retentionDays
        clipboardPollIntervalControl.value = store.clipboard.pollIntervalMilliseconds
        clipboardStructuredPreviewLimitControl.value = store.clipboard.structuredPreviewLimitKB
        clipboardExcludedAppsField.text = store.clipboard.excludedBundleIdentifiers.joined(separator: ", ")
    }

    private func loadContextMenuControls() {
        contextMenuEnabledSwitch.state = store.contextMenu.enabled ? .on : .off
    }

    func saveClipboardConfig(hotKey: HotKeyConfig? = nil) {
        var config = store.clipboard
        config.enabled = clipboardEnabledSwitch.state == .on
        config.hotKeyEnabled = clipboardHotKeyEnabledSwitch.state == .on
        if config.recordingPaused != (clipboardPausedSwitch.state == .on) { config.pauseUntil = nil }
        config.recordingPaused = clipboardPausedSwitch.state == .on
        config.excludeKnownPasswordManagers = clipboardExcludePasswordManagersSwitch.state == .on
        config.retentionDays = clipboardRetentionDaysControl.value
        config.pollIntervalMilliseconds = ClipboardConfig.normalizedPollIntervalMilliseconds(clipboardPollIntervalControl.value)
        config.structuredPreviewLimitKB = ClipboardConfig.normalizedStructuredPreviewLimitKB(clipboardStructuredPreviewLimitControl.value)
        config.excludedBundleIdentifiers = parsedExcludedBundleIdentifiers()
        config.maxHistoryCount = normalizedMaxHistoryCount()
        if let hotKey {
            config.hotKey = hotKey
        }
        store.clipboard = config
        onSave()
    }

    private func saveClipboardShortcut(_ shortcut: ClipboardShortcut, hotKey: HotKeyConfig? = nil, enabled: Bool? = nil) {
        var config = store.clipboard
        var binding = config.shortcuts.binding(for: shortcut)
        if let hotKey {
            binding.hotKey = hotKey
        }
        if let enabled {
            binding.enabled = enabled
        }
        config.shortcuts.setBinding(binding, for: shortcut)
        store.clipboard = config
        clipboardShortcutRecorders[shortcut]?.isRecorderEnabled = binding.enabled
        onSave()
    }

    private func parsedExcludedBundleIdentifiers() -> [String] {
        clipboardExcludedAppsField.text
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func normalizedMaxHistoryCount() -> Int {
        let value = maxHistoryCountControl.value
        return min(10000, max(10, value))
    }

    @objc private func clipboardExcludedAppsChanged() {
        saveClipboardConfig()
    }

    @objc private func clipboardHotKeyEnabledChanged() {
        hotKeyRecorder.isRecorderEnabled = clipboardHotKeyEnabledSwitch.state == .on
        saveClipboardConfig()
    }

    @objc private func clipboardShortcutEnabledChanged(_ sender: MacSwitchControl) {
        guard let shortcut = clipboardShortcutSwitches.first(where: { $0.value === sender })?.key else { return }
        saveClipboardShortcut(shortcut, enabled: sender.state == .on)
    }

    @objc private func selectSidebarPage(_ sender: SidebarNavItem) {
        guard let (route, _) = sidebarItems.first(where: { $0.1 === sender }) else { return }
        selectPage(route)
    }

    func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc func controlChanged(_ sender: Any?) {
        if sender as? MacSwitchControl === closeDisplaySwitch {
            handleCloseDisplayChanged()
        } else if sender as? MacSwitchControl === clipboardEnabledSwitch
            || sender as? MacSwitchControl === clipboardPausedSwitch
            || sender as? MacSwitchControl === clipboardExcludePasswordManagersSwitch {
            saveClipboardConfig()
        } else if sender as? MacSwitchControl === contextMenuEnabledSwitch {
            saveContextMenuEnabled()
        } else if sender as? MacSwitchControl === archiveStripMacMetadataSwitch {
            saveArchiveOptions()
        } else if sender as? MacSwitchControl === archiveDefaultOpenerSwitch {
            saveArchiveOptions()
        } else if sender as? MacSwitchControl === archiveAutoCloseExtractionProgressSwitch {
            saveArchiveOptions()
        } else if let switchControl = sender as? MacSwitchControl,
                  let format = archiveFormatSwitches.first(where: { $0.value === switchControl })?.key {
            saveArchiveFormat(format, enabled: switchControl.state == .on)
        } else {
            saveSelectedProfile()
        }
    }

}

enum ContextMenuMoveDirection {
    case up
    case down
}

extension DisconnectConfig {
    func disabled() -> DisconnectConfig {
        DisconnectConfig(
            enabled: false,
            allowSoftDisconnect: false,
            autoReconnect: autoReconnect,
            autoReconnectDelaySeconds: autoReconnectDelaySeconds,
            externalOnly: false,
            confirmBeforeDisconnect: confirmBeforeDisconnect
        )
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [] }
        return stride(from: 0, to: count, by: size).map { index in
            Array(self[index..<Swift.min(index + size, count)])
        }
    }
}
