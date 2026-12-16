import AppKit
import ApplicationServices
import Foundation
import QuickLookUI

final class ClipboardHistoryWindowController: NSWindowController, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    enum Layout {
        static let defaultSize = NSSize(width: 352, height: 632)
        static let minSize = NSSize(width: 300, height: 420)
        static let previewSize = NSSize(width: 760, height: 620)
        static let screenMargin: CGFloat = 36
        static let rowHeight: CGFloat = 64
        static let rowSpacing: CGFloat = 2
        static let rowOverscan = 4
        static let panelLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
    }

    private enum Filter: Int, CaseIterable {
        case all, text, image, favorites
        var title: String { ["全部", "文本", "图片", "收藏"][rawValue] }
    }

    let controller: ClipboardHistoryController
    let searchField = MacSearchField()
    private let filters = MacPillSelector(Filter.allCases.map(\.title), grouped: false)
    private let clearButton = MacIconButton(symbolName: "ellipsis")
    private let pinButton = MacIconButton(symbolName: "pin")
    private let listScrollView = ClipboardResultsScrollView()
    private let listStack = NSStackView()
    private let recordingLabel = MacAssistantUI.caption("", size: 10)
    private let footerCountLabel = NSTextField(labelWithString: "")
    private let previewButton = MacTextButton(title: "预览", role: .plain)
    private let pasteButton = MacTextButton(title: "粘贴", role: .primary)
    private var localOutsideClickMonitor: Any?
    private var globalOutsideClickMonitor: Any?
    private var searchTask: DispatchWorkItem?
    private var searchID = UUID()
    private var isSearching = false {
        didSet { listScrollView.suspendsActions = isSearching }
    }
    private let searchQueue = DispatchQueue(label: "com.fusheng.mac-tool.clipboard.search", qos: .userInitiated)
    private var selectedFilter = Filter.all
    private var selectedApplication: String?
    var selectedItemID: UUID?
    private var displayedItems: [ClipboardHistoryItem] = []
    private var searchResults: [ClipboardHistoryItem] = []
    private var rowViewsByID: [UUID: ClipboardHistoryRowView] = [:]
    private let listTopSpacer = NSView()
    private let listBottomSpacer = NSView()
    private var listTopSpacerHeightConstraint: NSLayoutConstraint?
    private var listBottomSpacerHeightConstraint: NSLayoutConstraint?
    private weak var emptyListView: NSView?
    private var renderGeneration = 0
    private var renderedRange: Range<Int> = 0..<0
    private var shortcutHintedItemIDs = Set<UUID>()
    private var isPinned = false
    var quickLookItem: ClipboardQuickLookItem?
    var quickLookCleanupURL: URL?
    var previewPanel: NSPanel?
    weak var imagePreview: ClipboardPreviewImageView?
    var preferredPreviewHeight = Layout.previewSize.height
    var previewedItemID: UUID?
    var quickLookKeyMonitor: Any?
    private var ignoreOutsideClicksUntil: TimeInterval = 0

    init(controller: ClipboardHistoryController) {
        self.controller = controller
        let panel = ClipboardPanel(
            contentRect: NSRect(origin: .zero, size: Layout.defaultSize),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.level = Layout.panelLevel
        panel.hidesOnDeactivate = false
        panel.minSize = Layout.minSize
        panel.maxSize = Layout.defaultSize
        super.init(window: panel)
        panel.onKeyDown = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }
        panel.onOrderOut = { [weak self] in
            self?.closeQuickLookPreview()
            self?.removeOutsideClickMonitors()
            self?.cancelSearch()
            self?.window?.makeFirstResponder(nil)
            self?.controller.panelDidClose()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(dismissForPrivacy),
                name: name, object: nil)
        }
        buildUI()
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        searchTask?.cancel()
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    func showPanel() {
        ignoreOutsideClicksUntil = Date.timeIntervalSinceReferenceDate + 0.35
        positionAtTopRight()
        window?.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window?.level = Layout.panelLevel
        resetSearchSession()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        if let content = window?.contentView { MacMotion.appear(content, y: -7, duration: 0.16) }
        installOutsideClickMonitors()
    }

    func resetSearchSession() {
        cancelSearch()
        if previewPanel?.isVisible == true { closeQuickLookPreview() }
        searchField.unmarkText()
        searchField.inputContext?.discardMarkedText()
        selectedFilter = .all
        selectedApplication = nil
        clearSelection()
        searchField.resetText()
        searchField.focusForEditing()
        window?.layoutIfNeeded()
        rebuildApplicationFilter()
        rebuildList()
    }

    func reload() {
        guard window?.isVisible == true else { return }
        rebuildApplicationFilter()
        if searchField.text.isEmpty { rebuildList() }
        else { performDebouncedSearch(searchField.text) }
    }

    func hideIfNeededAfterPaste() {
        if isPinned {
            MacMotion.pulse(pasteButton)
            if previewPanel?.isVisible == true { closeQuickLookPreview() }
            (window as? ClipboardPanel)?.returnFocusToApplication()
        } else {
            window?.orderOut(nil)
        }
    }

    private func buildUI() {
        guard let window else { return }
        let contentView = LayerBackedView()
        MacGlassSurface.installPanel(in: window, content: contentView, radius: 20)

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        root.addArrangedSubview(buildHeader())
        root.addArrangedSubview(buildFilterBar())
        root.addArrangedSubview(buildScrollView())
        root.addArrangedSubview(buildFooter())
        for child in root.arrangedSubviews { child.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true }
    }

    @objc private func dismissForPrivacy() {
        guard window?.isVisible == true || previewPanel?.isVisible == true else { return }
        window?.orderOut(nil)
    }

    @objc private func displaysChanged() {
        guard let window, window.isVisible, let screen = window.screen ?? NSScreen.main else { return }
        let frame = Self.panelFrame(in: screen.visibleFrame, preserving: window.frame)
        if frame != window.frame { window.setFrame(frame, display: true) }
        if let previewPanel, previewPanel.isVisible {
            previewPanel.setFrame(currentPreviewFrame(), display: true)
        }
    }

    static func panelFrame(in visible: NSRect, preserving previous: NSRect? = nil) -> NSRect {
        // Yield the margin before shrinking the panel below its minimum size.
        let dx = min(Layout.screenMargin, max(0, (visible.width - Layout.minSize.width) / 2))
        let dy = min(Layout.screenMargin, max(0, (visible.height - Layout.minSize.height) / 2))
        let width = min(Layout.defaultSize.width, visible.width - 2 * dx)
        let height = min(Layout.defaultSize.height, visible.height - 2 * dy)
        let x = previous?.minX ?? visible.maxX - dx - width
        let y = (previous?.maxY ?? visible.maxY - dy) - height
        return NSRect(x: min(max(x, visible.minX), visible.maxX - width),
                      y: min(max(y, visible.minY), visible.maxY - height), width: width, height: height)
    }

    private func positionAtTopRight() {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        window?.setFrame(Self.panelFrame(in: visible), display: true)
        window?.layoutIfNeeded()
    }

    private func buildHeader() -> NSView {
        let header = LayerBackedView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.heightAnchor.constraint(equalToConstant: 60).isActive = true

        let capsule = LayerBackedView(backgroundColor: NSColor.labelColor.withAlphaComponent(0.065), cornerRadius: 20)
        header.addSubview(capsule)
        searchField.embedded = true
        searchField.placeholder = "搜索剪贴板"
        searchField.onChange = { [weak self] text in
            self?.selectedItemID = nil
            self?.performDebouncedSearch(text)
        }
        searchField.setAccessibilityLabel("搜索剪贴板")
        searchField.toolTip = "⌘F 选中搜索词 · Tab 切换筛选 · Esc 清空或关闭"
        header.addSubview(searchField)

        clearButton.tintColor = .secondaryLabelColor
        clearButton.style = .subtle
        clearButton.target = self
        clearButton.action = #selector(showClearMenu)
        clearButton.toolTip = "筛选来源与清理历史"
        header.addSubview(clearButton)

        pinButton.tintColor = .secondaryLabelColor
        pinButton.style = .subtle
        pinButton.target = self
        pinButton.action = #selector(togglePinned)
        pinButton.toolTip = "置顶面板"
        header.addSubview(pinButton)

        NSLayoutConstraint.activate([
            capsule.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            capsule.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -14),
            capsule.heightAnchor.constraint(equalToConstant: 40),
            capsule.topAnchor.constraint(equalTo: header.topAnchor, constant: 15),
            searchField.leadingAnchor.constraint(equalTo: capsule.leadingAnchor, constant: 3),
            searchField.trailingAnchor.constraint(equalTo: pinButton.leadingAnchor),
            searchField.centerYAnchor.constraint(equalTo: capsule.centerYAnchor),
            pinButton.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -3),
            clearButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: capsule.trailingAnchor, constant: -6),
            pinButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor)
        ])

        return header
    }

    private func buildFilterBar() -> NSView {
        let bar = LayerBackedView()
        filters.translatesAutoresizingMaskIntoConstraints = false
        filters.onSelect = { [weak self] index in
            if let filter = Filter(rawValue: index) { self?.selectFilter(filter) }
        }
        bar.addSubview(filters)
        let divider = MacAssistantUI.separator()
        bar.addSubview(divider)
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 46),
            filters.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            filters.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            filters.topAnchor.constraint(equalTo: bar.topAnchor, constant: 4),
            filters.heightAnchor.constraint(equalToConstant: 31),
            divider.leadingAnchor.constraint(equalTo: filters.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: filters.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        return bar
    }

    private func buildScrollView() -> NSScrollView {
        let scrollView = listScrollView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        listStack.orientation = .vertical
        listStack.alignment = .centerX
        listStack.spacing = Layout.rowSpacing
        listStack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        listStack.translatesAutoresizingMaskIntoConstraints = false
        configureVirtualListSpacer(listTopSpacer, constraint: &listTopSpacerHeightConstraint)
        configureVirtualListSpacer(listBottomSpacer, constraint: &listBottomSpacerHeightConstraint)

        let documentView = ClipboardFlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(listStack)
        scrollView.documentView = documentView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(listScrollViewDidScroll),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        NSLayoutConstraint.activate([
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            documentView.heightAnchor.constraint(greaterThanOrEqualTo: listStack.heightAnchor),

            listStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            listStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor)
        ])
        return scrollView
    }

    private func buildFooter() -> NSView {
        let footer = LayerBackedView()
        previewButton.target = self
        previewButton.action = #selector(previewPressed)
        pasteButton.target = self
        pasteButton.action = #selector(pastePressed)
        footerCountLabel.font = .systemFont(ofSize: 11)
        footerCountLabel.textColor = .secondaryLabelColor
        footerCountLabel.translatesAutoresizingMaskIntoConstraints = false
        footerCountLabel.lineBreakMode = .byTruncatingTail
        footerCountLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let divider = MacAssistantUI.separator()
        recordingLabel.translatesAutoresizingMaskIntoConstraints = false
        recordingLabel.lineBreakMode = .byTruncatingTail
        recordingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        [previewButton, recordingLabel, footerCountLabel, pasteButton, divider].forEach { footer.addSubview($0) }
        NSLayoutConstraint.activate([
            footer.heightAnchor.constraint(equalToConstant: 52),
            divider.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 14),
            divider.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -14),
            divider.topAnchor.constraint(equalTo: footer.topAnchor),
            previewButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 6),
            previewButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            pasteButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -14),
            pasteButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            pasteButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 82),
            footerCountLabel.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
            footerCountLabel.leadingAnchor.constraint(greaterThanOrEqualTo: previewButton.trailingAnchor, constant: 4),
            footerCountLabel.trailingAnchor.constraint(lessThanOrEqualTo: pasteButton.leadingAnchor, constant: -4),
            footerCountLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor, constant: -6),
            recordingLabel.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
            recordingLabel.leadingAnchor.constraint(greaterThanOrEqualTo: previewButton.trailingAnchor, constant: 4),
            recordingLabel.trailingAnchor.constraint(lessThanOrEqualTo: pasteButton.leadingAnchor, constant: -4),
            recordingLabel.topAnchor.constraint(equalTo: footerCountLabel.bottomAnchor, constant: 1)
        ])
        return footer
    }

    @objc private func previewPressed() { _ = toggleQuickLookPreview() }
    @objc private func pastePressed() { _ = pasteSelected(mode: .formatted) }

    private func rebuildApplicationFilter() {
        let source = selectedApplication.flatMap { key in controller.history.first { appFilterKey(for: $0) == key } }
        if source == nil { selectedApplication = nil }
        filters.selection = source == nil ? selectedFilter.rawValue : -1
        clearButton.tintColor = source == nil ? .secondaryLabelColor : MacAssistantUI.Color.accentText
        searchField.placeholder = source.map { "搜索 " + $0.sourceApplicationName } ?? "搜索剪贴板"
    }

    private func rebuildList() {
        renderGeneration += 1
        let generation = renderGeneration

        let items = filteredItems()
        displayedItems = items
        validateSelection(in: items)
        selectDefaultItemIfNeeded(in: items)
        pruneReusableRows()
        updateFooter()
        if items.isEmpty {
            renderedRange = 0..<0
            if isSearching {
                showEmptyList(title: "正在搜索", detail: "", symbolName: "magnifyingglass")
                return
            }
            if controller.isLoadingHistory {
                showEmptyList(
                    title: "正在加载剪贴板历史",
                    detail: "历史较多时会先打开面板，再在后台载入内容。",
                    symbolName: "clock"
                )
                updateVisibleShortcutHints()
                return
            }
            showEmptyList(
                title: controller.history.isEmpty ? "暂无剪贴板历史" : "没有匹配结果",
                detail: controller.history.isEmpty ? (controller.configuration.recordingPaused || !controller.configuration.enabled ? "记录已暂停，可在剪贴板设置中开启。" : "复制后可在这里搜索、预览和粘贴。") : "换个关键词，或按 Esc 清除筛选。",
                symbolName: controller.history.isEmpty ? "doc.on.clipboard" : "magnifyingglass"
            )
        } else {
            hideEmptyList()
            scrollListToTop()
            renderRows(from: items, range: visibleRenderRange(for: items), generation: generation)
        }
        updateVisibleShortcutHints()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.renderGeneration == generation else { return }
            self.updateVisibleShortcutHints()
        }
    }

    private var rowStride: CGFloat {
        Layout.rowHeight + Layout.rowSpacing
    }

    private func configureVirtualListSpacer(_ spacer: NSView, constraint: inout NSLayoutConstraint?) {
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.isHidden = true
        let height = spacer.heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
        constraint = height
    }

    private func ensureVirtualListSpacers() {
        if listTopSpacer.superview == nil {
            listStack.insertArrangedSubview(listTopSpacer, at: 0)
        }
        if listBottomSpacer.superview == nil {
            listStack.addArrangedSubview(listBottomSpacer)
        } else if listStack.arrangedSubviews.last !== listBottomSpacer {
            listStack.removeArrangedSubview(listBottomSpacer)
            listStack.addArrangedSubview(listBottomSpacer)
        }
        listTopSpacer.isHidden = false
        listBottomSpacer.isHidden = false
    }

    private func removeVirtualListSpacers() {
        setVirtualSpacerHeights(top: 0, bottom: 0)
        for spacer in [listTopSpacer, listBottomSpacer] where spacer.superview != nil {
            listStack.removeArrangedSubview(spacer)
            spacer.removeFromSuperview()
            spacer.isHidden = true
        }
    }

    private func setVirtualSpacerHeights(top: CGFloat, bottom: CGFloat) {
        listTopSpacerHeightConstraint?.constant = max(0, top)
        listBottomSpacerHeightConstraint?.constant = max(0, bottom)
    }

    private func visibleRenderRange(for items: [ClipboardHistoryItem]) -> Range<Int> {
        guard !items.isEmpty else { return 0..<0 }
        let viewportHeight = max(
            listScrollView.contentView.bounds.height,
            Layout.defaultSize.height - 60 - 46 - 52
        )
        let visibleMinY = max(0, listScrollView.contentView.bounds.minY)
        let overscanHeight = CGFloat(Layout.rowOverscan) * rowStride
        let start = min(items.count - 1, max(0, Int(floor((visibleMinY - overscanHeight) / rowStride))))
        let end = min(items.count, Int(ceil((visibleMinY + viewportHeight + overscanHeight) / rowStride)) + 1)
        return start..<max(start + 1, end)
    }

    private func updateRenderedRowsForScroll() {
        guard !displayedItems.isEmpty else { return }
        let nextRange = visibleRenderRange(for: displayedItems)
        guard nextRange != renderedRange else { return }
        renderGeneration += 1
        renderRows(from: displayedItems, range: nextRange, generation: renderGeneration)
    }

    private func renderRows(from items: [ClipboardHistoryItem], range: Range<Int>, generation: Int) {
        guard renderGeneration == generation,
              !items.isEmpty else {
            return
        }

        let clampedStart = min(max(range.lowerBound, 0), items.count)
        let clampedEnd = min(max(range.upperBound, clampedStart), items.count)
        let clampedRange = clampedStart..<clampedEnd
        renderedRange = clampedRange
        ensureVirtualListSpacers()
        setVirtualSpacerHeights(top: CGFloat(clampedStart) * rowStride, bottom: CGFloat(items.count - clampedEnd) * rowStride)
        reconcileRows(Array(items[clampedRange]))
        updateVisibleShortcutHints()
    }

    private func constrainListItemWidth(_ view: NSView) {
        guard view.superview != nil else { return }
        if view.constraints.contains(where: { constraint in
            constraint.firstAttribute == .width && constraint.firstItem === view
        }) {
            return
        }
        view.widthAnchor.constraint(equalTo: listScrollView.contentView.widthAnchor, constant: -20).isActive = true
    }

    private func showEmptyList(title: String, detail: String, symbolName: String) {
        removeArrangedRows()
        removeVirtualListSpacers()
        clearVisibleShortcutHints()
        if let emptyListView {
            emptyListView.removeFromSuperview()
        }
        let empty = emptyState(title: title, detail: detail, symbolName: symbolName)
        emptyListView = empty
        listStack.addArrangedSubview(empty)
        constrainListItemWidth(empty)
    }

    private func hideEmptyList() {
        guard let emptyListView else { return }
        listStack.removeArrangedSubview(emptyListView)
        emptyListView.removeFromSuperview()
        self.emptyListView = nil
        ensureVirtualListSpacers()
    }

    private func removeArrangedRows() {
        for view in listStack.arrangedSubviews where view is ClipboardHistoryRowView {
            listStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func pruneReusableRows() {
        let validIDs = Set(controller.history.map(\.id))
        let staleIDs = rowViewsByID.keys.filter { !validIDs.contains($0) }
        for id in staleIDs {
            guard let row = rowViewsByID[id] else { continue }
            listStack.removeArrangedSubview(row)
            row.removeFromSuperview()
            rowViewsByID[id] = nil
            shortcutHintedItemIDs.remove(id)
        }
    }

    private func reconcileRows(_ items: [ClipboardHistoryItem]) {
        ensureVirtualListSpacers()
        let targetIDs = Set(items.map(\.id))
        for view in listStack.arrangedSubviews {
            guard let row = view as? ClipboardHistoryRowView,
                  !targetIDs.contains(row.itemID) else {
                continue
            }
            listStack.removeArrangedSubview(row)
            row.removeFromSuperview()
            rowViewsByID[row.itemID] = nil
            shortcutHintedItemIDs.remove(row.itemID)
        }

        for id in Array(rowViewsByID.keys) where !targetIDs.contains(id) {
            if let row = rowViewsByID[id], row.superview != nil {
                listStack.removeArrangedSubview(row)
                row.removeFromSuperview()
            }
            rowViewsByID[id] = nil
            shortcutHintedItemIDs.remove(id)
        }

        for (index, item) in items.enumerated() {
            let row = reusableRow(for: item)
            row.update(item: item, selected: selectedItemID == item.id)

            let currentIndex = listStack.arrangedSubviews.firstIndex(of: row)
            let targetIndex = index + 1
            if currentIndex == targetIndex {
                continue
            }
            if currentIndex != nil {
                listStack.removeArrangedSubview(row)
            }
            let insertionIndex = min(targetIndex, max(0, listStack.arrangedSubviews.count - 1))
            listStack.insertArrangedSubview(row, at: insertionIndex)
            constrainListItemWidth(row)
        }
    }

    private func reusableRow(for item: ClipboardHistoryItem) -> ClipboardHistoryRowView {
        if let row = rowViewsByID[item.id] {
            return row
        }
        let row = makeRow(for: item)
        rowViewsByID[item.id] = row
        return row
    }

    private func makeRow(for item: ClipboardHistoryItem) -> ClipboardHistoryRowView {
        let row = ClipboardHistoryRowView(
            item: item,
            selected: selectedItemID == item.id,
            onSelect: { [weak self] selected in
                self?.focusClipboardListIfNeeded()
                self?.selectItem(selected.id, scrollToSelection: false)
            },
            onPaste: { [weak self] selected, mode in
                guard let self, !self.isSearching else { return }
                self.controller.paste(selected, mode: mode)
            },
            onCopy: { [weak self] in self?.copyItem($0) },
            onToggleFavorite: { [weak self] selected in
                self?.controller.toggleFavorite(selected)
                self?.rebuildApplicationFilter()
            },
            onDelete: { [weak self] selected in
                self?.controller.delete(selected)
                self?.rebuildApplicationFilter()
            },
            thumbnailURL: { [weak self] selected in
                self?.controller.thumbnailURL(for: selected)
            },
            requestThumbnail: { [weak self] selected, completion in
                self?.controller.ensureThumbnail(for: selected, completion: completion)
            }
        )
        row.extendMenu = { [weak self] menu, item in self?.extendMenu(menu, item: item) }
        return row
    }

    private func scrollListToTop() {
        listScrollView.contentView.scroll(to: .zero)
        listScrollView.reflectScrolledClipView(listScrollView.contentView)
    }

    private func updateFooter() {
        let config = controller.configuration
        let filtered = !searchField.text.isEmpty || selectedApplication != nil || selectedFilter != .all
        recordingLabel.stringValue = controller.recordingStatus
        recordingLabel.toolTip = controller.recordingStatus
        footerCountLabel.stringValue = isSearching ? "正在搜索…" : (filtered ? "匹配 " : "共 ") + "\(displayedItems.count) 条"
        let preview = config.shortcuts.binding(for: .quickLook)
        let paste = config.shortcuts.binding(for: .pasteSelected)
        let editing = window?.firstResponder === searchField && !searchField.text.isEmpty
        let previewKey = preview.hotKey.displayText == "Space" ? (editing ? "⌘Y" : "空格") : preview.hotKey.displayText
        previewButton.title = preview.enabled ? "\(previewKey)  预览" : "预览"
        pasteButton.title = paste.enabled ? "粘贴  \(paste.hotKey.displayText)" : "粘贴"
        previewButton.isEnabled = selectedItemID != nil && !isSearching
        pasteButton.isEnabled = previewButton.isEnabled
        pasteButton.toolTip = ClipboardShortcut.allCases.compactMap { shortcut in
            let binding = config.shortcuts.binding(for: shortcut)
            return binding.enabled ? "\(binding.hotKey.displayText)  \(shortcut.title)" : nil
        }.joined(separator: "\n")
    }

    private func filteredItems() -> [ClipboardHistoryItem] {
        let search = searchField.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let source: [ClipboardHistoryItem]
        if search.isEmpty {
            source = controller.history
        } else {
            source = searchResults
        }
        return source.filter { item in
            if let selectedApplication, appFilterKey(for: item) != selectedApplication { return false }
            switch selectedFilter {
            case .all: return true
            case .favorites: return item.isFavorite
            case .image: return controller.contentKind(for: item) == .image
            case .text: return [.text, .richText].contains(controller.contentKind(for: item))
            }
        }
    }

    private func cancelSearch() {
        searchID = UUID()
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        searchResults = []
    }

    private func performDebouncedSearch(_ text: String) {
        cancelSearch()
        if previewPanel?.isVisible == true { closeQuickLookPreview() }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { rebuildList(); return }
        // Never allow Return or a click to paste a previous query's result.
        isSearching = true
        updateFooter()
        let id = searchID
        // Avoid flashing an empty list between keystrokes. While the old rows
        // are still visible neither mouse nor keyboard actions can paste them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self, self.searchID == id, self.isSearching else { return }
            self.rebuildList()
        }
        let snapshot = controller.history
        let task = DispatchWorkItem { @Sendable [weak self] in
            let matches = ClipboardHistoryStore.matching(snapshot, query: query, limit: snapshot.count)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.searchID == id else { return }
                self.isSearching = false
                self.searchResults = matches
                self.rebuildList()
            }
        }
        searchTask = task
        searchQueue.asyncAfter(deadline: .now() + (snapshot.count > 200 ? 0.045 : 0), execute: task)
    }

    private func appFilterKey(for item: ClipboardHistoryItem) -> String {
        let bundleId = item.sourceBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bundleId.isEmpty {
            return "app:\(bundleId)"
        }
        return "app-name:\(item.sourceApplicationName)"
    }

    @objc private func listScrollViewDidScroll() {
        updateRenderedRowsForScroll()
        updateVisibleShortcutHints()
    }

    private func selectRelativeApplicationFilter(_ offset: Int) -> Bool {
        let count = Filter.allCases.count
        guard let next = Filter(rawValue: (selectedFilter.rawValue + offset + count) % count) else { return false }
        selectFilter(next)
        return true
    }

    private func selectFilter(_ filter: Filter, application: String? = nil) {
        if previewPanel?.isVisible == true { closeQuickLookPreview() }
        let direction = filter.rawValue - selectedFilter.rawValue
        selectedFilter = filter
        selectedApplication = application
        selectedItemID = nil
        rebuildApplicationFilter()
        rebuildList()
        MacMotion.appear(listScrollView, x: CGFloat(direction.signum()) * 7, duration: 0.15)
    }

    @objc private func togglePinned() {
        isPinned.toggle()
        window?.level = Layout.panelLevel
        pinButton.toolTip = isPinned ? "取消置顶" : "置顶面板"
        pinButton.symbolName = isPinned ? "pin.fill" : "pin"
        pinButton.tintColor = isPinned ? MacAssistantUI.Color.accent : .secondaryLabelColor
    }

    @objc private func showClearMenu() {
        guard !controller.isLoadingHistory else { return }
        let menu = NSMenu()
        if controller.canUndoDelete {
            menu.addAction("撤销上次删除") { [weak self] in self?.controller.undoDelete() }
        }
        if !controller.queue.isEmpty {
            menu.addAction("按顺序粘贴 \(controller.queue.count) 条") { [weak self] in self?.controller.pasteQueue() }
            menu.addAction("清空粘贴队列") { [weak self] in self?.controller.queue.removeAll() }
        }
        menu.addAction("新建常用片段…") { [weak self] in
            guard let values = MacDialog.input("新建常用片段", fields: [("分组", "常用"), ("片段内容", "")]), !values[1].isEmpty else { return }
            var record = ClipboardHistoryItem(sourceApplicationName: "常用片段", sourceBundleIdentifier: "local.snippet", plainText: values[1],
                previewText: String(values[1].prefix(220)), storedTypes: [.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(values[1].utf8))], isFavorite: true)
            record.group = String(values[0].prefix(50))
            self?.controller.addRecord(record)
        }
        let groups = NSMenu()
        for name in Set(controller.history.filter(\.isFavorite).compactMap(\.group)).sorted() where !name.isEmpty {
            groups.addAction(name) { [weak self] in
                self?.selectFilter(.favorites)
                self?.searchField.text = "group:" + name
            }
        }
        if !groups.items.isEmpty { menu.addItem(withTitle: "收藏分组", action: nil, keyEquivalent: "").submenu = groups }
        let sources = NSMenu()
        sources.addAction("全部应用") { [weak self] in self?.selectFilter(.all) }
        sources.items.last?.state = selectedApplication == nil ? .on : .off
        var seen = Set<String>()
        for item in controller.history {
            let key = appFilterKey(for: item)
            guard seen.insert(key).inserted else { continue }
            sources.addAction(item.sourceApplicationName) { [weak self] in self?.selectFilter(.all, application: key) }
            sources.items.last?.state = selectedApplication == key ? .on : .off
        }
        menu.addItem(withTitle: "按来源应用筛选", action: nil, keyEquivalent: "").submenu = sources
        menu.addItem(.separator())
        let clearUnfavorited = NSMenuItem(title: "只保留收藏", action: #selector(clearUnfavoritedItems), keyEquivalent: "")
        clearUnfavorited.target = self
        clearUnfavorited.isEnabled = controller.history.contains { !$0.isFavorite }
        menu.addItem(clearUnfavorited)

        let counts = controller.unfavoritedCounts
        for kind in ClipboardContentKind.allCases {
            let item = NSMenuItem(title: "清理\(kind.title)", action: #selector(clearKindItems(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind.rawValue
            item.isEnabled = counts[kind, default: 0] > 0
            menu.addItem(item)
        }

        let clearAll = NSMenuItem(title: "清空全部", action: #selector(clearAllItems), keyEquivalent: "")
        clearAll.target = self
        clearAll.isEnabled = !controller.history.isEmpty
        menu.addItem(clearAll)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: clearButton.bounds.maxY + 2), in: clearButton)
    }

    @objc private func clearUnfavoritedItems() {
        let alert = NSAlert()
        alert.messageText = "清理未收藏的记录？"
        alert.informativeText = "所有应用的未收藏记录都将被删除，此操作无法撤销。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清理")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        controller.clearUnfavorited()
        selectedItemID = nil
        rebuildApplicationFilter()
        rebuildList()
    }

    @objc private func clearKindItems(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let kind = ClipboardContentKind(rawValue: rawValue) else {
            return
        }
        let count = controller.unfavoritedCounts[kind, default: 0]
        guard count > 0 else { return }
        let alert = NSAlert()
        alert.messageText = "清理\(kind.title)记录？"
        alert.informativeText = "将删除 \(count) 条未收藏的\(kind.title)记录，收藏会保留。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清理")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        controller.clearItems(kind: kind)
        selectedItemID = nil
        rebuildApplicationFilter()
        rebuildList()
    }

    @objc private func clearAllItems() {
        let alert = NSAlert()
        alert.messageText = "清空全部剪贴板历史？"
        alert.informativeText = "这会删除收藏和未收藏记录。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        controller.clearAll()
        selectedItemID = nil
        rebuildApplicationFilter()
        rebuildList()
    }

    private func installOutsideClickMonitors() {
        removeOutsideClickMonitors()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localOutsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.closeIfClickedOutside(localEvent: event)
            return event
        }
        globalOutsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.closeIfClickedOutside(globalEvent: event)
        }
    }

    private func removeOutsideClickMonitors() {
        if let localOutsideClickMonitor {
            NSEvent.removeMonitor(localOutsideClickMonitor)
            self.localOutsideClickMonitor = nil
        }
        if let globalOutsideClickMonitor {
            NSEvent.removeMonitor(globalOutsideClickMonitor)
            self.globalOutsideClickMonitor = nil
        }
    }

    private func closeIfClickedOutside(localEvent event: NSEvent) {
        guard !isPinned, window?.isVisible == true else { return }
        guard Date.timeIntervalSinceReferenceDate >= ignoreOutsideClicksUntil else { return }
        if event.window !== window && event.window !== previewPanel {
            window?.orderOut(nil)
        }
    }

    private func closeIfClickedOutside(globalEvent event: NSEvent) {
        guard !isPinned,
              let window,
              window.isVisible else { return }
        guard Date.timeIntervalSinceReferenceDate >= ignoreOutsideClicksUntil else { return }
        if !window.frame.contains(event.locationInWindow) {
            window.orderOut(nil)
        }
    }

    func emptyState(title: String, detail: String, symbolName: String) -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 210).isActive = true

        let icon = NSImageView(image: MacAssistantUI.symbol(symbolName, pointSize: 28, weight: .regular) ?? NSImage())
        icon.contentTintColor = .tertiaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let detailLabel = NSTextField(wrappingLabelWithString: detail)
        detailLabel.font = .systemFont(ofSize: 12, weight: .regular)
        detailLabel.textColor = .tertiaryLabelColor
        detailLabel.alignment = .center
        detailLabel.maximumNumberOfLines = 2
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [icon, titleLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 34),
            icon.heightAnchor.constraint(equalToConstant: 34),
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
        ])
        return view
    }

    func handleKeyDown(_ event: NSEvent) -> Bool {
        // Let the original event reach the input method without invoking panel actions.
        guard !searchField.hasMarkedText() else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if previewPanel?.isVisible == true, imagePreview?.handleZoom(event) == true { return true }
        let editing = window?.firstResponder === searchField
        if event.isARepeat, [36, 76, 53].contains(event.keyCode) { return true }
        if event.keyCode == 53 {
            if previewPanel?.isVisible == true { closeQuickLookPreview() }
            else if !searchField.text.isEmpty {
                selectedFilter = .all
                selectedApplication = nil
                rebuildApplicationFilter()
                searchField.text = ""
                searchField.focusForEditing()
            }
            else if selectedApplication != nil || selectedFilter != .all { selectFilter(.all) }
            else { window?.orderOut(nil) }
            return true
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            searchField.focusForEditing()
            return searchField.handleTextInput(from: event)
        }
        if flags == .command, [0, 3].contains(event.keyCode) {
            searchField.focusForEditing(selectAll: true)
            return true
        }
        if flags == .command, event.keyCode == 9 {
            searchField.focusForEditing()
            return searchField.handleTextInput(from: event)
        }
        if editing, !searchField.text.isEmpty, [123, 124, 49].contains(event.keyCode), flags.isEmpty,
           previewPanel?.isVisible != true {
            return searchField.handleTextInput(from: event)
        }

        if shortcut(.quickLook, matches: event) {
            return handleShortcutAction(.quickLook)
        }

        if let index = visibleShortcutIndex(for: event) {
            return event.isARepeat || isSearching || pasteShortcut(at: index)
        }

        if shortcut(.showActionsMenu, matches: event) {
            return handleShortcutAction(.showActionsMenu)
        }
        if shortcut(.pastePlainText, matches: event) {
            return handleShortcutAction(.pastePlainText)
        }
        if shortcut(.pasteSelected, matches: event) {
            return handleShortcutAction(.pasteSelected)
        }
        if shortcut(.selectPreviousApplication, matches: event) {
            return handleShortcutAction(.selectPreviousApplication)
        }
        if shortcut(.selectNextApplication, matches: event) {
            return handleShortcutAction(.selectNextApplication)
        }
        if shortcut(.selectNextItem, matches: event) {
            return handleShortcutAction(.selectNextItem)
        }
        if shortcut(.selectPreviousItem, matches: event) {
            return handleShortcutAction(.selectPreviousItem)
        }

        if event.keyCode == 48, flags.subtracting(.shift).isEmpty {
            return selectRelativeApplicationFilter(flags.contains(.shift) ? -1 : 1)
        }
        if flags == .command, event.keyCode == 8, searchField.selectedRange().length == 0, let item = selectedItem() {
            copyItem(item)
            return true
        }
        if flags == .command, event.keyCode == 16, controller.configuration.shortcuts.binding(for: .quickLook).enabled {
            return handleShortcutAction(.quickLook)
        }
        if editing { return false }
        return focusSearchAndHandleTextInput(event, flags: flags)
    }

    private var copyFeedbackID = 0

    private func copyItem(_ item: ClipboardHistoryItem) {
        guard !isSearching, controller.copyBackToPasteboard(item, mode: .formatted) else { return }
        copyFeedbackID &+= 1
        let id = copyFeedbackID
        MacMotion.replaceContent(footerCountLabel)
        footerCountLabel.stringValue = "已复制"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            guard let self, id == self.copyFeedbackID, self.footerCountLabel.stringValue == "已复制" else { return }
            MacMotion.replaceContent(self.footerCountLabel)
            self.updateFooter()
        }
    }

    private func handleShortcutAction(_ shortcut: ClipboardShortcut) -> Bool {
        if isSearching && shortcut != .selectNextApplication && shortcut != .selectPreviousApplication { return true }
        switch shortcut {
        case .quickLook:
            return toggleQuickLookPreview()
        case .showActionsMenu:
            return showSelectedItemContextMenu()
        case .pastePlainText:
            return pasteSelected(mode: .plainText)
        case .pasteSelected:
            return pasteSelected(mode: .formatted)
        case .selectPreviousApplication:
            return selectRelativeApplicationFilter(-1)
        case .selectNextApplication:
            return selectRelativeApplicationFilter(1)
        case .selectNextItem:
            focusClipboardListIfNeeded()
            return selectRelative(1)
        case .selectPreviousItem:
            focusClipboardListIfNeeded()
            return selectRelative(-1)
        case .pasteVisibleItem:
            return false
        }
    }

    private func focusSearchAndHandleTextInput(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        let commandFlags: NSEvent.ModifierFlags = [.command, .control, .option]
        guard flags.intersection(commandFlags).isEmpty else { return false }
        guard let characters = event.characters, !characters.isEmpty else { return false }

        let visible = String(characters.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        guard !visible.isEmpty else { return false }

        window?.makeFirstResponder(searchField)
        return searchField.handleTextInput(from: event)
    }

    private func focusClipboardListIfNeeded() {
        guard window?.firstResponder === searchField else { return }
        window?.makeFirstResponder(nil)
        updateFooter()
    }

    private func visibleShortcutIndex(for event: NSEvent) -> Int? {
        let binding = controller.configuration.shortcuts.binding(for: .pasteVisibleItem)
        guard binding.enabled,
              HotKeyFormatter.carbonModifiers(from: event.modifierFlags) == binding.hotKey.carbonModifiers else {
            return nil
        }
        switch event.keyCode {
        case 18: return 0
        case 19: return 1
        case 20: return 2
        case 21: return 3
        case 23: return 4
        case 22: return 5
        case 26: return 6
        case 28: return 7
        case 25: return 8
        default: return nil
        }
    }

    func shortcut(_ shortcut: ClipboardShortcut, matches event: NSEvent) -> Bool {
        let binding = controller.configuration.shortcuts.binding(for: shortcut)
        guard binding.enabled,
              HotKeyFormatter.carbonModifiers(from: event.modifierFlags) == binding.hotKey.carbonModifiers else {
            return false
        }
        return keyCode(UInt32(event.keyCode), matches: binding.hotKey.keyCode)
    }

    func keyCode(_ eventKeyCode: UInt32, matches shortcutKeyCode: UInt32) -> Bool {
        if eventKeyCode == shortcutKeyCode {
            return true
        }
        let returnKeyCodes: Set<UInt32> = [36, 76]
        return returnKeyCodes.contains(eventKeyCode) && returnKeyCodes.contains(shortcutKeyCode)
    }

    private func validateSelection(in items: [ClipboardHistoryItem]) {
        guard let selectedItemID,
              items.contains(where: { $0.id == selectedItemID }) else {
            selectedItemID = nil
            return
        }
    }

    private func selectDefaultItemIfNeeded(in items: [ClipboardHistoryItem]) {
        guard selectedItemID == nil, let firstItem = items.first else { return }
        selectedItemID = firstItem.id
    }

    private func pasteSelected(mode: ClipboardPasteMode) -> Bool {
        let items = displayedItems
        validateSelection(in: items)
        guard let selectedItemID,
              let item = items.first(where: { $0.id == selectedItemID }) else {
            return false
        }
        controller.paste(item, mode: mode)
        return true
    }

    private func showSelectedItemContextMenu() -> Bool {
        let items = displayedItems
        validateSelection(in: items)
        guard let selectedItemID else { return false }
        if let row = rowViewsByID[selectedItemID] {
            row.showContextMenu()
            return true
        }

        selectItem(selectedItemID, scrollToSelection: true)
        DispatchQueue.main.async { [weak self] in
            self?.rowViewsByID[selectedItemID]?.showContextMenu()
        }
        return true
    }

    private func pasteShortcut(at index: Int) -> Bool {
        guard let first = visibleShortcutItems().first,
              let start = displayedItems.firstIndex(where: { $0.id == first.id }),
              displayedItems.indices.contains(start + index) else { return true }
        let item = displayedItems[start + index]
        selectItem(item.id, scrollToSelection: true)
        controller.paste(item, mode: .formatted)
        return true
    }

    private func selectRelative(_ offset: Int) -> Bool {
        let items = displayedItems
        guard !items.isEmpty else { return false }
        validateSelection(in: items)

        let targetIndex: Int
        if let currentIndex = selectedItemID.flatMap({ id in items.firstIndex(where: { $0.id == id }) }) {
            targetIndex = min(max(currentIndex + offset, 0), items.count - 1)
            guard targetIndex != currentIndex else { return true }
        } else {
            targetIndex = offset < 0 ? items.count - 1 : 0
        }

        selectItem(items[targetIndex].id, scrollToSelection: true)
        if previewPanel?.isVisible == true { _ = showQuickLookPreview() }
        return true
    }

    private func clearSelection() {
        guard selectedItemID != nil else { return }
        selectedItemID = nil
        rowViewsByID.values.forEach { $0.setSelected(false) }
    }

    private func selectItem(_ itemID: UUID, scrollToSelection: Bool) {
        guard displayedItems.contains(where: { $0.id == itemID }) else { return }
        let previousItemID = selectedItemID
        selectedItemID = itemID
        if previousItemID != itemID {
            previousItemID.flatMap { rowViewsByID[$0] }?.setSelected(false)
            rowViewsByID[itemID]?.setSelected(true)
        }
        guard scrollToSelection else { return }
        if rowViewsByID[itemID] == nil, let index = displayedItems.firstIndex(where: { $0.id == itemID }) {
            // Keyboard navigation can jump beyond the rows rendered after manual scrolling.
            let rect = NSRect(x: 0, y: 6 + CGFloat(index) * rowStride, width: 1, height: Layout.rowHeight)
            listScrollView.documentView?.scrollToVisible(rect)
            updateRenderedRowsForScroll()
            listStack.layoutSubtreeIfNeeded()
        }
        if let row = rowViewsByID[itemID] {
            row.setSelected(true)
            row.scrollToVisible(row.bounds)
            updateVisibleShortcutHints()
        }
    }

    private func updateVisibleShortcutHints() {
        let showsVisibleItemShortcuts = controller.configuration.shortcuts.binding(for: .pasteVisibleItem).enabled
        guard showsVisibleItemShortcuts else {
            clearVisibleShortcutHints()
            return
        }

        let shortcutItems = visibleShortcutItems()
        let shortcutIndexesByID = Dictionary(uniqueKeysWithValues: shortcutItems.enumerated().map { ($0.element.id, $0.offset) })
        let nextHintedIDs = Set(shortcutIndexesByID.keys)
        let updateIDs = shortcutHintedItemIDs.union(nextHintedIDs)

        for id in updateIDs {
            let shortcutText = shortcutIndexesByID[id].map(visibleShortcutText)
            rowViewsByID[id]?.setShortcutText(shortcutText)
        }
        shortcutHintedItemIDs = nextHintedIDs
    }

    private func clearVisibleShortcutHints() {
        for id in shortcutHintedItemIDs {
            rowViewsByID[id]?.setShortcutText(nil)
        }
        shortcutHintedItemIDs.removeAll()
    }

    private func visibleShortcutText(for index: Int) -> String {
        let modifiers = controller.configuration.shortcuts.binding(for: .pasteVisibleItem).hotKey.carbonModifiers
        return "\(HotKeyFormatter.modifierDisplayText(modifiers))\(index + 1)"
    }

    private func visibleShortcutItems() -> [ClipboardHistoryItem] {
        guard let documentView = listScrollView.documentView else {
            return Array(displayedItems.prefix(9))
        }

        listStack.layoutSubtreeIfNeeded()
        let visibleRect = listScrollView.contentView.bounds
        let visibleItems = listStack.arrangedSubviews.compactMap { view -> (item: ClipboardHistoryItem, y: CGFloat)? in
            guard let row = view as? ClipboardHistoryRowView else {
                return nil
            }
            let rowRect = row.convert(row.bounds, to: documentView)
            guard rowRect.intersection(visibleRect).height >= rowRect.height * 0.5 else { return nil }
            return (row.currentItem, rowRect.minY)
        }
        return visibleItems
            .sorted { $0.y < $1.y }
            .prefix(9)
            .map(\.item)
    }

    func selectedItem() -> ClipboardHistoryItem? {
        let items = displayedItems
        validateSelection(in: items)
        guard let selectedItemID else { return nil }
        return items.first { $0.id == selectedItemID }
    }

}

final class ClipboardQuickLookItem: NSObject, QLPreviewItem {
    let id: UUID
    let url: URL
    let title: String

    init(id: UUID, url: URL, title: String) {
        self.id = id
        self.url = url
        self.title = title
        super.init()
    }

    var previewItemURL: URL? {
        url
    }

    var previewItemTitle: String? {
        title
    }
}

private final class AspectFitImageView: NSView {
    var image: NSImage {
        didSet { needsDisplay = true }
    }

    var contentInset: CGFloat {
        didSet { needsDisplay = true }
    }

    init(image: NSImage, contentInset: CGFloat) {
        self.image = image
        self.contentInset = contentInset
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard image.isValid, image.size.width > 0, image.size.height > 0 else { return }

        let available = bounds.insetBy(dx: contentInset, dy: contentInset)
        guard available.width > 0, available.height > 0 else { return }

        let scale = min(available.width / image.size.width, available.height / image.size.height)
        let drawSize = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let drawRect = NSRect(
            x: available.midX - drawSize.width / 2,
            y: available.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
    }
}

final class ClipboardPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onOrderOut: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    func returnFocusToApplication() {
        // Relinquish the nonactivating panel's keyboard focus without ending
        // the pinned search session or capturing the generated paste event.
        guard isKeyWindow else { return }
        super.orderOut(nil)
        orderFrontRegardless()
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        onOrderOut?()
    }

    // Handle only events AppKit delivers to this panel. A pinned panel must
    // never capture keys intended for another application.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.contains(.command), onKeyDown?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }
}

private final class ClipboardResultsScrollView: NSScrollView {
    var suspendsActions = false
    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        return suspendsActions && target != nil ? self : target
    }
}

private final class ClipboardFlippedView: NSView {
    override var isFlipped: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        if let enclosingScrollView {
            enclosingScrollView.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
