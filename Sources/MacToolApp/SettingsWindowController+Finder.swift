import AppKit
import ApplicationServices
import CoreGraphics
import CoreServices
import Foundation
import MacToolCore
import UniformTypeIdentifiers

extension SettingsWindowController {
    func contextMenuGeneralSection() -> NSView {
        let tools = MacSwitchControl()
        tools.state = store.contextMenu.fileToolsEnabled == false ? .off : .on
        tools.target = self
        tools.action = #selector(toggleFinderTools(_:))
        let shortcuts = MacTextButton(title: "管理…")
        shortcuts.target = self
        shortcuts.action = #selector(editShortcuts)
        return section(title: "", rows: [
            controlRow(title: "打开方式与文件模板", detail: "已添加 \(store.contextMenu.shortcuts?.count ?? 0) 项。模板保留在原位置。", control: shortcuts),
            switchRow(title: "文件工具", detail: "重命名、复制文件名和相对路径、校验、图片转换和空间分析。", control: tools),
            switchRow(title: "启用自定义右键菜单", detail: "在 Finder 空白处或文件上右键，显示增强功能。", control: contextMenuEnabledSwitch),
            hintRow("用箭头调整顺序。若 Finder 中没有显示菜单，请检查扩展权限。")
        ])
    }

    @objc private func toggleFinderTools(_ sender: MacSwitchControl) {
        var menu = store.contextMenu
        menu.fileToolsEnabled = sender.state == .on
        store.contextMenu = menu
        onSave()
    }

    @objc private func editShortcuts() {
        var menu = store.contextMenu
        var items = menu.shortcuts ?? []
        guard let i = MacDialog.choose("自定义 Finder 菜单", options: ["添加打开方式…", "添加文件模板…"] + items.map { "移除 · " + $0.name }) else { return }
        if i >= 2 {
            items.remove(at: i - 2)
        } else {
            let picker = NSOpenPanel()
            if i == 0 {
                picker.directoryURL = URL(fileURLWithPath: "/Applications")
                picker.allowedContentTypes = [.applicationBundle]
            }
            guard picker.runModal() == .OK, let url = picker.url else { return }
            if i == 0 {
                guard let bundle = Bundle(url: url)?.bundleIdentifier, let values = MacDialog.input("显示条件", fields: [("扩展名，如 swift,md；留空适用所有项目", "")]) else { return }
                let extensions = values[0].lowercased().split { ",，. ".contains($0) }.map(String.init)
                items.append(FinderShortcut(name: "用 " + url.deletingPathExtension().lastPathComponent + " 打开", application: bundle, extensions: extensions))
            } else {
                items.append(FinderShortcut(name: "新建 " + url.lastPathComponent, template: url.path))
            }
        }
        menu.shortcuts = items
        store.contextMenu = menu
        onSave()
        reloadContextMenuSettings()
    }

    func archiveOptionsSection() -> NSView {
        archiveStripMacMetadataSwitch.state = store.archive.stripMacMetadataWhenCompressing ? .on : .off
        archiveStripMacMetadataSwitch.target = self
        archiveStripMacMetadataSwitch.action = #selector(controlChanged(_:))
        archiveDefaultOpenerSwitch.state = store.archive.registerAsDefaultArchiveOpener ? .on : .off
        archiveDefaultOpenerSwitch.target = self
        archiveDefaultOpenerSwitch.action = #selector(controlChanged(_:))
        archiveAutoCloseExtractionProgressSwitch.state = store.archive.autoCloseProgressWindowAfterExtraction ? .on : .off
        archiveAutoCloseExtractionProgressSwitch.target = self
        archiveAutoCloseExtractionProgressSwitch.action = #selector(controlChanged(_:))
        archiveCompressionLevelControl.value = ArchiveConfig.normalizedCompressionLevel(store.archive.defaultCompressionLevel)
        return section(title: "压缩与解压行为", rows: [
            switchRow(
                title: "压缩时自动去除 .DS_Store",
                detail: "创建压缩包时跳过 Finder 生成的 .DS_Store，并排除常见 macOS 元数据文件。",
                control: archiveStripMacMetadataSwitch
            ),
            switchRow(
                title: "解压完成后自动关闭弹窗",
                detail: "解压成功后短暂停留完成状态，然后自动收起进度弹窗。",
                control: archiveAutoCloseExtractionProgressSwitch
            ),
            switchRow(
                title: "设为压缩包默认打开方式",
                detail: "关闭后不会继续接管 ZIP、7Z、RAR 等文件；已被系统记录的默认应用需在 Finder 显示简介中改回。",
                control: archiveDefaultOpenerSwitch
            ),
            controlRow(
                title: "默认压缩等级",
                detail: "自定义压缩默认使用的等级，范围 0 到 9；0 更快，9 压缩率更高。",
                control: archiveCompressionLevelControl
            ),
            archiveDependencySummaryRow()
        ])
    }

    func archiveFormatsSection() -> NSView {
        let rows = ArchiveFormat.allCases.map { archiveFormatRow(format: $0) }
        return section(title: "支持格式", rows: rows)
    }

    private func archiveFormatRow(format: ArchiveFormat) -> NSView {
        let control = MacSwitchControl()
        control.state = store.archive.supports(format) ? .on : .off
        control.target = self
        control.action = #selector(controlChanged(_:))
        archiveFormatSwitches[format] = control
        return controlRow(title: format.title, detail: format.detail, control: control)
    }

    func archiveContextMenuSection() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(contextMenuHeaderRow())

        let config = store.contextMenu.normalized()
        guard let archiveItem = config.items.first(where: { $0.id == .archive }) else {
            return section(title: "右键菜单", rows: [hintRow("压缩/解压右键菜单配置缺失，重新打开设置后会自动补齐。")])
        }

        stack.addArrangedSubview(contextMenuRow(
            item: archiveItem,
            level: 0,
            parentEnabled: config.enabled,
            isFirst: true,
            isLast: true
        ))
        for (childIndex, child) in archiveItem.children.enumerated() {
            stack.addArrangedSubview(contextMenuRow(
                item: child,
                level: 1,
                parentEnabled: config.enabled && archiveItem.enabled,
                isFirst: childIndex == 0,
                isLast: childIndex == archiveItem.children.count - 1
            ))
        }

        return section(title: "右键菜单", rows: [
            hintRow("这些选项只在 Finder 选中文件或文件夹时显示；智能解压还会按上方格式开关过滤。", compact: true),
            stack
        ])
    }

    func contextMenuItemsSection() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        let header = contextMenuHeaderRow()
        stack.addArrangedSubview(header)

        let config = store.contextMenu.normalized()
        let visibleItems = config.items.filter { $0.id != .archive }
        for (index, item) in visibleItems.enumerated() {
            stack.addArrangedSubview(contextMenuRow(
                item: item,
                level: 0,
                parentEnabled: config.enabled,
                isFirst: index == 0,
                isLast: index == visibleItems.count - 1
            ))
            for (childIndex, child) in item.children.enumerated() {
                stack.addArrangedSubview(contextMenuRow(
                    item: child,
                    level: 1,
                    parentEnabled: config.enabled && item.enabled,
                    isFirst: childIndex == 0,
                    isLast: childIndex == item.children.count - 1
                ))
            }
        }

        return section(title: "菜单项", rows: [stack])
    }

    private func contextMenuHeaderRow() -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 28).isActive = true

        let name = headerLabel("菜单名称")
        let order = headerLabel("顺序")
        let enabled = headerLabel("启用")
        row.addSubview(name)
        row.addSubview(order)
        row.addSubview(enabled)

        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            name.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            order.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -74),
            order.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            enabled.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            enabled.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func headerLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func contextMenuRow(item: ContextMenuItemConfig, level: Int, parentEnabled: Bool, isFirst: Bool, isLast: Bool) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 42).isActive = true
        row.identifier = NSUserInterfaceItemIdentifier("finder-row-" + item.id.rawValue)

        let icon = NSImageView()
        icon.image = MacAssistantUI.symbol(item.id.symbolName, pointSize: level == 0 ? 15 : 14, weight: .regular)
        icon.contentTintColor = level == 0 ? .labelColor : .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: item.id.title)
        title.font = .systemFont(ofSize: 13, weight: level == 0 ? .semibold : .regular)
        title.textColor = parentEnabled ? .labelColor : .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false

        func moveButton(up: Bool) -> MacIconButton {
            let button = MacIconButton(symbolName: up ? "arrow.up" : "arrow.down")
            button.style = .subtle
            button.tintColor = .labelColor
            button.isEnabled = parentEnabled && !(up ? isFirst : isLast)
            let label = (up ? "上移" : "下移") + item.id.title
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.identifier = NSUserInterfaceItemIdentifier(item.id.rawValue)
            button.target = self
            button.action = up ? #selector(moveItemUp(_:)) : #selector(moveItemDown(_:))
            return button
        }

        let upButton = moveButton(up: true)
        let downButton = moveButton(up: false)
        let enabledSwitch = MacCheckboxControl()
        enabledSwitch.identifier = NSUserInterfaceItemIdentifier(item.id.rawValue)
        enabledSwitch.target = self
        enabledSwitch.action = #selector(toggleMenuItem(_:))
        enabledSwitch.setAccessibilityLabel("启用" + item.id.title)
        enabledSwitch.state = item.enabled ? .on : .off
        enabledSwitch.isEnabled = parentEnabled

        row.addSubview(icon)
        row.addSubview(title)
        row.addSubview(upButton)
        row.addSubview(downButton)
        row.addSubview(enabledSwitch)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: CGFloat(level) * 24),
            icon.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),

            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: upButton.leadingAnchor, constant: -16),

            upButton.trailingAnchor.constraint(equalTo: downButton.leadingAnchor, constant: -2),
            upButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            downButton.trailingAnchor.constraint(equalTo: enabledSwitch.leadingAnchor, constant: -34),
            downButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            enabledSwitch.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            enabledSwitch.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func archiveDependencySummaryRow() -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        let title = MacAssistantUI.title("归档引擎状态", size: 12, weight: .semibold)
        title.textColor = .secondaryLabelColor
        stack.addArrangedSubview(title)

        stack.addArrangedSubview(archiveDependencyStatusLine(
            title: "内置引擎",
            executableURL: try? ArchiveToolLocator().sevenZipURL(),
            missingDetail: "内置 7-Zip 组件缺失，请重新安装 Mac助手"
        ))
        stack.addArrangedSubview(archiveDependencyStatusLine(title: "RAR 写入", names: ["rar"]))

        row.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            stack.topAnchor.constraint(equalTo: row.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12)
        ])
        return row
    }

    private func archiveDependencyStatusLine(title: String, names: [String]) -> NSView {
        archiveDependencyStatusLine(
            title: title,
            executableURL: SystemCapabilities.firstAvailableTool(names),
            missingDetail: "可选组件未安装；读取和解压不受影响"
        )
    }

    private func archiveDependencyStatusLine(title: String, executableURL: URL?, missingDetail: String) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.widthAnchor.constraint(equalToConstant: 84).isActive = true

        let status = PermissionStatusPill(
            title: executableURL == nil ? "未找到" : "已安装",
            kind: executableURL == nil ? .needed : .granted
        )

        let detailText = executableURL?.path ?? missingDetail
        let detailLabel = MacAssistantUI.caption(detailText, size: 11)
        detailLabel.maximumNumberOfLines = 2
        detailLabel.textColor = .tertiaryLabelColor
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        row.addSubview(titleLabel)
        row.addSubview(status)
        row.addSubview(detailLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 3),
            status.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 10),
            status.topAnchor.constraint(equalTo: row.topAnchor, constant: 1),
            detailLabel.leadingAnchor.constraint(equalTo: status.trailingAnchor, constant: 10),
            detailLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 3),
            detailLabel.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])
        return row
    }

    func saveArchiveFormat(_ format: ArchiveFormat, enabled: Bool) {
        var config = store.archive
        if enabled {
            config.enabledFormats.insert(format)
        } else {
            config.enabledFormats.remove(format)
        }
        store.archive = config
        onSave()
    }

    func saveArchiveOptions() {
        var config = store.archive
        config.stripMacMetadataWhenCompressing = archiveStripMacMetadataSwitch.state == .on
        config.defaultCompressionLevel = ArchiveConfig.normalizedCompressionLevel(archiveCompressionLevelControl.value)
        config.registerAsDefaultArchiveOpener = archiveDefaultOpenerSwitch.state == .on
        config.autoCloseProgressWindowAfterExtraction = archiveAutoCloseExtractionProgressSwitch.state == .on
        store.archive = config
        if config.registerAsDefaultArchiveOpener {
            registerArchiveDocumentHandlers()
        }
        onSave()
    }

    private func registerArchiveDocumentHandlers() {
        SystemCapabilities.registerArchiveDocumentHandlers()
    }

    func saveContextMenuEnabled() {
        var config = store.contextMenu.normalized()
        config.enabled = contextMenuEnabledSwitch.state == .on
        store.contextMenu = config
        onSave()
        reloadContextMenuSettings()
    }

    private func updateContextMenuItem(_ itemID: ContextMenuItemID, update: (inout ContextMenuItemConfig) -> Void) {
        var config = store.contextMenu.normalized()
        _ = Self.updateContextMenuItem(itemID, items: &config.items, update: update)
        store.contextMenu = config
        onSave()
        reloadContextMenuSettings()
    }

    private func moveContextMenuItem(_ itemID: ContextMenuItemID, direction: ContextMenuMoveDirection) {
        var config = store.contextMenu.normalized()
        guard Self.moveContextMenuItem(itemID, items: &config.items, direction: direction) else { return }
        // Rebuilding also moves children of the reordered group. Match each
        // visible row by identity so the whole group travels together.
        func rows(_ view: NSView) -> [NSView] {
            if view.identifier?.rawValue.hasPrefix("finder-row-") == true { return [view] }
            return view.subviews.flatMap(rows)
        }
        var origins: [NSUserInterfaceItemIdentifier: CGFloat] = [:]
        if MacMotion.enabled(in: contentStack) {
            for row in rows(contentStack) {
                if let key = row.identifier { origins[key] = row.convert(row.bounds, to: nil).midY }
            }
        }
        store.contextMenu = config
        onSave()
        reloadContextMenuSettings()
        guard !origins.isEmpty else { return }
        window?.layoutIfNeeded()
        for row in rows(contentStack) {
            guard let key = row.identifier, let old = origins[key], !row.visibleRect.isEmpty else { continue }
            let offset = row.convert(row.bounds, to: nil).midY - old
            if abs(offset) > 1 { MacMotion.appear(row, y: offset) }
        }
    }

    private static func updateContextMenuItem(_ itemID: ContextMenuItemID, items: inout [ContextMenuItemConfig], update: (inout ContextMenuItemConfig) -> Void) -> Bool {
        for index in items.indices {
            if items[index].id == itemID {
                update(&items[index])
                return true
            }
            if updateContextMenuItem(itemID, items: &items[index].children, update: update) {
                return true
            }
        }
        return false
    }

    private static func moveContextMenuItem(_ itemID: ContextMenuItemID, items: inout [ContextMenuItemConfig], direction: ContextMenuMoveDirection) -> Bool {
        if let index = items.firstIndex(where: { $0.id == itemID }) {
            switch direction {
            case .up where index > items.startIndex:
                items.swapAt(index, items.index(before: index))
            case .down where index < items.index(before: items.endIndex):
                items.swapAt(index, items.index(after: index))
            default:
                break
            }
            return true
        }

        for index in items.indices {
            if moveContextMenuItem(itemID, items: &items[index].children, direction: direction) {
                return true
            }
        }
        return false
    }

    @objc private func toggleMenuItem(_ button: MacCheckboxControl) {
        guard let id = button.identifier.flatMap({ ContextMenuItemID(rawValue: $0.rawValue) }) else { return }
        updateContextMenuItem(id) { $0.enabled = button.state == .on }
    }

    @objc private func moveItemUp(_ button: MacIconButton) {
        guard let id = button.identifier.flatMap({ ContextMenuItemID(rawValue: $0.rawValue) }) else { return }
        moveContextMenuItem(id, direction: .up)
    }

    @objc private func moveItemDown(_ button: MacIconButton) {
        guard let id = button.identifier.flatMap({ ContextMenuItemID(rawValue: $0.rawValue) }) else { return }
        moveContextMenuItem(id, direction: .down)
    }
}
