import AppKit
import UniformTypeIdentifiers

extension ArchiveBrowserWindowController {
    func updateInspector() {
        previewGeneration += 1
        let nodes = selectedNodes()
        MacMotion.replaceContent(previewTitleLabel)
        openButton.isEnabled = nodes.count == 1
        if let node = nodes.first, node.isDirectory {
            openButton.title = outlineView.isItemExpanded(node) ? "折叠" : "展开"
        } else { openButton.title = "打开" }
        if nodes.isEmpty {
            updatePreviewPlaceholder()
            return
        }
        if nodes.count > 1 {
            updatePreviewForMultipleSelection(nodes)
            return
        }
        updatePreview(for: nodes[0])
    }

    func updatePreviewPlaceholder() {
        showPreviewImage(configuredSymbol(named: "archivebox.fill", pointSize: 64, weight: .regular), tint: MacAssistantUI.Color.accent)
        previewImageView.contentTintColor = MacAssistantUI.Color.accent
        previewTitleLabel.stringValue = "选择文件查看详情"
        previewSubtitleLabel.stringValue = "左侧选择目录，中央选择文件后，这里会显示缩略图和属性。"
        previewSizeValue.stringValue = "--"
        previewPathValue.stringValue = selectedDirectoryPath ?? archiveURL.lastPathComponent
        previewKindValue.stringValue = service.formatTitle + " 归档"
        previewModifiedValue.stringValue = "--"
    }

    private func updatePreviewForMultipleSelection(_ nodes: [Node]) {
        let selected = selectedEntries()
        let totalSize = selected.compactMap(\.size).reduce(Int64(0), +)
        showPreviewImage(configuredSymbol(named: "checklist", pointSize: 64, weight: .regular), tint: MacAssistantUI.Color.green)
        previewTitleLabel.stringValue = "已选中 \(nodes.count) 项"
        previewSubtitleLabel.stringValue = "可以批量提取或删除所选文件；选中文件夹时会包含其中的所有文件。"
        previewSizeValue.stringValue = selected.isEmpty ? "--" : ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
        previewPathValue.stringValue = selectedDirectoryPath ?? archiveURL.lastPathComponent
        previewKindValue.stringValue = "\(selected.count) 个文件"
        previewModifiedValue.stringValue = "--"
    }

    private func updatePreview(for node: Node) {
        previewGeneration += 1
        let containedFiles = fileEntries(containedIn: node)
        let totalSize = containedFiles.compactMap(\.size).reduce(Int64(0), +)
        previewTitleLabel.stringValue = node.name
        previewSubtitleLabel.stringValue = node.isDirectory
            ? "文件夹包含 \(containedFiles.count) 个文件，点击右上角按钮展开或折叠。"
            : "按回车键临时解压并打开，也可以拖到 Finder。"
        previewSizeValue.stringValue = node.isDirectory
            ? (containedFiles.isEmpty ? "--" : ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file))
            : text(for: node, column: Column.size)
        previewPathValue.stringValue = node.path.isEmpty ? archiveURL.lastPathComponent : node.path
        previewKindValue.stringValue = kindTitle(for: node)
        previewModifiedValue.stringValue = text(for: node, column: Column.modified).isEmpty ? "--" : text(for: node, column: Column.modified)

        if node.isDirectory {
            showPreviewImage(configuredSymbol(named: "folder.fill", pointSize: 70, weight: .regular), tint: MacAssistantUI.Color.amber)
            return
        }

        guard let entry = node.entry else {
            previewSubtitleLabel.stringValue = "点击「打开」临时解压并使用默认应用打开。"
            showPreviewImage(icon(for: node), tint: nil)
            return
        }

        guard isImageEntry(entry) || isTextEntry(entry) else {
            previewSubtitleLabel.stringValue = "点击「打开」临时解压并使用默认应用打开。"
            showPreviewImage(icon(for: node), tint: nil)
            return
        }

        let generation = previewGeneration
        let password = password
        previewSubtitleLabel.stringValue = "正在生成预览..."
        showPreviewImage(icon(for: node), tint: nil)
        previewQueue.async { [weak self] in
            guard let self else { return }
            let result = self.makePreviewResult(entry: entry, password: password)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.previewGeneration == generation else { return }
                self.applyPreviewResult(result)
            }
        }
    }

    nonisolated private func makePreviewResult(entry: ArchiveBrowserEntry, password: String?) -> PreviewResult {
        do {
            return try service.withPreviewFile(entry: entry, password: password) { url in
                if isImageEntry(entry), let image = NSImage(data: try Data(contentsOf: url)) {
                    return .image(image)
                }
                if isTextEntry(entry) { return .text(try textPreview(from: url)) }
                return .fallback
            }
        } catch ArchiveBrowserError.passwordRequired {
            return .passwordRequired
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func applyPreviewResult(_ result: PreviewResult) {
        switch result {
        case .image(let image):
            showPreviewImage(image, tint: nil)
            previewSubtitleLabel.stringValue = "已显示图片预览，点击「打开」查看完整文件。"
        case .text(let preview):
            showPreviewText(preview)
            previewSubtitleLabel.stringValue = preview.isEmpty
                ? "文本文件为空，按回车键用默认应用打开。"
                : "已显示文本预览，点击「打开」查看完整文件。"
        case .fallback:
            previewSubtitleLabel.stringValue = "点击「打开」临时解压并使用默认应用打开。"
        case .passwordRequired:
            previewSubtitleLabel.stringValue = "该文件需要密码，执行打开或解压时会提示输入。"
        case .failure(let message):
            previewSubtitleLabel.stringValue = message
        }
    }

    private func showPreviewImage(_ image: NSImage, tint: NSColor?) {
        previewTextScrollView.isHidden = true
        previewImageView.isHidden = false
        previewImageView.image = image
        MacMotion.appear(previewImageView, y: 4, duration: 0.15)
        previewImageView.contentTintColor = tint
        previewTextView.string = ""
    }

    private func showPreviewText(_ text: String) {
        previewImageView.isHidden = true
        previewTextScrollView.isHidden = false
        previewTextView.string = text
        MacMotion.appear(previewTextScrollView, y: 4, duration: 0.15)
    }

    private func fileEntries(containedIn node: Node) -> [ArchiveBrowserEntry] {
        if let entry = node.entry, !entry.isDirectory {
            return [entry]
        }
        let prefix = node.path.hasSuffix("/") ? node.path : "\(node.path)/"
        return entries.filter { !$0.isDirectory && $0.path.hasPrefix(prefix) }
    }

    nonisolated private func isImageEntry(_ entry: ArchiveBrowserEntry) -> Bool {
        let ext = URL(fileURLWithPath: entry.displayName).pathExtension
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image)
    }

    nonisolated private func isTextEntry(_ entry: ArchiveBrowserEntry) -> Bool {
        let ext = URL(fileURLWithPath: entry.displayName).pathExtension
        guard let type = UTType(filenameExtension: ext) else {
            return ["txt", "md", "json", "xml", "csv", "log", "yaml", "yml", "swift", "js", "ts", "html", "css"].contains(ext.lowercased())
        }
        return type.conforms(to: .plainText)
            || type.conforms(to: .sourceCode)
            || type.conforms(to: .json)
            || type.conforms(to: .xml)
            || type.conforms(to: .commaSeparatedText)
    }

    nonisolated private func textPreview(from url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 200_000
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        let sample = data.prefix(limit)
        let text = String(data: sample, encoding: .utf8)
            ?? String(data: sample, encoding: .utf16)
            ?? String(data: sample, encoding: .isoLatin1)
            ?? ""
        return data.count > limit ? "\(text)\n\n...（仅显示前 \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file))）" : text
    }
}
