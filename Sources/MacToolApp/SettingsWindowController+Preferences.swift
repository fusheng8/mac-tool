import AppKit
import ApplicationServices
import CoreGraphics
import CoreServices
import Foundation
import MacToolCore
import UniformTypeIdentifiers

extension SettingsWindowController {
    func clipboardSection() -> NSView {
        section(title: "记录与呼出", rows: [
            switchRow(title: "启用剪贴板历史", detail: "在这台 Mac 上保存复制的内容。", control: clipboardEnabledSwitch),
            controlRow(title: "呼出快捷键", detail: "在任何应用中打开历史，直接输入即可搜索。", control: shortcutControl(enabledSwitch: clipboardHotKeyEnabledSwitch, recorder: hotKeyRecorder)),
            switchRow(title: "暂停记录", detail: "暂停期间仍可查看和粘贴已有记录。", control: clipboardPausedSwitch)
        ])
    }

    func clipboardPrivacySection() -> NSView {
        section(title: "隐私与保留期限", rows: [
            switchRow(title: "跳过常见密码管理器", detail: "包括 1Password、Bitwarden 和 KeePassXC 等。", control: clipboardExcludePasswordManagersSwitch),
            controlRow(title: "排除应用", detail: "输入 Bundle ID，多个用逗号分隔。要排除隐私窗口，请排除整个浏览器。", control: excludedAppsControl()),
            controlRow(title: "历史记录上限", detail: "普通历史 10 至 10000 条，收藏单独保留。", control: maxHistoryControl()),
            controlRow(title: "自动清理", detail: "默认保留 30 天，收藏的记录不会过期。", control: daysControl(clipboardRetentionDaysControl))
        ])
    }

    func clipboardStorageSection() -> NSView {
        let limits = MacTextButton(title: "调整…")
        limits.target = self
        limits.action = #selector(adjustLimits)
        let ocr = MacSwitchControl()
        ocr.state = store.clipboard.automaticOCR ? .on : .off
        ocr.target = self
        ocr.action = #selector(setOCR(_:))
        let config = store.clipboard
        let favorites = clipboardController.history.filter(\.isFavorite).reduce(0) { $0 + ($1.metadata.contentByteCount ?? 0) }
        return section(title: "存储与性能", rows: [
            switchRow(title: "本机图片文字识别", detail: "识别新图片，文字加密保存并参与搜索。也可以右键单张识别。", control: ocr),
            controlRow(title: "内容容量", detail: "图片 \(config.imageMB) MB · 单条 \(config.recordMB) MB · 普通历史 \(config.historyMB) MB · 收藏 \(formatBytes(UInt64(max(0, favorites))))", control: limits),
            controlRow(title: "监听间隔", detail: "间隔越短，记录越及时，应用唤醒越频繁。", control: millisecondsControl(clipboardPollIntervalControl)),
            controlRow(title: "结构化预览上限", detail: "JSON、Markdown、表格和代码超出这个大小时显示原文。", control: kilobytesControl(clipboardStructuredPreviewLimitControl)),
            settingsActionRow(
                title: "加密存储",
                detail: "\(clipboardController.encryptionStatus) · 正在统计…",
                buttons: [
                    settingsActionButton(title: "重试访问", symbolName: "key", action: .retryClipboardKey),
                    settingsActionButton(title: "清空历史", symbolName: "trash", action: .clearUndecryptableClipboard)
                ],
                configureDetail: { [weak self] label in
                    self?.clipboardController.requestStorageSize { [weak self, weak label] size in
                        guard let self else { return }
                        label?.stringValue = "\(self.clipboardController.encryptionStatus) · \(self.formatBytes(UInt64(max(0, size))))"
                    }
                }
            ),
            hintRow("数据位置：\(clipboardController.dataLocation)"),
            hintRow("默认按格式粘贴；按 ⇧↩ 可粘贴纯文本。", compact: true)
        ])
    }

    @objc private func setOCR(_ sender: MacSwitchControl) {
        store.clipboard.automaticOCR = sender.state == .on
        onSave()
    }

    @objc private func adjustLimits() {
        var config = store.clipboard
        guard let values = MacDialog.input("内容容量（MB）", fields: [("图片", String(config.imageMB)), ("单条", String(config.recordMB)), ("普通历史", String(config.historyMB))],
            detail: "依次为图片、单条、普通历史。单条最多 128 MB，历史最多 32768 MB。降低上限会清理旧记录。"),
            let image = Int(values[0]), let record = Int(values[1]), let total = Int(values[2]),
            image > 0, image <= record, record <= 128, record <= total, total <= 32768 else { return }
        if total < config.historyMB {
            let alert = NSAlert()
            alert.messageText = "清理超出上限的普通历史？"
            alert.informativeText = "保留收藏。清理后无法撤销。"
            alert.addSafeConfirmation("调整并清理")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        config.imageMB = image
        config.recordMB = record
        config.historyMB = total
        store.clipboard = config
        onSave()
        reloadCurrentPage()
    }

    func clipboardShortcutSection() -> NSView {
        let rows = ClipboardShortcut.allCases.map { shortcut in
            controlRow(
                title: shortcut.title,
                detail: shortcut.detail,
                control: shortcutControl(
                    enabledSwitch: clipboardShortcutSwitches[shortcut] ?? MacSwitchControl(),
                    recorder: clipboardShortcutRecorders[shortcut] ?? HotKeyRecorderView(hotKey: shortcut.defaultBinding.hotKey)
                )
            )
        }
        return section(title: "剪贴板面板快捷键", rows: rows)
    }

    func configManagementSection() -> NSView {
        return section(title: "本地备份", rows: [
            settingsActionRow(
                title: "导入与导出",
                detail: "导出当前配置为 JSON，或从已有 JSON 配置恢复显示器、剪贴板、压缩和右键菜单设置。",
                buttons: [
                    settingsActionButton(title: "导出", symbolName: "square.and.arrow.up", action: .exportConfig),
                    settingsActionButton(title: "导入", symbolName: "square.and.arrow.down", action: .importConfig),
                    settingsActionButton(title: "回滚", symbolName: "clock.arrow.circlepath", action: .restoreHistory)
                ]
            ),
            hintRow("当前配置文件：\(AppPaths.configURL.path)")
        ])
    }

    func versionSection() -> NSView {
        return section(title: "", rows: [
            settingsActionRow(
                title: "Mac助手",
                detail: currentVersionText(),
                buttons: [
                    settingsActionButton(title: "检测更新", symbolName: "arrow.clockwise", action: .checkForUpdates)
                ]
            )
        ])
    }

    private func currentVersionText() -> String {
        let bundle = Bundle.main
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "未知"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "未知"
        return "版本 \(version)（\(build)）"
    }

    func iCloudSettingsSection() -> NSView {
        return section(title: "iCloud 备份", rows: [
            settingsActionRow(
                title: "备份与恢复",
                detail: "备份包含版本和时间戳，不包含剪贴板密钥、历史内容或 Finder 桥接密钥。",
                buttons: [
                    settingsActionButton(title: "备份到 iCloud", symbolName: "icloud.and.arrow.up", action: .iCloudBackup),
                    settingsActionButton(title: "从 iCloud 恢复", symbolName: "icloud.and.arrow.down", action: .iCloudSync)
                ]
            ),
            iCloudStatusRow()
        ])
    }

    func permissionsSection() -> NSView {
        let accessibilityGranted = AXIsProcessTrusted()
        return section(title: "权限管理", rows: [
            permissionRow(
                symbolName: "accessibility",
                accentColor: MacAssistantUI.Color.accent,
                title: "辅助功能",
                detail: "受影响：剪贴板单击粘贴、快捷键粘贴、自动向当前应用发送粘贴快捷键。",
                statusTitle: accessibilityGranted ? "已授权" : "未授权",
                statusKind: accessibilityGranted ? .granted : .needed,
                buttonTitle: accessibilityGranted ? "打开设置" : "引导授权",
                action: .accessibility
            ),
            permissionRow(
                symbolName: "gearshape.2",
                accentColor: MacAssistantUI.Color.amber,
                title: "自动化",
                detail: "受影响：后续 Finder 或系统应用联动动作；macOS 会按目标应用逐项确认。",
                statusTitle: "系统确认",
                statusKind: .manual,
                buttonTitle: "打开设置",
                action: .automation
            ),
            permissionRow(
                symbolName: "folder",
                accentColor: MacAssistantUI.Color.purple,
                title: "Finder 扩展",
                detail: "受影响：Finder 右键菜单、压缩/解压、复制路径、新建文件等入口显示。",
                statusTitle: "检测中",
                statusKind: .manual,
                buttonTitle: "打开扩展",
                action: .finderExtension
            ),
            finderExtensionTestRow(),
            permissionRow(
                symbolName: "externaldrive",
                accentColor: MacAssistantUI.Color.green,
                title: "完全磁盘访问",
                detail: "受影响：双击打开桌面、文稿、下载、外置磁盘中的压缩包时，减少反复确认文件夹访问。",
                statusTitle: "需手动开启",
                statusKind: .manual,
                buttonTitle: "引导授权",
                action: .fullDiskAccess
            ),
            permissionRefreshRow()
        ])
    }

    func permissionHintSection() -> NSView {
        return section(title: "", rows: [
            hintRow("点击“引导授权”会打开对应系统设置页；辅助功能和完全磁盘访问会显示可拖拽的 Mac助手 面板。授权后回到此页点击“重新检测”。")
        ])
    }

    func diagnosticsSection() -> NSView {
        return section(title: "诊断", rows: [
            diagnosticsCopyRow(),
            hintRow("诊断信息会复制应用状态、配置路径、权限状态、显示器摘要和最近日志摘要，方便反馈问题。", compact: true)
        ])
    }

    private func permissionRow(
        symbolName: String,
        accentColor: NSColor,
        title: String,
        detail: String,
        statusTitle: String,
        statusKind: PermissionStatusPill.Kind,
        buttonTitle: String,
        action: PermissionAction
    ) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 94).isActive = true

        let iconWrap = LayerBackedView(
            backgroundColor: accentColor.withAlphaComponent(0.13),
            cornerRadius: 8
        )
        iconWrap.widthAnchor.constraint(equalToConstant: 34).isActive = true
        iconWrap.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let icon = NSImageView()
        icon.image = MacAssistantUI.symbol(symbolName, pointSize: 16, weight: .semibold)
        icon.contentTintColor = accentColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWrap.addSubview(icon)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let detailLabel = MacAssistantUI.caption(detail, size: 12)
        detailLabel.maximumNumberOfLines = 3
        detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 406).isActive = true

        let textStack = NSStackView(views: [titleLabel, detailLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let status = PermissionStatusPill(title: statusTitle, kind: statusKind)
        if action == .finderExtension {
            SystemCapabilities.finderExtensionStatus(refresh: forceFinderCheck) { [weak self, weak status] enabled in
                guard let self else { return }
                status?.update(title: self.finderExtensionStatusTitle(enabled), kind: self.finderExtensionStatusKind(enabled))
            }
            forceFinderCheck = false
        }
        let button = MacTextButton(title: buttonTitle, target: self, action: #selector(permissionActionPressed(_:)))
        button.tag = action.rawValue

        let rightStack = NSStackView(views: [status, button])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 8
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(iconWrap)
        row.addSubview(textStack)
        row.addSubview(rightStack)

        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: iconWrap.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWrap.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),

            iconWrap.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            iconWrap.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: iconWrap.trailingAnchor, constant: 12),
            textStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -16),

            rightStack.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            rightStack.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func diagnosticsCopyRow() -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 56).isActive = true

        let label = MacAssistantUI.caption("一键复制当前诊断信息，用于定位权限、显示器和配置问题。", size: 12)
        let copyButton = MacTextButton(title: "复制", target: self, action: #selector(permissionActionPressed(_:)))
        copyButton.tag = PermissionAction.copyDiagnostics.rawValue
        let exportButton = MacTextButton(title: "导出文件", target: self, action: #selector(permissionActionPressed(_:)))
        exportButton.tag = PermissionAction.exportDiagnostics.rawValue
        let buttons = NSStackView(views: [copyButton, exportButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(label)
        row.addSubview(buttons)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -16),
            buttons.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            buttons.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    func displayRecoveryFallbackRow() -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 74).isActive = true

        let label = MacAssistantUI.caption("备份并清除 WindowServer 显示布局缓存，然后重启图形服务。需要管理员授权，屏幕会短暂中断。", size: 12)
        label.maximumNumberOfLines = 2
        let button = MacTextButton(title: "兜底恢复显示器", target: self, action: #selector(permissionActionPressed(_:)))
        button.tag = PermissionAction.displayRecovery.rawValue

        row.addSubview(label)
        row.addSubview(button)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -16),
            button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func permissionRefreshRow() -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 52).isActive = true

        let label = MacAssistantUI.caption("完成系统授权后，回到这里重新检测权限状态。", size: 12)
        let button = MacTextButton(title: "重新检测", target: self, action: #selector(permissionActionPressed(_:)))
        button.tag = PermissionAction.refresh.rawValue

        row.addSubview(label)
        row.addSubview(button)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -16),
            button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func finderExtensionTestRow() -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 52).isActive = true

        let label = MacAssistantUI.caption("打开下载目录后，在 Finder 空白处或文件上右键，确认能看到 Mac助手菜单项。", size: 12)
        let button = MacTextButton(title: "打开测试目录", target: self, action: #selector(permissionActionPressed(_:)))
        button.tag = PermissionAction.finderExtensionTest.rawValue

        row.addSubview(label)
        row.addSubview(button)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -16),
            button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func fullDiagnosticText() -> String {
        let now = ISO8601DateFormatter().string(from: Date())
        let bundle = Bundle.main
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "未知"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "未知"
        let processInfo = ProcessInfo.processInfo

        return """
        Mac助手诊断信息
        生成时间: \(now)

        应用状态
        版本: \(version) (\(build))
        进程 ID: \(processInfo.processIdentifier)
        macOS: \(processInfo.operatingSystemVersionString)
        当前设置页: \(pageTitleLabel.stringValue)
        显示器配置数: \(profiles.count)
        等待恢复显示器数: \(store.pendingReconnects.count)
        剪贴板历史: \(store.clipboard.enabled ? "已启用" : "已关闭")，最多 \(store.clipboard.maxHistoryCount) 条，快捷键 \(store.clipboard.hotKey.displayText)
        Finder 右键菜单: \(store.contextMenu.enabled ? "已启用" : "已关闭")
        压缩/解压格式: \(store.archive.enabledFormats.map(\.title).sorted().joined(separator: ", "))

        配置路径
        应用支持目录: \(pathDiagnostic(AppPaths.applicationSupportDirectory))
        配置文件: \(pathDiagnostic(AppPaths.configURL))
        状态文件: \(pathDiagnostic(AppPaths.stateURL))
        剪贴板加密库: \(pathDiagnostic(AppPaths.clipboardDatabaseURL))
        Finder 扩展配置: \(pathDiagnostic(AppPaths.finderSyncConfigURL))
        日志目录: \(pathDiagnostic(AppPaths.logsDirectory))

        权限状态
        辅助功能: \(AXIsProcessTrusted() ? "已授权" : "未授权")。影响剪贴板单击粘贴、快捷键粘贴、自动粘贴。
        自动化: 需在系统设置中按目标应用确认。影响 Finder 或系统应用联动动作。
        Finder 扩展: 需在系统设置中启用。影响 Finder 右键菜单、压缩/解压、复制路径、新建文件入口。
        完全磁盘访问: 需在系统设置中手动开启。影响双击打开受保护目录或外置磁盘中的压缩包。

        显示器摘要
        \(displayDiagnosticsSummary())

        最近日志
        \(AppLogger.shared.recentLogSummary())
        """
    }

    private func pathDiagnostic(_ url: URL) -> String {
        "\(url.path) (\(FileManager.default.fileExists(atPath: url.path) ? "存在" : "不存在"))"
    }

    private func displayDiagnosticsSummary() -> String {
        guard !scannedDisplays.isEmpty else {
            return "未扫描到显示器。"
        }
        return scannedDisplays.enumerated().map { index, display in
            let profile = existingProfile(for: display) ?? makeProfile(for: display)
            return """
            #\(index + 1) \(suggestedProfileName(for: display))
              类型: \(display.isBuiltIn ? "内置" : "外接")
              状态: \(display.isActive ? "在线" : "已关闭/离线")
              系统 ID: \(display.runtimeDisplayID == 0 ? "未知" : "\(display.runtimeDisplayID)")
              当前模式: \(currentDisplayModeDescription(display: display))
              EDID UUID: \(normalizedDetail(display.edidUUID))
              厂商/型号/序列号: \(normalizedDetail(display.vendorId)) / \(normalizedDetail(display.modelId)) / \(normalizedDetail(display.serialNumber == "0" ? "" : display.serialNumber))
              IO 位置: \(normalizedDetail(display.ioLocation))
              运行状态: \(runtimeStatusText(profile: profile, display: display))
            """
        }.joined(separator: "\n")
    }

    @objc func generalSettingsActionPressed(_ sender: MacTextButton) {
        guard let action = GeneralSettingsAction(rawValue: sender.tag) else { return }
        switch action {
        case .checkForUpdates:
            onCheckForUpdates()
        case .exportConfig:
            exportConfig()
        case .restoreHistory:
            chooseBackup(cloud: false)
        case .importConfig:
            importConfig()
        case .iCloudBackup:
            backupConfigToICloud()
        case .iCloudSync:
            syncConfigFromICloud()
        case .retryClipboardKey, .clearUndecryptableClipboard:
            let clear = action == .clearUndecryptableClipboard
            if clear && !confirmClipboardHistoryClear() { return }
            sender.isEnabled = false
            clipboardController.repairStorage(clearHistory: clear) { [weak self, weak sender] error in
                sender?.isEnabled = true
                guard let self else { return }
                if self.selectedSettingsPage == .clipboard { self.reloadCurrentPage() }
                if let error {
                    self.showAlert(title: clear ? "未能清空历史" : "无法访问剪贴板存储", message: error.localizedDescription)
                }
            }
        }
    }

    private func confirmClipboardHistoryClear() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "清空全部剪贴板历史？"
        alert.informativeText = "这会删除当前加密库、blob 和缩略图，无法撤销。不会删除应用配置。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空历史")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func exportConfig() {
        let panel = NSSavePanel()
        panel.title = "导出配置"
        panel.nameFieldStringValue = "Mac助手配置.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true

        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try self.store.exportConfig(to: url)
                self.showAlert(title: "配置已导出", message: "已导出到：\(url.path)")
            } catch {
                self.showAlert(title: "导出配置失败", message: error.localizedDescription)
            }
        }

        if let window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }

    func importConfig() {
        let panel = NSOpenPanel()
        panel.title = "导入配置"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.previewRestore(url, cloud: false)
        }

        if let window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }

    private func backupConfigToICloud() {
        Task { [weak self, store] in
            do {
                let url = try await Task.detached { try store.backupConfigToICloud() }.value
                if self?.selectedSettingsPage == .preferences { self?.reloadGeneralSettings() }
                self?.showAlert(title: "iCloud 备份完成", message: url.path)
            } catch { self?.showAlert(title: "iCloud 备份失败", message: error.localizedDescription) }
        }
    }

    private func syncConfigFromICloud() { chooseBackup(cloud: true) }

    private func chooseBackup(cloud: Bool) {
        Task { [weak self, store] in
            do {
                let versions = try await Task.detached { () -> [(URL, String)] in
                    var urls: [URL]
                    if cloud {
                        guard let url = AppPaths.iCloudConfigBackupURL else { throw ProfileStoreError.iCloudUnavailable }
                        urls = try store.backupHistory(in: url.deletingLastPathComponent().appendingPathComponent("History"))
                        if FileManager.default.fileExists(atPath: url.path) { urls.insert(url, at: 0) }
                    } else { urls = try store.backupHistory() }
                    return urls.enumerated().map { i, url in
                        let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                        let time = date?.formatted(date: .numeric, time: .standard) ?? "未知时间"
                        return (url, (i == 0 ? "最近一次  " : "\(i + 1)  ") + time)
                    }
                }.value
                guard let self else { return }
                if versions.isEmpty { return MacDialog.message("暂无可恢复的备份") }
                guard let i = MacDialog.choose(cloud ? "从 iCloud 恢复" : "回滚至导入前", options: versions.map(\.1)) else { return }
                previewRestore(versions[i].0, cloud: cloud)
            } catch { self?.showAlert(title: "读取备份失败", message: error.localizedDescription) }
        }
    }

    private func previewRestore(_ url: URL, cloud: Bool) {
        Task { [weak self, store] in
            do {
                let incoming = try await Task.detached { try store.readBackup(url, cloud: cloud) }.value
                guard let self else { return }
                let scopes = RestoreScope.allCases
                guard let i = MacDialog.choose("选择恢复范围", options: scopes.map(\.rawValue),
                                               message: RestoreScope.difference(store.config, incoming)) else { return }
                let alert = NSAlert()
                alert.messageText = "恢复\(scopes[i].rawValue)？"
                alert.informativeText = "覆盖前会自动保存当前配置，可在本地备份中回滚。最近 10 个版本会被保留。"
                alert.addSafeConfirmation("恢复")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
                try await Task.detached { try store.restore(incoming, scope: scopes[i]) }.value
                reloadAfterExternalConfigChange()
                showAlert(title: "已恢复配置", message: scopes[i].rawValue)
            } catch { self?.showAlert(title: "配置恢复失败", message: error.localizedDescription) }
        }
    }

    private func reloadAfterExternalConfigChange() {
        profiles = store.profiles
        onSave()
        refreshDisplays()
    }

    private func iCloudStatusRow() -> NSView {
        let label = MacAssistantUI.caption("正在检查 iCloud 备份…", size: 12)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        Task { [weak label] in
            let text = await Task.detached {
                guard let url = AppPaths.iCloudConfigBackupURL else { return "iCloud Drive 当前不可用" }
                guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
                    return "暂无备份 · \(url.path)"
                }
                return "最近备份 \(date.formatted()) · \(url.path)"
            }.value
            label?.stringValue = text
            label?.toolTip = text
        }
        return label
    }

    @objc private func permissionActionPressed(_ sender: MacTextButton) {
        guard let action = PermissionAction(rawValue: sender.tag) else { return }
        let message = "权限按钮点击：\(action)"
        NSLog("%@", message)
        switch action {
        case .accessibility:
            PermissionGuideFlow.shared.authorize(.accessibility)
        case .automation:
            PermissionGuideFlow.shared.authorize(.automation)
        case .finderExtension:
            PermissionGuideFlow.shared.authorize(.finderExtension)
        case .fullDiskAccess:
            PermissionGuideFlow.shared.authorize(.fullDiskAccess)
        case .refresh:
            forceFinderCheck = true
            reloadCurrentPage()
        case .copyDiagnostics:
            copyDiagnosticsToPasteboard()
        case .exportDiagnostics:
            exportDiagnostics()
        case .displayRecovery:
            runDisplayRecoveryFallback()
        case .finderExtensionTest:
            openFinderExtensionTestDirectory()
        }
    }

    private func openFinderExtensionTestDirectory() {
        let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        NSWorkspace.shared.open(downloads)
        showAlert(title: "测试 Finder 右键菜单", message: "已打开下载目录。请在 Finder 空白处或任意文件上右键，确认能看到 Mac助手菜单项；如果没有，请在系统设置中启用 Finder 扩展。")
    }

    private func finderExtensionStatusTitle(_ enabled: Bool?) -> String {
        switch enabled {
        case .some(true):
            return "已启用"
        case .some(false):
            return "未启用"
        case .none:
            return "需确认"
        }
    }

    private func finderExtensionStatusKind(_ enabled: Bool?) -> PermissionStatusPill.Kind {
        switch enabled {
        case .some(true):
            return .granted
        case .some(false):
            return .needed
        case .none:
            return .manual
        }
    }

    private func runDisplayRecoveryFallback() {
        let alert = NSAlert()
        alert.messageText = "执行兜底恢复显示器？"
        alert.informativeText = "将备份并清除 WindowServer 的显示布局缓存，然后重启图形服务。macOS 会要求管理员授权，当前屏幕会短暂黑屏或回到登录界面。"
        alert.alertStyle = .warning
        alert.addSafeConfirmation("执行")
        guard alert.runModal() == .alertSecondButtonReturn else {
            return
        }

        let byHostDirectory = shellQuoted(NSHomeDirectory() + "/Library/Preferences/ByHost")
        let command = """
        timestamp=$(date +%Y%m%d-%H%M%S)
        for f in \(byHostDirectory)/com.apple.windowserver.displays.*.plist; do
            if [ -f "$f" ]; then
                mv "$f" "$f.disabled-$timestamp"
            fi
        done
        if [ -f /Library/Preferences/com.apple.windowserver.displays.plist ]; then
            mv /Library/Preferences/com.apple.windowserver.displays.plist /Library/Preferences/com.apple.windowserver.displays.plist.disabled-$timestamp
        fi
        killall cfprefsd
        killall WindowServer
        """
        let scriptSource = "do shell script \(appleScriptStringLiteral(command)) with administrator privileges"
        var errorInfo: NSDictionary?
        let result = NSAppleScript(source: scriptSource)?.executeAndReturnError(&errorInfo)
        if result == nil, let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "\(errorInfo)"
            AppLogger.shared.error("兜底恢复显示器失败：\(message)")
            showAlert(title: "兜底恢复失败", message: message)
        }
    }

    private func shellQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private func appleScriptStringLiteral(_ value: String) -> String {
        "\"" + value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    private func copyDiagnosticsToPasteboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(fullDiagnosticText(), forType: .string)
        showAlert(title: "诊断信息已复制", message: "已复制应用状态、配置路径、权限状态、显示器摘要和最近日志摘要。")
    }

    func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.title = "导出本地诊断"
        panel.nameFieldStringValue = "Mac助手诊断.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true

        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try self.fullDiagnosticText().write(to: url, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                self.showAlert(title: "诊断已导出", message: "诊断文件仅保存在本机：\(url.path)")
            } catch {
                self.showAlert(title: "诊断导出失败", message: error.localizedDescription)
            }
        }

        if let window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }
}
