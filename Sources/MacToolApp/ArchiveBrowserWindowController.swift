import AppKit
import UniformTypeIdentifiers

final class ArchiveBrowserWindowController: NSWindowController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    enum Column {
        static let name = NSUserInterfaceItemIdentifier("name")
        static let size = NSUserInterfaceItemIdentifier("size")
        static let modified = NSUserInterfaceItemIdentifier("modified")
        static let kind = NSUserInterfaceItemIdentifier("kind")
    }

    enum FilterMode: Int {
        case all
        case files
        case folders
    }

    enum SortMode: Int {
        case name
        case size
        case modified
        case kind
    }

    final class Node: NSObject {
        let name: String
        let path: String
        var entry: ArchiveBrowserEntry?
        var children: [Node] = []

        init(name: String, path: String, entry: ArchiveBrowserEntry? = nil) {
            self.name = name
            self.path = path
            self.entry = entry
        }

        var isDirectory: Bool {
            entry?.isDirectory ?? !children.isEmpty
        }
    }

    enum PreviewResult {
        case image(NSImage)
        case text(String)
        case fallback
        case passwordRequired
        case failure(String)
    }

    enum ArchiveOperationResult {
        case success(String?)
        case passwordRequired
        case failure(Error)
    }

    let service: ArchiveBrowserService
    let archiveURL: URL
    private let entryLoadQueue = DispatchQueue(label: "com.fusheng.mac-tool.archive-browser.entries", qos: .userInitiated)
    let previewQueue = DispatchQueue(label: "com.fusheng.mac-tool.archive-browser.preview", qos: .utility)
    let operationQueue = DispatchQueue(label: "com.fusheng.mac-tool.archive-browser.operation", qos: .userInitiated)
    var entries: [ArchiveBrowserEntry] = []
    var rootNodes: [Node] = []
    var visibleNodes: [Node] = []
    var mayRequirePassword = false
    private var archivePassword: String?
    var filterMode: FilterMode = .all
    var sortMode: SortMode = .name
    var conflictPolicy = ArchiveConflict.keepBoth
    var searchQuery = ""
    var isExpanded = false
    var sidebarRootNode: Node?
    var selectedDirectoryPath: String?
    private var entryLoadGeneration = 0
    var previewGeneration = 0
    var isLoadingEntries = false
    var isArchiveOperationRunning = false

    let outlineView = MacActionOutlineView()
    let openButton = MacTextButton(title: "打开", role: .link)
    let sidebarOutlineView = NSOutlineView()
    let statusLabel = NSTextField(labelWithString: "")
    let addButton = ArchiveToolbarButton()
    private let addLabel = NSTextField(labelWithString: "增加")
    private let extractButton = ArchiveToolbarButton()
    private let extractLabel = NSTextField(labelWithString: "提取")
    private let deleteButton = ArchiveToolbarButton()
    private let deleteLabel = NSTextField(labelWithString: "删除")
    private let cleanButton = ArchiveToolbarButton()
    private let cleanLabel = NSTextField(labelWithString: "清理")
    let expandButton = ArchiveToolbarButton()
    let expandLabel = NSTextField(labelWithString: "全部展开")
    let filterPopup = MacSelectControl()
    let sortPopup = MacSelectControl()
    let searchField = MacSearchField()
    let previewImageView = NSImageView()
    let previewTextView = NSTextView()
    let previewTextScrollView = NSScrollView()
    let previewTitleLabel = NSTextField(labelWithString: "选择文件查看详情")
    let previewSubtitleLabel = NSTextField(wrappingLabelWithString: "左侧选择目录，中央选择文件后，这里会显示缩略图和属性。")
    let previewSizeValue = NSTextField(labelWithString: "--")
    let previewPathValue = NSTextField(labelWithString: "--")
    let previewKindValue = NSTextField(labelWithString: "--")
    let previewModifiedValue = NSTextField(labelWithString: "--")
    var compactRows = false

    init(archiveURL: URL, password: String? = nil) throws {
        self.service = try ArchiveBrowserService(archiveURL: archiveURL)
        self.archiveURL = archiveURL
        self.archivePassword = password
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1320, height: 760),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = archiveURL.path
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 1100, height: 560)
        super.init(window: window)
        buildUI()
        reload()
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    func show() {
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true
        window?.backgroundColor = MacAssistantUI.Color.window

        let toolbar = makeToolbar()
        let content = makeContentView()
        let footer = makeFooter()

        contentView.addSubview(toolbar)
        contentView.addSubview(content)
        contentView.addSubview(footer)

        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: contentView.topAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 112),

            content.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            content.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -16),

            footer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    private func makeToolbar() -> NSView {
        let toolbar = LayerBackedView(backgroundColor: MacAssistantUI.Color.window)

        let titleLabel = NSTextField(labelWithString: archiveURL.lastPathComponent)
        titleLabel.font = .systemFont(ofSize: 19, weight: .bold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let pathLabel = NSTextField(labelWithString: archiveURL.path)
        pathLabel.font = .systemFont(ofSize: 11, weight: .regular)
        pathLabel.textColor = MacAssistantUI.Color.mutedText
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let titleStack = NSStackView(views: [titleLabel, pathLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 3
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        let addItem = makeToolbarAction(
            title: "增加",
            symbol: "plus",
            tint: .systemGreen,
            button: addButton,
            label: addLabel,
            action: #selector(addItems),
            enabled: true
        )
        let extractItem = makeToolbarAction(
            title: "提取",
            symbol: "arrow.right.doc.on.clipboard",
            tint: .systemPurple,
            button: extractButton,
            label: extractLabel,
            action: #selector(extractSelected),
            enabled: false
        )
        let extractAllButton = ArchiveToolbarButton()
        let extractAllItem = makeToolbarAction(
            title: "全部解压",
            symbol: "archivebox.fill",
            tint: .systemOrange,
            button: extractAllButton,
            action: #selector(extractAll)
        )
        let deleteItem = makeToolbarAction(
            title: "删除",
            symbol: "xmark",
            tint: .systemRed,
            button: deleteButton,
            label: deleteLabel,
            action: #selector(deleteItems),
            enabled: false
        )
        let cleanItem = makeToolbarAction(
            title: "清理",
            symbol: "paintbrush",
            tint: .systemTeal,
            button: cleanButton,
            label: cleanLabel,
            action: #selector(cleanItems),
            enabled: true
        )
        let expandItem = makeToolbarAction(
            title: "全部展开",
            symbol: "chevron.right",
            tint: MacAssistantUI.Color.accent,
            button: expandButton,
            label: expandLabel,
            action: #selector(toggleExpandAll)
        )

        let buttonStack = NSStackView(views: [addItem, extractItem, extractAllItem, deleteItem, cleanItem, expandItem])
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.spacing = 2
        let actions = MacGlassSurface(buttonStack, placement: .action, radius: 19, inset: 1)

        filterPopup.setAccessibilityLabel("筛选文件类型")
        sortPopup.setAccessibilityLabel("排序方式")
        filterPopup.items = ["全部", "文件", "文件夹"]
        filterPopup.target = self
        filterPopup.action = #selector(filterChanged)
        filterPopup.translatesAutoresizingMaskIntoConstraints = false

        sortPopup.items = ["按名称", "按大小", "按修改日期", "按类型"]
        sortPopup.target = self
        sortPopup.action = #selector(sortChanged)
        sortPopup.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholder = "搜索文件名或路径"
        searchField.onChange = { [weak self] _ in self?.searchChanged() }
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 180).isActive = true

        let viewButton = smallToolbarIcon("list.bullet", action: #selector(toggleListDensity))
        let settingsButton = smallToolbarIcon("gearshape", action: #selector(openArchiveSettings))
        let aboutButton = smallToolbarIcon("info.circle", action: #selector(showArchiveInfo))
        for (button, label) in [(viewButton, "切换列表密度"), (settingsButton, "压缩设置"), (aboutButton, "压缩包信息")] {
            button.toolTip = label
            button.setAccessibilityLabel(label)
        }
        let verify = smallToolbarIcon("checkmark.shield", action: #selector(verifyArchive))
        verify.toolTip = "校验压缩包完整性"
        verify.setAccessibilityLabel(verify.toolTip)
        let utilityStack = NSStackView(views: [verify, viewButton, settingsButton, aboutButton])
        utilityStack.spacing = 2
        let utilities = MacGlassSurface(utilityStack, placement: .action)
        let filters = NSStackView(views: [filterPopup, sortPopup, searchField])
        filters.alignment = .centerY
        filters.spacing = 8
        filters.translatesAutoresizingMaskIntoConstraints = false
        [titleStack, utilities, actions, filters].forEach { toolbar.addSubview($0) }

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 22),
            titleStack.topAnchor.constraint(equalTo: toolbar.topAnchor, constant: 8),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: utilities.leadingAnchor, constant: -20),
            utilities.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -18),
            utilities.centerYAnchor.constraint(equalTo: titleStack.centerYAnchor),
            actions.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 18),
            actions.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: -8),
            actions.trailingAnchor.constraint(lessThanOrEqualTo: filters.leadingAnchor, constant: -14),
            filterPopup.widthAnchor.constraint(equalToConstant: 96),
            sortPopup.widthAnchor.constraint(equalToConstant: 120),
            filters.trailingAnchor.constraint(equalTo: utilities.trailingAnchor),
            filters.centerYAnchor.constraint(equalTo: actions.centerYAnchor)
        ])

        return toolbar
    }

    private func makeToolbarAction(
        title: String,
        symbol: String,
        tint: NSColor,
        button: ArchiveToolbarButton,
        label: NSTextField? = nil,
        action: Selector,
        enabled: Bool = true
    ) -> ArchiveToolbarButton {
        let stateLabel = label ?? NSTextField(labelWithString: title)
        stateLabel.stringValue = title
        button.target = self
        button.action = action
        button.isEnabled = enabled
        button.translatesAutoresizingMaskIntoConstraints = false
        button.configure(title: title, image: configuredSymbol(named: symbol, pointSize: 14, weight: .semibold), tint: tint)
        setToolbarItem(button: button, label: stateLabel, tint: tint, enabled: enabled)

        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: 36),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: title.count > 2 ? 92 : 76)
        ])
        return button
    }

    private func smallToolbarIcon(_ symbol: String, action: Selector) -> ArchiveToolbarButton {
        let button = ArchiveToolbarButton()
        button.configure(
            title: "",
            image: configuredSymbol(named: symbol, pointSize: 13, weight: .medium),
            tint: MacAssistantUI.Color.mutedText
        )
        button.target = self
        button.action = action
        button.isEnabled = true
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 34),
            button.heightAnchor.constraint(equalToConstant: 34)
        ])
        return button
    }

    private func makeContentView() -> NSView {
        let splitView = NSSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.translatesAutoresizingMaskIntoConstraints = false

        let sidebar = MacGlassSurface(makeSidebarView(), placement: .sidebar, radius: 16)
        let list = makeListContainer()
        let inspector = makeInspectorView()

        splitView.addArrangedSubview(sidebar)
        splitView.addArrangedSubview(list)
        splitView.addArrangedSubview(inspector)
        splitView.setHoldingPriority(.init(260), forSubviewAt: 0)
        splitView.setHoldingPriority(.init(260), forSubviewAt: 2)

        NSLayoutConstraint.activate([
            sidebar.widthAnchor.constraint(equalToConstant: 232),
            inspector.widthAnchor.constraint(equalToConstant: 304)
        ])
        return splitView
    }

    private func makeSidebarView() -> NSView {
        let container = LayerBackedView()
        let titleLabel = panelTitle("目录")
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = sidebarOutlineView

        sidebarOutlineView.delegate = self
        sidebarOutlineView.dataSource = self
        sidebarOutlineView.headerView = nil
        sidebarOutlineView.backgroundColor = .clear
        sidebarOutlineView.rowHeight = 30
        sidebarOutlineView.indentationPerLevel = 12
        sidebarOutlineView.intercellSpacing = .zero
        sidebarOutlineView.style = .plain
        sidebarOutlineView.selectionHighlightStyle = .regular
        sidebarOutlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let column = NSTableColumn(identifier: Column.name)
        column.title = ""
        column.minWidth = 180
        column.width = 208
        sidebarOutlineView.addTableColumn(column)
        sidebarOutlineView.outlineTableColumn = column

        container.addSubview(titleLabel)
        container.addSubview(scrollView)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 13),

            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            scrollView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8)
        ])
        return container
    }

    private func makeListContainer() -> NSView {
        let container = panelView()
        let scrollView = makeOutlineScrollView()
        container.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }

    private func makeInspectorView() -> NSView {
        let container = panelView()
        let titleLabel = panelTitle("预览与信息")
        openButton.target = self
        openButton.action = #selector(openSelected)
        openButton.isEnabled = false
        container.addSubview(openButton)

        let previewWell = LayerBackedView(
            backgroundColor: MacAssistantUI.Color.cardHover,
            cornerRadius: 10,
            borderColor: MacAssistantUI.Color.hairline,
            borderWidth: 1
        )
        previewImageView.imageScaling = .scaleProportionallyDown
        previewImageView.contentTintColor = MacAssistantUI.Color.accent
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewWell.addSubview(previewImageView)

        previewTextView.isEditable = false
        previewTextView.isSelectable = true
        previewTextView.drawsBackground = false
        previewTextView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        previewTextView.textColor = .labelColor
        previewTextView.textContainerInset = NSSize(width: 10, height: 10)
        previewTextScrollView.hasVerticalScroller = true
        previewTextScrollView.autohidesScrollers = true
        previewTextScrollView.drawsBackground = false
        previewTextScrollView.borderType = .noBorder
        previewTextScrollView.documentView = previewTextView
        previewTextScrollView.isHidden = true
        previewTextScrollView.translatesAutoresizingMaskIntoConstraints = false
        previewWell.addSubview(previewTextScrollView)

        previewTitleLabel.font = .systemFont(ofSize: 17, weight: .bold)
        previewTitleLabel.textColor = .labelColor
        previewTitleLabel.lineBreakMode = .byTruncatingMiddle
        previewTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        previewSubtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        previewSubtitleLabel.textColor = MacAssistantUI.Color.mutedText
        previewSubtitleLabel.lineBreakMode = .byWordWrapping
        previewSubtitleLabel.maximumNumberOfLines = 3
        previewSubtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let detailsStack = NSStackView(views: [
            detailRow(title: "大小", value: previewSizeValue),
            detailRow(title: "路径", value: previewPathValue),
            detailRow(title: "类型", value: previewKindValue),
            detailRow(title: "修改日期", value: previewModifiedValue)
        ])
        detailsStack.orientation = .vertical
        detailsStack.spacing = 0
        detailsStack.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(titleLabel)
        container.addSubview(previewWell)
        container.addSubview(previewTitleLabel)
        container.addSubview(previewSubtitleLabel)
        container.addSubview(detailsStack)

        let preferredHeight = previewWell.heightAnchor.constraint(equalToConstant: 190)
        preferredHeight.priority = .defaultLow
        NSLayoutConstraint.activate([
            preferredHeight,
            detailsStack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -12),
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: openButton.leadingAnchor, constant: -6),
            openButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            openButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 13),

            previewWell.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 18),
            previewWell.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -18),
            previewWell.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 16),
            previewWell.heightAnchor.constraint(greaterThanOrEqualToConstant: 64),

            previewImageView.leadingAnchor.constraint(equalTo: previewWell.leadingAnchor, constant: 18),
            previewImageView.trailingAnchor.constraint(equalTo: previewWell.trailingAnchor, constant: -18),
            previewImageView.topAnchor.constraint(equalTo: previewWell.topAnchor, constant: 18),
            previewImageView.bottomAnchor.constraint(equalTo: previewWell.bottomAnchor, constant: -18),

            previewTextScrollView.leadingAnchor.constraint(equalTo: previewWell.leadingAnchor, constant: 10),
            previewTextScrollView.trailingAnchor.constraint(equalTo: previewWell.trailingAnchor, constant: -10),
            previewTextScrollView.topAnchor.constraint(equalTo: previewWell.topAnchor, constant: 10),
            previewTextScrollView.bottomAnchor.constraint(equalTo: previewWell.bottomAnchor, constant: -10),

            previewTitleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 18),
            previewTitleLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -18),
            previewTitleLabel.topAnchor.constraint(equalTo: previewWell.bottomAnchor, constant: 18),

            previewSubtitleLabel.leadingAnchor.constraint(equalTo: previewTitleLabel.leadingAnchor),
            previewSubtitleLabel.trailingAnchor.constraint(equalTo: previewTitleLabel.trailingAnchor),
            previewSubtitleLabel.topAnchor.constraint(equalTo: previewTitleLabel.bottomAnchor, constant: 8),

            detailsStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 18),
            detailsStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -18),
            detailsStack.topAnchor.constraint(equalTo: previewSubtitleLabel.bottomAnchor, constant: 18)
        ])

        updatePreviewPlaceholder()
        return container
    }

    private func panelView() -> NSView {
        LayerBackedView(
            backgroundColor: MacAssistantUI.Color.card,
            cornerRadius: 10,
            borderColor: MacAssistantUI.Color.hairline,
            borderWidth: 1
        )
    }

    private func panelTitle(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .bold)
        label.textColor = MacAssistantUI.Color.mutedText
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func detailRow(title: String, value: NSTextField) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = MacAssistantUI.Color.mutedText
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        value.font = .systemFont(ofSize: 12, weight: .semibold)
        value.textColor = .labelColor
        value.alignment = .right
        value.lineBreakMode = .byTruncatingMiddle
        value.translatesAutoresizingMaskIntoConstraints = false

        let separator = LayerBackedView(backgroundColor: MacAssistantUI.Color.separator)

        row.addSubview(titleLabel)
        row.addSubview(value)
        row.addSubview(separator)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 33),

            titleLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            value.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 16),
            value.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            value.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            value.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),

            separator.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
        return row
    }

    private func makeOutlineScrollView() -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = outlineView

        outlineView.delegate = self
        outlineView.dataSource = self
        outlineView.allowsMultipleSelection = true
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.rowHeight = 34
        outlineView.intercellSpacing = NSSize(width: 0, height: 0)
        outlineView.backgroundColor = .clear
        outlineView.gridStyleMask = [.solidHorizontalGridLineMask]
        outlineView.gridColor = MacAssistantUI.Color.hairline
        outlineView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outlineView.registerForDraggedTypes([.fileURL])
        outlineView.setDraggingSourceOperationMask(.copy, forLocal: false)
        outlineView.target = self
        outlineView.doubleAction = #selector(openSelected)
        outlineView.openSelection = { [weak self] in self?.openSelected() }
        outlineView.selectionMenu = { [weak self] in
            guard let self else { return nil }
            let menu = NSMenu()
            if self.selectedNodes().count == 1 {
                menu.addAction(self.openButton.title) { [weak self] in self?.openSelected() }
            }
            if self.extractButton.isEnabled {
                menu.addAction("提取所选项目…") { [weak self] in self?.extractSelected() }
            }
            return menu
        }

        let nameColumn = NSTableColumn(identifier: Column.name)
        nameColumn.title = "名称"
        nameColumn.minWidth = 156
        nameColumn.width = 156
        outlineView.addTableColumn(nameColumn)
        outlineView.outlineTableColumn = nameColumn

        let sizeColumn = NSTableColumn(identifier: Column.size)
        sizeColumn.title = "大小"
        sizeColumn.minWidth = 72
        sizeColumn.width = 74
        outlineView.addTableColumn(sizeColumn)

        let modifiedColumn = NSTableColumn(identifier: Column.modified)
        modifiedColumn.title = "修改日期"
        modifiedColumn.minWidth = 116
        modifiedColumn.width = 128
        outlineView.addTableColumn(modifiedColumn)

        let kindColumn = NSTableColumn(identifier: Column.kind)
        kindColumn.title = "种类"
        kindColumn.minWidth = 92
        kindColumn.width = 92
        outlineView.addTableColumn(kindColumn)
        outlineView.sizeLastColumnToFit()

        return scrollView
    }

    private func makeFooter() -> NSView {
        let footer = LayerBackedView(backgroundColor: MacAssistantUI.Color.card)

        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = .labelColor
        statusLabel.alignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        let separator = LayerBackedView(backgroundColor: MacAssistantUI.Color.separator)

        footer.addSubview(separator)
        footer.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            separator.topAnchor.constraint(equalTo: footer.topAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            statusLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -16),
            statusLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])
        return footer
    }

    func reload(successMessage: String? = nil) {
        entryLoadGeneration += 1
        let generation = entryLoadGeneration
        let password = password
        let sortMode = sortMode
        showLoadingState()

        entryLoadQueue.async { [weak self] in
            guard let self else { return }
            let result: Result<(entries: [ArchiveBrowserEntry], mayRequirePassword: Bool, rootNodes: [Node]), Error> = Result {
                let listed = try self.service.listEntries(password: password)
                return (
                    entries: listed.entries,
                    mayRequirePassword: listed.mayRequirePassword,
                    rootNodes: self.buildTree(from: listed.entries, sortMode: sortMode)
                )
            }

            DispatchQueue.main.async { [weak self] in
                guard let self, self.entryLoadGeneration == generation else { return }
                self.applyLoadResult(result, successMessage: successMessage)
            }
        }
    }

    private func showLoadingState() {
        isLoadingEntries = true
        previewGeneration += 1
        statusLabel.stringValue = "正在读取压缩包列表..."
        entries = []
        rootNodes = []
        visibleNodes = []
        selectedDirectoryPath = nil
        sidebarRootNode = nil
        outlineView.reloadData()
        sidebarOutlineView.reloadData()
        updateSelectionState()
    }

    private func applyLoadResult(
        _ result: Result<(entries: [ArchiveBrowserEntry], mayRequirePassword: Bool, rootNodes: [Node]), Error>,
        successMessage: String?
    ) {
        isLoadingEntries = false
        switch result {
        case .success(let loaded):
            entries = loaded.entries
            mayRequirePassword = loaded.mayRequirePassword
            rootNodes = loaded.rootNodes
            refreshSidebar()
            applyFilter()
            MacMotion.appear(outlineView.enclosingScrollView ?? outlineView, y: 6)
            if let successMessage {
                statusLabel.stringValue = successMessage
            } else {
                updateFooter()
            }
        case .failure(ArchiveBrowserError.passwordRequired):
            guard requestPassword() else {
                statusLabel.stringValue = "已取消输入密码"
                return
            }
            reload(successMessage: successMessage)
        case .failure(let error):
            statusLabel.stringValue = error.localizedDescription
        }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if outlineView === sidebarOutlineView {
            guard let item = item as? Node else {
                return sidebarRootNode == nil ? 0 : 1
            }
            return directoryChildren(of: item).count
        }
        return (item as? Node)?.children.count ?? visibleNodes.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if outlineView === sidebarOutlineView {
            guard let item = item as? Node else {
                return sidebarRootNode!
            }
            return directoryChildren(of: item)[index]
        }
        return ((item as? Node)?.children ?? visibleNodes)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if outlineView === sidebarOutlineView {
            guard let node = item as? Node else { return false }
            return !directoryChildren(of: node).isEmpty
        }
        return (item as? Node)?.children.isEmpty == false
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        outlineView === sidebarOutlineView ? SidebarRowView() : nil
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node, let tableColumn else { return nil }
        if outlineView === sidebarOutlineView {
            return sidebarCell(for: node)
        }

        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: text(for: node, column: tableColumn.identifier))
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = tableColumn.identifier == Column.name ? .byTruncatingMiddle : .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        if tableColumn.identifier == Column.name {
            let imageView = NSImageView(image: icon(for: node))
            imageView.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(imageView)
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: 18),
                imageView.heightAnchor.constraint(equalToConstant: 18),

                label.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 7),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        } else {
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSOutlineView === sidebarOutlineView {
            guard let node = sidebarOutlineView.item(atRow: sidebarOutlineView.selectedRow) as? Node else { return }
            selectedDirectoryPath = node.path.isEmpty ? nil : node.path
            applyFilter()
            MacMotion.appear(outlineView.enclosingScrollView ?? outlineView, x: 7, duration: 0.16)
            return
        }
        updateSelectionState()
    }

    private func sidebarCell(for node: Node) -> NSView {
        let cell = NSTableCellView()
        let imageView = NSImageView(image: configuredSymbol(
            named: node.path.isEmpty ? "archivebox.fill" : "folder.fill",
            pointSize: 14,
            weight: .semibold
        ))
        imageView.contentTintColor = node.path.isEmpty ? MacAssistantUI.Color.accent : MacAssistantUI.Color.amber
        imageView.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: node.name)
        label.font = .systemFont(ofSize: 13, weight: node.path.isEmpty ? .semibold : .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false

        cell.addSubview(imageView)
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 16),
            imageView.heightAnchor.constraint(equalToConstant: 16),

            label.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func selectedNodes() -> [Node] {
        outlineView.selectedRowIndexes.compactMap { row in
            outlineView.item(atRow: row) as? Node
        }
    }

    func selectedEntries() -> [ArchiveBrowserEntry] {
        ArchiveBrowserEntry.selection(entries, under: Set(selectedNodes().map(\.path)))
    }

    var password: String? {
        archivePassword
    }

    func requestPassword() -> Bool {
        do {
            guard let password = try ArchivePasswordPrompt.requestPassword(for: archiveURL, validator: { [service] password in
                try service.validatePassword(password)
            }) else {
                return false
            }
            archivePassword = password
            return true
        } catch {
            statusLabel.stringValue = error.localizedDescription
            return false
        }
    }

    func updateSelectionState() {
        let hasSelection = !selectedEntries().isEmpty
        setToolbarItem(
            button: extractButton,
            label: extractLabel,
            tint: .systemPurple,
            enabled: hasSelection
        )
        setToolbarItem(
            button: deleteButton,
            label: deleteLabel,
            tint: .systemRed,
            enabled: hasSelection
        )
        updateInspector()
    }

    private func updateFooter() {
        let fileCount = entries.filter { !$0.isDirectory }.count
        let folderCount = flattenedDirectories(in: rootNodes).count
        let sizeText = archiveFileSize().map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "--"
        statusLabel.stringValue = "压缩包大小：\(sizeText)，共 \(fileCount) 个文件，\(folderCount) 个文件夹" + (mayRequirePassword ? "，已加密" : "")
    }

    func archiveFileSize() -> Int64? {
        (try? archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }

    func text(for node: Node, column: NSUserInterfaceItemIdentifier) -> String {
        switch column {
        case Column.name:
            return node.name
        case Column.size:
            guard !node.isDirectory, let size = node.entry?.size else { return "--" }
            return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        case Column.modified:
            guard let date = node.entry?.modifiedAt else { return "" }
            return Self.dateFormatter.string(from: date)
        case Column.kind:
            return kindTitle(for: node)
        default:
            return ""
        }
    }

    func kindTitle(for node: Node) -> String {
        if node.isDirectory {
            return "文件夹"
        }
        let ext = URL(fileURLWithPath: node.name).pathExtension
        if let type = UTType(filenameExtension: ext), let description = type.localizedDescription {
            return description
        }
        return ext.isEmpty ? "文件" : "\(ext.uppercased()) 文件"
    }

    nonisolated func kindTitle(for entry: ArchiveBrowserEntry) -> String {
        if entry.isDirectory {
            return "文件夹"
        }
        let ext = URL(fileURLWithPath: entry.displayName).pathExtension
        if let type = UTType(filenameExtension: ext), let description = type.localizedDescription {
            return description
        }
        return ext.isEmpty ? "文件" : "\(ext.uppercased()) 文件"
    }

    func icon(for node: Node) -> NSImage {
        if node.isDirectory {
            return NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil) ?? NSImage()
        }
        let ext = URL(fileURLWithPath: node.name).pathExtension
        if let type = UTType(filenameExtension: ext) {
            return NSWorkspace.shared.icon(for: type)
        }
        return NSImage(systemSymbolName: "doc", accessibilityDescription: nil) ?? NSImage()
    }

    func expandAll() {
        for node in visibleNodes {
            outlineView.expandItem(node, expandChildren: true)
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private func setToolbarItem(button: ArchiveToolbarButton, label: NSTextField, tint: NSColor, enabled: Bool) {
        button.isEnabled = enabled
        button.setTint(tint)
        button.setTitle(label.stringValue)
    }

    func setToolbarButtonSymbol(_ button: ArchiveToolbarButton, named name: String, pointSize: CGFloat, weight: NSFont.Weight) {
        button.setImage(configuredSymbol(named: name, pointSize: pointSize, weight: weight))
    }

    func configuredSymbol(named name: String, pointSize: CGFloat, weight: NSFont.Weight) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
        if #available(macOS 11.0, *) {
            return image.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)) ?? image
        }
        return image
    }
}
