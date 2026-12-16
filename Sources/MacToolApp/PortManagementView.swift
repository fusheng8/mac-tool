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

    private var annotations: [Int: PortProject] = UserDefaults.standard.data(forKey: "port.projects")
        .flatMap { try? JSONDecoder().decode([Int: PortProject].self, from: $0) } ?? [:]
    private let interval = MacSelectControl()
    private let seconds = [0, 2, 5, 10]
    private var automatic: Timer?
    private var project: String?
    private var previous: [PortUsage]?
    private var lastChanges = ""
    private let projectButton = MacTextButton(title: "项目", symbolName: "folder")
    private var pendingVerification: [PortUsage] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTimer()
    }

    @objc private func updateTimer() {
        automatic?.invalidate()
        automatic = nil
        let n = seconds[interval.selectedIndex]
        guard window != nil, n > 0 else { return }
        UserDefaults.standard.set(n, forKey: "port.interval")
        let timer = MainRunLoopTimer.make(timeInterval: Double(n), repeats: true) { [weak self] _ in
            guard let self, self.window?.occlusionState.contains(.visible) == true,
                  !self.isHiddenOrHasHiddenAncestor, self.window?.attachedSheet == nil else { return }
            self.refresh(quiet: true)
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .default)
        automatic = timer
    }

    @objc private func setInterval() {
        UserDefaults.standard.set(seconds[interval.selectedIndex], forKey: "port.interval")
        updateTimer()
    }

    @objc private func projects() {
        let menu = NSMenu()
        let alertsKey = "port.changeNotifications"
        let enabled = UserDefaults.standard.bool(forKey: alertsKey)
        menu.addAction(enabled ? "关闭端口变化通知" : "开启端口变化通知") {
            UserDefaults.standard.set(!enabled, forKey: alertsKey)
        }
        menu.addAction("全部项目") { [weak self] in self?.selectProject(nil) }
        menu.addAction("添加端口备注…") { [weak self] in self?.editPort(nil) }
        if !lastChanges.isEmpty {
            menu.addAction("最近变化…") { [weak self] in MacDialog.message("监听变化", self?.lastChanges ?? "") }
        }
        for name in Set(annotations.values.map(\.project)).sorted() {
            menu.addItem(.separator())
            menu.addAction(name.isEmpty ? "未分组" : "筛选 · " + name) { [weak self] in self?.selectProject(name) }
            for port in annotations.keys.sorted() where annotations[port]?.project == name {
                let live = usages.contains { $0.port == port }
                let status = live ? "监听中" : (refreshError == nil && udpError == nil && previous != nil ? "未监听" : "未知")
                menu.addAction("    \(port)   \(annotations[port]?.note ?? "")   ·   \(status) …") { [weak self] in self?.editPort(port) }
            }
        }
        menu.popUp(positioning: nil, at: .zero, in: projectButton)
    }

    private func selectProject(_ name: String?) {
        project = name
        projectButton.title = name == nil ? "项目" : "已筛选"
        projectButton.toolTip = name
        applyFilter()
    }

    private func editPort(_ fixed: Int?) {
        let saved = annotations[fixed ?? 0]
        let fields = (fixed == nil ? [("端口号", "")] : []) + [("项目名称", saved?.project ?? ""), ("端口备注", saved?.note ?? "")]
        guard let values = MacDialog.input(fixed.map { "端口 \($0)" } ?? "添加端口", fields: fields, detail: "按端口号保存，项目和备注都留空可移除。") else { return }
        guard let port = fixed ?? Int(values[0]), (1...65535).contains(port) else { MacDialog.message("端口应为 1 到 65535"); return }
        let text = values.suffix(2).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)) }
        let entry = PortProject(project: text[0], note: text[1])
        annotations[port] = entry.label.isEmpty ? nil : entry
        UserDefaults.standard.set(try? JSONEncoder().encode(annotations), forKey: "port.projects")
        selectProject(nil)
    }

    private let manager: PortManager
    private var udpError: String?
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

    isolated deinit {
        automatic?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    func find(port: Int) {
        selectProject(nil)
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
        interval.items = ["手动刷新", "每 2 秒", "每 5 秒", "每 10 秒"]
        interval.selectedIndex = seconds.firstIndex(of: UserDefaults.standard.integer(forKey: "port.interval")) ?? 0
        interval.setAccessibilityLabel("端口自动刷新间隔")
        interval.widthAnchor.constraint(equalToConstant: 108).isActive = true
        interval.target = self
        interval.action = #selector(setInterval)
        projectButton.target = self
        projectButton.action = #selector(projects)
        let actions = NSStackView(views: [statusLabel, projectButton, interval, MacGlassSurface(refreshButton, placement: .action)])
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

    func refresh() { refresh(quiet: false) }

    private func refresh(quiet: Bool) {
        guard !isLoading else { return }
        isLoading = true
        refreshError = nil
        udpError = nil
        statusLabel.toolTip = nil
        placeholder.toolTip = nil
        refreshButton.isEnabled = false
        if !quiet { statusLabel.stringValue = "正在刷新…" }
        if !quiet && filteredUsages.isEmpty {
            placeholder.showMessage(title: "正在读取监听端口", detail: "可先输入端口号或应用名称", loading: true)
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = Result { try self.manager.scanListeningPorts() }
            DispatchQueue.main.async { [self] in
                self.isLoading = false
                if !quiet { self.refreshButton.spinOnce() }
                self.refreshButton.isEnabled = true

                switch result {
                case .success(let scan):
                    self.usages = scan.usages
                    self.udpError = scan.udpError
                case .failure(let error):
                    self.usages = []
                    self.refreshError = error.localizedDescription
                }
                self.applyFilter(preserve: quiet)
                if self.refreshError == nil && self.udpError == nil {
                    if let previous = self.previous {
                        let change = PortChanges.summary(previous, self.usages)
                        if !change.isEmpty {
                            self.lastChanges = change
                            if quiet && UserDefaults.standard.bool(forKey: "port.changeNotifications") {
                                MacAssistantNotifier.notify(title: "端口监听变化", message: String(change.prefix(180)))
                            }
                            self.statusLabel.stringValue = change
                            self.statusLabel.toolTip = change
                        }
                    }
                    self.previous = self.usages
                }
                for usage in self.pendingVerification {
                    let unknown = self.refreshError != nil || (usage.protocolName == "UDP" && self.udpError != nil)
                    let result = unknown ? "\(usage.port) 释放状态未知，请刷新" : PortChanges.verification(usage, after: self.usages)
                    self.lastChanges = result
                    self.statusLabel.stringValue = result
                    self.statusLabel.toolTip = result
                }
                self.pendingVerification.removeAll()
                if !quiet && !self.filteredUsages.isEmpty { MacMotion.appear(self.scrollView, y: 5) }
            }
        }
    }

    private func applyFilter(preserve: Bool = false) {
        let expanded = expandedRow.flatMap { filteredUsages.indices.contains($0) ? filteredUsages[$0].id : nil }
        let selected = filteredUsages.indices.contains(tableView.selectedRow) ? filteredUsages[tableView.selectedRow].id : nil
        expandedRow = nil
        let query = searchField.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let exact = query.hasPrefix(":") ? ControlCenterRoute.portNumber(query) : nil
        filteredUsages = usages
            .filter { protocolFilter.includes($0) && (!favoritesOnly || favoritePorts.contains($0.port)) }
            .filter { scopeFilter.includes($0) && (project == nil || annotations[$0.port]?.project == project) }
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
                    usage.user, annotations[usage.port]?.label ?? "",
                    favoritePorts.contains(usage.port) ? "常用 收藏 favorite" : ""
                ].contains { $0.lowercased().contains(query) }
            }
        let tcp = usages.lazy.filter { $0.protocolName == "TCP" }.count
        let udp = usages.lazy.filter { $0.protocolName == "UDP" }.count
        counts.stringValue = udpError != nil ? "TCP \(tcp)   ·   UDP 未知" : usages.isEmpty ? "" : "\(usages.count)      TCP \(tcp)   ·   UDP \(udp)"
        sortFilteredUsages()
        if preserve { expandedRow = filteredUsages.firstIndex { $0.id == expanded } }
        updateColumnWidths()
        tableView.reloadData()
        if preserve {
            if let index = filteredUsages.firstIndex(where: { $0.id == selected }) {
                tableView.selectRowIndexes([index], byExtendingSelection: false)
            } else { tableView.deselectAll(nil) }
        } else if !filteredUsages.isEmpty { tableView.scrollRowToVisible(0) }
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
        if let udpError {
            statusLabel.stringValue = "UDP 查询失败，请刷新"
            statusLabel.toolTip = udpError
            if filteredUsages.isEmpty {
                placeholder.showMessage(title: "没有匹配的 TCP 结果", detail: udpError, loading: false)
            }
            return
        }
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
            let titles = NSStackView(views: [name])
            titles.orientation = .vertical
            titles.alignment = .leading
            titles.spacing = 1
            if let text = annotations[usage.port]?.label {
                let label = MacAssistantUI.caption(text, size: 11)
                label.lineBreakMode = .byTruncatingTail
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                titles.addArrangedSubview(label)
            }
            let cell = centeredCell(NSStackView(views: [icon, titles]))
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
        menu.addAction("编辑项目与备注…") { [weak self] in self?.editPort(usage.port) }
        if usage.protocolName == "TCP", ["*", "0.0.0.0", "127.0.0.1", "::", "::1", "localhost"].contains(usage.listenAddress) {
            let host = usage.listenAddress == "::1" || usage.listenAddress == "::" ? "[::1]" : "127.0.0.1"
            let scheme = [443, 8443].contains(usage.port) ? "https" : "http"
            if let url = URL(string: "\(scheme)://\(host):\(usage.port)") {
                menu.addAction("浏览器打开 \(url.absoluteString)") { NSWorkspace.shared.open(url) }
            }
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

    private func verifyStop(_ usage: PortUsage) {
        if isLoading {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.verifyStop(usage) }
            return
        }
        pendingVerification.append(usage)
        refresh()
    }

    private func performStop(_ usage: PortUsage, method: PortStopMethod) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self, manager] in
            let result = Result { try manager.stop(usage, method: method) }
            DispatchQueue.main.async { [weak self] in
                switch result {
                case .success:
                    AppLogger.shared.info("已请求停止端口进程：method=\(method.displayName), port=\(usage.port), pid=\(usage.pid), app=\(usage.displayName)")
                    DispatchQueue.main.asyncAfter(deadline: .now() + (method == .graceful ? 1.2 : 0.5)) { [weak self] in
                        self?.verifyStop(usage)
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
    isolated deinit { timer?.invalidate() }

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
        let timer = MainRunLoopTimer.make(timeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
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
