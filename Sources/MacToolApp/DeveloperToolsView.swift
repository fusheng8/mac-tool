import AppKit

@MainActor final class DeveloperToolsView: NSView {
    let actions = NSStackView()
    private let search = MacSearchField()
    private let category = MacSelectControl()
    private let scroll = NSScrollView()
    private let rows = NSStackView()
    private let heading = MacAssistantUI.title("", size: 15)
    private let back = MacTextButton(title: "全部工具", symbolName: "chevron.left")
    private let favorite = MacTextButton(title: "收藏", symbolName: "star")
    private var document: DeveloperToolDocument?
    private var selected: DeveloperTool?
    private var matches: [DeveloperTool] = []
    var defaults = UserDefaults.standard
    private var favorites: [String] {
        get { defaults.stringArray(forKey: "developer.favorites") ?? [] }
        set { defaults.set(newValue, forKey: "developer.favorites") }
    }
    private var recent: [String] {
        get { defaults.stringArray(forKey: "developer.recent") ?? [] }
        set { defaults.set(newValue, forKey: "developer.recent") }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        search.placeholder = "搜索名称或关键词，回车打开"
        search.setAccessibilityLabel("搜索开发者工具")
        search.widthAnchor.constraint(equalToConstant: 260).isActive = true
        search.onChange = { [weak self] _ in self?.reload() }
        search.onKeyCommand = { [weak self] event in
            guard let self, [36, 76].contains(event.keyCode), let first = self.matches.first else { return false }
            self.open(first)
            return true
        }
        category.items = ["全部分类", "我的收藏", "最近使用"] + Set(DeveloperTool.all.map(\.category)).sorted()
        category.widthAnchor.constraint(equalToConstant: 146).isActive = true
        category.target = self
        category.action = #selector(reload)
        back.target = self
        back.action = #selector(dismissTool)
        favorite.target = self
        favorite.action = #selector(toggleFavorite)
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actions.spacing = 10
        [heading, back.glassAction(), favorite.glassAction(), category, search].forEach(actions.addArrangedSubview)
        let content = FlippedView()
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = content
        fill(scroll)
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 12
        rows.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(rows)
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            rows.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 2),
            rows.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            rows.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            rows.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        dismissTool()
    }
    required init?(coder: NSCoder) { nil }

    private func fill(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func focusSearch() {
        if selected != nil { dismissTool() }
        search.focusForEditing(selectAll: true)
    }

    private func displayToolbar(detail: Bool) {
        for (i, view) in actions.arrangedSubviews.enumerated() { view.isHidden = (i < 3) != detail }
        scroll.isHidden = detail
    }

    @objc func dismissTool() {
        document?.close()
        document = nil
        selected = nil
        displayToolbar(detail: false)
        reload()
    }

    @objc private func toggleFavorite() {
        guard let tool = selected else { return }
        favorites = favorites.contains(tool.id) ? favorites.filter { $0 != tool.id } : [tool.id] + favorites
        updateFavorite(tool)
    }

    private func updateFavorite(_ tool: DeveloperTool) {
        let saved = favorites.contains(tool.id)
        favorite.title = saved ? "已收藏" : "收藏"
        favorite.symbolName = saved ? "star.fill" : "star"
    }

    func open(_ tool: DeveloperTool) {
        document?.close()
        window?.makeFirstResponder(nil)
        selected = tool
        heading.stringValue = tool.name
        heading.toolTip = tool.english
        recent = Array(([tool.id] + recent.filter { $0 != tool.id }).prefix(12))
        updateFavorite(tool)
        displayToolbar(detail: true)
        let page = DeveloperToolDocument(tool: tool)
        document = page
        fill(page.view)
        page.load()
    }

    @objc private func reindex(_ button: MacTextButton) {
        button.isEnabled = false
        SpotlightActionIndexer.shared.indexActions { [weak button] problem in
            button?.isEnabled = true
            MacDialog.message(
                problem == nil ? "已提交 Spotlight 索引" : "索引更新失败",
                problem ?? "可按 ⌘ 空格输入工具名称。系统更新搜索结果可能需要一些时间。")
        }
    }

    @objc private func reload() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let saved = favorites
        let tools = DeveloperTool.all
        switch category.selectedIndex {
        case 0: matches = tools
        case 1: matches = tools.filter { saved.contains($0.id) }
        case 2: matches = recent.compactMap { id in tools.first { $0.id == id } }
        default: matches = tools.filter { $0.category == category.selectedTitle }
        }
        matches = DeveloperTool.search(search.text, in: matches)
        let summary =
            tools.isEmpty
            ? "未能读取本地工具包" : matches.isEmpty ? "没有匹配的工具" : "\(matches.count) 个工具   ·   本地运行   ·   可用 ⌘ 空格搜索"
        let rebuild = MacTextButton(title: "更新 Spotlight 索引", symbolName: "arrow.clockwise", role: .plain)
        rebuild.target = self
        rebuild.action = #selector(reindex(_:))
        let status = NSStackView(views: [MacAssistantUI.caption(summary, size: 12), NSView(), rebuild])
        rows.addArrangedSubview(status)
        status.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        for offset in stride(from: 0, to: matches.count, by: 3) {
            let line = NSStackView()
            line.distribution = .fillEqually
            line.spacing = 12
            for index in offset..<(offset + 3) {
                guard matches.indices.contains(index) else {
                    line.addArrangedSubview(NSView())
                    continue
                }
                let tool = matches[index]
                let tile = MacActionTile(
                    title: tool.name, detail: tool.category + " · " + tool.english,
                    symbol: saved.contains(tool.id) ? "star.fill" : tool.symbol, compact: true)
                tile.toolTip = tool.name + " · " + tool.english
                tile.onActivate = { [weak self] in self?.open(tool) }
                line.addArrangedSubview(tile)
            }
            rows.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        scroll.contentView.scroll(to: .zero)
    }
}
