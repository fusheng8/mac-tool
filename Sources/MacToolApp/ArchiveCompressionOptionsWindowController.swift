import AppKit
import MacToolCore

final class ArchiveCompressionOptionsWindowController: NSWindowController, NSWindowDelegate {
    private var finished = false
    private let preset = MacSelectControl()
    private let volume = MacSelectControl()
    private let volumes = [0, 10, 100, 500, 1024, 2048]
    private let createButton = MacTextButton(title: "开始压缩", role: .primary)
    private let urls: [URL]
    private let config: ArchiveConfig
    private let completion: (ArchiveCompressionOptions) -> Void
    private let onCancel: () -> Void

    private let nameField = MacSearchField()
    private let formatPopup = MacSelectControl()
    private let stripMetadataCheckbox = MacCheckboxControl()
    private let compressionLevelSlider = MacSliderControl(value: 6, minValue: 0, maxValue: 9, target: nil, action: nil)
    private let compressionLevelLabel = NSTextField(labelWithString: "")
    private let passwordField = MacSearchField()
    private let wrapFolderCheckbox = MacCheckboxControl()
    private let hintLabel = NSTextField(labelWithString: "")
    private var availableFormats: [ArchiveFormat] = []

    init(
        urls: [URL],
        config: ArchiveConfig,
        completion: @escaping (ArchiveCompressionOptions) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.urls = urls
        self.config = config
        self.completion = completion
        self.onCancel = onCancel
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 500),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "压缩"
        panel.isReleasedWhenClosed = false
        super.init(window: panel)
        panel.delegate = self
        buildUI()
        panel.initialFirstResponder = nameField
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

        let title = NSTextField(labelWithString: "压缩参数")
        title.font = .systemFont(ofSize: 18, weight: .semibold)

        nameField.text = defaultArchiveName()
        nameField.placeholder = "压缩包文件名"
        nameField.showsSearchIcon = false

        let singleFile = urls.count == 1 && (try? urls[0].resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        let enabled = config.enabledFormats.isEmpty ? ArchiveConfig.defaultValue : config
        availableFormats = ArchiveFormat.allCases.filter { enabled.supports($0) && (singleFile || !$0.isSingleFileCompression) }
        createButton.isEnabled = !availableFormats.isEmpty && !urls.isEmpty
        formatPopup.isEnabled = createButton.isEnabled
        formatPopup.items = availableFormats.map(\.title)
        selectFormat(.zip)
        formatPopup.target = self
        formatPopup.action = #selector(formatChanged)

        stripMetadataCheckbox.state = config.stripMacMetadataWhenCompressing ? .on : .off

        compressionLevelSlider.integerValue = ArchiveConfig.normalizedCompressionLevel(config.defaultCompressionLevel)
        compressionLevelSlider.increment = 1
        compressionLevelSlider.target = self
        compressionLevelSlider.action = #selector(compressionLevelChanged)
        compressionLevelLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        compressionLevelLabel.textColor = .secondaryLabelColor
        updateCompressionLevelLabel()

        passwordField.placeholder = "可选，仅支持英文、数字和半角符号"
        passwordField.showsSearchIcon = false
        passwordField.isSecure = true
        for field in [nameField, passwordField] {
            field.onKeyCommand = { [weak self] event in
                switch event.keyCode {
                case 36, 76: self?.confirm()
                case 53: self?.cancel()
                default: return false
                }
                return true
            }
        }
        MacMotion.replaceContent(hintLabel)
        if passwordField.isEnabled != selectedFormat.supportsCompressionPassword { MacMotion.replaceContent(passwordField) }
        if compressionLevelSlider.isEnabled != selectedFormat.supportsCompressionLevel { MacMotion.replaceContent(compressionLevelSlider) }
        passwordField.isEnabled = selectedFormat.supportsCompressionPassword

        wrapFolderCheckbox.state = urls.count > 1 ? .on : .off

        hintLabel.textColor = .secondaryLabelColor
        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.maximumNumberOfLines = 2
        formatChanged()

        let cancelButton = MacTextButton(title: "取消")
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        createButton.target = self
        createButton.action = #selector(confirm)

        let buttonStack = NSStackView(views: [cancelButton.glassAction(), createButton.glassAction()])
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.spacing = 10

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(title)
        preset.items = ["自定义", "日常分享 · ZIP", "项目源码 · ZIP（排除构建目录）", "长期归档 · 7Z 并校验"]
        preset.target = self
        preset.action = #selector(applyPreset)
        volume.items = ["不分卷"] + volumes.dropFirst().map { "\($0) MB" }
        for control in [preset, volume] { control.widthAnchor.constraint(equalToConstant: 300).isActive = true }
        stack.addArrangedSubview(row(title: "方案", control: preset))
        stack.addArrangedSubview(row(title: "分卷", control: volume))
        stack.addArrangedSubview(row(title: "文件名", control: nameField))
        stack.addArrangedSubview(row(title: "格式", control: formatPopup))
        stack.addArrangedSubview(row(title: "压缩等级", control: compressionLevelControl()))
        stack.addArrangedSubview(row(title: "密码", control: passwordField))
        stack.addArrangedSubview(checkboxRow(title: "去除 .DS_Store 和 macOS 元数据", control: stripMetadataCheckbox))
        stack.addArrangedSubview(checkboxRow(title: "包一层文件夹", control: wrapFolderCheckbox))
        stack.addArrangedSubview(hintLabel)
        let footer = NSStackView(views: [NSView(), buttonStack])
        stack.addArrangedSubview(footer)

        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 22),

            nameField.widthAnchor.constraint(equalToConstant: 300),
            formatPopup.widthAnchor.constraint(equalToConstant: 300),
            compressionLevelSlider.widthAnchor.constraint(equalToConstant: 250),
            compressionLevelLabel.widthAnchor.constraint(equalToConstant: 42),
            passwordField.widthAnchor.constraint(equalToConstant: 300),
            hintLabel.widthAnchor.constraint(equalToConstant: 410),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func compressionLevelControl() -> NSView {
        let stack = NSStackView(views: [compressionLevelSlider, compressionLevelLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func row(title: String, control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.alignment = .right
        label.translatesAutoresizingMaskIntoConstraints = false
        control.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [label, control])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.widthAnchor.constraint(equalToConstant: 64)
        ])
        return stack
    }

    private func checkboxRow(title: String, control: MacCheckboxControl) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        control.setAccessibilityLabel(title)
        let stack = NSStackView(views: [control, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        return stack
    }

    @objc private func applyPreset() {
        guard preset.selectedIndex > 0 else { return }
        let format: ArchiveFormat = preset.selectedIndex == 3 ? .sevenZip : .zip
        guard availableFormats.contains(format) else { preset.selectedIndex = 0; NSSound.beep(); return }
        selectFormat(format)
        compressionLevelSlider.integerValue = format == .zip ? 6 : 9
        stripMetadataCheckbox.state = .on
        formatChanged()
    }

    @objc private func formatChanged() {
        volume.isEnabled = [.zip, .sevenZip].contains(selectedFormat)
        if !volume.isEnabled { volume.selectedIndex = 0 }
        if preset.selectedIndex > 0 && selectedFormat != (preset.selectedIndex == 3 ? .sevenZip : .zip) { preset.selectedIndex = 0 }
        MacMotion.replaceContent(hintLabel)
        if passwordField.isEnabled != selectedFormat.supportsCompressionPassword { MacMotion.replaceContent(passwordField) }
        if compressionLevelSlider.isEnabled != selectedFormat.supportsCompressionLevel { MacMotion.replaceContent(compressionLevelSlider) }
        passwordField.isEnabled = selectedFormat.supportsCompressionPassword
        if !passwordField.isEnabled {
            passwordField.text = ""
        }
        compressionLevelSlider.isEnabled = selectedFormat.supportsCompressionLevel
        if selectedFormat.isSingleFileCompression {
            wrapFolderCheckbox.state = .off
        }
        wrapFolderCheckbox.isEnabled = !selectedFormat.isSingleFileCompression
        updateCompressionLevelLabel()
        updateHint()
    }

    @objc private func compressionLevelChanged() {
        updateCompressionLevelLabel()
        updateHint()
    }

    @objc private func confirm() {
        guard !finished, createButton.isEnabled else { return }
        let name = nameField.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            nameField.focusForEditing(selectAll: true)
            MacMotion.invalidInput(nameField)
            NSSound.beep()
            return
        }
        let password = passwordField.text
        let options = ArchiveCompressionOptions(
            archiveName: name,
            format: selectedFormat,
            stripMacMetadata: stripMetadataCheckbox.state == .on,
            compressionLevel: compressionLevelSlider.integerValue,
            password: password.isEmpty ? nil : password,
            wrapInFolder: wrapFolderCheckbox.state == .on,
            volumeMB: volumes[volume.selectedIndex],
            sourcePackage: preset.selectedIndex == 2,
            verifyAfterCreation: preset.selectedIndex == 3
        )
        finished = true
        window?.close()
        completion(options)
    }

    @objc private func cancel() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        guard !finished else { return }
        finished = true
        onCancel()
    }

    private var selectedFormat: ArchiveFormat {
        availableFormats.indices.contains(formatPopup.selectedIndex) ? availableFormats[formatPopup.selectedIndex] : .zip
    }

    private func selectFormat(_ format: ArchiveFormat) {
        formatPopup.selectedIndex = availableFormats.firstIndex(of: format) ?? 0
    }

    private func updateHint() {
        guard !availableFormats.isEmpty else {
            hintLabel.stringValue = "当前格式只支持单个文件。请在压缩设置中启用 ZIP 等多文件格式。"
            return
        }
        let count = urls.count
        let passwordHint = selectedFormat.supportsCompressionPassword ? "可设置密码。" : "该格式不支持密码。"
        let levelHint = selectedFormat.supportsCompressionLevel ? "等级 \(compressionLevelSlider.integerValue)。" : "TAR 不使用压缩等级。"
        hintLabel.stringValue = "将压缩 \(count) 项。\(levelHint)\(passwordHint)"
    }

    private func updateCompressionLevelLabel() {
        compressionLevelLabel.stringValue = selectedFormat.supportsCompressionLevel ? "\(compressionLevelSlider.integerValue)" : "无"
    }

    private func defaultArchiveName() -> String {
        guard urls.count == 1, let first = urls.first else {
            return "压缩包"
        }
        return first.lastPathComponent
    }
}
