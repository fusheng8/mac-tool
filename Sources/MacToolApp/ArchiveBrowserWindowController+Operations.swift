import AppKit
import UniformTypeIdentifiers

extension ArchiveBrowserWindowController {
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard outlineView === self.outlineView else { return nil }
        guard let node = item as? Node, !isLoadingEntries else { return nil }
        let selected = selectedNodes()
        if selected.contains(where: { $0 === node }),
           selected.contains(where: { $0.isDirectory && node.path.hasPrefix($0.path + "/") }) { return nil }
        let contents = ArchiveBrowserEntry.selection(entries, under: [node.path])
        guard !contents.isEmpty else { return nil }
        let promise = ArchivePromise(service: service, path: node.path, entries: contents, password: password) { [weak self] text in
            self?.statusLabel.stringValue = text
        }
        let provider = NSFilePromiseProvider(fileType: node.isDirectory ? UTType.folder.identifier : UTType.data.identifier, delegate: promise)
        provider.userInfo = promise
        return provider
    }

    @objc func verifyArchive() {
        guard !isArchiveOperationRunning else { return }
        statusLabel.stringValue = "正在校验…"
        performArchiveMutation(successMessage: "压缩包校验通过") { [service] password in
            try service.verify(password: password)
            return nil
        }
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        validateDrop info: NSDraggingInfo,
        proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> NSDragOperation {
        guard outlineView === self.outlineView, service.canAddItems, !fileURLs(from: info).isEmpty else {
            return []
        }
        return .copy
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        acceptDrop info: NSDraggingInfo,
        item: Any?,
        childIndex index: Int
    ) -> Bool {
        guard outlineView === self.outlineView else { return false }
        let urls = fileURLs(from: info)
        guard !urls.isEmpty else { return false }
        performArchiveMutation(successMessage: "已添加 \(urls.count) 项") { [service] password in
            try service.addItems(urls, password: password)
            return nil
        }
        return true
    }

    private func fileURLs(from draggingInfo: NSDraggingInfo) -> [URL] {
        let pasteboard = draggingInfo.draggingPasteboard
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [NSURL] ?? []
        return objects.compactMap { $0 as URL }
    }

    @objc func extractSelected() {
        let selected = selectedEntries()
        guard !selected.isEmpty else { return }
        chooseDestination(selected) { [weak self] destination in
            self?.extract(entries: selected, to: destination)
        }
    }

    @objc func extractAll() {
        let allFiles = entries
        guard !allFiles.isEmpty else { return }
        chooseDestination(allFiles) { [weak self] destination in
            self?.extract(entries: allFiles, to: destination)
        }
    }

    @objc func openSelected() {
        guard let node = selectedNodes().first else { return }
        if node.isDirectory {
            if outlineView.isItemExpanded(node) {
                outlineView.collapseItem(node)
            } else {
                outlineView.expandItem(node)
            }
            updateInspector()
            return
        }
        guard let entry = node.entry, !entry.isDirectory else { return }
        let password = password
        statusLabel.stringValue = "正在临时解压并打开..."
        operationQueue.async { [weak self] in
            guard let self else { return }
            let result: Result<URL, Error> = Result {
                try self.service.extractForPreview(entry: entry, password: password)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch result {
                case .success(let url):
                    NSWorkspace.shared.open(url)
                    self.statusLabel.stringValue = "已打开 \(entry.displayName)"
                case .failure(ArchiveBrowserError.passwordRequired):
                    guard self.requestPassword() else { return }
                    self.openSelected()
                case .failure(let error):
                    self.statusLabel.stringValue = error.localizedDescription
                }
            }
        }
    }

    @objc func toggleExpandAll() {
        isExpanded.toggle()
        if isExpanded {
            expandAll()
            setToolbarButtonSymbol(expandButton, named: "chevron.down", pointSize: 14, weight: .semibold)
            expandLabel.stringValue = "全部折叠"
        } else {
            outlineView.collapseItem(nil, collapseChildren: true)
            setToolbarButtonSymbol(expandButton, named: "chevron.right", pointSize: 14, weight: .semibold)
            expandLabel.stringValue = "全部展开"
        }
    }

    @objc func filterChanged() {
        filterMode = FilterMode(rawValue: filterPopup.selectedIndex) ?? .all
        applyFilter()
    }

    @objc func sortChanged() {
        sortMode = SortMode(rawValue: sortPopup.selectedIndex) ?? .name
        guard !isLoadingEntries else { return }
        rootNodes = buildTree(from: entries, sortMode: sortMode)
        refreshSidebar()
        applyFilter()
    }

    @objc func searchChanged() {
        searchQuery = searchField.text
        applyFilter()
    }

    @objc func addItems() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = "添加"
        panel.beginSheetModal(for: window!) { [weak self] response in
            guard response == .OK, let self else { return }
            let urls = panel.urls
            self.performArchiveMutation(successMessage: "已添加 \(urls.count) 项") { [service = self.service] password in
                try service.addItems(urls, password: password)
                return nil
            }
        }
    }

    @objc func deleteItems() {
        let selected = selectedEntries()
        guard !selected.isEmpty else { return }
        confirm(
            title: "删除所选内容？",
            message: "将从压缩包中删除 \(selected.count) 个文件，此操作会直接修改压缩包。"
        ) { [weak self] in
            guard let self else { return }
            self.performArchiveMutation(successMessage: "已删除 \(selected.count) 个文件") { [service = self.service] password in
                try service.delete(entries: selected, password: password)
                return nil
            }
        }
    }

    @objc func cleanItems() {
        let alert = NSAlert()
        alert.messageText = "从压缩包中清理系统元数据？"
        alert.informativeText = "会直接修改压缩包。"
        alert.addSafeConfirmation("清理")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        performArchiveMutation(successMessage: nil) { [service] password in
            let count = try service.cleanMetadata(password: password)
            return count == 0 ? "没有需要清理的系统元数据" : "已清理 \(count) 个系统元数据项"
        }
    }

    @objc func toggleListDensity() {
        compactRows.toggle()
        outlineView.rowHeight = compactRows ? 24 : 32
        statusLabel.stringValue = compactRows ? "已切换为紧凑列表" : "已切换为舒展列表"
    }

    @objc func openArchiveSettings() {
        if let url = URL(string: "macassistant://open?page=archive") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func showArchiveInfo() {
        let fileCount = entries.filter { !$0.isDirectory }.count
        let folderCount = flattenedDirectories(in: rootNodes).count
        let sizeText = archiveFileSize().map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "--"
        showInfo(
            title: "压缩包信息",
            message: """
            路径：\(archiveURL.path)
            大小：\(sizeText)
            文件：\(fileCount) 个
            文件夹：\(folderCount) 个
            加密：\(mayRequirePassword ? "是" : "否")
            """
        )
    }

    private func chooseDestination(_ entries: [ArchiveBrowserEntry], _ completion: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "解压到这里"
        panel.message = ArchiveBrowserEntry.estimate(entries)
        let conflict = MacSelectControl(frame: NSRect(x: 0, y: 0, width: 260, height: 32))
        conflict.items = ["同名时保留两份", "跳过同名文件", "同名时停止（已提取项保留）"]
        panel.accessoryView = conflict
        panel.beginSheetModal(for: window!) { response in
            guard response == .OK, let destination = panel.url else { return }
            self.conflictPolicy = ArchiveConflict(rawValue: conflict.selectedIndex) ?? .keepBoth
            completion(destination)
        }
    }

    private func extract(entries: [ArchiveBrowserEntry], to destination: URL) {
        guard !isArchiveOperationRunning else { return }
        isArchiveOperationRunning = true
        let password = password
        let policy = conflictPolicy
        let task = UUID()
        let token = ArchiveCancellationToken()
        ArchiveTaskCenter.shared.begin(task, title: "提取 · " + service.title, cancel: { token.cancel() }) { [weak self] in
            self?.extract(entries: entries, to: destination)
        }
        statusLabel.stringValue = "正在解压 \(entries.count) 个文件..."
        operationQueue.async { [weak self] in
            guard let self else { return }
            let result: Result<Void, Error> = Result {
                try self.service.extract(entries: entries, to: destination, password: password, conflict: policy, cancellation: token) { progress in
                    DispatchQueue.main.async { ArchiveTaskCenter.shared.update(task, "正在提取", fraction: progress) }
                }
            }
            DispatchQueue.main.async { [weak self] in
                switch result {
                case .success: ArchiveTaskCenter.shared.finish(task, location: destination)
                case .failure(let error): ArchiveTaskCenter.shared.finish(task, error: error.localizedDescription)
                }
                guard let self else { return }
                self.isArchiveOperationRunning = false
                switch result {
                case .success:
                    self.statusLabel.stringValue = "提取完成" + (policy == .skip ? " · 已跳过重名文件" : "")
                    NSWorkspace.shared.open(destination)
                case .failure(ArchiveBrowserError.passwordRequired):
                    guard self.requestPassword() else { return }
                    self.extract(entries: entries, to: destination)
                case .failure(let error):
                    self.statusLabel.stringValue = error.localizedDescription
                }
            }
        }
    }

    private func performArchiveMutation(successMessage: String?, operation: @escaping @Sendable (String?) throws -> String?) {
        guard !isArchiveOperationRunning else { return }
        isArchiveOperationRunning = true
        let password = password
        statusLabel.stringValue = "正在处理压缩包…"
        operationQueue.async { [weak self] in
            guard let self else { return }
            let result: ArchiveOperationResult
            do {
                let operationMessage = try operation(password)
                result = .success(operationMessage ?? successMessage)
            } catch ArchiveBrowserError.passwordRequired {
                result = .passwordRequired
            } catch {
                result = .failure(error)
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isArchiveOperationRunning = false
                switch result {
                case .success(let message):
                    self.reload(successMessage: message)
                case .passwordRequired:
                    guard self.requestPassword() else { return }
                    self.performArchiveMutation(successMessage: successMessage, operation: operation)
                case .failure(let error):
                    self.showError(error)
                }
            }
        }
    }

    private func confirm(title: String, message: String, confirmed: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addSafeConfirmation("删除")
        alert.beginSheetModal(for: window!) { response in
            if response == .alertSecondButtonReturn {
                confirmed()
            }
        }
    }

    private func showError(_ error: Error) {
        statusLabel.stringValue = error.localizedDescription
        let alert = NSAlert()
        alert.messageText = "压缩包操作失败"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func showInfo(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
