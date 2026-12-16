import AppKit
import XCTest
@testable import MacToolApp

final class InteractionTests: XCTestCase {
    @MainActor
    func testClipboardFitsChangedDisplayAndPreservesDraggedPosition() async {
        let display = NSRect(x: -1600, y: 50, width: 1600, height: 900)
        let initial = ClipboardHistoryWindowController.panelFrame(in: display)
        XCTAssertEqual(initial.maxX, -36)
        XCTAssertEqual(initial.maxY, display.maxY - 36)
        let moved = initial.offsetBy(dx: -500, dy: -100)
        XCTAssertEqual(ClipboardHistoryWindowController.panelFrame(in: display, preserving: moved), moved)
        let smaller = NSRect(x: 70, y: 20, width: 800, height: 450)
        let restored = ClipboardHistoryWindowController.panelFrame(in: smaller, preserving: moved)
        XCTAssertTrue(smaller.contains(restored))
        XCTAssertEqual(restored.height, 420)
    }

    @MainActor
    func testSystemAccessibilityActionsRespectLimitsAndDisabledControls() async {
        _ = NSApplication.shared
        let toggle = MacSwitchControl()
        XCTAssertTrue(toggle.accessibilityPerformPress())
        XCTAssertEqual(toggle.state, .on)
        toggle.isEnabled = false
        XCTAssertFalse(toggle.accessibilityPerformPress())
        toggle.keyDown(with: key(49))
        XCTAssertEqual(toggle.state, .on)

        let slider = MacSliderControl()
        slider.maxValue = 2
        slider.increment = 2
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        XCTAssertFalse(slider.accessibilityPerformIncrement())
        XCTAssertEqual(slider.value, 2)
        slider.keyDown(with: key(123))
        XCTAssertEqual(slider.value, 0)
        slider.isEnabled = false
        XCTAssertFalse(slider.accessibilityPerformIncrement())

        let number = MacNumberControl()
        var committed: [Int] = []
        number.onChange = { committed.append($0) }
        number.value = number.minValue
        XCTAssertFalse(number.accessibilityPerformDecrement())
        XCTAssertTrue(number.accessibilityPerformIncrement())
        number.isEnabled = false
        XCTAssertFalse(number.accessibilityPerformDecrement())
        XCTAssertEqual(committed, [number.minValue + number.increment])
    }

    func testActivityHistoryBoundsAndGaps() {
        var history = ActivityHistory()
        let start = Date(timeIntervalSince1970: 100)
        for i in 0...4200 {
            history.append(ActivityPoint(time: start.addingTimeInterval(Double(i)), cpu: i == 4200 ? 99 : 10,
                                        memory: 32, disk: nil, download: nil, upload: nil))
        }
        XCTAssertEqual(history.points.count, 3601)
        let minute = history.plot(.cpu, seconds: 60, count: 20)
        XCTAssertEqual(minute.bars.count, 20)
        XCTAssertEqual(minute.peak, 99)
        XCTAssertEqual(minute.average ?? 0, 699.0 / 61, accuracy: 0.001)
        history.append(ActivityPoint(time: start.addingTimeInterval(4500), cpu: 50, memory: 32, disk: nil, download: nil, upload: nil))
        let resumed = history.plot(.cpu, seconds: 60, count: 20)
        XCTAssertEqual(resumed.bars.compactMap { $0 }.count, 1)
        XCTAssertEqual(resumed.average, 50)
        XCTAssertNil(history.plot(.network, seconds: 60, count: 20).peak)
    }

    func testProcessSamplingResetsAndThrottles() throws {
        let sampler = ActiveProcessSampler()
        XCTAssertTrue(try XCTUnwrap(sampler.sample(generation: 0, now: 0)).isEmpty)
        XCTAssertNil(sampler.sample(generation: 0, now: 1))
        let samples = try XCTUnwrap(sampler.sample(generation: 0, now: 6))
        XCTAssertFalse(samples.isEmpty)
        XCTAssertLessThanOrEqual(samples.count, 3)
        XCTAssertEqual(samples.map(\.cpu), samples.map(\.cpu).sorted(by: >))
        XCTAssertTrue(try XCTUnwrap(sampler.sample(generation: 1, now: 12)).isEmpty)
    }

    @MainActor
    func testRapidMotionRetargetingAndProgress() async throws {
        _ = NSApplication.shared
        let window = NSPanel(contentRect: NSRect(x: -16000, y: -16000, width: 340, height: 110),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let view = try XCTUnwrap(window.contentView)
        let selector = MacPillSelector(["概览", "端口", "工具", "活动"])
        selector.frame = NSRect(x: 10, y: 60, width: 320, height: 34)
        view.addSubview(selector)
        selector.selection = 0
        let track = MacProgressTrack()
        view.addSubview(track)
        NSLayoutConstraint.activate([
            track.leadingAnchor.constraint(equalTo: selector.leadingAnchor),
            track.widthAnchor.constraint(equalTo: selector.widthAnchor),
            track.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)
        ])
        window.layoutIfNeeded()
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let indicator = try XCTUnwrap(selector.layer?.sublayers?.first { $0.cornerRadius > 0 })
        let original = indicator.frame
        selector.selection = 3
        XCTAssertGreaterThan(indicator.frame.minX, original.maxX)
        if MacMotion.enabled(in: selector) { XCTAssertNotNil(indicator.animation(forKey: "mac.move")) }
        selector.selection = 1
        selector.selection = 0
        XCTAssertEqual(indicator.frame, original)
        MacMotion.appear(selector, x: 12)
        MacMotion.appear(selector, x: -12)
        MacMotion.pulse(selector)
        MacMotion.rotate(selector, by: .pi / 2)
        track.setProgress(0.6)
        track.setProgress(1.2)
        XCTAssertEqual(track.fraction, 1)
        track.setProgress(-0.1)
        XCTAssertEqual(track.fraction, 0)
        try await Task.sleep(nanoseconds: 420_000_000)
        XCTAssertEqual(selector.layer?.opacity, 1)
        XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(selector.layer?.transform)))
        XCTAssertNil(indicator.animation(forKey: "mac.move"))
        XCTAssertTrue(descendants(of: selector).compactMap { $0 as? MacSegmentButton }.first?.selected == true)
        XCTAssertEqual(indicator.frame, original)
        selector.isHidden = true
        XCTAssertFalse(MacMotion.enabled(in: selector))
    }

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
    private func fixture(pasteboard: NSPasteboard = NSPasteboard.withUniqueName(), invalidLegacyFile: Bool = false) async throws -> (ProfileStore, ClipboardHistoryController) {
        _ = NSApplication.shared
        addTeardownBlock { pasteboard.releaseGlobally() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(configURL: root.appendingPathComponent("config.json"),
                                 stateURL: root.appendingPathComponent("state.json"), finderSyncConfigURL: nil)
        let legacyURL = root.appendingPathComponent("legacy.json")
        let db = ClipboardHistoryStore(rootDirectory: root, databaseURL: root.appendingPathComponent("test.sqlite"),
            blobDirectory: root.appendingPathComponent("blobs"), thumbnailDirectory: root.appendingPathComponent("thumbnails"),
            thumbnailCacheDirectory: root.appendingPathComponent("cache"), legacyHistoryURL: legacyURL,
            cryptoProvider: EphemeralClipboardCryptoProvider())
        if invalidLegacyFile { try Data("[".utf8).write(to: legacyURL) }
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
    func testUnreadableLegacyFileDoesNotHideExistingHistory() async throws {
        let (_, controller) = try await fixture(invalidLegacyFile: true)
        XCTAssertEqual(controller.history.count, 8)
        XCTAssertEqual(controller.history.filter(\.isFavorite).count, 1)
    }

    @MainActor
    func testClipboardRecordingPauseAndSnapshotCounts() async throws {
        let board = NSPasteboard.withUniqueName()
        let (store, controller) = try await fixture(pasteboard: board)
        try store.completeOnboarding(clipboardEnabled: true, displayAutomationApproved: false)
        try store.updateConfig {
            $0.clipboard.hotKeyEnabled = false
            $0.clipboard.pollIntervalMilliseconds = 200
        }
        XCTAssertEqual(controller.unfavoritedCounts[.text], 7)
        XCTAssertEqual(controller.searchHistory("", favoritesOnly: true).count, 1)
        controller.start()
        defer { controller.stop() }
        board.clearContents()
        XCTAssertTrue(board.setString("new snapshot", forType: .string))
        for _ in 0..<60 where controller.history.count == 8 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(controller.history.first?.plainText, "new snapshot")
        XCTAssertEqual(controller.unfavoritedCounts[.text], 8)
        try store.updateConfig { $0.clipboard.recordingPaused = true }
        controller.updateConfiguration()
        board.clearContents()
        XCTAssertTrue(board.setString("paused", forType: .string))
        try store.updateConfig { $0.clipboard.recordingPaused = false }
        controller.updateConfiguration()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(controller.searchHistory("paused").isEmpty)
        let size = await withCheckedContinuation { continuation in
            controller.requestStorageSize { continuation.resume(returning: $0) }
        }
        XCTAssertGreaterThan(size, 0)
        let cachedSize = await withCheckedContinuation { continuation in
            controller.requestStorageSize { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(cachedSize, size)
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
        window.sendEvent(key(48, .shift))
        try await waitFor("匹配 1 条", in: window)
        window.sendEvent(key(48, .shift))
        try await waitFor("匹配 0 条", in: window)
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
    func testClipboardClickAndShortcuts() async throws {
        let board = NSPasteboard.withUniqueName()
        let (_, clipboard) = try await fixture(pasteboard: board)
        let panel = ClipboardHistoryWindowController(controller: clipboard)
        let window = try XCTUnwrap(panel.window)
        panel.resetSearchSession()
        window.layoutIfNeeded()
        let root = try XCTUnwrap(window.contentView)
        XCTAssertGreaterThan(root.bounds.height, root.bounds.width * 1.65)
        let row = try XCTUnwrap(descendants(of: root).first { $0.accessibilityLabel()?.hasPrefix("https://example.org，") == true })
        let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, at location: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 1,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        row.mouseDown(with: mouse(.leftMouseDown, at: point))
        row.mouseUp(with: mouse(.leftMouseUp, at: .zero))
        XCTAssertNil(board.string(forType: .string))
        row.mouseDown(with: mouse(.leftMouseDown, at: point))
        row.mouseUp(with: mouse(.leftMouseUp, at: point))
        XCTAssertEqual(board.string(forType: .string), "https://example.org")
        XCTAssertTrue(window.performKeyEquivalent(with: key(8, .command, "c")))
        XCTAssertEqual(board.string(forType: .string), "https://example.org")
        window.sendEvent(key(18, .command, "1"))
        XCTAssertEqual(board.string(forType: .string), "整理本周的产品反馈")
        window.sendEvent(key(125))
        let button = try XCTUnwrap(descendants(of: root).compactMap { $0 as? MacTextButton }.first { $0.title.hasPrefix("粘贴") })
        XCTAssertTrue(button.accessibilityPerformPress())
        XCTAssertEqual(board.string(forType: .string), "https://example.org")
        window.sendEvent(key(28, .command, "8"))
        XCTAssertEqual(board.string(forType: .string), "更多文档")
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
    func testWideClipboardImageAndZoom() async throws {
        let (_, clipboard) = try await fixture()
        let history = ClipboardHistoryWindowController(controller: clipboard)
        let visible = NSRect(x: -1440, y: 24, width: 1440, height: 860)
        let source = ClipboardHistoryWindowController.panelFrame(in: visible)
        let pixels = NSSize(width: 3370, height: 348)
        let frame = ClipboardHistoryWindowController.previewFrame(in: visible, beside: source,
                                                                 pixels: pixels, backing: 2)
        XCTAssertTrue(visible.contains(frame))
        XCTAssertFalse(frame.intersects(source))
        XCTAssertLessThan(frame.height, 260)
        XCTAssertGreaterThan(frame.width, 900)
        let tall = ClipboardHistoryWindowController.previewFrame(in: visible, beside: source,
            pixels: NSSize(width: 460, height: 5400), backing: 2)
        XCTAssertTrue(visible.contains(tall))
        XCTAssertGreaterThan(tall.height, tall.width)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3370, pixelsHigh: 348,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(origin: .zero, size: pixels).fill()
        let titles = ["今日访问", "设备", "浏览器", "系统", "状态"]
        let values = ["16:55:10", "MacBook Pro", "Safari", "macOS", "已完成"]
        for (i, text) in titles.enumerated() {
            let x = CGFloat(120 + i * 660)
            (text as NSString).draw(at: NSPoint(x: x, y: 210), withAttributes: [
                .font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.gray])
            (values[i] as NSString).draw(at: NSPoint(x: x, y: 75), withAttributes: [
                .font: NSFont.systemFont(ofSize: 54, weight: .medium), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        var item = try XCTUnwrap(clipboard.history.first)
        item.metadata.contentType = "图片"
        item.sourceApplicationName = "Google Chrome"
        item.metadata.contentByteCount = 90_000
        let panel = NSPanel(contentRect: frame, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        let root = history.makePreviewContentView(for: item, url: url)
        panel.contentView = root
        try checkMaterial(in: panel)
        XCTAssertEqual(labels(root).filter { $0 == "图片预览" }.count, 1)
        let canvas = try XCTUnwrap(descendants(of: root).compactMap { $0 as? ClipboardPreviewImageView }.first)
        XCTAssertEqual(canvas.pixels, pixels)
        XCTAssertTrue(canvas.bounds.insetBy(dx: -1, dy: -1).contains(canvas.imageRect))
        XCTAssertFalse(descendants(of: root).contains { ($0 as? LayerBackedView)?.layer?.borderWidth ?? 0 > 0 })
        try capture(panel, "preview-wide")
        let fit = canvas.scale
        XCTAssertTrue(canvas.handleZoom(key(24, .command, "=")))
        XCTAssertGreaterThan(canvas.scale, fit)
        canvas.actualSize()
        XCTAssertEqual(canvas.scale, 1)
        XCTAssertTrue(canvas.handleZoom(key(29, .command, "0")))
        XCTAssertEqual(canvas.scale, fit)
        XCTAssertFalse(canvas.handleZoom(key(18, .command, "1")))
    }

    @MainActor
    func testOtherClipboardPreviewsHaveOneHeader() async throws {
        let (_, clipboard) = try await fixture()
        let history = ClipboardHistoryWindowController(controller: clipboard)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 350),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("preview.txt")
        for (name, text, title) in [
            ("table", "名称,状态,完成时间\n测试,完成,10:23\n归档,完成,10:27", "表格预览"),
            ("url", "https://example.org/notes/preview", "链接预览"),
            ("file", "/Applications/Safari.app", "文件预览"),
            ("markdown", "# 今日工作\n\n- 调整间距\n- 验证深浅色外观", "Markdown 预览"),
            ("json", "{\"version\": 2, \"ready\": true}", "JSON 预览")
        ] {
            var item = try XCTUnwrap(clipboard.history.first)
            item.plainText = text
            item.metadata.contentByteCount = text.utf8.count
            let root = history.makePreviewContentView(for: item, url: url)
            panel.contentView = root
            try checkMaterial(in: panel)
            XCTAssertEqual(labels(root).filter { $0 == title }.count, 1, name)
            XCTAssertFalse(labels(root).contains { $0.contains("  0 KB") })
            if name == "file" { XCTAssertTrue(labels(root).contains(text)) }
            try capture(panel, "preview-" + name)
        }
    }

    @MainActor
    func testPortExpansionAndFilter() async throws {
        struct Runner: PortCommandRunning, @unchecked Sendable {
            func run(executableURL: URL, arguments: [String], timeout: TimeInterval, outputLimit: Int) throws -> PortCommandOutput {
                let ports = arguments.contains("-iUDP") ? [9090] : [3000, 5432, 6379, 8080]
                let proto = arguments.contains("-iUDP") ? "UDP" : "TCP"
                let result = ports.map { "p\(100000 + $0)\ncService-\($0)\nLuser\nP\(proto)\nn127.0.0.1:\($0)\n" }.joined()
                return PortCommandOutput(exitCode: 0, stdout: Data(result.utf8), stderr: Data())
            }
        }
        _ = NSApplication.shared
        let view = PortManagementView(manager: PortManager(commandRunner: Runner()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 974, height: 510),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        let actions = view.pageActions
        window.layoutIfNeeded()
        view.refresh()
        let table = try XCTUnwrap(descendants(of: view).compactMap { $0 as? MacActionTableView }.first)
        for _ in 0..<100 where table.numberOfRows != 5 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(table.numberOfRows, 5)
        guard table.numberOfRows == 5 else { return }
        XCTAssertTrue(labels(actions).contains("5/5 个监听端口"))
        let menu = try XCTUnwrap(table.rowMenu?(0))
        XCTAssertTrue(menu.items.contains { $0.title == "复制监听地址" })
        XCTAssertEqual(menu.items.last?.title, "强行停止…")
        XCTAssertTrue(menu.items.dropLast().last?.isSeparatorItem == true)
        XCTAssertFalse(try XCTUnwrap(menu.items.last).isEnabled, "A missing process identity must disable force stop")
        view.toggleExpansion(at: 0)
        window.layoutIfNeeded()
        XCTAssertGreaterThan(table.rect(ofRow: 0).height, table.rect(ofRow: 1).height)
        let button = try XCTUnwrap(descendants(of: table).compactMap { $0 as? MacTextButton }.first { $0.title == "复制地址" })
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: view.superview)
        XCTAssertTrue(view.hitTest(point) === button, "Unexpected hit: \(String(describing: view.hitTest(point)))")
        try capture(window, "ports-expanded")
        view.toggleExpansion(at: 1)
        XCTAssertLessThan(table.rect(ofRow: 0).height, table.rect(ofRow: 1).height)
        view.find(port: 6379)
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertLessThan(table.rect(ofRow: 0).height, 70)
        XCTAssertNil(window.attachedSheet)
    }

    @MainActor
    func testPortRefreshFailureStaysInlineAndRetryHandlesEmptySockets() async throws {
        final class Runner: PortCommandRunning, @unchecked Sendable {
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
        let overview = try XCTUnwrap(descendants(of: window.contentView!).compactMap { $0 as? MacOverviewView }.first)
        XCTAssertFalse(overview.isHidden)
        let sample = SystemInfoProvider.snapshot()
        var busy: UInt64 = 0
        for i in 0...90 {
            let cpu = 25 + Int((sin(Double(i) / 6) + 1) * 14) + i % 7
            busy += UInt64(cpu)
            let ticks = UInt64((i + 1) * 100)
            let point = SystemInfoSnapshot(generatedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(i)),
                computerName: "Mac", hostName: "Mac", modelIdentifier: sample.modelIdentifier, cpuBrand: sample.cpuBrand,
                architecture: sample.architecture, processorCount: 10, activeProcessorCount: 10,
                operatingSystem: sample.operatingSystem, kernelVersion: "", uptimeSeconds: 280000 + Double(i),
                physicalMemoryBytes: sample.physicalMemoryBytes, loadAverage: [], memory: sample.memory, disk: sample.disk,
                processorTicks: SystemProcessorTicks(user: busy, system: 0, idle: ticks - busy, nice: 0),
                productName: "MacBook Pro", battery: 82, interfaces: ["en0": InterfaceCounters(
                    received: ticks * 80000 + UInt64(cpu * 400000), sent: ticks * 10000 + UInt64(cpu * 70000))])
            overview.update(point)
        }
        overview.updateProcesses([
            ActiveProcess(pid: 2147483647, name: "Safari", cpu: 8.4, memory: 1374389535),
            ActiveProcess(pid: 2147483646, name: "Docker", cpu: 6.1, memory: 2534030704),
            ActiveProcess(pid: 2147483645, name: "Terminal", cpu: 2.7, memory: 677380096)
        ])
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
            if route == .tools {
                let tiles = views.compactMap { $0 as? MacActionTile }
                XCTAssertEqual(tiles.count, 6)
                XCTAssertTrue(tiles.allSatisfy { $0.bounds.width >= 800 })
            }
            if route == .ports {
                let table = try XCTUnwrap(views.compactMap { $0 as? NSTableView }.first)
                XCTAssertFalse(try XCTUnwrap(table.enclosingScrollView).hasHorizontalScroller)
                XCTAssertLessThanOrEqual(table.tableColumns.filter { !$0.isHidden }.reduce(0) { $0 + $1.width }, table.bounds.width + 1)
            }
            try capture(window, route.rawValue + "-min")
            if route == .developer {
                let workspace = try XCTUnwrap(views.compactMap { $0 as? DeveloperToolsView }.first)
                let suite = "test.tools." + UUID().uuidString
                workspace.defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
                defer { workspace.defaults.removePersistentDomain(forName:suite) }
                for id in ["json","qr","wifi","emoji","diff","uuid"] {
                    let tool = try XCTUnwrap(DeveloperTool.spotlight("developer.tool." + id))
                    center.openDeveloperTool(tool)
                    try await Task.sleep(for:.milliseconds(130))
                    window.layoutIfNeeded()
                    XCTAssertTrue(labels(window.contentView!).contains(tool.name))
                    try capture(window,"developer-" + id)
                }
            }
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
        func trace(_ step: String) {
            guard ProcessInfo.processInfo.environment["CI"] != nil else { return }
            FileHandle.standardError.write(Data("AppKit test — \(step)\n".utf8))
        }
        trace("prepare fixture")
        let (store, clipboard) = try await fixture()
        let file = try XCTUnwrap(Bundle.module.url(forResource: "rar-legacy-v2.rar", withExtension: nil, subdirectory: "Fixtures"))
        trace("create browser")
        let browser = try ArchiveBrowserWindowController(archiveURL: file)
        trace("create progress window")
        let progress = ContextMenuProgressWindowController()
        progress.update(detail: "正在解压项目文档", fractionCompleted: 0.64)
        let usage = PortUsage(port: 8080, protocolName: "TCP", endpoint: "127.0.0.1:8080", pid: 999999,
                              command: "example", user: "mac", executablePath: "/usr/bin/example", bundlePath: nil, processIdentity: nil)
        trace("create controllers")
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
            trace("layout " + name)
            let window = try XCTUnwrap(controller.window)
            if name == "browser" { window.setContentSize(window.minSize) }
            try checkMaterial(in: window)
            try capture(window, name)
        }
        trace("permission guide")
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 318, height: 184),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        MacGlassSurface.installPanel(in: panel, content: PermissionGuidePanelView(pane: .accessibility, appURL: Bundle.main.bundleURL))
        try checkMaterial(in: panel)
        try capture(panel, "permission")
        trace("clipboard preview")
        let history = ClipboardHistoryWindowController(controller: clipboard)
        panel.setContentSize(NSSize(width: 540, height: 410))
        panel.contentView = history.makePreviewContentView(for: try XCTUnwrap(clipboard.history.first), url: file)
        try checkMaterial(in: panel)
        try capture(panel, "preview")
        trace("finished previews")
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
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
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
