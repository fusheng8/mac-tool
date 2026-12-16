import AppKit
import QuartzCore
import UniformTypeIdentifiers

@MainActor final class DeveloperToolDocument: NSObject {
    let view = NSScrollView()
    private let tool: DeveloperTool
    private let form: ToolForm
    private let stack = NSStackView()
    private var formColumn: NSStackView?
    private var showsPreview: Bool { ["qr", "wifi", "svg"].contains(tool.id) }
    private let emojiRows = NSStackView()
    private var emojiPage = 0
    private var emojiMatches: [String] = []
    private var fields: [String: NSControl] = [:]
    private var source: MacCodeArea?
    private var other: MacCodeArea?
    private let output = MacCodeArea(editable: false, height: 208)
    private let note = MacAssistantUI.caption("", size: 12)
    private let image = NSImageView()
    private let actions = NSStackView()
    private let saveButton = MacTextButton(title: "保存", symbolName: "square.and.arrow.down")
    private let copyButton = MacTextButton(title: "复制", symbolName: "doc.on.doc")
    private var result: ToolResult?
    private var file: URL?
    private var generation = 0
    private var work: Task<Void, Never>?
    private var camera: CameraToolView?
    private var clock: Timer?
    private var started: TimeInterval?
    private var accumulated = 0.0
    private var laps: [String] = []
    private var keyCapture: MacKeyCapture?

    init(tool: DeveloperTool) {
        self.tool = tool
        form = ToolForm(tool.id)
        super.init()
        let root = FlippedView()
        root.translatesAutoresizingMaskIntoConstraints = false
        view.hasVerticalScroller = true
        view.autohidesScrollers = true
        view.drawsBackground = false
        view.documentView = root
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalTo: view.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
        ])
    }

    private func row(_ v: NSView) {
        let column = formColumn ?? stack
        column.addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
    }

    private func labeled(_ title: String, _ v: NSView) -> NSStackView {
        v.setAccessibilityLabel(title)
        let box = NSStackView(views: [MacAssistantUI.caption(title, size: 12), v])
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 6
        v.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
        return box
    }

    func load() {
        let intro = MacAssistantUI.caption(
            tool.english + "   ·   " + (form.hint.isEmpty ? "本地处理" : form.hint), size: 12)
        intro.lineBreakMode = .byTruncatingTail
        row(intro)
        if tool.id == "camera" {
            let recorder = CameraToolView()
            camera = recorder
            row(recorder)
            return
        }
        if tool.id == "keyboard" {
            let key = MacKeyCapture()
            key.translatesAutoresizingMaskIntoConstraints = false
            key.heightAnchor.constraint(equalToConstant: 64).isActive = true
            key.receive = { [weak self] event in
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let chars = event.type == .flagsChanged ? "" : event.charactersIgnoringModifiers ?? ""
                self?.present(
                    ToolResult(
                        "字符  \(chars)\n硬件键码  \(event.keyCode)\n修饰键  \(modifiers.rawValue)\nCommand  \(modifiers.contains(.command))\nShift  \(modifiers.contains(.shift))\nOption  \(modifiers.contains(.option))\nControl  \(modifiers.contains(.control))"
                    ))
            }
            keyCapture = key
            row(key)
        }
        if showsPreview {
            let left = NSStackView()
            left.orientation = .vertical
            left.alignment = .leading
            left.spacing = 12
            image.imageScaling = .scaleProportionallyDown
            image.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            image.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            let preview = labeled("预览", image)
            image.heightAnchor.constraint(equalToConstant: 230).isActive = true
            preview.widthAnchor.constraint(equalToConstant: 250).isActive = true
            let columns = NSStackView(views: [left, preview])
            columns.alignment = .top
            left.widthAnchor.constraint(equalTo: columns.widthAnchor, constant: -274).isActive = true
            columns.spacing = 24
            row(columns)
            formColumn = left
        }
        for begin in stride(from: 0, to: form.options.count, by: 3) {
            let line = NSStackView()
            line.distribution = .fillEqually
            line.spacing = 12
            for option in form.options[begin..<min(begin + 3, form.options.count)] {
                let v: NSControl
                if option.values.isEmpty {
                    let field = MacSearchField()
                    field.isSecure = option.secret
                    field.showsSearchIcon = false
                    field.text = option.initial
                    field.placeholder = option.title
                    field.onChange = { [weak self] _ in self?.changed() }
                    v = field
                } else {
                    let picker = MacSelectControl()
                    picker.items = option.values
                    picker.target = self
                    picker.action = #selector(changed)
                    v = picker
                }
                fields[option.title] = v
                line.addArrangedSubview(labeled(option.title, v))
            }
            row(line)
        }
        if form.file {
            let choose = MacTextButton(title: "选择文件…", symbolName: "folder")
            choose.target = self
            choose.action = #selector(chooseFile(_:))
            stack.addArrangedSubview(choose)
        }
        if let initial = form.input {
            let area = MacCodeArea(
                editable: true, rich: tool.id == "editor",
                height: showsPreview || tool.id == "emoji" ? 65 : form.second == nil ? 126 : 98)
            area.value = initial
            area.editor.setAccessibilityLabel(form.label)
            area.onChange = { [weak self] in self?.changed() }
            source = area
            if let second = form.second {
                let rhs = MacCodeArea(editable: true, height: 98)
                rhs.value = second
                rhs.onChange = { [weak self] in self?.changed() }
                other = rhs
                let pair = NSStackView(views: [labeled(form.label, area), labeled(form.secondLabel, rhs)])
                pair.distribution = .fillEqually
                pair.spacing = 12
                row(pair)
            } else {
                row(labeled(form.label, area))
            }
        }
        formColumn = nil
        if tool.id == "emoji" {
            emojiRows.orientation = .vertical
            emojiRows.alignment = .leading
            emojiRows.spacing = 6
            row(emojiRows)
        }
        for (index, title) in form.commands.enumerated() {
            let b = MacTextButton(title: title, role: index == 0 ? .primary : .neutral)
            b.tag = index
            b.target = self
            b.action = #selector(runCommand(_:))
            actions.addArrangedSubview(b)
        }
        if !form.commands.isEmpty && tool.id != "emoji" { stack.addArrangedSubview(actions) }
        note.lineBreakMode = .byTruncatingTail
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        copyButton.target = self
        copyButton.action = #selector(copyResult)
        saveButton.target = self
        saveButton.action = #selector(save)
        let footer = NSStackView(views: [note, NSView(), saveButton, copyButton])
        if source != nil && form.commands.count > 1 && !showsPreview && !["editor", "cron", "regex"].contains(tool.id) {
            let use = MacTextButton(title: "结果作为输入", symbolName: "arrow.uturn.up")
            use.target = self
            use.action = #selector(reuse)
            footer.insertArrangedSubview(use, at: 2)
        }
        row(footer)
        output.editor.setAccessibilityLabel("结果")
        row(output)
        updateControls()
        if form.runOnOpen { perform(0) }
        if let keyCapture { view.window?.makeFirstResponder(keyCapture) }
    }

    func close() {
        generation += 1
        work?.cancel()
        camera?.stop()
        clock?.invalidate()
        view.removeFromSuperview()
    }

    @objc private func changed() {
        generation += 1
        work?.cancel()
        result = nil
        updateControls()
        note.stringValue = "输入已更改"
        guard form.runOnOpen, form.commands.count == 1, tool.id != "editor",
            !["uuid", "ulid", "random-token", "mac", "port", "ula", "lorem"].contains(tool.id)
        else { return }
        let version = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
            if self?.generation == version { self?.perform(0) }
        }
    }

    private func updateControls() {
        saveButton.isEnabled = result != nil
        copyButton.isEnabled = result != nil
        if result == nil {
            output.value = ""
            output.isHidden = false
            image.image = nil
            emojiRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        }
    }

    @objc private func chooseFile(_ sender: MacTextButton) {
        let panel = NSOpenPanel()
        if tool.id == "pdf" { panel.allowedContentTypes = [.pdf] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = url
        sender.title = String(url.lastPathComponent.prefix(50))
        perform(0)
    }

    @objc private func runCommand(_ sender: MacTextButton) { perform(sender.tag) }
    private func perform(_ index: Int) {
        if tool.id == "timer" {
            timerAction(index)
            return
        }
        if tool.id == "editor" {
            edit(index)
            return
        }
        if tool.id == "color" && index == 1 {
            NSColorSampler().show { [weak self] color in
                guard let color = color?.usingColorSpace(.sRGB) else { return }
                let hex = String(
                    format: "#%02X%02X%02X", Int(color.redComponent * 255), Int(color.greenComponent * 255),
                    Int(color.blueComponent * 255))
                Task { @MainActor [weak self] in
                    self?.source?.value = hex
                    self?.perform(0)
                }
            }
            return
        }
        if tool.id == "device" {
            let screen = view.window?.screen ?? NSScreen.main
            let info = ProcessInfo.processInfo
            let size = screen?.frame.size ?? .zero
            present(
                ToolResult(
                    "系统  \(info.operatingSystemVersionString)\n逻辑核心  \(info.processorCount)\n内存  \(info.physicalMemory >> 30) GB\n屏幕  \(Int(size.width)) × \(Int(size.height)) pt\n缩放  \(screen?.backingScaleFactor ?? 1)×\n地区  \(Locale.current.identifier)\n时区  \(TimeZone.current.identifier)"
                ))
            return
        }
        var job = NativeTool(tool.id, form: form)
        job.input = source?.value ?? ""
        job.other = other?.value ?? ""
        job.action = index
        job.file = file
        for (key, control) in fields {
            job.options[key] = (control as? MacSelectControl)?.selectedTitle ?? (control as? MacSearchField)?.text
        }
        generation += 1
        let version = generation
        work?.cancel()
        note.stringValue = "正在处理…"
        work = Task { [weak self, job] in
            let worker = Task.detached(priority: .userInitiated) { try job.run() }
            do {
                let answer = try await withTaskCancellationHandler(
                    operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard let self, version == self.generation else { return }
                self.present(answer)
                if job.id == "markdown" && index == 1 { try self.printMarkdown(job.input) }
                if job.id == "base64-file" && index == 1 { self.save() }
            } catch {
                guard let self, version == self.generation else { return }
                self.result = nil
                self.updateControls()
                self.note.stringValue = "无法处理"
                self.output.value = error.localizedDescription
            }
        }
    }

    private func present(_ value: ToolResult) {
        result = value
        updateControls()
        image.image = value.preview.flatMap { NSImage(data: $0) }
        if tool.id == "emoji" {
            emojiPage = 0
            emojiMatches = value.text.split(separator: "\n").map(String.init)
            showEmojiPage()
        }
        output.isHidden = image.image != nil && value.text.isEmpty
        let limited = value.text.utf8.count > 500_000
        output.value = limited ? String(value.text.prefix(100_000)) : value.text
        note.stringValue = limited ? "仅预览开头，可复制或保存全文" : "结果"
    }
    private func showEmojiPage() {
        emojiRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let count = emojiMatches.count
        let offset = emojiPage * 50
        for start in stride(from: offset, to: min(offset + 50, count), by: 10) {
            let line = NSStackView()
            line.distribution = .fillEqually
            for index in start..<(start + 10) {
                guard index < count, let char = emojiMatches[index].first else {
                    line.addArrangedSubview(NSView())
                    continue
                }
                let button = MacTextButton(title: String(char))
                button.toolTip = emojiMatches[index]
                button.target = self
                button.action = #selector(copyEmoji(_:))
                line.addArrangedSubview(button)
            }
            emojiRows.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: emojiRows.widthAnchor).isActive = true
        }
        let previous = MacTextButton(title: "上一页")
        let next = MacTextButton(title: "下一页")
        previous.isEnabled = offset > 0
        next.isEnabled = offset + 50 < count
        for button in [previous, next] {
            button.tag = button === next ? 1 : -1
            button.target = self
            button.action = #selector(changeEmojiPage(_:))
        }
        let hint = count == 0 ? "没有匹配的表情" : "点击复制   ·   \(offset+1)–\(min(offset+50,count)) / \(count)"
        emojiRows.addArrangedSubview(NSStackView(views: [previous, next, MacAssistantUI.caption(hint, size: 12)]))
    }

    @objc private func changeEmojiPage(_ sender: MacTextButton) {
        emojiPage += sender.tag
        showEmojiPage()
    }

    @objc private func copyEmoji(_ sender: MacTextButton) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sender.title, forType: .string)
        sender.confirmCopy()
    }

    @objc private func reuse() {
        guard let result, !result.text.isEmpty else { return }
        source?.value = result.text
        changed()
    }
    @objc private func copyResult() {
        guard let result else { return }
        let board = NSPasteboard.general
        board.clearContents()
        if result.ext == "png", let image = image.image {
            board.writeObjects([image])
        } else {
            board.setString(result.text, forType: .string)
        }
        if ["rsa", "mnemonic", "random-token", "otp", "cipher", "basic-auth", "jwt", "wifi"].contains(tool.id) {
            board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        }
        copyButton.confirmCopy()
    }
    @objc private func save() {
        guard let result else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "result." + result.ext
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try (result.bytes ?? Data(result.text.utf8)).write(to: url, options: .atomic) } catch {
            MacDialog.message("保存失败", error.localizedDescription)
        }
    }

    private func timerAction(_ index: Int) {
        let t = CACurrentMediaTime()
        if index == 0 {
            if let started {
                accumulated += t - started
                self.started = nil
                clock?.invalidate()
            } else {
                started = t
                clock = MainRunLoopTimer.make(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
                if let clock { RunLoop.main.add(clock, forMode: .common) }
            }
        } else if index == 1 {
            laps.insert("第 \(laps.count+1) 次  " + timeText(), at: 0)
        } else {
            clock?.invalidate()
            accumulated = 0
            started = nil
            laps.removeAll()
        }
        tick()
    }
    private func timeText() -> String {
        let ms = Int((accumulated + (started.map { CACurrentMediaTime() - $0 } ?? 0)) * 1000)
        return String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }
    private func tick() { present(ToolResult(([timeText()] + laps).joined(separator: "\n"))) }

    private func printMarkdown(_ text: String) throws {
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 700))
        editor.textStorage?.setAttributedString(try NSAttributedString(markdown: text))
        editor.sizeToFit()
        NSPrintOperation(view: editor).run()
    }

    private func edit(_ index: Int) {
        guard let editor = source?.editor, let storage = editor.textStorage else { return }
        let range = editor.selectedRange()
        do {
            if index == 4 {
                let parsed = try NativeHTML.decode(editor.string)
                storage.setAttributedString(parsed)
            } else if index > 0 {
                guard range.length > 0 else { throw ToolIssue("请先选中要修改的文字") }
                if index == 3 {
                    storage.addAttribute(.underlineStyle, value: 1, range: range)
                } else {
                    let trait: NSFontTraitMask = index == 1 ? .boldFontMask : .italicFontMask
                    let font =
                        storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
                        ?? .systemFont(ofSize: 14)
                    storage.addAttribute(
                        .font, value: NSFontManager.shared.convert(font, toHaveTrait: trait), range: range)
                }
            }
            let data = try storage.data(
                from: NSRange(location: 0, length: storage.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.html])
            present(ToolResult(String(decoding: data, as: UTF8.self), ext: "html"))
        } catch { note.stringValue = error.localizedDescription }
    }
}
