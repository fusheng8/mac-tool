import AppKit

@MainActor final class ArchiveTaskCenter: NSObject {
    static let shared = ArchiveTaskCenter()
    private struct Entry {
        let id: UUID
        let title: String
        var status: String
        var cancel: (() -> Void)?
        var retry: (() -> Void)?
        var location: URL?
        var finished = false
    }

    private var entries: [Entry] = []
    private var panel: NSWindow?
    private let rows = NSStackView()
    private var labels: [UUID: NSTextField] = [:]

    func begin(_ id: UUID, title: String, cancel: (() -> Void)?, retry: @escaping () -> Void) {
        entries.insert(Entry(id: id, title: title, status: "准备中", cancel: cancel, retry: retry), at: 0)
        refresh()
    }

    func update(_ id: UUID, _ detail: String, fraction: Double?) {
        guard let i = entries.firstIndex(where: { $0.id == id && !$0.finished }) else { return }
        let status = (fraction.map { "\(Int(100 * min(1, max(0, $0))))%  ·  " } ?? "") + detail
        entries[i].status = status
        labels[id]?.stringValue = status
        labels[id]?.toolTip = status
    }

    func finish(_ id: UUID, error: String? = nil, location: URL? = nil) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].finished = true
        entries[i].status = error ?? "已完成"
        entries[i].location = location
        entries[i].cancel = nil
        if error == nil { entries[i].retry = nil }
        let expired = Set(entries.filter(\.finished).dropFirst(20).map(\.id))
        entries.removeAll { expired.contains($0.id) }
        refresh()
    }

    @objc func show() {
        if panel == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 360),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "压缩与解压任务"
            window.minSize = NSSize(width: 410, height: 200)
            window.isReleasedWhenClosed = false
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            let document = FlippedView()
            document.translatesAutoresizingMaskIntoConstraints = false
            rows.orientation = .vertical
            rows.alignment = .leading
            rows.spacing = 18
            rows.translatesAutoresizingMaskIntoConstraints = false
            document.addSubview(rows)
            scroll.documentView = document
            window.contentView = scroll
            NSLayoutConstraint.activate([
                document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                rows.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 20),
                rows.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -20),
                rows.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
                rows.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -20)
            ])
            window.center()
            panel = window
        }
        refresh()
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func refresh() {
        guard panel != nil else { return }
        labels.removeAll()
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if entries.isEmpty { rows.addArrangedSubview(MacAssistantUI.caption("本次启动后还没有任务", size: 13)) }
        for (index, entry) in entries.enumerated() {
            let status = MacAssistantUI.caption(entry.status, size: 12)
            labels[entry.id] = status
            let title = MacAssistantUI.title(entry.title, size: 14)
            for label in [title, status] {
                label.lineBreakMode = .byTruncatingMiddle
                label.toolTip = label.stringValue
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let text = NSStackView(views: [title, status])
            text.orientation = .vertical
            text.alignment = .leading
            let row = NSStackView(views: [text])
            if entry.cancel != nil || (entry.finished && (entry.retry != nil || entry.location != nil)) {
                let button = MacTextButton(title: !entry.finished ? "取消" : entry.location == nil ? "重试" : "在 Finder 中显示")
                button.target = self
                button.tag = index
                button.action = #selector(performAction(_:))
                row.addArrangedSubview(button)
            }
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
    }

    @objc private func performAction(_ sender: MacTextButton) {
        guard entries.indices.contains(sender.tag) else { return }
        let entry = entries[sender.tag]
        if !entry.finished { entry.cancel?() }
        else if let url = entry.location { NSWorkspace.shared.open(url) }
        else { entry.retry?() }
    }
}
