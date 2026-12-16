import AppKit
import UniformTypeIdentifiers
import ApplicationServices
import Foundation
import ImageIO
import MacToolCore

extension Notification.Name {
    static let clipboardHistoryDidChange = Notification.Name("com.fusheng.mac-tool.clipboardHistoryDidChange")
}

enum ClipboardPasteMode {
    case formatted
    case plainText
}

struct ClipboardChangeTracker {
    private(set) var lastChangeCount: Int

    init(changeCount: Int) {
        lastChangeCount = changeCount
    }

    mutating func reset(to changeCount: Int) {
        lastChangeCount = changeCount
    }

    mutating func consumeChange(_ changeCount: Int) -> Bool {
        guard changeCount != lastChangeCount else { return false }
        lastChangeCount = changeCount
        return true
    }
}

struct ClipboardSourceAttributionTracker {
    private(set) var activeProcessIdentifier: pid_t?

    mutating func reset(to processIdentifier: pid_t?) {
        activeProcessIdentifier = processIdentifier
    }

    mutating func activate(_ processIdentifier: pid_t?) -> pid_t? {
        let previous = activeProcessIdentifier
        activeProcessIdentifier = processIdentifier
        return previous
    }
}

@MainActor
final class ClipboardHistoryController {
    private let store: ProfileStore
    private let historyStore: ClipboardHistoryStore
    private let processingQueue = DispatchQueue(label: "com.fusheng.mac-tool.clipboard.processing", qos: .utility)
    private let pasteboard: NSPasteboard
    private var timer: Timer?
    private var changeTracker: ClipboardChangeTracker
    private var monitoringGeneration = 0
    private var hasLoadedHistory = false
    private var historyLimits: (maxCount: Int, days: Int, bytes: Int64)?
    private var resumeTimer: Timer?
    var queue: [UUID] = []
    private var deleted: ClipboardHistoryItem?
    private var deletionGeneration = 0
    private var recordingWarning: String?
    var canUndoDelete: Bool { deleted != nil }
    var onResume: (() -> Void)?

    private(set) var isLoadingHistory = false
    private var historyLoadCompletions: [() -> Void] = []
    private var hotKeyManager: GlobalHotKeyManager?
    private var targetApplication: NSRunningApplication?
    private var lastExternalApp: NSRunningApplication?
    private var wasPaused = false
    private var windowController: ClipboardHistoryWindowController?
    private var sourceAttributionTracker = ClipboardSourceAttributionTracker()
    private var applicationActivationObserver: NSObjectProtocol?

    private(set) var history: [ClipboardHistoryItem] = [] {
        didSet {
            cachedStorageSize = nil
            windowController?.reload()
            NotificationCenter.default.post(name: .clipboardHistoryDidChange, object: self)
        }
    }

    var recordingStatus: String {
        if !store.clipboard.enabled { return "记录已关闭" }
        if historyStore.initializationError != nil { return "存储不可用" }
        if store.clipboard.recordingPaused { return "已暂停记录" }
        if !store.backgroundTasksAllowed { return "等待授权" }
        return recordingWarning ?? "正在记录"
    }

    var configuration: ClipboardConfig {
        store.clipboard
    }

    private struct CapturedPasteboardItem {
        let sourceApplicationName: String
        let sourceBundleIdentifier: String
        let plainText: String
        let storedTypes: [ClipboardStoredType]
    }

    init(store: ProfileStore, historyStore: ClipboardHistoryStore? = nil, pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        self.store = store
        self.historyStore = historyStore ?? ClipboardHistoryStore(openingQueue: processingQueue)
        self.changeTracker = ClipboardChangeTracker(changeCount: pasteboard.changeCount)
        if historyStore == nil {
            processingQueue.async { [weak self] in
                DispatchQueue.main.async {
                    guard let self, !self.isLoadingHistory else { return }
                    NotificationCenter.default.post(name: .clipboardHistoryDidChange, object: self)
                }
            }
        }
    }

    func start() {
        stop()
        let generation = monitoringGeneration
        wasPaused = store.clipboard.recordingPaused
        guard store.backgroundTasksAllowed, store.clipboard.enabled else {
            hotKeyManager?.unregister()
            return
        }
        configureHotKey()
        startSourceApplicationTracking()
        loadHistoryIfNeeded { [weak self] in
            guard let self, self.monitoringGeneration == generation, self.store.backgroundTasksAllowed, self.store.clipboard.enabled else { return }
            self.synchronizePasteboardBaseline()
            self.scheduleClipboardTimer()
        }
    }

    private func scheduleClipboardTimer() {
        timer?.invalidate()
        timer = nil
        resumeTimer?.invalidate()
        if store.clipboard.recordingPaused, let end = store.clipboard.pauseUntil {
            let resume = MainRunLoopTimer.make(timeInterval: max(0.05, end.timeIntervalSinceNow), repeats: false) { [weak self] _ in
                guard let self, self.store.clipboard.pauseUntil == end else { return }
                do {
                    try self.store.updateConfig { $0.clipboard.recordingPaused = false; $0.clipboard.pauseUntil = nil }
                    self.updateConfiguration()
                    self.onResume?()
                } catch { MacDialog.message("恢复记录失败", error.localizedDescription) }
            }
            resume.fireDate = end
            resumeTimer = resume
            RunLoop.main.add(resume, forMode: .common)
        }
        guard !store.clipboard.recordingPaused else { return }
        let interval = TimeInterval(ClipboardConfig.normalizedPollIntervalMilliseconds(store.clipboard.pollIntervalMilliseconds)) / 1000
        let timer = MainRunLoopTimer.make(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, self.pasteboard.changeCount != self.changeTracker.lastChangeCount else { return }
            self.pollPasteboard(sourceApp: self.trackedSourceApplication())
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        resumeTimer?.invalidate()
        monitoringGeneration &+= 1
        timer?.invalidate()
        timer = nil
        hotKeyManager?.unregister()
        stopSourceApplicationTracking()
    }

    func updateConfiguration() {
        resumeTimer?.invalidate()
        monitoringGeneration &+= 1
        let generation = monitoringGeneration
        windowController?.reload()
        let wasRecording = timer != nil && !wasPaused
        wasPaused = store.clipboard.recordingPaused
        hotKeyManager?.unregister()
        timer?.invalidate()
        timer = nil
        guard store.backgroundTasksAllowed, store.clipboard.enabled else {
            stopSourceApplicationTracking()
            return
        }
        configureHotKey()
        startSourceApplicationTracking()
        loadHistoryIfNeeded { [weak self] in
            guard let self, self.monitoringGeneration == generation, self.store.backgroundTasksAllowed, self.store.clipboard.enabled else { return }
            let config = self.store.clipboard
            if self.historyLimits?.maxCount != config.maxHistoryCount || self.historyLimits?.days != config.retentionDays || self.historyLimits?.bytes != config.historyBytes {
                self.reloadHistoryFromStore()
            }
            if !wasRecording {
                self.synchronizePasteboardBaseline()
            }
            self.scheduleClipboardTimer()
        }
    }

    private func synchronizePasteboardBaseline() {
        changeTracker.reset(to: pasteboard.changeCount)
    }

    func showHistoryPanel() {
        if let app = NSWorkspace.shared.frontmostApplication,
           app.bundleIdentifier != Bundle.main.bundleIdentifier {
            targetApplication = app
        } else {
            targetApplication = lastExternalApp
        }
        if windowController == nil {
            windowController = ClipboardHistoryWindowController(controller: self)
        }
        windowController?.showPanel()
        loadHistoryIfNeeded()
    }

    func paste(_ item: ClipboardHistoryItem, mode: ClipboardPasteMode) {
        guard writeToPasteboard(item, mode: mode) else { return }
        let writtenChange = pasteboard.changeCount
        if windowController?.window?.isVisible == true, let current = NSWorkspace.shared.frontmostApplication,
           current.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            targetApplication = current
        }
        windowController?.hideIfNeededAfterPaste()
        guard pasteboard.name == .general, let app = targetApplication, !app.isTerminated else { return }
        // A second copy or paste supersedes this pending keystroke.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, self.pasteboard.changeCount == writtenChange, !app.isTerminated else { return }
            app.activate(options: [.activateIgnoringOtherApps])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                if app.isActive && self.pasteboard.changeCount == writtenChange { self.sendPasteShortcut() }
            }
        }
    }

    @discardableResult
    func copyBackToPasteboard(_ item: ClipboardHistoryItem, mode: ClipboardPasteMode) -> Bool {
        writeToPasteboard(item, mode: mode)
    }

    private func writeToPasteboard(_ item: ClipboardHistoryItem, mode: ClipboardPasteMode) -> Bool {
        // Resolve lazy blobs first. A stale record must not clear the user's current copy.
        let objects: [NSPasteboardItem]
        switch mode {
        case .formatted:
            objects = pasteboardItems(for: item)
        case .plainText:
            let text = NSPasteboardItem()
            objects = !item.plainText.isEmpty && text.setString(item.plainText, forType: .string) ? [text] : []
        }
        guard !objects.isEmpty, objects.allSatisfy({ !$0.types.isEmpty }) else {
            if pasteboard.name == .general { NSSound.beep() }
            return false
        }
        pasteboard.clearContents()
        let success = pasteboard.writeObjects(objects)
        changeTracker.reset(to: pasteboard.changeCount)
        if !success { AppLogger.shared.error("未能写入剪贴板，已取消自动粘贴") }
        return success
    }

    func delete(_ item: ClipboardHistoryItem) {
        discardUndo()
        let generation = deletionGeneration
        processingQueue.async { [weak self] in
            guard let self else { return }
            do {
                var snapshot = item
                snapshot.storedTypes = (try? self.historyStore.loadStoredTypes(itemID: item.id)) ?? []
                let newHistory = try self.historyStore.delete(item.id)
                DispatchQueue.main.async { [snapshot] in
                    self.history = newHistory
                    guard self.deletionGeneration == generation, !snapshot.storedTypes.isEmpty else { return }
                    self.deleted = snapshot
                    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                        if self?.deletionGeneration == generation { self?.discardUndo() }
                    }
                }
            } catch { DispatchQueue.main.async { MacDialog.message("删除失败", error.localizedDescription) } }
        }
    }

    private func discardUndo() { deleted = nil; deletionGeneration &+= 1 }

    func undoDelete() {
        guard var item = deleted else { return }
        discardUndo()
        item.createdAt = Date()
        addRecord(item)
    }

    func addRecord(_ item: ClipboardHistoryItem) {
        let config = store.clipboard
        updateHistoryFromStore { try $0.insert(item, maxHistoryCount: config.maxHistoryCount, retentionDays: config.retentionDays, byteLimit: config.historyBytes) }
    }

    func annotate(_ item: ClipboardHistoryItem, group: String) {
        updateHistoryFromStore { try $0.annotate(item.id, group: group) }
    }

    func recognize(_ item: ClipboardHistoryItem, interactive: Bool = true) {
        processingQueue.async { [weak self] in
            guard let self else { return }
            do {
                guard let data = ClipboardActions.image(try self.historyStore.loadStoredTypes(itemID: item.id)) else { throw CocoaError(.fileReadCorruptFile) }
                let text = try ClipboardActions.recognize(data)
                let loaded = try self.historyStore.annotate(item.id, text: text)
                DispatchQueue.main.async {
                    self.history = loaded
                    if interactive { MacDialog.showReport("图片文字", text.isEmpty ? "未识别到文字" : text) }
                }
            } catch { if interactive { DispatchQueue.main.async { MacDialog.message("无法识别文字", error.localizedDescription) } } }
        }
    }

    func saveImage(_ item: ClipboardHistoryItem) {
        guard let i = MacDialog.choose("图片副本", options: ["PNG", "JPEG · 82%", "JPEG · 55%", "WebP · 82%（需要 cwebp）"]) else { return }
        let panel = NSSavePanel()
        let ext = ["png","jpg","jpg","webp"][i]
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .image]
        panel.nameFieldStringValue = "图片." + ext
        guard panel.runModal() == .OK, let url = panel.url else { return }
        processingQueue.async { [historyStore] in
            do {
                guard let data = ClipboardActions.image(try historyStore.loadStoredTypes(itemID: item.id)) else { throw CocoaError(.fileReadCorruptFile) }
                try FileTools.convert(data, to: url, quality: i == 2 ? 0.55 : 0.82)
            } catch { DispatchQueue.main.async { MacDialog.message("无法保存，请使用新文件名", error.localizedDescription) } }
        }
    }

    func pasteQueue() {
        let ids = queue
        queue.removeAll()
        guard let app = targetApplication ?? lastExternalApp, !app.isTerminated, AXIsProcessTrusted() else {
            queue = ids
            MacDialog.message("无法连续粘贴", "请确认已授权辅助功能，并从目标应用唤出剪贴板。")
            return
        }
        windowController?.window?.orderOut(nil)
        app.activate(options: [.activateIgnoringOtherApps])
        func next(_ remaining: ArraySlice<UUID>, _ expected: Int) {
            guard let id = remaining.first else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, app.isActive, self.pasteboard.changeCount == expected,
                      let item = self.history.first(where: { $0.id == id }),
                      self.writeToPasteboard(item, mode: .formatted) else { return }
                self.sendPasteShortcut()
                next(remaining.dropFirst(), self.pasteboard.changeCount)
            }
        }
        next(ids[...], pasteboard.changeCount)
    }

    func toggleFavorite(_ item: ClipboardHistoryItem) {
        updateHistoryFromStore { try $0.toggleFavorite(item.id) }
    }

    func clearUnfavorited() {
        discardUndo()
        updateHistoryFromStore { try $0.clearUnfavorited() }
    }

    func clearAll() {
        discardUndo()
        queue.removeAll()
        updateHistoryFromStore { try $0.clearAll() }
    }

    func clearItems(kind: ClipboardContentKind) {
        discardUndo()
        updateHistoryFromStore { try $0.clearItems(kind: kind) }
    }

    var unfavoritedCounts: [ClipboardContentKind: Int] {
        var result: [ClipboardContentKind: Int] = [:]
        for item in history where !item.isFavorite { result[contentKind(for: item), default: 0] += 1 }
        return result
    }

    func searchHistory(
        _ query: String,
        applicationKey: String? = nil,
        favoritesOnly: Bool = false,
        limit: Int? = nil
    ) -> [ClipboardHistoryItem] {
        ClipboardHistoryStore.matching(history, query: query,
            filter: ClipboardHistorySearchFilter(applicationKey: applicationKey, favoritesOnly: favoritesOnly),
            limit: limit ?? history.count)
    }

    var encryptionStatus: String { historyStore.encryptionStatus }
    private var cachedStorageSize: (time: TimeInterval, bytes: Int64)?
    private var sizeCallbacks: [@MainActor (Int64) -> Void] = []

    func requestStorageSize(_ completion: @escaping @MainActor (Int64) -> Void) {
        if let cachedStorageSize, ProcessInfo.processInfo.systemUptime - cachedStorageSize.time < 30 {
            completion(cachedStorageSize.bytes)
            return
        }
        sizeCallbacks.append(completion)
        guard sizeCallbacks.count == 1 else { return }
        DispatchQueue.global(qos: .utility).async { [weak self, historyStore] in
            let bytes = historyStore.storageSize()
            DispatchQueue.main.async {
                guard let self else { return }
                self.cachedStorageSize = (ProcessInfo.processInfo.systemUptime, bytes)
                let callbacks = self.sizeCallbacks
                self.sizeCallbacks.removeAll()
                callbacks.forEach { $0(bytes) }
            }
        }
    }

    var dataLocation: String { AppPaths.clipboardDirectory.path }

    func repairStorage(clearHistory: Bool, completion: @escaping @MainActor (Error?) -> Void) {
        let maxCount = store.clipboard.maxHistoryCount
        if clearHistory { discardUndo() }
        let byteLimit = store.clipboard.historyBytes
        let days = store.clipboard.retentionDays
        processingQueue.async { [weak self] in
            guard let self else { return }
            let result = Result { () throws -> [ClipboardHistoryItem] in
                if clearHistory {
                    try self.historyStore.clearUndecryptableHistory()
                    return []
                }
                try self.historyStore.retryKeyAccess()
                return try self.historyStore.loadHistory(maxHistoryCount: maxCount, retentionDays: days, byteLimit: byteLimit)
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let items):
                    self.hasLoadedHistory = true
                    self.historyLimits = (maxCount, days, byteLimit)
                    self.history = items
                    completion(nil)
                case .failure(let error):
                    AppLogger.shared.error("剪贴板存储操作失败：\(error.localizedDescription)")
                    completion(error)
                }
            }
        }
    }

    func panelDidClose() {
        processingQueue.async { [historyStore] in historyStore.clearThumbnailCache() }
    }

    func storedTypes(for item: ClipboardHistoryItem) -> [ClipboardStoredType] {
        do {
            let storedTypes = try historyStore.loadStoredTypes(itemID: item.id)
            return storedTypes.isEmpty ? item.storedTypes : storedTypes
        } catch {
            AppLogger.shared.error("剪贴板内容读取失败：\(error.localizedDescription)")
            return item.storedTypes
        }
    }

    private func pasteboardItems(for item: ClipboardHistoryItem) -> [NSPasteboardItem] {
        Dictionary(grouping: storedTypes(for: item), by: \.itemIndex)
            .sorted { $0.key < $1.key }
            .map { _, storedTypes in
                let pasteboardItem = NSPasteboardItem()
                for storedType in storedTypes {
                    pasteboardItem.setData(storedType.data, forType: NSPasteboard.PasteboardType(storedType.type))
                }
                return pasteboardItem
            }
    }

    func thumbnailURL(for item: ClipboardHistoryItem) -> URL? {
        historyStore.thumbnailURL(for: item)
    }

    func ensureThumbnail(for item: ClipboardHistoryItem, completion: @escaping @MainActor (UUID, URL?) -> Void) {
        processingQueue.async { [weak self] in
            guard let self else { return }
            let url: URL?
            do {
                url = try self.historyStore.ensureThumbnail(for: item.id)
            } catch {
                AppLogger.shared.error("剪贴板缩略图生成失败：\(error.localizedDescription)")
                url = nil
            }
            DispatchQueue.main.async {
                completion(item.id, url)
            }
        }
    }

    private func configureHotKey() {
        guard store.clipboard.hotKeyEnabled else {
            hotKeyManager?.unregister()
            return
        }
        if hotKeyManager == nil {
            hotKeyManager = GlobalHotKeyManager { [weak self] in
                self?.showHistoryPanel()
            }
        }
        hotKeyManager?.register(store.clipboard.hotKey)
    }

    private func pollPasteboard(sourceApp: NSRunningApplication?) {
        guard store.backgroundTasksAllowed, store.clipboard.enabled, historyStore.initializationError == nil,
              pasteboard.changeCount != changeTracker.lastChangeCount else { return }
        guard hasLoadedHistory else {
            loadHistoryIfNeeded()
            return
        }
        _ = changeTracker.consumeChange(pasteboard.changeCount)
        guard !store.clipboard.recordingPaused else { return }
        let resolvedSourceApp = sourceApp ?? NSWorkspace.shared.frontmostApplication
        guard shouldRecordClipboard(from: resolvedSourceApp),
              let capturedItem = capturePasteboardItem(sourceApp: resolvedSourceApp) else { return }

        let maxHistoryCount = store.clipboard.maxHistoryCount
        let retentionDays = store.clipboard.retentionDays
        let byteLimit = store.clipboard.historyBytes
        let ocr = store.clipboard.automaticOCR

        processingQueue.async { [weak self] in
            guard let self,
                  let item = self.makeHistoryItem(from: capturedItem) else { return }
            let updatedHistory: [ClipboardHistoryItem]
            do {
                updatedHistory = try self.historyStore.insert(item, maxHistoryCount: maxHistoryCount, retentionDays: retentionDays, byteLimit: byteLimit)
            } catch {
                AppLogger.shared.error("剪贴板历史写入失败：\(error.localizedDescription)")
                return
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.history = updatedHistory
                if ocr && self.contentKind(for: item) == .image { self.recognize(item, interactive: false) }
            }
        }
    }

    private func shouldRecordClipboard(from app: NSRunningApplication?) -> Bool {
        guard let bundleIdentifier = app?.bundleIdentifier,
              !bundleIdentifier.isEmpty else {
            return true
        }
        let config = store.clipboard
        return !ClipboardPrivacyPolicy.excludes(bundleIdentifier, custom: config.excludedBundleIdentifiers,
                                                skipPasswordManagers: config.excludeKnownPasswordManagers)
    }

    private func capturePasteboardItem(sourceApp: NSRunningApplication?) -> CapturedPasteboardItem? {
        guard let pasteboardItems = pasteboard.pasteboardItems, !pasteboardItems.isEmpty else { return nil }
        let typeNames = Set(pasteboardItems.flatMap { $0.types.map(\.rawValue) })
        guard !Self.containsSensitiveMarker(Array(typeNames)) else {
            AppLogger.shared.info("已跳过带敏感标记的剪贴板内容。")
            return nil
        }
        let config = store.clipboard.normalized()
        var remaining = config.recordMB * 1_048_576
        var storedTypes: [ClipboardStoredType] = []
        var skipped = false
        var strings: [String] = []
        for (index, object) in pasteboardItems.enumerated() {
            let before = storedTypes.count
            let types = object.types.sorted { lhs, rhs in
                let priority = [NSPasteboard.PasteboardType.string, .png, .fileURL]
                return (priority.firstIndex(of: lhs) ?? 3) < (priority.firstIndex(of: rhs) ?? 3)
            }
            for type in types {
                guard let data = object.data(forType: type) else { continue }
                let image = UTType(type.rawValue)?.conforms(to: .image) == true
                guard data.count <= remaining, !image || data.count <= config.imageMB * 1_048_576 else { skipped = true; continue }
                storedTypes.append(ClipboardStoredType(type: type.rawValue, data: data, itemIndex: index))
                remaining -= data.count
                if type == .string, let text = object.string(forType: type), !text.isEmpty { strings.append(text) }
            }
            if before == storedTypes.count { storedTypes.removeAll(); skipped = true; break }
        }
        recordingWarning = skipped ? (storedTypes.isEmpty ? "上条超限或不可读，未保存" : "上条超限，仅保存部分格式") : nil
        if skipped { NotificationCenter.default.post(name: .clipboardHistoryDidChange, object: self) }
        guard !storedTypes.isEmpty else { return nil }
        let plainText = strings.joined(separator: "\n")
        return CapturedPasteboardItem(
            sourceApplicationName: sourceApp?.localizedName ?? "未知应用",
            sourceBundleIdentifier: sourceApp?.bundleIdentifier ?? "",
            plainText: plainText,
            storedTypes: storedTypes
        )
    }

    nonisolated static func containsSensitiveMarker(_ rawTypes: [String]) -> Bool {
        ClipboardPrivacyPolicy.containsSensitiveMarker(rawTypes)
    }

    private func startSourceApplicationTracking() {
        sourceAttributionTracker.reset(to: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        guard applicationActivationObserver == nil else { return }
        applicationActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { self?.sourceApplicationDidActivate(pid) }
        }
    }

    private func stopSourceApplicationTracking() {
        guard let applicationActivationObserver else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(applicationActivationObserver)
        self.applicationActivationObserver = nil
        sourceAttributionTracker.reset(to: nil)
    }

    private func sourceApplicationDidActivate(_ pid: pid_t?) {
        let previousPID = sourceAttributionTracker.activate(pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let previousApplication = previousPID.flatMap(NSRunningApplication.init(processIdentifier:))
        if let previousApplication, previousApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastExternalApp = previousApplication
        }
        pollPasteboard(sourceApp: previousApplication)
    }

    private func trackedSourceApplication() -> NSRunningApplication? {
        sourceAttributionTracker.activeProcessIdentifier.flatMap(NSRunningApplication.init(processIdentifier:))
    }

    nonisolated private func makeHistoryItem(from capturedItem: CapturedPasteboardItem) -> ClipboardHistoryItem? {
        let metadata = makeMetadata(plainText: capturedItem.plainText, storedTypes: capturedItem.storedTypes)
        let preview = previewText(
            plainText: capturedItem.plainText,
            types: capturedItem.storedTypes.map(\.type),
            metadata: metadata
        )
        guard !preview.isEmpty else { return nil }

        return ClipboardHistoryItem(
            sourceApplicationName: capturedItem.sourceApplicationName,
            sourceBundleIdentifier: capturedItem.sourceBundleIdentifier,
            plainText: capturedItem.plainText,
            previewText: preview,
            storedTypes: capturedItem.storedTypes,
            metadata: metadata
        )
    }

    func contentKind(for item: ClipboardHistoryItem) -> ClipboardContentKind {
        switch item.metadata.contentType {
        case "图片":
            return .image
        case "文件":
            return .file
        case "富文本":
            return .richText
        default:
            return .text
        }
    }

    nonisolated private func previewText(plainText: String, types: [String], metadata: ClipboardContentMetadata) -> String {
        let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return String(trimmed.prefix(220))
        }
        if !metadata.fileNames.isEmpty {
            return metadata.fileNames.prefix(3).joined(separator: ", ")
        }
        if types.contains(where: { $0.contains("image") || $0.contains("tiff") || $0.contains("png") }) {
            return "图片"
        }
        if types.contains(where: { $0.contains("file-url") || $0.contains("filename") }) {
            return "文件"
        }
        return ""
    }

    nonisolated private func makeMetadata(
        plainText: String,
        storedTypes: [ClipboardStoredType]
    ) -> ClipboardContentMetadata {
        let typeNames = storedTypes.map(\.type)
        let lowercasedTypes = typeNames.map { $0.lowercased() }
        let fileURLs = extractFileURLs(from: storedTypes, plainText: plainText)
        let imageSize = imagePixelSize(from: storedTypes)
        let hasImage = imageSize != nil || lowercasedTypes.contains {
            $0.contains("image") || $0.contains("png") || $0.contains("tiff") || $0.contains("jpeg") || $0.contains("jpg") || $0.contains("heic")
        }
        let hasRichText = lowercasedTypes.contains { type in
            type.contains("rtf") || type.contains("html") || type.contains("webarchive")
        }
        let hasFiles = !fileURLs.isEmpty || lowercasedTypes.contains { $0.contains("file-url") || $0.contains("filename") }

        let contentType: String
        if hasFiles {
            contentType = "文件"
        } else if hasImage {
            contentType = "图片"
        } else if hasRichText {
            contentType = "富文本"
        } else {
            contentType = "文本"
        }

        let fileNames = fileURLs.map { $0.lastPathComponent }.filter { !$0.isEmpty }
        let sourcePaths = fileURLs.map(\.path).filter { !$0.isEmpty }
        let detailText = metadataDetail(
            contentType: contentType,
            fileNames: fileNames,
            sourcePaths: sourcePaths,
            imageSize: imageSize,
            typeNames: typeNames
        )

        return ClipboardContentMetadata(
            contentType: contentType,
            detailText: detailText,
            sourcePaths: sourcePaths,
            fileNames: fileNames,
            pasteboardTypes: typeNames,
            imagePixelWidth: imageSize?.width,
            imagePixelHeight: imageSize?.height,
            thumbnailFileName: nil,
            contentByteCount: storedTypes.reduce(0) { $0 + $1.data.count }
        )
    }

    nonisolated private func metadataDetail(
        contentType: String,
        fileNames: [String],
        sourcePaths: [String],
        imageSize: (width: Int, height: Int)?,
        typeNames: [String]
    ) -> String {
        var parts: [String] = [contentType]
        if let imageSize {
            parts.append("\(imageSize.width)x\(imageSize.height)")
        }
        if !fileNames.isEmpty {
            let countText = fileNames.count == 1 ? fileNames[0] : "\(fileNames.count) 个文件"
            parts.append(countText)
        }
        if let firstPath = sourcePaths.first {
            parts.append(firstPath)
        } else if let firstType = typeNames.first {
            parts.append(friendlyPasteboardType(firstType))
        }
        return parts.joined(separator: " · ")
    }

    nonisolated private func friendlyPasteboardType(_ type: String) -> String {
        switch type {
        case NSPasteboard.PasteboardType.string.rawValue:
            return "纯文本"
        case NSPasteboard.PasteboardType.rtf.rawValue:
            return "RTF"
        case NSPasteboard.PasteboardType.html.rawValue:
            return "HTML"
        case NSPasteboard.PasteboardType.png.rawValue:
            return "PNG"
        case NSPasteboard.PasteboardType.tiff.rawValue:
            return "TIFF"
        case NSPasteboard.PasteboardType.fileURL.rawValue:
            return "文件 URL"
        default:
            return type
        }
    }

    nonisolated private func extractFileURLs(from storedTypes: [ClipboardStoredType], plainText: String) -> [URL] {
        var urls: [URL] = []
        let candidateTypes = storedTypes.filter { storedType in
            let rawValue = storedType.type.lowercased()
            return rawValue.contains("file-url") || rawValue.contains("filename")
        }

        for storedType in candidateTypes {
            if let string = String(data: storedType.data, encoding: .utf8),
               let url = fileURL(from: string) {
                urls.append(url)
            } else if let fileURLs = fileURLs(from: storedType.data),
                      !fileURLs.isEmpty {
                urls.append(contentsOf: fileURLs)
            }
        }

        for line in plainText.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = fileURL(from: trimmed) {
                urls.append(url)
            }
        }

        var seen = Set<String>()
        return urls.filter { url in
            let key = url.path
            guard !seen.contains(key) else { return false }
            seen.insert(key)
            return true
        }
    }

    nonisolated private func fileURL(from string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), url.isFileURL {
            return url
        }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed)
        }
        return nil
    }

    nonisolated private func fileURLs(from data: Data) -> [URL]? {
        if let propertyList = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let paths = propertyList as? [String] {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        return nil
    }

    nonisolated private func imagePixelSize(from storedTypes: [ClipboardStoredType]) -> (width: Int, height: Int)? {
        for storedType in storedTypes where storedType.type.lowercased().contains("image")
            || storedType.type == NSPasteboard.PasteboardType.png.rawValue
            || storedType.type == NSPasteboard.PasteboardType.tiff.rawValue
            || storedType.type.lowercased().contains("jpeg")
            || storedType.type.lowercased().contains("jpg")
            || storedType.type.lowercased().contains("heic") {
            guard let source = CGImageSourceCreateWithData(storedType.data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
                continue
            }
            if let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
               let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
                return (width.intValue, height.intValue)
            }
        }
        return nil
    }

    private func sendPasteShortcut() {
        guard AXIsProcessTrusted() else {
            showAccessibilityAlert()
            return
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    private func showAccessibilityAlert() {
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)

            PermissionGuideFlow.shared.authorize(.accessibility)
        }
    }

    func loadHistoryIfNeeded(completion: (() -> Void)? = nil) {
        if hasLoadedHistory {
            completion?()
            return
        }
        if let completion {
            historyLoadCompletions.append(completion)
        }
        guard !isLoadingHistory else { return }

        isLoadingHistory = true
        windowController?.reload()
        let retentionDays = store.clipboard.retentionDays
        let maxHistoryCount = store.clipboard.maxHistoryCount
        let byteLimit = store.clipboard.historyBytes
        historyLimits = (maxHistoryCount, retentionDays, byteLimit)
        processingQueue.async { [weak self] in
            guard let self else { return }
            let loaded: [ClipboardHistoryItem]
            do {
                loaded = try self.historyStore.loadHistory(maxHistoryCount: maxHistoryCount, retentionDays: retentionDays, byteLimit: byteLimit) { [weak self] page in
                    DispatchQueue.main.async {
                        guard let self, self.isLoadingHistory else { return }
                        self.history = page
                    }
                }
            } catch {
                AppLogger.shared.error("剪贴板历史加载失败：\(error.localizedDescription)")
                // A broken legacy file must not hide the existing encrypted database.
                loaded = (try? self.historyStore.fetchItems()) ?? []
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isLoadingHistory = false
                self.hasLoadedHistory = true
                self.history = loaded
                let completions = self.historyLoadCompletions
                self.historyLoadCompletions.removeAll()
                completions.forEach { $0() }
            }
        }
    }

    private func updateHistoryFromStore(_ operation: @escaping @Sendable (ClipboardHistoryStore) throws -> [ClipboardHistoryItem]) {
        processingQueue.async { [weak self] in
            guard let self else { return }
            let updatedHistory: [ClipboardHistoryItem]
            do {
                updatedHistory = try operation(self.historyStore)
            } catch {
                AppLogger.shared.error("剪贴板历史更新失败：\(error.localizedDescription)")
                return
            }
            DispatchQueue.main.async { [weak self] in
                self?.history = updatedHistory
            }
        }
    }

    private func reloadHistoryFromStore() {
        let maxHistoryCount = store.clipboard.maxHistoryCount
        let retentionDays = store.clipboard.retentionDays
        let byteLimit = store.clipboard.historyBytes
        historyLimits = (maxHistoryCount, retentionDays, byteLimit)
        processingQueue.async { [weak self] in
            guard let self else { return }
            let loaded: [ClipboardHistoryItem]
            do {
                loaded = try self.historyStore.loadHistory(maxHistoryCount: maxHistoryCount, retentionDays: retentionDays, byteLimit: byteLimit)
            } catch {
                AppLogger.shared.error("剪贴板历史刷新失败：\(error.localizedDescription)")
                return
            }
            DispatchQueue.main.async { [weak self] in
                self?.history = loaded
            }
        }
    }
}
