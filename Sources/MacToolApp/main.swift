import AppKit
import CoreServices
import CoreSpotlight
import Darwin
import Foundation
import MacToolBridge
import MacToolCore
import Sparkle
import UniformTypeIdentifiers

private extension Notification.Name {
    static let macToolOpenSettings = Notification.Name("com.fusheng.mac-tool.openSettings")
    static let macToolOpenFiles = Notification.Name("com.fusheng.mac-tool.openFiles")
    static let macToolOpenURL = Notification.Name("com.fusheng.mac-tool.openURL")
}

private let displayRestoreWatchdogArgument = "--display-restore-watchdog"
private let parentPIDArgument = "--parent-pid"

private final class SingleInstanceLock {
    private let fileDescriptor: Int32

    private init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
    }

    static func acquire() throws -> SingleInstanceLock? {
        try FileManager.default.createDirectory(
            at: AppPaths.applicationSupportDirectory,
            withIntermediateDirectories: true
        )

        let lockURL = AppPaths.applicationSupportDirectory.appendingPathComponent("app.lock")
        let descriptor = Darwin.open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        guard Darwin.lockf(descriptor, F_TLOCK, 0) == 0 else {
            let lockError = errno
            Darwin.close(descriptor)
            if lockError == EACCES || lockError == EAGAIN {
                return nil
            }
            throw POSIXError(POSIXErrorCode(rawValue: lockError) ?? .EIO)
        }

        Darwin.ftruncate(descriptor, 0)
        let pidText = "\(getpid())\n"
        _ = pidText.withCString { pointer in
            Darwin.write(descriptor, pointer, strlen(pointer))
        }
        return SingleInstanceLock(fileDescriptor: descriptor)
    }

    deinit {
        Darwin.lockf(fileDescriptor, F_ULOCK, 0)
        Darwin.close(fileDescriptor)
    }
}

@discardableResult
private func forwardOpenURLsToExistingInstance(_ urls: [URL]) -> Bool {
    let filePaths = urls
        .filter(\.isFileURL)
        .map { $0.standardizedFileURL.path }
    let appURLs = urls
        .filter { !$0.isFileURL }
        .map(\.absoluteString)

    var didForward = false
    if !filePaths.isEmpty {
        DistributedNotificationCenter.default().postNotificationName(
            .macToolOpenFiles,
            object: nil,
            userInfo: ["paths": filePaths],
            deliverImmediately: true
        )
        didForward = true
    }

    for urlString in appURLs {
        DistributedNotificationCenter.default().postNotificationName(
            .macToolOpenURL,
            object: nil,
            userInfo: ["url": urlString],
            deliverImmediately: true
        )
        didForward = true
    }
    return didForward
}

@discardableResult
private func forwardLaunchArgumentsToExistingInstance() -> Bool {
    let urls = CommandLine.arguments.dropFirst().compactMap { argument -> URL? in
        if argument.hasPrefix("-psn_") || argument.hasPrefix("--") {
            return nil
        }
        if let url = URL(string: argument), url.scheme == "macassistant" {
            return url
        }

        let path = (argument as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }
    return forwardOpenURLsToExistingInstance(urls)
}

private func processExists(pid: pid_t) -> Bool {
    guard pid > 1 else {
        return false
    }
    if Darwin.kill(pid, 0) == 0 {
        return true
    }
    return errno == EPERM
}

private func runDisplayRestoreWatchdog(parentPID: pid_t) {
    while getppid() == parentPID && processExists(pid: parentPID) {
        Thread.sleep(forTimeInterval: 0.5)
    }
    Thread.sleep(forTimeInterval: 0.5)

    let store = ProfileStore()
    let detector = DisplayDetector()
    let disconnect = SoftDisconnectController(detector: detector, store: store)
    disconnect.restoreDefaultDisplayState(store: store, reason: "应用被强制关闭")
}

private func startDisplayRestoreWatchdog() {
    guard let executableURL = Bundle.main.executableURL else {
        AppLogger.shared.error("显示器恢复守护进程启动失败：没有找到当前可执行文件。")
        return
    }

    let process = Process()
    process.executableURL = executableURL
    process.arguments = [
        displayRestoreWatchdogArgument,
        parentPIDArgument,
        String(getpid())
    ]

    if let nullOutput = FileHandle(forWritingAtPath: "/dev/null") {
        process.standardOutput = nullOutput
        process.standardError = nullOutput
    }

    do {
        try process.run()
        AppLogger.shared.info("显示器恢复守护进程已启动。")
    } catch {
        AppLogger.shared.error("显示器恢复守护进程启动失败：\(error.localizedDescription)")
    }
}

if CommandLine.arguments.contains(displayRestoreWatchdogArgument) {
    guard let pidArgumentIndex = CommandLine.arguments.firstIndex(of: parentPIDArgument) else {
        fputs("缺少父进程 PID\n", stderr)
        exit(2)
    }
    let valueIndex = CommandLine.arguments.index(after: pidArgumentIndex)
    guard CommandLine.arguments.indices.contains(valueIndex),
          let parentPID = pid_t(CommandLine.arguments[valueIndex]),
          parentPID > 1 else {
        fputs("父进程 PID 无效\n", stderr)
        exit(2)
    }

    runDisplayRestoreWatchdog(parentPID: parentPID)
    exit(0)
}

if CommandLine.arguments.contains("--list-displays") {
    let detector = DisplayDetector()
    for display in detector.onlineDisplays() {
        let location = display.isBuiltIn ? "内置" : "外接"
        print("\(location) | id=\(display.runtimeDisplayID) | \(display.displayName) | \(display.vendorId) | \(display.modelId) | serial=\(display.serialNumber) | edid=\(display.edidUUID)")
    }
    exit(0)
}

@MainActor
private enum AppRuntime {
    static var isSecondaryInstance = false
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = ProfileStore()
    private let detector = DisplayDetector()
    private let statuses = RuntimeStatusStore()

    private var automation: AutomationController!
    private var disconnect: SoftDisconnectController!
    private var recovery: RecoveryManager!
    private var menuBar: MenuBarController!
    private var clipboard: ClipboardHistoryController!
    private var updaterController: SPUStandardUpdaterController!
    private let spotlightIndexer = SpotlightActionIndexer.shared
    private var didIndexSpotlightActions = false
    private var didStartDisplayRestoreWatchdog = false
    private var progressWindows: [UUID: ContextMenuProgressWindowController] = [:]
    private var compressionWindows: [UUID: ArchiveCompressionOptionsWindowController] = [:]
    private var archiveWindows: [ArchiveBrowserWindowController] = []
    private var handledContextMenuRequestIDs: [String: Date] = [:]
    private var onboardingWindowController: OnboardingWindowController?
    private var backgroundServicesStarted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["MAC_TOOL_QA_DARK"] == "1" {
            DispatchQueue.main.async {
                NSApp.appearance = NSAppearance(named: .darkAqua)
            }
        }
        guard !AppRuntime.isSecondaryInstance else {
            forwardLaunchArgumentsToExistingInstance()
            terminateSecondaryInstanceSoon()
            return
        }

        NSApp.setActivationPolicy(.accessory)
        try? AppPaths.ensureDirectories()
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleOpenSettingsNotification(_:)),
            name: .macToolOpenSettings,
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleOpenFilesNotification(_:)),
            name: .macToolOpenFiles,
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleOpenURLNotification(_:)),
            name: .macToolOpenURL,
            object: nil
        )

        disconnect = SoftDisconnectController(detector: detector, store: store)
        automation = AutomationController(store: store, disconnect: disconnect)
        recovery = RecoveryManager(store: store, disconnect: disconnect, automation: automation, statuses: statuses)
        clipboard = ClipboardHistoryController(store: store)
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        do {
            _ = try BridgeCredentialFile.createIfMissing(at: AppPaths.finderBridgeCredentialURL)
        } catch {
            AppLogger.shared.error("Finder 桥接凭据初始化失败：\(error.localizedDescription)")
        }
        if store.contextMenu.enabled {
            SystemCapabilities.registerBundledFinderExtensionIfAvailable()
        }
        SystemCapabilities.migrateLegacyArchiveDocumentHandlersIfNeeded()
        if store.archive.registerAsDefaultArchiveOpener {
            SystemCapabilities.registerArchiveDocumentHandlers()
        }
        menuBar = MenuBarController(
            store: store,
            detector: detector,
            automation: automation,
            disconnect: disconnect,
            recovery: recovery,
            statuses: statuses,
            clipboard: clipboard,
            openArchive: { [weak self] in self?.openArchiveBrowser($0) },
            compress: { [weak self] in self?.showCompressionOptions(urls: $0) },
            onOpenPortManagement: { [weak self] in
                self?.indexSpotlightActionsIfNeeded()
            },
            onCheckForUpdates: { [weak self] in
                self?.updaterController.checkForUpdates(nil)
            },
            onConfigurationChanged: { [weak self] in
                self?.automation.updateBackgroundActivity()
                self?.startDisplayRestoreWatchdogIfNeeded()
            }
        )
        startDisplayRestoreWatchdogIfNeeded()
        indexSpotlightActionsIfNeeded()
        DispatchQueue.global(qos: .utility).async { ArchivePreviewCache.cleanExpired() }

        statuses.onChange = { [weak self] in
            DispatchQueue.main.async {
                self?.automation.updateBackgroundActivity()
                self?.startDisplayRestoreWatchdogIfNeeded()
                self?.menuBar.rebuildMenu()
            }
        }
        automation.onChange = { [weak self] in
            DispatchQueue.main.async {
                self?.menuBar.refreshAfterDisplayChange()
            }
        }
        recovery.onCountdownTick = { [weak self] in
            DispatchQueue.main.async {
                self?.menuBar.rebuildMenu()
            }
        }

        let previousExitWasAbnormal = (try? store.markApplicationStarted()) ?? false
        if previousExitWasAbnormal {
            AppLogger.shared.error("检测到上次异常退出；本地诊断信息可在设置中导出。")
        }
        if store.backgroundTasksAllowed {
            startBackgroundServices()
        } else {
            showOnboarding()
        }
        if let recoveryNotice = store.recoveryNotice {
            AppLogger.shared.error(recoveryNotice)
        }
        AppLogger.shared.info("Mac助手已启动")
    }

    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self)
        automation?.stop()
        if let disconnect {
            disconnect.operationQueue.sync {
                if hasDisplayBackgroundWork() {
                    disconnect.restoreDefaultDisplayState(store: store, reason: "应用退出")
                }
            }
        }
        clipboard?.stop()
        try? store.markApplicationStoppedCleanly()
        AppLogger.shared.info("Mac助手已退出")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !AppRuntime.isSecondaryInstance else {
            terminateSecondaryInstanceSoon()
            return false
        }

        menuBar.openSystemOverview()
        return false
    }

    private func showOnboarding() {
        let controller = OnboardingWindowController(store: store) { [weak self] in
            guard let self else { return }
            self.onboardingWindowController = nil
            self.startBackgroundServices()
            self.menuBar.openSystemOverview()
        }
        onboardingWindowController = controller
        controller.show()
    }

    private func startBackgroundServices() {
        guard !backgroundServicesStarted, store.backgroundTasksAllowed else { return }
        backgroundServicesStarted = true
        automation.start()
        clipboard.start()
        if store.displayAutomationAllowed {
            recovery.recoverPendingOnLaunch()
        }
        startDisplayRestoreWatchdogIfNeeded()
    }

    @objc private func handleOpenSettingsNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.menuBar.openSettingsWindow()
        }
    }

    @objc private func handleOpenFilesNotification(_ notification: Notification) {
        let paths = notification.userInfo?["paths"] as? [String] ?? []
        for path in paths {
            openArchiveBrowser(URL(fileURLWithPath: path))
        }
    }

    @objc private func handleOpenURLNotification(_ notification: Notification) {
        guard let urlString = notification.userInfo?["url"] as? String,
              let url = URL(string: urlString) else {
            return
        }
        handleURL(url)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !AppRuntime.isSecondaryInstance else {
            forwardOpenURLsToExistingInstance(urls)
            terminateSecondaryInstanceSoon()
            return
        }

        for url in urls {
            if url.isFileURL {
                openArchiveBrowser(url)
            } else {
                handleURL(url)
            }
        }
    }

    func application(_ application: NSApplication, willContinueUserActivityWithType userActivityType: String) -> Bool {
        userActivityType == CSSearchableItemActionType
    }

    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard !AppRuntime.isSecondaryInstance else {
            terminateSecondaryInstanceSoon()
            return false
        }

        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String else {
            return false
        }

        if let tool = DeveloperTool.spotlight(identifier) {
            DispatchQueue.main.async { [weak self] in self?.menuBar.openSettings(page: .developer, tool: tool) }
            return true
        }
        switch identifier {
        case SpotlightActionIdentifier.portManagement:
            DispatchQueue.main.async { [weak self] in
                self?.menuBar.openPortManagement()
            }
            return true
        default:
            return false
        }
    }

    private func handleURL(_ url: URL) {
        guard url.scheme == "macassistant" else {
            return
        }

        if url.host == "open",
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let page = components.queryItems?.first(where: { $0.name == "page" })?.value {
            if let route = ControlCenterRoute.deepLink(page) {
                let port = components.queryItems?.first(where: { $0.name == "port" })?.value.flatMap(ControlCenterRoute.portNumber)
                let id = components.queryItems?.first(where: { $0.name == "tool" })?.value
                let tool = route == .developer ? DeveloperTool.all.first { $0.id == id } : nil
                menuBar.openSettings(page: route, port: route == .ports ? port : nil, tool: tool)
            }
            return
        }

        handleContextMenuActionURL(url)
    }

    private func openArchiveBrowser(_ url: URL) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            do {
                let password: String?
                switch try self.passwordPreflight(for: url) {
                case .notRequired:
                    password = nil
                case .provided(let value):
                    password = value
                case .cancelled:
                    return
                }
                let controller = try ArchiveBrowserWindowController(archiveURL: url, password: password)
                self.archiveWindows.append(controller)
                controller.window?.delegate = self
                controller.show()
            } catch {
                self.showArchiveOpenError(error)
            }
        }
    }

    private func indexSpotlightActionsIfNeeded() {
        guard !didIndexSpotlightActions else {
            return
        }
        didIndexSpotlightActions = true
        spotlightIndexer.indexActions()
    }

    private func startDisplayRestoreWatchdogIfNeeded() {
        guard !didStartDisplayRestoreWatchdog, hasDisplayBackgroundWork() else {
            return
        }
        didStartDisplayRestoreWatchdog = true
        startDisplayRestoreWatchdog()
    }

    private func hasDisplayBackgroundWork() -> Bool {
        let hasDesiredClose = store.profiles.contains {
            $0.enabled && $0.disconnect.enabled && $0.disconnect.allowSoftDisconnect
        }
        return DisplayBackgroundWorkPolicy.shouldMonitor(
            displayAutomationAllowed: store.displayAutomationAllowed,
            hasDesiredClose: hasDesiredClose,
            hasPendingReconnect: !store.pendingReconnects.isEmpty,
            hasAppDisconnectedDisplays: !store.state.appDisconnectedDisplayIDs.isEmpty
        )
    }

    private func showArchiveOpenError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "无法打开压缩包"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func registerArchiveDocumentHandlers() {
        SystemCapabilities.registerArchiveDocumentHandlers()
    }

    private func handleContextMenuActionURL(_ url: URL) {
        guard url.scheme == "macassistant",
              url.host == "context-menu",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let payload = components.queryItems?.first(where: { $0.name == "payload" })?.value,
              let signature = components.queryItems?.first(where: { $0.name == "signature" })?.value else {
            AppLogger.shared.error("拒绝缺少签名的 Finder 请求。")
            return
        }
        let menu = store.contextMenu
        guard menu.enabled else { return }
        let shortcuts = menu.shortcuts ?? []
        let extras = menu.fileToolsEnabled == false ? [] : FinderTool.allCases.map(\.rawValue)
        let request: FinderActionRequest
        do {
            let key = try BridgeCredentialFile.read(at: AppPaths.finderBridgeCredentialURL)
            request = try FinderActionCodec.verify(
                payload: payload,
                signature: signature,
                keyData: key,
                allowedActions: Set(ContextMenuItemID.allCases.map(\.rawValue) + extras + shortcuts.map(\.action))
            )
        } catch {
            AppLogger.shared.error("拒绝无效 Finder 请求：\(error.localizedDescription)")
            return
        }
        guard shouldHandleContextMenuRequest(request.id.uuidString) else { return }
        let urls = request.paths.map { URL(fileURLWithPath: $0) }
        if let tool = FinderTool(rawValue: request.action) { FileTools.run(tool, urls: urls); return }
        if let shortcut = shortcuts.first(where: { $0.action == request.action }) { FileTools.run(shortcut, urls: urls); return }
        guard let itemID = ContextMenuItemID(rawValue: request.action) else { return }
        if requiresDestructiveConfirmation(itemID), !confirmDestructiveFinderAction(itemID: itemID, urls: urls) {
            AppLogger.shared.info("用户取消了需二次确认的 Finder 动作：\(request.action)")
            return
        }
        performContextMenuAction(itemID: itemID, rawAction: request.action, urls: urls)
    }

    private func shouldHandleContextMenuRequest(_ requestID: String?) -> Bool {
        guard let requestID, !requestID.isEmpty else { return false }

        let now = Date()
        handledContextMenuRequestIDs = handledContextMenuRequestIDs.filter { now.timeIntervalSince($0.value) < 30 }
        guard handledContextMenuRequestIDs[requestID] == nil else {
            AppLogger.shared.info("忽略重复右键菜单动作：\(requestID)")
            return false
        }

        handledContextMenuRequestIDs[requestID] = now
        return true
    }

    private func requiresDestructiveConfirmation(_ itemID: ContextMenuItemID) -> Bool {
        itemID == .smartExtractAndDelete || itemID == .extractToArchiveNameAndDelete
    }

    private func confirmDestructiveFinderAction(itemID: ContextMenuItemID, urls: [URL]) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认执行“\(itemID.title)”？"
        alert.informativeText = "成功解压后将删除原压缩文件。即将处理 \(urls.count) 项，此操作需要再次确认。"
        alert.addSafeConfirmation("继续")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func performContextMenuAction(itemID: ContextMenuItemID, rawAction: String, urls: [URL]) {
        if itemID == .compressCustom {
            showCompressionOptions(urls: urls)
            return
        }

        let archivePasswords: [String: String]
        do {
            guard let passwords = try passwordsIfRequired(itemID: itemID, urls: urls) else {
                return
            }
            archivePasswords = passwords
        } catch {
            showArchivePasswordError(error)
            return
        }

        let taskID = UUID()
        let archiveCancellation = itemID.isArchiveAction ? ArchiveCancellationToken() : nil
        if itemID.isArchiveAction {
            ArchiveTaskCenter.shared.begin(taskID, title: itemID.title + " · " + (urls.first?.lastPathComponent ?? ""),
                cancel: { archiveCancellation?.cancel() }) { [weak self] in
                    self?.performContextMenuAction(itemID: itemID, rawAction: rawAction, urls: urls)
                }
            showArchiveProgress(
                taskID: taskID, title: itemID.title,
                detail: "准备处理 \(max(urls.count, 1)) 项",
                cancellation: archiveCancellation
            )
        }
        let resultURL = archiveResultLocation(itemID: itemID, urls: urls)

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let executor = ContextMenuActionExecutor(progressHandler: { [weak self] progress in
                    DispatchQueue.main.async {
                        self?.updateArchiveProgress(progress, taskID: taskID)
                    }
                }, archivePasswords: archivePasswords, archiveCancellation: archiveCancellation)
                let targetApplication = self.store.contextMenu.item(for: itemID)?.targetApplication
                try executor.perform(itemID: itemID, urls: urls, targetApplication: targetApplication)
                AppLogger.shared.info("右键菜单动作执行成功：\(rawAction)")
                DispatchQueue.main.async {
                    MacAssistantNotifier.notify(title: "\(itemID.title)完成", message: self.archiveSuccessMessage(itemID: itemID, count: urls.count, resultURL: resultURL))
                }
                if itemID.isArchiveAction {
                    DispatchQueue.main.async { [weak self] in
                        self?.showArchiveSuccess(taskID: taskID, itemID: itemID, count: urls.count, resultURL: resultURL)
                    }
                }
            } catch ArchiveEngineError.cancelled {
                DispatchQueue.main.async { [weak self] in
                    ArchiveTaskCenter.shared.finish(taskID, error: "已取消")
                    self?.progressWindows[taskID]?.showCancelled()
                }
            } catch {
                AppLogger.shared.error("右键菜单动作执行失败：\(rawAction)：\(error.localizedDescription)")
                DispatchQueue.main.async {
                    MacAssistantNotifier.notify(title: "\(itemID.title)失败", message: error.localizedDescription)
                }
                if itemID.isArchiveAction {
                    DispatchQueue.main.async { [weak self] in
                        ArchiveTaskCenter.shared.finish(taskID, error: error.localizedDescription)
                    self?.progressWindows[taskID]?.showError(detail: error.localizedDescription)
                    }
                } else {
                    NSSound.beep()
                }
            }
        }
    }

    private func showCompressionOptions(urls: [URL]) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let optionsID = UUID()
            let controller = ArchiveCompressionOptionsWindowController(
                urls: urls,
                config: self.store.archive,
                completion: { [weak self] options in
                    self?.compressionWindows[optionsID] = nil
                    self?.performCustomCompression(urls: urls, options: options)
                },
                onCancel: { [weak self] in
                    self?.compressionWindows[optionsID] = nil
                }
            )
            self.compressionWindows[optionsID] = controller
            controller.show()
        }
    }

    private func performCustomCompression(urls: [URL], options: ArchiveCompressionOptions) {
        let cancellation = ArchiveCancellationToken()
        let taskID = UUID()
        ArchiveTaskCenter.shared.begin(taskID, title: "压缩 · " + (urls.first?.lastPathComponent ?? ""),
            cancel: { cancellation.cancel() }) { [weak self] in self?.showCompressionOptions(urls: urls) }
        showArchiveProgress(taskID: taskID, title: "压缩", detail: "准备处理 \(max(urls.count, 1)) 项", cancellation: cancellation)
        let resultURL = urls.first?.deletingLastPathComponent()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let executor = ArchiveActionExecutor(progressHandler: { [weak self] progress in
                    DispatchQueue.main.async {
                        self?.updateArchiveProgress(progress, taskID: taskID)
                    }
                }, cancellation: cancellation)
                try executor.compress(urls: urls, options: options)
                DispatchQueue.main.async { [weak self] in
                    ArchiveTaskCenter.shared.finish(taskID, location: resultURL)
                    self?.progressWindows[taskID]?.showSuccess(detail: "压缩已完成，共处理 \(urls.count) 项", resultURL: resultURL)
                }
            } catch ArchiveEngineError.cancelled {
                DispatchQueue.main.async { [weak self] in
                    ArchiveTaskCenter.shared.finish(taskID, error: "已取消")
                    self?.progressWindows[taskID]?.showCancelled()
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    ArchiveTaskCenter.shared.finish(taskID, error: error.localizedDescription)
                    self?.progressWindows[taskID]?.showError(detail: error.localizedDescription)
                }
            }
        }
    }

    private func showArchiveProgress(taskID: UUID, title: String, detail: String, cancellation: ArchiveCancellationToken?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let controller = ContextMenuProgressWindowController()
            controller.window?.delegate = self
            self.progressWindows[taskID] = controller
            controller.showRunning(title: title, detail: detail, onCancel: cancellation.map { token in
                { token.cancel() }
            })
        }
    }

    private func updateArchiveProgress(_ progress: ArchiveActionExecutor.Progress, taskID: UUID) {
        let detail = progress.total > 1
            ? "\(progress.message)（\(progress.current)/\(progress.total)）"
            : progress.message
        ArchiveTaskCenter.shared.update(taskID, detail, fraction: progress.fractionCompleted)
        progressWindows[taskID]?.update(detail: detail, fractionCompleted: progress.fractionCompleted)
    }

    private func showArchiveSuccess(taskID: UUID, itemID: ContextMenuItemID, count: Int, resultURL: URL?) {
        ArchiveTaskCenter.shared.finish(taskID, location: resultURL)
        progressWindows[taskID]?.showSuccess(
            detail: "\(itemID.title) 已完成，共处理 \(max(count, 1)) 项",
            resultURL: resultURL,
            autoClose: itemID.isExtractionAction ? store.archive.autoCloseProgressWindowAfterExtraction : nil
        )
    }

    private func archiveSuccessMessage(itemID: ContextMenuItemID, count: Int, resultURL: URL?) -> String {
        let location = resultURL.map { "，位置：\($0.path)" } ?? ""
        return "共处理 \(max(count, 1)) 项\(location)"
    }

    private func archiveResultLocation(itemID: ContextMenuItemID, urls: [URL]) -> URL? {
        guard itemID.isArchiveAction else {
            return nil
        }
        switch itemID {
        case .smartExtract, .smartExtractAndDelete, .extractHere, .extractToArchiveName, .extractToArchiveNameAndDelete,
             .compressZip, .compressTar, .compressTarGzip, .compressTarBzip2,
             .compressTarXz, .compressGzip, .compressBzip2, .compressXz,
             .compressSevenZip, .compressRar:
            return urls.first?.deletingLastPathComponent()
        case .compressCustom:
            return urls.first?.deletingLastPathComponent()
        case .createFolder, .copyPath, .open, .openWithIDEA, .openWithTypora,
             .openWithVSCode, .openInTerminal, .openInWarp, .newFile, .newTextFile, .newMarkdownFile,
             .newJSONFile, .newHTMLFile, .newWordFile, .newExcelFile,
             .newPowerPointFile, .archive:
            return nil
        }
    }

    private func passwordsIfRequired(itemID: ContextMenuItemID, urls: [URL]) throws -> [String: String]? {
        guard itemID.requiresArchivePasswordPreflight else {
            return [:]
        }

        var passwords: [String: String] = [:]
        for url in urls {
            switch try passwordPreflight(for: url) {
            case .notRequired:
                continue
            case .provided(let password):
                passwords[url.standardizedFileURL.path] = password
            case .cancelled:
                return nil
            }
        }
        return passwords
    }

    private func passwordPreflight(for url: URL) throws -> ArchivePasswordPreflightResult {
        let service = try ArchiveBrowserService(archiveURL: url)
        guard try service.requiresPassword() else {
            return .notRequired
        }
        guard let password = try ArchivePasswordPrompt.requestPassword(for: url, validator: { password in
            try service.validatePassword(password)
        }) else {
            return .cancelled
        }
        return .provided(password)
    }

    private func showArchivePasswordError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "无法处理压缩包"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func terminateSecondaryInstanceSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            NSApp.terminate(nil)
        }
    }
}

private enum ArchivePasswordPreflightResult {
    case notRequired
    case provided(String)
    case cancelled
}

private extension ContextMenuItemID {
    var isExtractionAction: Bool {
        switch self {
        case .smartExtract, .smartExtractAndDelete, .extractHere, .extractToArchiveName, .extractToArchiveNameAndDelete:
            return true
        default:
            return false
        }
    }

    var requiresArchivePasswordPreflight: Bool {
        switch self {
        case .smartExtract, .smartExtractAndDelete, .extractHere, .extractToArchiveName, .extractToArchiveNameAndDelete:
            return true
        case .createFolder, .copyPath, .open, .openWithIDEA, .openWithTypora, .openWithVSCode, .openInTerminal, .openInWarp, .newFile, .newTextFile, .newMarkdownFile, .newJSONFile, .newHTMLFile, .newWordFile, .newExcelFile, .newPowerPointFile, .archive, .compressCustom, .compressZip, .compressTar, .compressTarGzip, .compressTarBzip2, .compressTarXz, .compressGzip, .compressBzip2, .compressXz, .compressSevenZip, .compressRar:
            return false
        }
    }
}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        archiveWindows.removeAll { $0.window === window }
        progressWindows = progressWindows.filter { $0.value.window !== window }
    }
}

private let singleInstanceLock: SingleInstanceLock?
do {
    if let acquiredLock = try SingleInstanceLock.acquire() {
        singleInstanceLock = acquiredLock
        AppRuntime.isSecondaryInstance = false
    } else {
        singleInstanceLock = nil
        AppRuntime.isSecondaryInstance = true
    }
} catch {
    singleInstanceLock = nil
    AppRuntime.isSecondaryInstance = false
    fputs("无法创建单实例锁：\(error.localizedDescription)\n", stderr)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
