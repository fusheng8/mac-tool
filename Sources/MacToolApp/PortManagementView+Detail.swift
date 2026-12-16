import AppKit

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

    isolated deinit {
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
        stack.addArrangedSubview(resourceRow(title: "工作目录", field: .directory))
        resourceQueue.async { [weak self, usage] in
            let output = try? PortCommandRunner().run(executableURL: URL(fileURLWithPath: "/usr/sbin/lsof"),
                arguments: ["-a", "-p", "\(usage.pid)", "-d", "cwd", "-Fn"], timeout: 2)
            let path = output.flatMap { String(decoding: $0.stdout, as: UTF8.self).split(separator: "\n").first { $0.hasPrefix("n/") }.map { String($0.dropFirst()) } }
            DispatchQueue.main.async { [weak self] in self?.resourceLabels[.directory]?.stringValue = path ?? "不可用" }
        }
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
        let timer = MainRunLoopTimer.make(timeInterval: 2, repeats: true) { [weak self] _ in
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
    case directory
    case commandLine
}
