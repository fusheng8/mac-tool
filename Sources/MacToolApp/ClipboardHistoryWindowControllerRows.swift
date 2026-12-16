import AppKit
import ApplicationServices
import Foundation
import QuickLookUI

private final class ClipboardShortcutBadgeView: NSView {
    var text = "" {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var isSelected = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 18).isActive = true
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override var intrinsicContentSize: NSSize {
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        return NSSize(width: max(28, ceil(width + 12)), height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !text.isEmpty else { return }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: isSelected ? MacAssistantUI.Color.accentText : NSColor.secondaryLabelColor
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let textRect = NSRect(
            x: floor((bounds.width - textSize.width) / 2),
            y: floor((bounds.height - textSize.height) / 2),
            width: ceil(textSize.width),
            height: ceil(textSize.height)
        )
        text.draw(in: textRect, withAttributes: attributes)
    }

    let font = NSFont.systemFont(ofSize: 13, weight: .medium)
}

final class ClipboardHistoryRowView: NSView {
    private enum Metrics {
        static let accessoryColumnWidth: CGFloat = 52
        static let shortcutBadgeWidth: CGFloat = 38
    }

    var item: ClipboardHistoryItem
    let onSelect: (ClipboardHistoryItem) -> Void
    let onPaste: (ClipboardHistoryItem, ClipboardPasteMode) -> Void
    let onCopy: (ClipboardHistoryItem) -> Void
    let onToggleFavorite: (ClipboardHistoryItem) -> Void
    let onDelete: (ClipboardHistoryItem) -> Void
    let thumbnailURL: (ClipboardHistoryItem) -> URL?
    let requestThumbnail: (ClipboardHistoryItem, @escaping @MainActor (UUID, URL?) -> Void) -> Void
    private var isRowSelected: Bool
    private weak var iconView: NSImageView?
    weak var titleLabel: NSTextField?
    weak var detailLabel: NSTextField?
    private weak var favoriteIcon: NSImageView?
    private weak var shortcutBadge: ClipboardShortcutBadgeView?
    private weak var thumbnailImageView: NSImageView?

    init(
        item: ClipboardHistoryItem,
        selected: Bool,
        onSelect: @escaping (ClipboardHistoryItem) -> Void,
        onPaste: @escaping (ClipboardHistoryItem, ClipboardPasteMode) -> Void,
        onCopy: @escaping (ClipboardHistoryItem) -> Void,
        onToggleFavorite: @escaping (ClipboardHistoryItem) -> Void,
        onDelete: @escaping (ClipboardHistoryItem) -> Void,
        thumbnailURL: @escaping (ClipboardHistoryItem) -> URL?,
        requestThumbnail: @escaping (ClipboardHistoryItem, @escaping @MainActor (UUID, URL?) -> Void) -> Void
    ) {
        self.item = item
        self.onSelect = onSelect
        self.onPaste = onPaste
        self.onCopy = onCopy
        self.onToggleFavorite = onToggleFavorite
        self.onDelete = onDelete
        self.thumbnailURL = thumbnailURL
        self.requestThumbnail = requestThumbnail
        self.isRowSelected = selected
        super.init(frame: .zero)
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    var itemID: UUID {
        item.id
    }

    var currentItem: ClipboardHistoryItem {
        item
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        pendingPasteID = nil
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        guard event.clickCount == 1 else { return }
        pendingPasteID = item.id
        if let iconView { MacMotion.pulse(iconView, scale: 0.90) }
        onSelect(item)
    }

    private var isHovered = false
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true; updateSelectionAppearance() }
    override func mouseExited(with event: NSEvent) { isHovered = false; updateSelectionAppearance() }

    private var pendingPasteID: UUID?

    override func mouseUp(with event: NSEvent) {
        defer { pendingPasteID = nil }
        guard pendingPasteID == item.id, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onPaste(item, .formatted)
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect(item)
        onPaste(item, .formatted)
        return true
    }

    override func rightMouseDown(with event: NSEvent) {
        showContextMenu(at: convert(event.locationInWindow, from: nil))
    }

    var extendMenu: ((NSMenu, ClipboardHistoryItem) -> Void)?

    func showContextMenu(at point: NSPoint? = nil) {
        onSelect(item)
        let menu = NSMenu()

        let favoriteTitle = item.isFavorite ? "取消收藏" : "收藏"
        let favoriteItem = NSMenuItem(title: favoriteTitle, action: #selector(toggleFavorite), keyEquivalent: "")
        favoriteItem.target = self
        menu.addItem(favoriteItem)

        menu.addItem(.separator())

        let pasteItem = NSMenuItem(title: "粘贴", action: #selector(pasteFormatted), keyEquivalent: "")
        pasteItem.target = self
        menu.addItem(pasteItem)
        menu.addAction("复制") { [weak self] in guard let self else { return }; self.onCopy(self.item) }

        let plainTextItem = NSMenuItem(title: "以纯文本粘贴", action: #selector(pastePlainText), keyEquivalent: "")
        plainTextItem.target = self
        plainTextItem.isEnabled = !item.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        menu.addItem(plainTextItem)
        extendMenu?(menu, item)

        menu.addItem(.separator())

        let deleteItem = NSMenuItem(title: "删除", action: #selector(deleteItem), keyEquivalent: "")
        deleteItem.target = self
        menu.addItem(deleteItem)

        menu.popUp(positioning: nil, at: point ?? NSPoint(x: bounds.midX, y: bounds.midY), in: self)
    }

    func setSelected(_ selected: Bool) {
        guard isRowSelected != selected else { return }
        isRowSelected = selected
        updateSelectionAppearance()
    }

    func update(item: ClipboardHistoryItem, selected: Bool) {
        if item.isFavorite && !self.item.isFavorite, let favoriteIcon {
            favoriteIcon.isHidden = false
            MacMotion.pulse(favoriteIcon, scale: 1.23)
        }
        self.item = item
        isRowSelected = selected
        toolTip = tooltipText()
        iconView?.image = appIcon()
        titleLabel?.stringValue = Self.singleLineText(item.previewText, fallback: "")
        detailLabel?.stringValue = Self.singleLineText(detailText(), fallback: item.sourceApplicationName)
        setAccessibilityLabel(item.previewText + "，" + detailText())
        favoriteIcon?.image = item.isFavorite ? MacAssistantUI.symbol("star.fill", pointSize: 11, weight: .semibold) : nil
        favoriteIcon?.isHidden = !item.isFavorite
        loadPreviewThumbnailIfNeeded()
        updateSelectionAppearance()
    }

    func setShortcutText(_ text: String?) {
        let nextText = text ?? ""
        if shortcutBadge?.text != nextText {
            shortcutBadge?.text = nextText
        }
        let shouldHide = text == nil
        if shortcutBadge?.isHidden != shouldHide {
            shortcutBadge?.isHidden = shouldHide
        }
    }

    private func build() {
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 64).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        toolTip = tooltipText()

        let iconView = NSImageView(image: appIcon())
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        if hasImagePreview() {
            thumbnailImageView = iconView
            iconView.wantsLayer = true
            iconView.layer?.masksToBounds = true
            loadPreviewThumbnailIfNeeded()
        }
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 8
        iconView.layer?.cornerCurve = .continuous
        iconView.widthAnchor.constraint(equalToConstant: 32).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 32).isActive = true
        addSubview(iconView)
        self.iconView = iconView

        let previewView = makePreviewView()
        previewView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(previewView)

        let accessoryStack = NSStackView()
        accessoryStack.orientation = .horizontal
        accessoryStack.alignment = .centerY
        accessoryStack.spacing = 5
        accessoryStack.translatesAutoresizingMaskIntoConstraints = false
        accessoryStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        accessoryStack.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(accessoryStack)

        let favoriteIcon = NSImageView()
        favoriteIcon.image = item.isFavorite ? MacAssistantUI.symbol("star.fill", pointSize: 10, weight: .semibold) : nil
        favoriteIcon.isHidden = !item.isFavorite
        favoriteIcon.translatesAutoresizingMaskIntoConstraints = false
        favoriteIcon.widthAnchor.constraint(equalToConstant: 12).isActive = true
        favoriteIcon.heightAnchor.constraint(equalToConstant: 12).isActive = true
        accessoryStack.addArrangedSubview(favoriteIcon)
        self.favoriteIcon = favoriteIcon

        let shortcut = ClipboardShortcutBadgeView()
        shortcut.isHidden = true
        shortcut.widthAnchor.constraint(equalToConstant: Metrics.shortcutBadgeWidth).isActive = true
        accessoryStack.addArrangedSubview(shortcut)
        self.shortcutBadge = shortcut

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),

            previewView.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            previewView.trailingAnchor.constraint(equalTo: accessoryStack.leadingAnchor, constant: -10),
            previewView.centerYAnchor.constraint(equalTo: centerYAnchor),

            accessoryStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            accessoryStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            accessoryStack.widthAnchor.constraint(equalToConstant: Metrics.accessoryColumnWidth)
        ])
        updateSelectionAppearance()
    }

    private func makePreviewView() -> NSView {
        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: Self.singleLineText(item.previewText, fallback: ""))
        title.font = .systemFont(ofSize: 15, weight: .medium)
        configureSingleLineLabel(title, truncation: .byTruncatingTail)
        textStack.addArrangedSubview(title)
        titleLabel = title

        let detail = NSTextField(labelWithString: Self.singleLineText(detailText(), fallback: item.sourceApplicationName))
        detail.font = .systemFont(ofSize: 12, weight: .regular)
        configureSingleLineLabel(detail, truncation: .byTruncatingMiddle)
        textStack.addArrangedSubview(detail)
        detailLabel = detail

        return textStack
    }

    private func configureSingleLineLabel(_ label: NSTextField, truncation: NSLineBreakMode) {
        label.isSelectable = false
        label.lineBreakMode = truncation
        label.maximumNumberOfLines = 1
        label.cell?.wraps = false
        label.cell?.isScrollable = true
        label.cell?.usesSingleLineMode = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSelectionAppearance()
    }

    private func updateSelectionAppearance() {
        let selected = isRowSelected
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let background: NSColor = selected ? MacAssistantUI.Color.sidebarSelected :
                isHovered ? NSColor.labelColor.withAlphaComponent(0.055) : .clear
            MacMotion.highlight(layer, color: background.cgColor, animated: MacMotion.enabled(in: self))
            iconView?.layer?.backgroundColor = NSColor.clear.cgColor
        }
        titleLabel?.textColor = .labelColor
        detailLabel?.textColor = .secondaryLabelColor
        favoriteIcon?.contentTintColor = MacAssistantUI.Color.amber
        shortcutBadge?.isSelected = selected
    }

    private func appIcon() -> NSImage {
        let cacheKey = item.sourceBundleIdentifier.isEmpty
            ? "name:\(item.sourceApplicationName)"
            : "bundle:\(item.sourceBundleIdentifier)"
        if let cached = Self.appIconCache[cacheKey] {
            return cached
        }

        let image: NSImage
        if !item.sourceBundleIdentifier.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.sourceBundleIdentifier) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: item.sourceApplicationName) ?? NSImage()
        }
        Self.appIconCache[cacheKey] = image
        return image
    }

    private func hasImagePreview() -> Bool {
        item.metadata.contentType == "图片"
            || item.metadata.imagePixelWidth != nil
            || item.metadata.pasteboardTypes.contains { type in
                let lower = type.lowercased()
                return lower.contains("image")
                    || lower.contains("png")
                    || lower.contains("tiff")
                    || lower.contains("jpeg")
                    || lower.contains("jpg")
                    || lower.contains("heic")
            }
    }

    private func loadPreviewThumbnailIfNeeded() {
        guard let imageView = thumbnailImageView else { return }
        guard hasImagePreview() else {
            imageView.image = nil
            return
        }
        if let cached = Self.thumbnailCache[item.id] {
            imageView.image = cached
            return
        }

        if let url = thumbnailURL(item),
           let image = NSImage(contentsOf: url) {
            Self.cacheThumbnail(image, for: item.id)
            imageView.image = image
            return
        }

        imageView.image = Self.thumbnailPlaceholderImage
        imageView.contentTintColor = .tertiaryLabelColor
        Self.requestThumbnail(id: item.id, item: item, loader: requestThumbnail) { [weak self] id, image in
            guard let self,
                  self.item.id == id,
                  let image else {
                return
            }
            self.thumbnailImageView?.image = image
        }
    }

    @objc private func deleteItem() {
        onDelete(item)
    }

    @objc func toggleFavorite() {
        onToggleFavorite(item)
    }

    @objc private func pasteFormatted() {
        onPaste(item, .formatted)
    }

    @objc func pastePlainText() {
        onPaste(item, .plainText)
    }

    private func detailText() -> String {
        [item.sourceApplicationName, Self.displayDateText(for: item.createdAt)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func tooltipText() -> String {
        var lines = [item.previewText, detailText(), item.metadata.detailText]
        if !item.metadata.sourcePaths.isEmpty {
            lines.append(contentsOf: item.metadata.sourcePaths.prefix(4))
        }
        if !item.metadata.pasteboardTypes.isEmpty {
            lines.append("类型：" + item.metadata.pasteboardTypes.prefix(4).joined(separator: ", "))
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func singleLineText(_ text: String, fallback: String) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? fallback : collapsed
    }

    private static func displayDateText(for date: Date, now: Date = Date()) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 60 { return "刚刚" }
        if elapsed < 3600 { return "\(Int(elapsed / 60)) 分钟前" }
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return timeFormatter.string(from: date)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天"
        }
        if let dayBeforeYesterday = calendar.date(byAdding: .day, value: -2, to: now),
           calendar.isDate(date, inSameDayAs: dayBeforeYesterday) {
            return "前天"
        }
        return dateFormatter.string(from: date)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    private static var appIconCache: [String: NSImage] = [:]
    private static var thumbnailCache: [UUID: NSImage] = [:]
    private static var thumbnailCacheOrder: [UUID] = []
    private static var thumbnailRequests = Set<UUID>()
    private static let thumbnailCacheLimit = 160

    private static let thumbnailPlaceholderImage: NSImage = {
        NSImage(systemSymbolName: "photo", accessibilityDescription: "图片") ?? NSImage()
    }()

    static func requestThumbnail(
        id: UUID,
        item: ClipboardHistoryItem,
        loader: @escaping (ClipboardHistoryItem, @escaping @MainActor (UUID, URL?) -> Void) -> Void,
        completion: @escaping (UUID, NSImage?) -> Void
    ) {
        if let cached = thumbnailCache[id] {
            completion(id, cached)
            return
        }
        guard !thumbnailRequests.contains(id) else { return }
        thumbnailRequests.insert(id)

        loader(item) { resolvedID, url in
            thumbnailRequests.remove(resolvedID)
            guard resolvedID == id,
                  let url,
                  let image = NSImage(contentsOf: url) else {
                completion(resolvedID, nil)
                return
            }
            cacheThumbnail(image, for: resolvedID)
            completion(resolvedID, image)
        }
    }

    private static func cacheThumbnail(_ image: NSImage, for id: UUID) {
        thumbnailCache[id] = image
        thumbnailCacheOrder.removeAll { $0 == id }
        thumbnailCacheOrder.append(id)
        while thumbnailCacheOrder.count > thumbnailCacheLimit {
            let removed = thumbnailCacheOrder.removeFirst()
            thumbnailCache[removed] = nil
        }
    }
}
