import AppKit
import XCTest
@testable import MacToolApp

final class InteractionTests: XCTestCase {
    func testRoutes() {
        XCTAssertEqual(ControlCenterRoute.matches("屏幕 亮度"), [.displays])
        XCTAssertEqual(ControlCenterRoute.matches(" Pid "), [.ports])
        XCTAssertEqual(ControlCenterRoute.matches("解压"), [.archive])
        XCTAssertEqual(ControlCenterRoute.matches("8080"), [.ports])
        XCTAssertEqual(ControlCenterRoute.portNumber(" :3000 "), 3000)
        XCTAssertNil(ControlCenterRoute.portNumber("65536"))
        XCTAssertNil(ControlCenterRoute.portNumber("0"))
        XCTAssertEqual(ControlCenterRoute.deepLink("port-management"), .ports)
        for route in ControlCenterRoute.allCases {
            XCTAssertTrue(ControlCenterRoute.matches(route.title).contains(route))
            XCTAssertEqual(ControlCenterRoute.deepLink(route.rawValue), route)
        }
    }

    @MainActor
    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ text: String = "") -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: text,
                         charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }

    @MainActor
    func testEditingAndComposition() {
        _ = NSApplication.shared
        let field = MacSearchField()
        field.text = "甲👨‍👩‍👦乙"
        field.handleTextInput(from: key(123))
        field.handleTextInput(from: key(51))
        XCTAssertEqual(field.text, "甲乙")
        field.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(field.hasMarkedText())
        XCTAssertEqual(field.markedRange().location, 1)
        field.insertText("中", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(field.text, "甲中乙")
        field.handleTextInput(from: key(0, .command, "a"))
        XCTAssertEqual(field.text, "甲中乙")
        field.handleTextInput(from: key(51))
        XCTAssertEqual(field.text, "")
        field.text = "文档 2026"
        field.handleTextInput(from: key(51, .option))
        XCTAssertEqual(field.text, "文档 ")
        field.handleTextInput(from: key(51, .command))
        XCTAssertEqual(field.text, "")
    }

    @MainActor
    private func fixture(pasteboard: NSPasteboard = NSPasteboard.withUniqueName()) async throws -> (ProfileStore, ClipboardHistoryController) {
        _ = NSApplication.shared
        addTeardownBlock { pasteboard.releaseGlobally() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(configURL: root.appendingPathComponent("config.json"),
                                 stateURL: root.appendingPathComponent("state.json"), finderSyncConfigURL: nil)
        let db = ClipboardHistoryStore(rootDirectory: root, databaseURL: root.appendingPathComponent("test.sqlite"),
            blobDirectory: root.appendingPathComponent("blobs"), thumbnailDirectory: root.appendingPathComponent("thumbnails"),
            thumbnailCacheDirectory: root.appendingPathComponent("cache"), legacyHistoryURL: nil,
            cryptoProvider: EphemeralClipboardCryptoProvider())
        for (index, value) in ["整理本周的产品反馈", "https://example.org", "周五 14:00 设计评审", "open ./Package.swift", "macOS 开发笔记", "项目清单", "新建工作区", "更多文档"].enumerated() {
            var metadata = ClipboardContentMetadata.empty
            metadata.contentType = "文本"
            metadata.detailText = "文本 · 纯文本"
            let item = ClipboardHistoryItem(createdAt: Date().addingTimeInterval(Double(-index * 121)),
                sourceApplicationName: index % 2 == 0 ? "备忘录" : "Safari",
                sourceBundleIdentifier: index % 2 == 0 ? "com.apple.Notes" : "com.apple.Safari",
                plainText: value, previewText: value, storedTypes: [ClipboardStoredType(type: "public.utf8-plain-text", data: Data(value.utf8))],
                isFavorite: index == 1, metadata: metadata)
            _ = try db.insert(item, maxHistoryCount: 100, retentionDays: 30)
        }
        let clipboard = ClipboardHistoryController(store: store, historyStore: db, pasteboard: pasteboard)
        await withCheckedContinuation { continuation in
            clipboard.loadHistoryIfNeeded { continuation.resume() }
        }
        return (store, clipboard)
    }

    @MainActor
    func testUnavailableContentLeavesPasteboardUntouched() async throws {
        let board = NSPasteboard.withUniqueName()
        let (_, clipboard) = try await fixture(pasteboard: board)
        let item = ClipboardHistoryItem(sourceApplicationName: "Test", sourceBundleIdentifier: "example.test",
            plainText: "", previewText: "图片", storedTypes: [], metadata: .empty)
        board.clearContents()
        XCTAssertTrue(board.setString("original", forType: .string))
        let count = board.changeCount
        clipboard.paste(item, mode: .formatted)
        XCTAssertEqual(board.changeCount, count)
        clipboard.copyBackToPasteboard(item, mode: .plainText)
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    @MainActor
    func testNavigationPasteAndFilter() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        let (_, clipboard) = try await fixture(pasteboard: pasteboard)
        let panel = ClipboardHistoryWindowController(controller: clipboard)
        let window = try XCTUnwrap(panel.window)
        panel.resetSearchSession()
        let field = try XCTUnwrap(window.firstResponder as? MacSearchField)
        window.sendEvent(key(125))
        window.sendEvent(key(36))
        XCTAssertEqual(pasteboard.string(forType: .string), "https://example.org")
        window.sendEvent(key(126))
        window.sendEvent(key(36, .shift))
        XCTAssertEqual(pasteboard.string(forType: .string), "整理本周的产品反馈")
        field.text = "Safari"
        try await waitFor("匹配 4 条", in: window)
        window.sendEvent(key(48))
        try await waitFor("匹配 1 条", in: window)
        window.sendEvent(key(48, .shift))
        try await waitFor("匹配 4 条", in: window)
        window.sendEvent(key(125))
        window.sendEvent(key(51))
        XCTAssertEqual(field.text, "Safar")
        window.sendEvent(key(3, .command, "f"))
        XCTAssertEqual(field.selectedRange().length, 5)
        window.sendEvent(key(51))
        XCTAssertTrue(field.text.isEmpty)
        field.text = "还没有结果"
        window.sendEvent(key(36))
        XCTAssertEqual(pasteboard.string(forType: .string), "整理本周的产品反馈")
    }

    @MainActor
    private func waitFor(_ label: String, in window: NSWindow) async throws {
        for _ in 0..<100 {
            if labels(window.contentView!).contains(label) { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Missing label \(label)")
    }

    @MainActor
    func testClipboardSession() async throws {
        let (_, clipboard) = try await fixture()
        let panel = ClipboardHistoryWindowController(controller: clipboard)
        let window = try XCTUnwrap(panel.window)
        panel.resetSearchSession()
        let field = try XCTUnwrap(window.firstResponder as? MacSearchField)
        XCTAssertEqual(clipboard.history.count, 8)
        try checkMaterial(in: window)
        try capture(window, "history")
        let originalSize = try XCTUnwrap(window.contentView?.bounds.size)
        window.setContentSize(window.minSize)
        try checkMaterial(in: window)
        try capture(window, "history-min")
        window.setContentSize(originalSize)
        field.text = "文档"
        window.makeFirstResponder(nil)
        window.sendEvent(key(51))
        XCTAssertEqual(field.text, "文")
        window.sendEvent(key(51))
        window.sendEvent(key(51))
        XCTAssertTrue(field.text.isEmpty)
        window.sendEvent(key(48))
        field.text = "不存在"
        panel.resetSearchSession()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(field.text, "")
        XCTAssertTrue(window.firstResponder === field)
        XCTAssertEqual(clipboard.history.count, 8)
        XCTAssertTrue(labels(window.contentView!).contains("共 8 条"))
        field.text = "文档"
        try await waitFor("匹配 1 条", in: window)
        try capture(window, "history-filtered")
        window.sendEvent(key(53))
        XCTAssertEqual(field.text, "")
    }

    @MainActor
    private func labels(_ view: NSView) -> [String] {
        if let label = view as? NSTextField { return [label.stringValue] }
        return view.subviews.flatMap(labels)
    }

    @MainActor
    func testPortRefreshFailureStaysInlineAndRetryHandlesEmptySockets() async throws {
        final class Runner: PortCommandRunning {
            var first = true
            func run(executableURL: URL, arguments: [String], timeout: TimeInterval, outputLimit: Int) throws -> PortCommandOutput {
                defer { first = false }
                return PortCommandOutput(exitCode: 1, stdout: Data(), stderr: first ? Data("permission denied".utf8) : Data())
            }
        }

        _ = NSApplication.shared
        let view = PortManagementView(manager: PortManager(commandRunner: Runner()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        let actions = view.pageActions
        view.refresh()
        try await waitFor("无法读取端口，请点击刷新重试", in: window)
        view.find(port: 8080)
        XCTAssertTrue(labels(actions).contains("查询失败"))
        XCTAssertNil(NSApp.modalWindow)
        view.refresh()
        try await waitFor("未发现监听端口", in: window)
        XCTAssertTrue(labels(actions).contains("0 个监听端口"))
    }

    @MainActor
    func testControlCenterLayout() async throws {
        let (store, clipboard) = try await fixture()
        let detector = DisplayDetector(displayProvider: { [
            DisplaySnapshot(runtimeDisplayID: 0, displayName: "Display", edidUUID: "", vendorId: "", modelId: "",
                            serialNumber: "", manufacturer: "", alphanumericSerial: "", isBuiltIn: true, isActive: true, ioLocation: "")
        ] })
        let disconnect = SoftDisconnectController(detector: detector, store: store)
        let statuses = RuntimeStatusStore()
        let automation = AutomationController(store: store, disconnect: disconnect)
        let recovery = RecoveryManager(store: store, disconnect: disconnect, automation: automation, statuses: statuses)
        var saves = 0
        let center = SettingsWindowController(store: store, detector: detector, disconnect: disconnect, recovery: recovery,
            statuses: statuses, clipboardController: clipboard, openArchive: { _ in }, compress: { _ in }, onSave: { saves += 1 }, onClose: {})
        let window = try XCTUnwrap(center.window)
        XCTAssertTrue(window.performKeyEquivalent(with: key(40, .command, "k")))
        let sidebar = try XCTUnwrap(window.firstResponder as? MacSearchField)
        XCTAssertTrue(window.performKeyEquivalent(with: key(1, [.option, .command], "s")))
        XCTAssertTrue(sidebar.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(window.performKeyEquivalent(with: key(40, .command, "k")))
        XCTAssertFalse(sidebar.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(window.firstResponder === sidebar)
        sidebar.text = "8080"
        XCTAssertTrue(labels(window.contentView!).contains("剪贴板历史"))
        sidebar.keyDown(with: key(36))
        XCTAssertEqual((window.firstResponder as? MacSearchField)?.text, ":8080")
        XCTAssertTrue(sidebar.text.isEmpty)
        for route in ControlCenterRoute.allCases {
            center.selectPage(route)
            window.layoutIfNeeded()
            XCTAssertTrue(labels(window.contentView!).contains(route.title))
            try checkMaterial(in: window, expectsAction: true)
            try capture(window, route.rawValue)
            window.setContentSize(window.minSize)
            window.layoutIfNeeded()
            let views = descendants(of: window.contentView!)
            if route == .overview {
                let tiles = views.compactMap { $0 as? MacActionTile }
                XCTAssertEqual(tiles.count, 6)
                XCTAssertEqual(tiles.filter { $0.bounds.width > 300 }.count, 2)
                XCTAssertTrue(tiles.allSatisfy { $0.bounds.width >= 150 })
            }
            if route == .ports {
                let table = try XCTUnwrap(views.compactMap { $0 as? NSTableView }.first)
                XCTAssertFalse(try XCTUnwrap(table.enclosingScrollView).hasHorizontalScroller)
                XCTAssertLessThanOrEqual(table.tableColumns.filter { !$0.isHidden }.reduce(0) { $0 + $1.width }, table.bounds.width + 1)
            }
            try capture(window, route.rawValue + "-min")
            window.setContentSize(NSSize(width: 1080, height: 724))
        }
        XCTAssertEqual(saves, 0)
        center.selectPage(.finder)
        let down = try XCTUnwrap(descendants(of: window.contentView!).compactMap { $0 as? MacIconButton }
            .first { $0.symbolName == "arrow.down" && $0.isEnabled })
        XCTAssertTrue(window.makeFirstResponder(down))
        down.keyDown(with: key(49))
        XCTAssertEqual(saves, 1)
        let moved = try XCTUnwrap(window.firstResponder as? MacIconButton)
        XCTAssertEqual(moved.identifier, down.identifier)
        XCTAssertFalse(moved === down)
    }

    @MainActor
    func testCompressionOptionsRespectFormatAndPreservePassword() throws {
        _ = NSApplication.shared
        let file = try XCTUnwrap(Bundle.module.url(forResource: "rar-legacy-v2.rar", withExtension: nil, subdirectory: "Fixtures"))
        var result: ArchiveCompressionOptions?
        var cancellations = 0
        let options = ArchiveCompressionOptionsWindowController(urls: [file], config: .defaultValue,
            completion: { result = $0 }, onCancel: { cancellations += 1 })
        let views = descendants(of: try XCTUnwrap(options.window?.contentView))
        let password = try XCTUnwrap(views.compactMap { $0 as? MacSearchField }.first { $0.isSecure })
        password.text = " spaced password "
        let confirm = try XCTUnwrap(views.compactMap { $0 as? MacTextButton }.first { $0.title == "开始压缩" })
        XCTAssertTrue(confirm.isEnabled)
        password.keyDown(with: key(36))
        XCTAssertEqual(result?.password, " spaced password ")
        XCTAssertEqual(cancellations, 0)

        var config = ArchiveConfig.defaultValue
        config.enabledFormats = [.gzip]
        let multiple = ArchiveCompressionOptionsWindowController(urls: [file, file], config: config,
            completion: { _ in XCTFail("Unexpected compression") }, onCancel: { cancellations += 1 })
        let buttons = descendants(of: try XCTUnwrap(multiple.window?.contentView)).compactMap { $0 as? MacTextButton }
        XCTAssertFalse(try XCTUnwrap(buttons.first { $0.title == "开始压缩" }).isEnabled)
        multiple.window?.close()
        XCTAssertEqual(cancellations, 1)
    }

    @MainActor
    func testAuxiliaryWindows() async throws {
        let (store, clipboard) = try await fixture()
        let file = try XCTUnwrap(Bundle.module.url(forResource: "rar-legacy-v2.rar", withExtension: nil, subdirectory: "Fixtures"))
        let browser = try ArchiveBrowserWindowController(archiveURL: file)
        let progress = ContextMenuProgressWindowController()
        progress.update(detail: "正在解压项目文档", fractionCompleted: 0.64)
        let usage = PortUsage(port: 8080, protocolName: "TCP", endpoint: "127.0.0.1:8080", pid: 999999,
                              command: "example", user: "mac", executablePath: "/usr/bin/example", bundlePath: nil, processIdentity: nil)
        let controllers: [(String, NSWindowController)] = [
            ("browser", browser),
            ("options", ArchiveCompressionOptionsWindowController(urls: [file], config: .defaultValue,
                completion: { _ in XCTFail() }, onCancel: {})),
            ("progress", progress),
            ("onboarding", OnboardingWindowController(store: store, completion: {})),
            ("plan", ApplicationUninstallPlanWindowController(plans: [], onDryRun: { _ in }, onConfirm: { _, _ in }, onClose: {})),
            ("audit", ApplicationUninstallHistoryWindowController(entries: [])),
            ("detail", PortDetailWindowController(usage: usage, manager: PortManager()))
        ]
        for (name, controller) in controllers {
            let window = try XCTUnwrap(controller.window)
            if name == "browser" { window.setContentSize(window.minSize) }
            try checkMaterial(in: window)
            try capture(window, name)
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 318, height: 184),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        MacGlassSurface.installPanel(in: panel, content: PermissionGuidePanelView(pane: .accessibility, appURL: Bundle.main.bundleURL))
        try checkMaterial(in: panel)
        try capture(panel, "permission")
        let history = ClipboardHistoryWindowController(controller: clipboard)
        panel.setContentSize(NSSize(width: 540, height: 410))
        panel.contentView = history.makePreviewContentView(for: try XCTUnwrap(clipboard.history.first), url: file)
        try checkMaterial(in: panel)
        try capture(panel, "preview")
    }

    @MainActor
    private func checkMaterial(in window: NSWindow, expectsAction: Bool = false) throws {
        window.layoutIfNeeded()
        let root = try XCTUnwrap(window.contentView)
        let views = [root] + descendants(of: root)
        let surfaces = views.compactMap { $0 as? MacGlassSurface }
        XCTAssertFalse(surfaces.isEmpty)
        for surface in surfaces {
            XCTAssertTrue(root.bounds.insetBy(dx: -1, dy: -1).contains(surface.convert(surface.bounds, to: root)), window.title)
            XCTAssertGreaterThan(surface.bounds.width, 0)
            XCTAssertGreaterThan(surface.bounds.height, 0)
        }
        for button in views.compactMap({ $0 as? MacTextButton }) where !button.isHiddenOrHasHiddenAncestor && button.isEnabled {
            let scrollView = button.enclosingScrollView
            let original = scrollView?.contentView.bounds.origin
            button.scrollToVisible(button.bounds)
            defer {
                if let scrollView, let original {
                    scrollView.contentView.scroll(to: original)
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
            }
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: root.superview)
            XCTAssertTrue(root.hitTest(center) === button, button.title)
        }
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = views.compactMap { $0 as? NSGlassEffectView }
            XCTAssertGreaterThanOrEqual(glass.count, surfaces.count)
            if #available(macOS 27, *), expectsAction {
                let workspace = NSWorkspace.shared
                let motion = !workspace.accessibilityDisplayShouldReduceMotion &&
                    !workspace.accessibilityDisplayShouldReduceTransparency && !workspace.accessibilityDisplayShouldIncreaseContrast
                XCTAssertEqual(glass.contains { $0.value(forKey: "effectIsInteractive") as? Bool == true }, motion)
            }
        }
        #endif
    }

    @MainActor
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    @MainActor
    private func capture(_ window: NSWindow, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["MAC_TOOL_QA_CAPTURES"] else { return }
        let view = try XCTUnwrap(window.contentView)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            window.layoutIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            // cacheDisplay omits the compositor-provided window background.
            if window.isOpaque, let context = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    window.backgroundColor.setFill()
                    view.bounds.fill(using: .destinationOver)
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(appearance.rawValue).png"))
        }
    }
}
