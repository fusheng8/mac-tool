import AppKit
import Foundation

final class PortManagementView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private enum ColumnID {
        static let disclosure = NSUserInterfaceItemIdentifier("disclosure")
        static let port = NSUserInterfaceItemIdentifier("port")
        static let proto = NSUserInterfaceItemIdentifier("protocol")
        static let app = NSUserInterfaceItemIdentifier("app")
        static let pid = NSUserInterfaceItemIdentifier("pid")
        static let endpoint = NSUserInterfaceItemIdentifier("endpoint")
        static let details = NSUserInterfaceItemIdentifier("details")
        static let path = NSUserInterfaceItemIdentifier("path")
    }

    private enum ProtocolFilter: Int, CaseIterable {
        case all
        case tcp
        case udp

        var title: String {
            switch self {
            case .all: return "全部协议"
            case .tcp: return "TCP"
            case .udp: return "UDP"
            }
        }

        func includes(_ usage: PortUsage) -> Bool {
            switch self {
            case .all:
                return true
            case .tcp:
                return usage.protocolName == "TCP"
            case .udp:
                return usage.protocolName == "UDP"
            }
        }
    }

    private enum ScopeFilter: Int, CaseIterable {
        case all
        case loopback
        case network

        var title: String {
            switch self {
            case .all: return "全部地址"
            case .loopback: return "仅本机"
            case .network: return "局域网/对外"
            }
        }

        func includes(_ usage: PortUsage) -> Bool {
            switch self {
            case .all:
                return true
            case .loopback:
                return usage.addressScope == .loopback
            case .network:
                return usage.addressScope == .network
            }
        }
    }

    private enum SortField: String, CaseIterable {
        case port
        case app
        case pid
        case proto
        case endpoint
        case path

        var title: String {
            switch self {
            case .port: return "端口"
            case .app: return "应用"
            case .pid: return "PID"
            case .proto: return "协议"
            case .endpoint: return "监听地址"
            case .path: return "路径"
            }
        }
    }

    private let manager: PortManager
    private var refreshError: String?
    private var usages: [PortUsage] = []
    private var filteredUsages: [PortUsage] = []
    private let placeholder = MacLoadingPlaceholderView(title: "", detail: "")
    private var isLoading = false
    private var favoritePorts: Set<Int> = []
    private var protocolFilter: ProtocolFilter = .all
    private var scopeFilter: ScopeFilter = .all
    private var sortField: SortField = .port
    private var sortAscending = true

    private let searchField = MacSearchField()
    private let protocols = MacPillSelector(["全部", "TCP", "UDP"], grouped: false)
    private let favorites = MacIconButton(symbolName: "star")
    private var favoritesOnly = false
    private var expandedRow: Int?
    private let counts = MacAssistantUI.title("", size: 15, weight: .regular)
    private let scopeSelect = MacSelectControl()
    private let sortSelect = MacSelectControl()
    private let refreshButton = MacIconButton(symbolName: "arrow.clockwise")
    private let statusLabel = NSTextField(labelWithString: "")
    private let tableView = MacActionTableView()
    private let scrollView = NSScrollView()
    private let tableHeaderView = PortTableHeaderView()
    private static let favoritePortsKey = "PortManagementView.favoritePorts"

    override func layout() {
        super.layout()
        updateColumnWidths()
    }

    init(manager: PortManager = PortManager()) {
        self.manager = manager
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        favoritePorts = Set(UserDefaults.standard.array(forKey: Self.favoritePortsKey) as? [Int] ?? [])
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func find(port: Int) {
        protocols.selection = 0
        setFavoritesOnly(false)
        scopeSelect.selectedIndex = 0
        protocolFilter = .all
        scopeFilter = .all
        searchField.text = ":\(port)"
        focusSearch()
    }

    func focusSearch() {
        if searchField.isEnabled { searchField.focusForEditing(selectAll: true) }
    }

    private func buildUI() {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 18
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        let filterView = filterToolbar()
        let tableViewContainer = tableContainer()
        root.addArrangedSubview(filterView)
        root.addArrangedSubview(tableViewContainer)

        NSLayoutConstraint.activate([
            filterView.widthAnchor.constraint(equalTo: root.widthAnchor),
            tableViewContainer.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])
    }

    private(set) lazy var pageActions: NSView = {
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.font = .systemFont(ofSize: 14)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .left
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholder = "搜索端口、进程、PID 或路径"
        searchField.toolTip = "输入 :8080 精确查找端口。单击展开，右键复制，点击详情查看进程。"
        searchField.onKeyCommand = { [weak self] event in
            guard let self, [36,76].contains(event.keyCode), !self.isLoading, self.filteredUsages.count == 1 else { return false }
            self.showDetails(for: self.filteredUsages[0])
            return true
        }
        searchField.onChange = { [weak self] _ in
            self?.applyFilter()
        }

        refreshButton.target = self
        refreshButton.action = #selector(refreshAction)
        refreshButton.toolTip = "刷新端口"
        refreshButton.style = .subtle
        refreshButton.tintColor = .labelColor
        searchField.setAccessibilityLabel(searchField.placeholder)
        statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 184).isActive = true
        counts.textColor = .secondaryLabelColor
        let actions = NSStackView(views: [statusLabel, MacGlassSurface(refreshButton, placement: .action)])
        actions.spacing = 10
        actions.alignment = .centerY
        return actions
    }()

    private func filterToolbar() -> NSView {
        let toolbar = LayerBackedView()
        toolbar.heightAnchor.constraint(equalToConstant: 34).isActive = true

        configureSelect(scopeSelect, titles: ScopeFilter.allCases.map(\.title), action: #selector(scopeFilterChanged))
        configureSelect(sortSelect, titles: SortField.allCases.map { "按\($0.title)" }, action: #selector(sortFieldChanged))
        protocols.selection = 0
        protocols.onSelect = { [weak self] index in
            self?.protocols.selection = index
            self?.protocolFilter = ProtocolFilter(rawValue: index) ?? .all
            self?.applyFilter()
            if let self { MacMotion.appear(self.scrollView, y: 4, duration: 0.14) }
        }
        favorites.target = self
        favorites.action = #selector(filterFavorites)
        favorites.style = .subtle
        setFavoritesOnly(false)

        let controls = NSStackView(views: [scopeSelect, sortSelect, protocols, favorites])
        controls.spacing = 12
        controls.translatesAutoresizingMaskIntoConstraints = false
        toolbar.addSubview(controls)
        toolbar.addSubview(searchField)
        NSLayoutConstraint.activate([
            controls.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -8),
            controls.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            searchField.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: controls.leadingAnchor, constant: -28),
            searchField.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            protocols.widthAnchor.constraint(equalToConstant: 228),
            protocols.heightAnchor.constraint(equalToConstant: 32),
            scopeSelect.widthAnchor.constraint(equalToConstant: 124),
            sortSelect.widthAnchor.constraint(equalToConstant: 112)
        ])
        return toolbar
    }

    var summary: NSView { counts }

    private func setFavoritesOnly(_ enabled: Bool) {
        favoritesOnly = enabled
        favorites.symbolName = enabled ? "star.fill" : "star"
        favorites.tintColor = enabled ? .systemOrange : .labelColor
        favorites.toolTip = enabled ? "显示全部端口" : "仅显示常用端口"
        favorites.setAccessibilityLabel(favorites.toolTip)
    }

    @objc private func filterFavorites() {
        setFavoritesOnly(!favoritesOnly)
        applyFilter()
        MacMotion.appear(scrollView, y: 4, duration: 0.14)
    }

    private func configureSelect(_ select: MacSelectControl, titles: [String], action: Selector) {
        select.items = titles
        select.selectedIndex = 0
        select.target = self
        select.action = action
        select.translatesAutoresizingMaskIntoConstraints = false
    }

    private func tableContainer() -> NSView {
        let container = LayerBackedView(backgroundColor: MacAssistantUI.Color.card, cornerRadius: 18)
        tableHeaderView.translatesAutoresizingMaskIntoConstraints = false
        tableHeaderView.onColumnClick = { [weak self] identifier in
            self?.sortByHeader(identifier: identifier)
        }
        container.addSubview(tableHeaderView)

        tableView.delegate = self
        tableView.dataSource = self
        tableView.headerView = nil
        tableView.rowHeight = 54
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.gridStyleMask = []
        tableView.gridColor = MacAssistantUI.Color.hairline
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.allowsMultipleSelection = false
        tableView.intercellSpacing = NSSize(width: 0, height: 3)
        tableView.target = self
        tableView.action = #selector(toggleSelectedPort)
        tableView.rowMenu = { [weak self] in self?.portMenu(row: $0) }
        tableView.openRow = { [weak self] in self?.showRow($0) }

        addColumn(identifier: ColumnID.disclosure, title: "", width: 48)
        addColumn(identifier: ColumnID.port, title: "端口", width: 70, sortField: .port)
        addColumn(identifier: ColumnID.proto, title: "协议", width: 62, sortField: .proto)
        addColumn(identifier: ColumnID.app, title: "应用", width: 130, sortField: .app)
        addColumn(identifier: ColumnID.endpoint, title: "监听地址", width: 150, sortField: .endpoint)
        addColumn(identifier: ColumnID.pid, title: "PID", width: 70, sortField: .pid)
        addColumn(identifier: ColumnID.path, title: "路径", width: 240, sortField: .path)
        addColumn(identifier: ColumnID.details, title: "操作", width: 84)
        updateSortDescriptors()

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(tableClipViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        container.addSubview(scrollView)
        placeholder.isHidden = true
        container.addSubview(placeholder)

        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            placeholder.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: scrollView.topAnchor),
            placeholder.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            tableHeaderView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            tableHeaderView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            tableHeaderView.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            tableHeaderView.heightAnchor.constraint(equalToConstant: 30),

            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            scrollView.topAnchor.constraint(equalTo: tableHeaderView.bottomAnchor, constant: 5),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8)
        ])
        return container
    }

    private func addColumn(identifier: NSUserInterfaceItemIdentifier, title: String, width: CGFloat, sortField: SortField? = nil) {
        let column = NSTableColumn(identifier: identifier)
        column.title = title
        column.width = width
        column.minWidth = min(width, 64)
        column.resizingMask = [.userResizingMask]
        if let sortField {
            column.sortDescriptorPrototype = NSSortDescriptor(key: sortField.rawValue, ascending: true)
        }
        tableView.addTableColumn(column)
    }

    func refresh() {
        guard !isLoading else { return }
        isLoading = true
        refreshError = nil
        statusLabel.toolTip = nil
        placeholder.toolTip = nil
        refreshButton.isEnabled = false
        statusLabel.stringValue = "正在刷新…"
        if filteredUsages.isEmpty {
            placeholder.showMessage(title: "正在读取监听端口", detail: "可先输入端口号或应用名称", loading: true)
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = Result { try self.manager.listListeningPorts() }
            DispatchQueue.main.async { [self] in
                self.isLoading = false
                self.refreshButton.spinOnce()
                self.refreshButton.isEnabled = true

                switch result {
                case .success(let usages):
                    self.usages = usages
                case .failure(let error):
                    self.usages = []
                    self.refreshError = error.localizedDescription
                }
                self.applyFilter()
                if !self.filteredUsages.isEmpty { MacMotion.appear(self.scrollView, y: 5) }
            }
        }
    }

    private func applyFilter() {
        expandedRow = nil
        let query = searchField.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let exact = query.hasPrefix(":") ? ControlCenterRoute.portNumber(query) : nil
        filteredUsages = usages
            .filter { protocolFilter.includes($0) && (!favoritesOnly || favoritePorts.contains($0.port)) }
            .filter { scopeFilter.includes($0) }
            .filter { usage in
                if let exact { return usage.port == exact }
                guard !query.isEmpty else { return true }
                return [
                    "\(usage.port)",
                    usage.protocolName,
                    usage.addressScope.displayName,
                    usage.displayName,
                    usage.command,
                    "\(usage.pid)",
                    usage.endpoint,
                    usage.displayPath,
                    usage.user,
                    favoritePorts.contains(usage.port) ? "常用 收藏 favorite" : ""
                ].contains { $0.lowercased().contains(query) }
            }
        let tcp = usages.lazy.filter { $0.protocolName == "TCP" }.count
        let udp = usages.lazy.filter { $0.protocolName == "UDP" }.count
        counts.stringValue = usages.isEmpty ? "" : "\(usages.count)      TCP \(tcp)   ·   UDP \(udp)"
        sortFilteredUsages()
        updateColumnWidths()
        tableView.reloadData()
        if !filteredUsages.isEmpty { tableView.scrollRowToVisible(0) }
        if isLoading { return }
        placeholder.stopAnimating()
        // A background refresh can finish after navigation. Keep its error on
        // this page and preserve it across filter edits until the next retry.
        if let refreshError {
            if statusLabel.stringValue != "查询失败" { MacMotion.invalidInput(statusLabel) }
            statusLabel.stringValue = "查询失败"
            statusLabel.toolTip = refreshError
            placeholder.toolTip = refreshError
            placeholder.showMessage(title: "无法读取端口，请点击刷新重试",
                                    detail: String(refreshError.prefix(180)), loading: false)
            return
        }
        placeholder.isHidden = !filteredUsages.isEmpty
        if filteredUsages.isEmpty {
            placeholder.showMessage(title: usages.isEmpty ? "未发现监听端口" : "没有匹配的端口",
                                    detail: usages.isEmpty ? "启动服务后点击刷新" : "试试其他关键词，或放宽协议和地址筛选", loading: false)
        }
        statusLabel.stringValue = filteredUsages.isEmpty
            ? "0 个监听端口"
            : "\(filteredUsages.count)/\(usages.count) 个监听端口"
    }

    private func sortFilteredUsages() {
        filteredUsages.sort { lhs, rhs in
            let favorite = favoritePorts.contains(lhs.port)
            if favorite != favoritePorts.contains(rhs.port) { return favorite }
            let result: ComparisonResult
            switch sortField {
            case .port:
                result = compare(lhs.port, rhs.port)
            case .app:
                result = lhs.displayName.localizedStandardCompare(rhs.displayName)
            case .pid:
                result = compare(lhs.pid, rhs.pid)
            case .proto:
                result = lhs.protocolName.localizedStandardCompare(rhs.protocolName)
            case .endpoint:
                result = lhs.endpoint.localizedStandardCompare(rhs.endpoint)
            case .path:
                result = lhs.displayPath.localizedStandardCompare(rhs.displayPath)
            }

            if result == .orderedSame {
                return tieBreak(lhs, rhs)
            }
            return sortAscending ? result == .orderedAscending : result == .orderedDescending
        }
    }

    private func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }

    private func tieBreak(_ lhs: PortUsage, _ rhs: PortUsage) -> Bool {
        if lhs.port != rhs.port {
            return lhs.port < rhs.port
        }
        if lhs.protocolName != rhs.protocolName {
            return lhs.protocolName.localizedStandardCompare(rhs.protocolName) == .orderedAscending
        }
        if lhs.displayName != rhs.displayName {
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
        return lhs.pid < rhs.pid
    }

    private func updateColumnWidths() {
        let contentWidth = scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width - 16
        guard contentWidth >= 500 else { return }
        let tableWidth = floor(contentWidth)
        let disclosureWidth: CGFloat = 48
        let portWidth: CGFloat = 96
        let protoWidth: CGFloat = 90
        let pidWidth: CGFloat = 97
        let detailsWidth: CGFloat = 99
        let flexible = tableWidth - detailsWidth - disclosureWidth - portWidth - protoWidth - pidWidth
        let showPath = tableWidth >= 1210
        let appWidth = floor(flexible * (showPath ? 0.30 : 0.44))
        let endpointWidth = showPath ? floor(flexible * 0.34) : flexible - appWidth
        let pathWidth = flexible - appWidth - endpointWidth
        let widths: [NSUserInterfaceItemIdentifier: CGFloat] = [
            ColumnID.details: detailsWidth,
            ColumnID.disclosure: disclosureWidth,
            ColumnID.port: portWidth,
            ColumnID.proto: protoWidth,
            ColumnID.app: appWidth,
            ColumnID.pid: pidWidth,
            ColumnID.endpoint: endpointWidth,
            ColumnID.path: pathWidth
        ]

        for column in tableView.tableColumns {
            guard let width = widths[column.identifier] else { continue }
            let hidden = column.identifier == ColumnID.path && !showPath
            if column.isHidden != hidden { column.isHidden = hidden }
            if !hidden && column.width != width { column.width = width }
        }
        tableHeaderView.columns = tableView.tableColumns.filter { !$0.isHidden }.map { column in
            PortTableHeaderView.Column(
                identifier: column.identifier,
                title: headerTitle(for: column.identifier),
                width: column.width,
                centered: [ColumnID.details, ColumnID.disclosure, ColumnID.proto].contains(column.identifier)
            )
        }

        if tableView.frame.width != tableWidth { tableView.setFrameSize(NSSize(width: tableWidth, height: tableView.frame.height)) }
    }

    @objc private func tableClipViewBoundsDidChange(_ notification: Notification) {
        tableHeaderView.horizontalOffset = scrollView.contentView.bounds.origin.x
    }

    private func headerTitle(for identifier: NSUserInterfaceItemIdentifier) -> String {
        let title: String
        let field: SortField?
        switch identifier {
        case ColumnID.details: return "操作"
        case ColumnID.disclosure:
            title = ""
            field = nil
        case ColumnID.port:
            title = "端口"
            field = .port
        case ColumnID.proto:
            title = "协议"
            field = .proto
        case ColumnID.app:
            title = "进程"
            field = .app
        case ColumnID.pid:
            title = "PID"
            field = .pid
        case ColumnID.endpoint:
            title = "监听地址"
            field = .endpoint
        case ColumnID.path:
            title = "路径"
            field = .path
        default:
            title = ""
            field = nil
        }

        guard field == sortField else { return title }
        return "\(title) \(sortAscending ? "↑" : "↓")"
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredUsages.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredUsages.indices.contains(row), let identifier = tableColumn?.identifier else {
            return nil
        }
        let usage = filteredUsages[row]

        switch identifier {
        case ColumnID.details:
            let button = MacTextButton(title: "详情  ›", role: .link)
            button.target = self
            button.action = #selector(detailsPressed(_:))
            button.setAccessibilityLabel("查看端口 \(usage.port) 的进程详情")
            return centeredCell(button, leading: 0, trailing: 0, centerHorizontally: true)
        case ColumnID.disclosure:
            let icon = NSImageView()
            icon.image = MacAssistantUI.symbol(expandedRow == row ? "chevron.down" : "chevron.right", pointSize: 12)
            icon.contentTintColor = .secondaryLabelColor
            return centeredCell(icon, leading: 0, trailing: 0, centerHorizontally: true)
        case ColumnID.port:
            let starred = favoritePorts.contains(usage.port)
            let label = MacAssistantUI.title("\(usage.port)", size: 17)
            if starred {
                let star = NSImageView()
                star.image = MacAssistantUI.symbol("star.fill", pointSize: 11)
                star.contentTintColor = .systemOrange
                return centeredCell(NSStackView(views: [label, star]), trailing: 0)
            }
            return centeredCell(label)
        case ColumnID.proto:
            return centeredCell(MacAssistantUI.title(usage.protocolName, size: 14, weight: .regular), centerHorizontally: true)
        case ColumnID.app:
            let icon = NSImageView()
            icon.image = usage.bundlePath.map { NSWorkspace.shared.icon(forFile: $0) } ?? MacAssistantUI.symbol("terminal", pointSize: 18)
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
            let name = MacAssistantUI.title(usage.displayName, size: 15, weight: .medium)
            name.lineBreakMode = .byTruncatingMiddle
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let cell = centeredCell(NSStackView(views: [icon, name]))
            cell.toolTip = usage.displayPath
            return cell
        case ColumnID.pid:
            return textCell("\(usage.pid)", color: .secondaryLabelColor)
        case ColumnID.endpoint:
            return textCell(usage.endpoint, color: .secondaryLabelColor)
        case ColumnID.path:
            let cell = textCell(usage.displayPath, color: .secondaryLabelColor)
            cell.toolTip = usage.displayPath
            return cell
        default:
            return nil
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = PortTableRowView()
        configureExpansion(view, row: row, animated: false)
        return view
    }

    private func configureExpansion(_ view: PortTableRowView, row: Int, animated: Bool) {
        view.detail?.removeFromSuperview()
        if expandedRow == row, filteredUsages.indices.contains(row) {
            let usage = filteredUsages[row]
            let detail = PortInlineSummary(usage: usage) { [weak self] in
                guard let self, self.filteredUsages.indices.contains(row), self.filteredUsages[row] == usage else { return nil }
                return self.portMenu(row: row)
            }
            view.addSubview(detail)
            view.detail = detail
            NSLayoutConstraint.activate([
                detail.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
                detail.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
                detail.topAnchor.constraint(equalTo: view.topAnchor, constant: 54),
                detail.heightAnchor.constraint(equalToConstant: 60)
            ])
            if animated { MacMotion.appear(detail, y: -6) }
        }
        view.needsDisplay = true
    }

    private func textCell(_ text: String, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTableCellView {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        let cell = centeredCell(label)
        cell.toolTip = text
        cell.textField = label
        return cell
    }

    private func centeredCell(_ contentView: NSView, leading: CGFloat = 10, trailing: CGFloat = 10, centerHorizontally: Bool = false) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.translatesAutoresizingMaskIntoConstraints = false
        contentView.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(contentView)

        var constraints = [
            contentView.centerYAnchor.constraint(equalTo: cell.topAnchor, constant: 27),
            contentView.topAnchor.constraint(greaterThanOrEqualTo: cell.topAnchor, constant: 2),
            contentView.bottomAnchor.constraint(lessThanOrEqualTo: cell.bottomAnchor, constant: -2)
        ]

        if centerHorizontally {
            constraints.append(contentView.centerXAnchor.constraint(equalTo: cell.centerXAnchor))
            constraints.append(contentView.leadingAnchor.constraint(greaterThanOrEqualTo: cell.leadingAnchor, constant: leading))
            constraints.append(contentView.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -trailing))
        } else {
            constraints.append(contentView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: leading))
            constraints.append(contentView.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -trailing))
        }

        NSLayoutConstraint.activate(constraints)
        return cell
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first,
              let key = descriptor.key,
              let field = SortField(rawValue: key) else {
            return
        }
        sortField = field
        sortAscending = descriptor.ascending
        MacMotion.replaceContent(scrollView)
        sortSelect.selectedIndex = SortField.allCases.firstIndex(of: field) ?? 0
        applyFilter()
    }

    @objc private func refreshAction() {
        refresh()
    }

    @objc private func scopeFilterChanged() {
        scopeFilter = ScopeFilter(rawValue: scopeSelect.selectedIndex) ?? .all
        applyFilter()
        MacMotion.appear(scrollView, y: 4, duration: 0.14)
    }

    @objc private func sortFieldChanged() {
        let index = sortSelect.selectedIndex
        sortField = SortField.allCases.indices.contains(index) ? SortField.allCases[index] : .port
        updateSortDescriptors()
        applyFilter()
    }

    @objc private func toggleSelectedPort() {
        let column = tableView.clickedColumn
        let row = tableView.clickedRow
        guard filteredUsages.indices.contains(row), tableView.tableColumns.indices.contains(column),
              tableView.tableColumns[column].identifier != ColumnID.details else { return }
        toggleExpansion(at: row)
    }

    func toggleExpansion(at row: Int) {
        guard filteredUsages.indices.contains(row) else { return }
        var changed = IndexSet(integer: row)
        if let expandedRow { changed.insert(expandedRow) }
        expandedRow = expandedRow == row ? nil : row
        let animated = MacMotion.enabled(in: tableView)
        for index in changed {
            guard let view = tableView.rowView(atRow: index, makeIfNecessary: false) as? PortTableRowView else { continue }
            configureExpansion(view, row: index, animated: animated)
            let cell = tableView.view(atColumn: 0, row: index, makeIfNecessary: false)
            if let icon = cell?.subviews.first as? NSImageView {
                let open = index == expandedRow
                icon.image = MacAssistantUI.symbol(open ? "chevron.down" : "chevron.right", pointSize: 12)
                if animated { MacMotion.rotate(icon, by: open ? .pi / 2 : -.pi / 2) }
            }
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? MacMotion.transition : 0
            context.timingFunction = MacMotion.ease
            context.allowsImplicitAnimation = animated
            tableView.noteHeightOfRows(withIndexesChanged: changed)
        }
        tableView.scrollRowToVisible(row)
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        expandedRow == row ? 114 : 54
    }

    @objc private func detailsPressed(_ sender: MacTextButton) {
        showRow(tableView.row(for: sender))
    }

    private func showRow(_ row: Int) {
        guard filteredUsages.indices.contains(row) else { return }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        showDetails(for: filteredUsages[row])
    }

    private func portMenu(row: Int) -> NSMenu? {
        guard filteredUsages.indices.contains(row) else { return nil }
        let usage = filteredUsages[row]
        let menu = NSMenu()
        menu.addAction(expandedRow == row ? "收起资源摘要" : "展开资源摘要") { [weak self] in
            guard let self, let current = self.filteredUsages.firstIndex(of: usage) else { return }
            self.toggleExpansion(at: current)
        }
        menu.addAction("查看进程详情") { [weak self] in self?.showDetails(for: usage) }
        menu.addAction(favoritePorts.contains(usage.port) ? "取消常用端口" : "标记为常用端口") { [weak self] in
            self?.toggleFavoritePort(usage.port)
        }
        menu.addItem(.separator())
        func copy(_ title: String, _ text: String) {
            menu.addAction(title) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
        copy("复制端口号 \(usage.port)", String(usage.port))
        copy("复制监听地址", usage.endpoint)
        copy("复制 PID \(usage.pid)", String(usage.pid))
        if !usage.executablePath.isEmpty { copy("复制可执行文件路径", usage.executablePath) }
        if let url = manager.locationURL(for: usage) {
            menu.addAction("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        menu.addItem(.separator())
        menu.addAction("强行停止…") { [weak self] in self?.stop(usage, method: .kill) }
        menu.autoenablesItems = false
        if let force = menu.items.last {
            force.isEnabled = usage.canRequestStop
            force.toolTip = force.isEnabled ? "强行停止 \(usage.displayName)（PID \(usage.pid)）" : "无法安全确认目标进程，或此进程受保护"
            force.image = MacAssistantUI.symbol("xmark.octagon", pointSize: 14)
        }
        return menu
    }

    private func showDetails(for usage: PortUsage) {
        guard let window, window.attachedSheet == nil else { return }
        let controller = PortDetailWindowController(usage: usage, manager: manager)
        controller.present(on: window) { [weak self] response in
            if case .stop(let method) = response { self?.stop(usage, method: method) }
        }
    }

    private func stop(_ usage: PortUsage, method: PortStopMethod) {
        guard usage.canRequestStop, let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        let action = method == .kill ? "强行停止" : method.displayName
        alert.messageText = "确认\(action)「\(usage.displayName)」？"
        let target = "PID \(usage.pid)  ·  \(usage.protocolName)  ·  \(usage.endpoint)"
        alert.informativeText = "\(target)\n\n\(method.riskDescription)\n此操作会影响该进程占用的所有端口。"
        alert.alertStyle = method == .kill ? .critical : (method == .terminate ? .warning : .informational)
        let cancel = alert.addButton(withTitle: "取消")
        let confirm = alert.addButton(withTitle: action)
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = ""
        cancel.keyEquivalent = "\u{1b}"
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            self.performStop(usage, method: method)
        }
    }

    private func performStop(_ usage: PortUsage, method: PortStopMethod) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self, manager] in
            let result = Result { try manager.stop(usage, method: method) }
            DispatchQueue.main.async { [weak self] in
                switch result {
                case .success:
                    AppLogger.shared.info("已请求停止端口进程：method=\(method.displayName), port=\(usage.port), pid=\(usage.pid), app=\(usage.displayName)")
                    DispatchQueue.main.asyncAfter(deadline: .now() + (method == .graceful ? 1.2 : 0.5)) { [weak self] in
                        self?.refresh()
                    }
                case .failure(let error):
                    self?.showAlert(title: "停止失败", message: error.localizedDescription)
                }
            }
        }
    }

    private func toggleFavoritePort(_ port: Int) {
        if favoritePorts.contains(port) {
            favoritePorts.remove(port)
        } else {
            favoritePorts.insert(port)
        }
        UserDefaults.standard.set(Array(favoritePorts).sorted(), forKey: Self.favoritePortsKey)
        applyFilter()
    }

    private func updateSortDescriptors() {
        let descriptor = NSSortDescriptor(key: sortField.rawValue, ascending: sortAscending)
        if tableView.sortDescriptors != [descriptor] {
            tableView.sortDescriptors = [descriptor]
        }
    }

    private func sortByHeader(identifier: NSUserInterfaceItemIdentifier) {
        guard let field = sortField(for: identifier) else { return }
        if sortField == field {
            sortAscending.toggle()
        } else {
            sortField = field
            sortAscending = true
        }
        sortSelect.selectedIndex = SortField.allCases.firstIndex(of: sortField) ?? 0
        updateSortDescriptors()
        applyFilter()
    }

    private func sortField(for identifier: NSUserInterfaceItemIdentifier) -> SortField? {
        switch identifier {
        case ColumnID.port:
            return .port
        case ColumnID.proto:
            return .proto
        case ColumnID.app:
            return .app
        case ColumnID.pid:
            return .pid
        case ColumnID.endpoint:
            return .endpoint
        case ColumnID.path:
            return .path
        default:
            return nil
        }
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

private final class PortInlineSummary: NSView {
    private let usage: PortUsage
    private let actions: () -> NSMenu?
    private let stats = MacAssistantUI.title("正在读取进程…", size: 14, weight: .medium)
    private let trend = PortTrend()
    private var timer: Timer?
    private var baseline: (time: TimeInterval, cpu: UInt64)?

    init(usage: PortUsage, actions: @escaping () -> NSMenu?) {
        self.usage = usage
        self.actions = actions
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let copy = MacTextButton(title: "复制地址", symbolName: "doc.on.doc", role: .plain)
        copy.target = self
        copy.action = #selector(copyAddress(_:))
        let more = MacIconButton(symbolName: "ellipsis")
        more.target = self
        more.style = .subtle
        more.action = #selector(showActions(_:))
        trend.translatesAutoresizingMaskIntoConstraints = false
        [trend, stats, copy, more].forEach {
            addSubview($0)
            $0.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            trend.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            trend.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.22),
            trend.heightAnchor.constraint(equalToConstant: 26),
            stats.leadingAnchor.constraint(equalTo: trend.trailingAnchor, constant: 30),
            copy.leadingAnchor.constraint(greaterThanOrEqualTo: stats.trailingAnchor, constant: 12),
            copy.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -15),
            more.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        ])
    }
    required init?(coder: NSCoder) { nil }
    deinit { timer?.invalidate() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(updateVisibility),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        updateVisibility()
    }

    override func viewDidHide() { super.viewDidHide(); updateVisibility() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateVisibility() }

    @objc private func updateVisibility() {
        timer?.invalidate()
        timer = nil
        baseline = nil
        guard window?.occlusionState.contains(.visible) == true, !isHiddenOrHasHiddenAncestor else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
        timer.tolerance = 0.3
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        sample()
    }

    @objc private func showActions(_ sender: MacIconButton) {
        actions()?.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc private func copyAddress(_ sender: MacTextButton) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(usage.endpoint, forType: .string) { sender.confirmCopy() }
    }

    private func sample() {
        guard !visibleRect.isEmpty, !isHiddenOrHasHiddenAncestor else { baseline = nil; return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let task = PortManager.taskInfo(pid: usage.pid),
              usage.processIdentity == nil || DarwinPortProcessInspector().identity(pid: usage.pid) == usage.processIdentity else {
            stats.stringValue = "进程已退出或无法读取，请刷新"
            timer?.invalidate()
            return
        }
        var cpu = "—"
        if let baseline, now > baseline.time, task.cpuNanos >= baseline.cpu {
            let percent = Double(task.cpuNanos - baseline.cpu) / (now - baseline.time) / 1e7
            cpu = String(format: "%.1f%%", percent)
            trend.append(percent)
        }
        baseline = (now, task.cpuNanos)
        let memory = ByteCountFormatter.string(fromByteCount: Int64(clamping: task.residentMemoryBytes), countStyle: .memory)
        stats.stringValue = "CPU   \(cpu)         内存   \(memory)"
    }
}

private final class PortTrend: NSView {
    private var values: [Double] = []
    func append(_ percent: Double) {
        values.append(percent)
        if values.count > 30 { values.removeFirst() }
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let peak = max(1, values.max() ?? 0)
        let path = NSBezierPath()
        for (index, value) in values.enumerated() {
            let p = NSPoint(x: bounds.width * CGFloat(index) / CGFloat(max(1, values.count - 1)),
                            y: 1 + (bounds.height - 2) * value / peak)
            if index == 0 { path.move(to: p) }
            path.line(to: p)
        }
        MacAssistantUI.Color.accent.setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

private final class PortTableRowView: NSTableRowView {
    weak var detail: PortInlineSummary?

    // AppKit stretches each column cell to the full expanded row height.
    // Route clicks in the lower strip to its controls before those cells.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let detail,
           let hit = detail.hitTest(convert(point, from: superview)) { return hit }
        return super.hitTest(point)
    }

    private var hovered = false { didSet { needsDisplay = true } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func drawBackground(in dirtyRect: NSRect) {
        let rect = NSRect(x: 4, y: 3, width: max(0, bounds.width - 8), height: 48)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        (bounds.height > 80 || isSelected ? MacAssistantUI.Color.sidebarSelected : hovered ? MacAssistantUI.Color.hairline : .clear).setFill()
        path.fill()

        if !isSelected {
            MacAssistantUI.Color.separator.setFill()
            NSRect(x: 10, y: 0, width: max(0, bounds.width - 20), height: 1).fill(using: .sourceOver)
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let rect = NSRect(x: 4, y: 3, width: max(0, bounds.width - 8), height: 48)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        MacAssistantUI.Color.accent.withAlphaComponent(0.12).setFill()
        path.fill()
        MacAssistantUI.Color.accent.withAlphaComponent(0.35).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private final class PortTableHeaderView: NSView {
    struct Column {
        let identifier: NSUserInterfaceItemIdentifier
        let title: String
        let width: CGFloat
        let centered: Bool
    }

    var columns: [Column] = [] {
        didSet { needsDisplay = true }
    }

    var horizontalOffset: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    var onColumnClick: ((NSUserInterfaceItemIdentifier) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let targetX = point.x + horizontalOffset
        var x: CGFloat = 0
        for column in columns {
            let range = x..<(x + column.width)
            if range.contains(targetX) {
                onColumnClick?(column.identifier)
                return
            }
            x += column.width
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        var x: CGFloat = -horizontalOffset
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor
        ]

        for column in columns {
            let rect = NSRect(x: x, y: 0, width: column.width, height: bounds.height)
            guard rect.maxX >= 0, rect.minX <= bounds.width else {
                x += column.width
                continue
            }
            let textSize = (column.title as NSString).size(withAttributes: attributes)
            let textX = column.centered ? rect.midX - textSize.width / 2 : rect.minX + 12
            column.title.draw(
                in: NSRect(x: textX, y: floor((bounds.height - textSize.height) / 2) - 0.5, width: min(textSize.width + 2, rect.width - 16), height: textSize.height),
                withAttributes: attributes
            )

            x += column.width
        }
    }
}

enum PortDetailResponse {
    case close
    case stop(PortStopMethod)
}

final class PortDetailWindowController: NSWindowController, NSWindowDelegate {
    private let usage: PortUsage
    private let manager: PortManager
    private let resourceQueue = DispatchQueue(label: "com.fusheng.mac-tool.port-detail-resource", qos: .utility)
    private var response: PortDetailResponse = .close
    private var refreshTimer: Timer?
    private var baseline: PortManager.ResourceBaseline?
    private var resourceLabels: [ResourceField: NSTextField] = [:]
    private var stopButton: MacTextButton?
    private var stopMethodPopup: MacSelectControl?
    private var isProcessAlive = true
    private var isResourceSnapshotLoading = false

    init(usage: PortUsage, manager: PortManager) {
        self.usage = usage
        self.manager = manager
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 580),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "端口详情"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    func present(on parent: NSWindow, completion: @escaping (PortDetailResponse) -> Void) {
        guard let window else { return }
        parent.beginSheet(window) { [self] _ in
            refreshTimer?.invalidate()
            completion(response)
        }
        startRefreshing()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true {
            startRefreshing()
        } else {
            refreshTimer?.invalidate()
            refreshTimer = nil
            baseline = nil
        }
    }

    deinit {
        refreshTimer?.invalidate()
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true
        window?.backgroundColor = MacAssistantUI.Color.window

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 16
        root.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        root.addArrangedSubview(headerView())
        root.addArrangedSubview(detailCard())
        root.addArrangedSubview(buttonRow())
    }

    private func headerView() -> NSView {
        let title = MacAssistantUI.title("\(usage.displayName) 正在监听 \(usage.port)", size: 17, weight: .bold)
        title.maximumNumberOfLines = 2
        let subtitle = MacAssistantUI.caption("停止进程会影响它占用的所有端口，请先确认进程和路径。", size: 12)
        subtitle.maximumNumberOfLines = 2

        let stack = NSStackView(views: [title, subtitle])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: 512).isActive = true
        return stack
    }

    private func detailCard() -> NSView {
        let card = LayerBackedView()
        card.widthAnchor.constraint(equalToConstant: 512).isActive = true

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        stack.addArrangedSubview(detailRow(title: "端口", value: "\(usage.port)"))
        stack.addArrangedSubview(detailRow(title: "协议", value: usage.protocolName))
        stack.addArrangedSubview(detailRow(title: "监听地址", value: usage.endpoint))
        stack.addArrangedSubview(detailRow(title: "地址范围", value: usage.addressScope.displayName))
        stack.addArrangedSubview(detailRow(title: "应用", value: usage.displayName))
        stack.addArrangedSubview(detailRow(title: "命令", value: usage.command))
        stack.addArrangedSubview(detailRow(title: "PID", value: "\(usage.pid)"))
        stack.addArrangedSubview(detailRow(title: "用户", value: usage.user.isEmpty ? "未知" : usage.user))
        stack.addArrangedSubview(sectionSeparator())
        stack.addArrangedSubview(resourceRow(title: "CPU", field: .cpu))
        stack.addArrangedSubview(resourceRow(title: "内存", field: .memory))
        stack.addArrangedSubview(resourceRow(title: "虚拟内存", field: .virtualMemory))
        stack.addArrangedSubview(resourceRow(title: "线程数", field: .threads))
        stack.addArrangedSubview(resourceRow(title: "文件描述符", field: .openFiles))
        stack.addArrangedSubview(resourceRow(title: "父进程", field: .parentPID))
        stack.addArrangedSubview(resourceRow(title: "状态", field: .state))
        stack.addArrangedSubview(resourceRow(title: "运行时长", field: .elapsed))
        stack.addArrangedSubview(resourceRow(title: "启动命令", field: .commandLine))
        stack.addArrangedSubview(sectionSeparator())
        stack.addArrangedSubview(detailRow(title: "路径", value: usage.displayPath))
        if !usage.executablePath.isEmpty, usage.executablePath != usage.displayPath {
            stack.addArrangedSubview(detailRow(title: "可执行文件", value: usage.executablePath))
        }

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])
        return card
    }

    private func resourceRow(title: String, field: ResourceField) -> NSView {
        let row = detailRow(title: title, value: "读取中...")
        if let valueLabel = row.subviews.compactMap({ $0 as? NSTextField }).last {
            resourceLabels[field] = valueLabel
        }
        return row
    }

    private func detailRow(title: String, value: String) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let valueLabel = NSTextField(wrappingLabelWithString: value)
        valueLabel.font = .systemFont(ofSize: 12, weight: .regular)
        valueLabel.textColor = .labelColor
        valueLabel.isSelectable = true
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.maximumNumberOfLines = 2
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(titleLabel)
        row.addSubview(valueLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 1),
            titleLabel.widthAnchor.constraint(equalToConstant: 78),

            valueLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 12),
            valueLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            valueLabel.topAnchor.constraint(equalTo: row.topAnchor),
            valueLabel.bottomAnchor.constraint(equalTo: row.bottomAnchor),

            row.widthAnchor.constraint(equalToConstant: 484)
        ])
        return row
    }

    private func sectionSeparator() -> NSView {
        let separator = MacAssistantUI.separator()
        separator.widthAnchor.constraint(equalToConstant: 484).isActive = true
        return separator
    }

    private func formattedCPU(_ value: Double?) -> String {
        guard let value else { return "未知" }
        return String(format: "%.1f%%", value)
    }

    private func formattedBytes(_ value: UInt64?) -> String {
        guard let value else { return "未知" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .memory
        return formatter.string(fromByteCount: Int64(value))
    }

    private func formattedCount(_ value: Int?) -> String {
        guard let value else { return "未知" }
        return "\(value)"
    }

    private func formattedPID(_ value: Int32?) -> String {
        guard let value else { return "未知" }
        return "\(value)"
    }

    private func buttonRow() -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: 512).isActive = true
        row.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let closeButton = MacTextButton(title: "关闭", role: .primary)
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        let closeAction = closeButton.glassAction()
        row.addSubview(closeAction)

        var constraints = [
            closeAction.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            closeAction.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            closeAction.widthAnchor.constraint(greaterThanOrEqualToConstant: 86)
        ]

        if usage.pid != getpid() {
            let revealButton = MacTextButton(title: "打开位置")
            revealButton.target = self
            revealButton.action = #selector(revealProcessLocation)
            revealButton.translatesAutoresizingMaskIntoConstraints = false
            revealButton.isEnabled = manager.locationURL(for: usage) != nil
            row.addSubview(revealButton)

            let copyKillButton = MacTextButton(title: "复制命令")
            copyKillButton.target = self
            copyKillButton.action = #selector(copyKillCommand)
            copyKillButton.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(copyKillButton)

            let stopMethodPopup = MacSelectControl()
            stopMethodPopup.isEnabled = usage.canRequestStop
            stopMethodPopup.items = PortStopMethod.allCases.map(\.displayName)
            stopMethodPopup.selectedIndex = PortStopMethod.allCases.firstIndex(of: .terminate) ?? 1
            stopMethodPopup.toolTip = "正常退出风险最低，TERM 可清理，KILL 立即强制结束。"
            stopMethodPopup.translatesAutoresizingMaskIntoConstraints = false
            self.stopMethodPopup = stopMethodPopup
            row.addSubview(stopMethodPopup)

            let stopButton = MacTextButton(title: "停止运行", role: .destructive)
            stopButton.isEnabled = usage.canRequestStop
            stopButton.target = self
            stopButton.action = #selector(stopPressed)
            stopButton.translatesAutoresizingMaskIntoConstraints = false
            self.stopButton = stopButton
            row.addSubview(stopButton)
            constraints.append(contentsOf: [
                stopButton.trailingAnchor.constraint(equalTo: closeAction.leadingAnchor, constant: -10),
                stopButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                stopButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 96),

                stopMethodPopup.trailingAnchor.constraint(equalTo: stopButton.leadingAnchor, constant: -8),
                stopMethodPopup.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                stopMethodPopup.widthAnchor.constraint(equalToConstant: 112),

                copyKillButton.trailingAnchor.constraint(equalTo: stopMethodPopup.leadingAnchor, constant: -8),
                copyKillButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                copyKillButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 82),

                revealButton.trailingAnchor.constraint(equalTo: copyKillButton.leadingAnchor, constant: -8),
                revealButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                revealButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 78)
            ])
        }

        NSLayoutConstraint.activate(constraints)
        return row
    }

    private func startRefreshing() {
        guard refreshTimer == nil, window?.sheetParent != nil, isProcessAlive,
              window?.occlusionState.contains(.visible) == true else { return }
        updateResourceSnapshot()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.updateResourceSnapshot()
        }
        timer.tolerance = 0.3
        refreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateResourceSnapshot() {
        guard !isResourceSnapshotLoading else {
            return
        }
        isResourceSnapshotLoading = true
        resourceQueue.async { [weak self, usage, manager, baseline] in
            let result = Result { try manager.resourceSnapshot(for: usage, previous: baseline) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isResourceSnapshotLoading = false
                guard self.window?.isVisible == true else { return }
                switch result {
                case .success(let (snapshot, baseline)):
                    self.baseline = baseline
                    self.isProcessAlive = true
                    self.stopButton?.isEnabled = self.usage.canRequestStop
                    self.stopMethodPopup?.isEnabled = self.usage.canRequestStop
                    self.apply(snapshot: snapshot)
                case .failure:
                    self.refreshTimer?.invalidate()
                    self.refreshTimer = nil
                    self.isProcessAlive = false
                    self.stopButton?.isEnabled = false
                    self.stopMethodPopup?.isEnabled = false
                    self.applyExitedState()
                }
            }
        }
    }

    private func apply(snapshot: ProcessResourceSnapshot) {
        resourceLabels[.cpu]?.stringValue = formattedCPU(snapshot.cpuPercent)
        resourceLabels[.memory]?.stringValue = formattedBytes(snapshot.residentMemoryBytes)
        resourceLabels[.virtualMemory]?.stringValue = formattedBytes(snapshot.virtualMemoryBytes)
        resourceLabels[.threads]?.stringValue = formattedCount(snapshot.threadCount)
        resourceLabels[.openFiles]?.stringValue = formattedCount(snapshot.openFileCount)
        resourceLabels[.parentPID]?.stringValue = formattedPID(snapshot.parentPID)
        resourceLabels[.state]?.stringValue = snapshot.state.isEmpty ? "未知" : snapshot.state
        resourceLabels[.elapsed]?.stringValue = snapshot.elapsedTime.isEmpty ? "未知" : snapshot.elapsedTime
        resourceLabels[.commandLine]?.stringValue = snapshot.commandLine.isEmpty ? "未知" : snapshot.commandLine
    }

    private func applyExitedState() {
        resourceLabels[.cpu]?.stringValue = "进程已退出"
        resourceLabels[.memory]?.stringValue = "进程已退出"
        resourceLabels[.virtualMemory]?.stringValue = "进程已退出"
        resourceLabels[.threads]?.stringValue = "进程已退出"
        resourceLabels[.openFiles]?.stringValue = "进程已退出"
        resourceLabels[.parentPID]?.stringValue = "进程已退出"
        resourceLabels[.state]?.stringValue = "进程已退出"
        resourceLabels[.elapsed]?.stringValue = "进程已退出"
        resourceLabels[.commandLine]?.stringValue = "进程已退出"
    }

    @objc private func closePressed() {
        response = .close
        closeSheet()
    }

    @objc private func stopPressed() {
        guard isProcessAlive else { return }
        let index = stopMethodPopup?.selectedIndex ?? PortStopMethod.allCases.firstIndex(of: .terminate) ?? 1
        let method = PortStopMethod.allCases.indices.contains(index) ? PortStopMethod.allCases[index] : .terminate
        response = .stop(method)
        closeSheet()
    }

    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
        isResourceSnapshotLoading = false
    }

    @objc private func copyKillCommand() {
        let index = stopMethodPopup?.selectedIndex ?? PortStopMethod.allCases.firstIndex(of: .terminate) ?? 1
        let method = PortStopMethod.allCases.indices.contains(index) ? PortStopMethod.allCases[index] : .terminate
        guard let command = manager.shellKillCommand(pid: usage.pid, method: method) else {
            showInlineAlert(title: "无法复制命令", message: "正常退出不是 shell kill 命令，请选择 TERM 或 KILL。")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        MacAssistantNotifier.notify(title: "已复制端口命令", message: command)
    }

    @objc private func revealProcessLocation() {
        guard let url = manager.locationURL(for: usage) else {
            showInlineAlert(title: "找不到进程位置", message: usage.displayPath)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func showInlineAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func closeSheet() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let window { window.sheetParent?.endSheet(window) }
    }
}

private enum ResourceField: Hashable {
    case cpu
    case memory
    case virtualMemory
    case threads
    case openFiles
    case parentPID
    case state
    case elapsed
    case commandLine
}
