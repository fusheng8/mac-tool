import AppKit
import ApplicationServices
import Foundation
import QuickLookUI

extension ClipboardHistoryWindowController {
    func toggleQuickLookPreview() -> Bool {
        if previewPanel?.isVisible == true {
            guard previewedItemID == selectedItemID else {
                return showQuickLookPreview()
            }
            closeQuickLookPreview()
            return true
        }

        return showQuickLookPreview()
    }

    func showQuickLookPreview() -> Bool {
        guard let item = selectedItem() else {
            AppLogger.shared.error("剪贴板快速预览失败：没有选中记录")
            return false
        }
        guard let previewURL = makeQuickLookURL(for: item) else {
            AppLogger.shared.error("剪贴板快速预览失败：无法生成预览文件，item=\(item.id)")
            return false
        }

        quickLookItem = ClipboardQuickLookItem(
            id: item.id,
            url: previewURL,
            title: quickLookTitle(for: item)
        )
        previewedItemID = item.id

        let panel = previewPanel ?? makePreviewPanel()
        previewPanel = panel
        panel.contentView = makePreviewContentView(for: item, url: previewURL)
        panel.setFrame(currentPreviewFrame(), display: true)
        let wasOpen = panel.isVisible
        panel.orderFrontRegardless()
        if let content = panel.contentView {
            MacMotion.appear(content, x: wasOpen ? 0 : 10, duration: wasOpen ? 0.12 : 0.19)
        }
        return true
    }

    func closeQuickLookPreview() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
        previewPanel?.orderOut(nil)
        clearQuickLookPreviewState()
    }

    private func clearQuickLookPreviewState() {
        quickLookItem = nil
        previewedItemID = nil
        if previewPanel?.isVisible != true { previewPanel?.contentView = nil }
        if let quickLookKeyMonitor {
            NSEvent.removeMonitor(quickLookKeyMonitor)
            self.quickLookKeyMonitor = nil
        }
        cleanupQuickLookFile()
    }

    private func makePreviewPanel() -> NSPanel {
        let panel = ClipboardPanel(
            contentRect: NSRect(origin: .zero, size: Layout.previewSize),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.level = Layout.panelLevel
        panel.hidesOnDeactivate = false
        panel.onKeyDown = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }
        panel.onOrderOut = { [weak self, weak panel] in
            guard let panel, self?.previewPanel === panel else { return }
            self?.clearQuickLookPreviewState()
        }
        return panel
    }

    func currentPreviewFrame() -> NSRect {
        let sourceFrame = window?.frame ?? NSRect(origin: NSEvent.mouseLocation, size: Layout.defaultSize)
        let screen = window?.screen
            ?? NSScreen.screens.first { NSMouseInRect(sourceFrame.origin, $0.frame, false) }
            ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? sourceFrame
        return Self.previewFrame(in: visibleFrame, beside: sourceFrame, preferredHeight: preferredPreviewHeight,
                                 pixels: imagePreview?.pixels, backing: screen?.backingScaleFactor ?? 1)
    }

    static func previewFrame(in visible: NSRect, beside history: NSRect, preferredHeight: CGFloat = 620,
                             pixels: NSSize? = nil, backing: CGFloat = 1) -> NSRect {
        let safe = visible.insetBy(dx: min(20, visible.width * 0.04), dy: min(20, visible.height * 0.04))
        let left = history.minX - safe.minX - 18
        let right = safe.maxX - history.maxX - 18
        let room = min(safe.width, max(left, right))
        let adjacent = room >= 480
        let available = adjacent ? room : safe.width
        var width = min(Layout.previewSize.width, available)
        var height = min(preferredHeight, safe.height)
        if let pixels, pixels.width > 0, pixels.height > 0 {
            let w = pixels.width / max(1, backing), h = pixels.height / max(1, backing)
            let limit = min(available, 1180)
            let maxHeight = min(920, safe.height)
            let scale = min(1, max(1, limit - 36) / w, max(1, maxHeight - 100) / h)
            width = min(limit, max(480, ceil(w * scale) + 36))
            height = min(maxHeight, max(204, ceil(h * scale) + 100))
        }
        let x = adjacent ? (left >= right ? history.minX - 18 - width : history.maxX + 18) : safe.midX - width / 2
        let y = (adjacent ? history.midY : safe.midY) - height / 2
        return NSRect(x: min(max(safe.minX, x), safe.maxX - width).rounded(),
                      y: min(max(safe.minY, y), safe.maxY - height).rounded(), width: width, height: height)
    }

    func makePreviewContentView(for item: ClipboardHistoryItem, url: URL) -> NSView {
        let root = LayerBackedView()
        let descriptor = ClipboardPreviewSupport.descriptor(
            for: item,
            previewURL: url,
            structuredTextLimitBytes: controller.configuration.structuredPreviewLimitBytes
        )
        let body = makePreviewBody(descriptor: descriptor, url: url, item: item)
        imagePreview = body as? ClipboardPreviewImageView
        switch descriptor.kind {
        case .url:
            preferredPreviewHeight = 232
        case .file:
            preferredPreviewHeight = min(Layout.previewSize.height, max(164, 94 + CGFloat((body as? ClipboardPreviewFileListView)?.rowCount ?? 1) * 62))
        case .table:
            preferredPreviewHeight = min(Layout.previewSize.height, max(168, 66 + CGFloat(descriptor.tableRows.count) * 30))
        case .text, .code, .json:
            let sample = String((descriptor.displayText ?? "").prefix(1600))
            let lines = sample.split(separator: "\n", omittingEmptySubsequences: false)
                .reduce(0) { $0 + max(1, ($1.utf8.count + 73) / 74) }
            preferredPreviewHeight = min(Layout.previewSize.height, max(158, 104 + CGFloat(lines) * 23))
        default:
            preferredPreviewHeight = Layout.previewSize.height
        }
        let header = makePreviewHeader(descriptor: descriptor)
        root.addSubview(header)
        root.addSubview(body)
        let inset: CGFloat = [.image, .file, .url].contains(descriptor.kind) ? 18 : 0
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            body.topAnchor.constraint(equalTo: header.bottomAnchor, constant: inset),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset)
        ])
        let panel = MacGlassSurface(root, placement: .panel)
        panel.translatesAutoresizingMaskIntoConstraints = true
        return panel
    }

    @objc private func dismissPreview() {
        closeQuickLookPreview()
        if window?.isVisible == true { window?.makeKey() }
    }

    private func makePreviewHeader(descriptor: ClipboardPreviewDescriptor) -> NSView {
        let header = LayerBackedView()
        let icon = NSImageView(image: MacAssistantUI.symbol(descriptor.symbolName, pointSize: 20) ?? NSImage())
        icon.contentTintColor = descriptor.tintColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        let title = MacAssistantUI.title(descriptor.title, size: 15)
        var details = descriptor.details.filter { !descriptor.title.hasPrefix($0) }
        if let pixels = imagePreview?.pixels {
            let size = "\(Int(pixels.width)) × \(Int(pixels.height))"
            if details.first?.range(of: #"^\d+x\d+$"#, options: .regularExpression) != nil { details[0] = size }
            else { details.insert(size, at: 0) }
        }
        let subtitle = MacAssistantUI.title(details.joined(separator: "  ·  "), size: 12, weight: .regular)
        subtitle.textColor = .secondaryLabelColor
        subtitle.toolTip = subtitle.stringValue
        for label in [title, subtitle] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let close = MacIconButton(symbolName: "xmark")
        close.style = .subtle
        close.toolTip = "关闭预览  Esc"
        close.setAccessibilityLabel("关闭预览")
        close.target = self
        close.action = #selector(dismissPreview)
        let divider = MacAssistantUI.separator()
        [icon, title, subtitle, close, divider].forEach(header.addSubview)
        var trailing = close.leadingAnchor
        if let controls = imagePreview?.controls {
            header.addSubview(controls)
            NSLayoutConstraint.activate([
                controls.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -12),
                controls.centerYAnchor.constraint(equalTo: header.centerYAnchor)
            ])
            trailing = controls.leadingAnchor
        }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 64),
            icon.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 19),
            icon.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 24),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            title.bottomAnchor.constraint(equalTo: header.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailing, constant: -8),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.topAnchor.constraint(equalTo: header.centerYAnchor, constant: 2),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: trailing, constant: -8),
            close.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -14),
            close.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            divider.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: header.bottomAnchor)
        ])
        return header
    }

    private func makePreviewBody(descriptor: ClipboardPreviewDescriptor, url: URL, item: ClipboardHistoryItem) -> NSView {
        let previewView: NSView
        switch descriptor.kind {
        case .image:
            previewView = ClipboardPreviewImageView(image: NSImage(contentsOf: url))
                ?? ClipboardPreviewBody.emptyState(title: "无法显示图片", message: "图片数据不完整或格式不受支持", symbolName: "photo")
        case .richText:
            if let richText = richTextPreviewAttributedString(for: item) {
                previewView = makeAttributedPreviewView(
                    attributedString: readablePreviewAttributedString(
                        richText,
                        defaultFont: textPreviewFont(codeLike: false),
                        lineSpacing: 4,
                        paragraphSpacing: 8
                    )
                )
            } else {
                previewView = ClipboardPreviewTextView(text: descriptor.displayText ?? "", mode: .plain)
            }
        case .json:
            previewView = ClipboardPreviewTextView(
                text: descriptor.formattedJSON ?? descriptor.displayText ?? "",
                mode: .code,
                showsLineNumbers: true
            )
        case .markdown:
            previewView = makeAttributedPreviewView(attributedString: markdownPreviewAttributedString(descriptor.displayText ?? ""))
        case .url:
            if let url = descriptor.url {
                previewView = ClipboardPreviewURLCardView(url: url)
            } else {
                previewView = ClipboardPreviewTextView(text: descriptor.displayText ?? "", mode: .plain)
            }
        case .code:
            previewView = ClipboardPreviewTextView(
                text: descriptor.displayText ?? "",
                mode: .code,
                showsLineNumbers: true
            )
        case .table:
            previewView = ClipboardPreviewTableView(rows: descriptor.tableRows)
        case .file:
            previewView = ClipboardPreviewFileListView(items: previewFileItems(for: item, fallbackURL: url))
        case .text:
            previewView = ClipboardPreviewTextView(text: descriptor.displayText ?? "", mode: .plain)
        }

        previewView.translatesAutoresizingMaskIntoConstraints = false
        return previewView
    }

    private func previewFileItems(for item: ClipboardHistoryItem, fallbackURL: URL) -> [ClipboardPreviewFileListView.Item] {
        var paths = item.metadata.sourcePaths
        if paths.isEmpty {
            let textPaths = normalizedPreviewText(item.plainText)
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.hasPrefix("/") || $0.hasPrefix("file://") }
            paths = textPaths
        }
        if paths.isEmpty, fallbackURL.isFileURL, fallbackURL != quickLookCleanupURL {
            paths = [fallbackURL.path]
        }
        return paths.map { path in
            if path.hasPrefix("file://"), let url = URL(string: path) {
                return ClipboardPreviewFileListView.Item(url: url)
            }
            return ClipboardPreviewFileListView.Item(path: path)
        }
    }

    private func makeAttributedPreviewView(attributedString: NSAttributedString) -> NSView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 21, height: 18)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: scrollView.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textStorage?.setAttributedString(attributedString)
        scrollView.documentView = textView

        return scrollView
    }

    private func readablePreviewAttributedString(
        _ attributedString: NSAttributedString,
        defaultFont: NSFont,
        lineSpacing: CGFloat,
        paragraphSpacing: CGFloat
    ) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: attributedString)
        let fullRange = NSRange(location: 0, length: mutable.length)
        guard fullRange.length > 0 else { return mutable }

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byWordWrapping
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.paragraphSpacing = paragraphSpacing
        mutable.addAttribute(.foregroundColor, value: NSColor.labelColor, range: fullRange)
        mutable.addAttribute(.paragraphStyle, value: paragraphStyle, range: fullRange)
        mutable.enumerateAttribute(.font, in: fullRange) { value, range, _ in
            guard value == nil else { return }
            mutable.addAttribute(.font, value: defaultFont, range: range)
        }
        return mutable
    }

    private func markdownPreviewAttributedString(_ text: String) -> NSAttributedString {
        let normalized = normalizedPreviewText(text)
        let result = NSMutableAttributedString()
        let baseFont = NSFont.systemFont(ofSize: 14, weight: .regular)
        let codeFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 8
        paragraph.lineBreakMode = .byWordWrapping

        var isCodeBlock = false
        for rawLine in normalized.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                isCodeBlock.toggle()
                continue
            }

            let attributes: [NSAttributedString.Key: Any]
            let displayLine: String
            if isCodeBlock {
                displayLine = rawLine
                attributes = [
                    .font: codeFont,
                    .foregroundColor: NSColor.labelColor,
                    .backgroundColor: NSColor.labelColor.withAlphaComponent(0.04),
                    .paragraphStyle: paragraph
                ]
            } else if line.hasPrefix("# ") {
                displayLine = String(line.dropFirst(2))
                attributes = [
                    .font: NSFont.systemFont(ofSize: 20, weight: .bold),
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: paragraph
                ]
            } else if line.hasPrefix("## ") {
                displayLine = String(line.dropFirst(3))
                attributes = [
                    .font: NSFont.systemFont(ofSize: 17, weight: .semibold),
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: paragraph
                ]
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                displayLine = "• " + line.dropFirst(2)
                attributes = [
                    .font: baseFont,
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: paragraph
                ]
            } else if line.hasPrefix("> ") {
                displayLine = String(line.dropFirst(2))
                attributes = [
                    .font: NSFont.systemFont(ofSize: 14, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: paragraph
                ]
            } else {
                displayLine = rawLine
                attributes = [
                    .font: baseFont,
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: paragraph
                ]
            }

            result.append(NSAttributedString(string: displayLine + "\n", attributes: attributes))
        }

        return result.length == 0
            ? NSAttributedString(string: normalized, attributes: [.font: baseFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
            : result
    }

    private func richTextPreviewAttributedString(for item: ClipboardHistoryItem) -> NSAttributedString? {
        for storedType in controller.storedTypes(for: item) {
            let type = storedType.type.lowercased()
            if type.contains("html"),
               let attributed = previewAttributedString(
                from: storedType.data,
                documentType: .html
               ) {
                return attributed
            }
            if type.contains("rtf"),
               let attributed = previewAttributedString(
                from: storedType.data,
                documentType: .rtf
               ) {
                return attributed
            }
        }
        return nil
    }

    private func previewAttributedString(
        from data: Data,
        documentType: NSAttributedString.DocumentType
    ) -> NSAttributedString? {
        let encodings: [String.Encoding?] = documentType == .html ? [.utf8, .utf16, nil] : [nil]
        for encoding in encodings {
            var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
                .documentType: documentType
            ]
            if let encoding {
                options[.characterEncoding] = encoding.rawValue
            }
            if let attributed = try? NSAttributedString(
                data: data,
                options: options,
                documentAttributes: nil
            ), !normalizedPreviewText(attributed.string).isEmpty {
                return attributed
            }
        }
        return nil
    }

    private func textPreviewFont(codeLike: Bool) -> NSFont {
        if codeLike {
            return .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        }
        return .systemFont(ofSize: 14, weight: .regular)
    }

    private func normalizedPreviewText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func installQuickLookKeyMonitor() {
        guard quickLookKeyMonitor == nil else { return }
        quickLookKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard self?.searchField.hasMarkedText() != true else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 49,
               flags.isEmpty,
               QLPreviewPanel.sharedPreviewPanelExists(),
               QLPreviewPanel.shared()?.isVisible == true {
                self?.closeQuickLookPreview()
                return nil
            }
            return event
        }
    }

    private func makeQuickLookURL(for item: ClipboardHistoryItem) -> URL? {
        cleanupQuickLookFile()

        if let path = item.metadata.sourcePaths.first,
           FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        guard let directory = makeQuickLookDirectory() else { return nil }
        if let imageData = quickLookImageData(for: item) {
            let url = directory.appendingPathComponent("\(item.id.uuidString).\(imageData.fileExtension)")
            do {
                try imageData.data.write(to: url, options: .atomic)
                quickLookCleanupURL = url
                return url
            } catch {
                AppLogger.shared.error("剪贴板预览图片写入失败：\(error.localizedDescription)")
                return nil
            }
        }

        let text = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? item.previewText
            : item.plainText
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let url = directory.appendingPathComponent("\(item.id.uuidString).txt")
        do {
            try trimmed.write(to: url, atomically: true, encoding: .utf8)
            quickLookCleanupURL = url
            return url
        } catch {
            AppLogger.shared.error("剪贴板预览文本写入失败：\(error.localizedDescription)")
            return nil
        }
    }

    private func makeQuickLookDirectory() -> URL? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-tool-clipboard-quicklook", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        } catch {
            AppLogger.shared.error("剪贴板预览目录创建失败：\(error.localizedDescription)")
            return nil
        }
    }

    private func quickLookImageData(for item: ClipboardHistoryItem) -> (data: Data, fileExtension: String)? {
        for storedType in controller.storedTypes(for: item) {
            let type = storedType.type.lowercased()
            if type == NSPasteboard.PasteboardType.png.rawValue || type.contains("png") {
                return (storedType.data, "png")
            }
            if type == NSPasteboard.PasteboardType.tiff.rawValue || type.contains("tiff") {
                return (storedType.data, "tiff")
            }
            if type.contains("jpeg") || type.contains("jpg") {
                return (storedType.data, "jpg")
            }
            if type.contains("heic") {
                return (storedType.data, "heic")
            }
        }
        return nil
    }

    private func quickLookTitle(for item: ClipboardHistoryItem) -> String {
        if let fileName = item.metadata.fileNames.first, !fileName.isEmpty {
            return fileName
        }
        return ClipboardHistoryRowView.singleLineText(item.previewText, fallback: "剪贴板预览")
    }

    private func cleanupQuickLookFile() {
        guard let quickLookCleanupURL else { return }
        try? FileManager.default.removeItem(at: quickLookCleanupURL)
        self.quickLookCleanupURL = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        quickLookItem == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        quickLookItem
    }

    func previewPanelWillClose(_ panel: QLPreviewPanel!) {
        clearQuickLookPreviewState()
    }
}
