import AppKit
import Foundation

/// The panel owns the only title and outline. Renderers supply just their content.
class ClipboardPreviewBody: NSView {
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { nil }

    func setContent(_ view: NSView) {
        subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    static func emptyState(title: String, message: String, symbolName: String = "doc.text.magnifyingglass") -> NSView {
        let view = NSView()
        let icon = NSImageView()
        icon.image = MacAssistantUI.symbol(symbolName, pointSize: 34, weight: .regular)
        icon.contentTintColor = MacAssistantUI.Color.mutedText
        icon.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = MacAssistantUI.title(title, size: 13, weight: .semibold)
        titleLabel.alignment = .center

        let messageLabel = MacAssistantUI.caption(message, size: 12)
        messageLabel.alignment = .center

        let stack = NSStackView(views: [icon, titleLabel, messageLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 38),
            icon.heightAnchor.constraint(equalToConstant: 38),
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
            view.heightAnchor.constraint(greaterThanOrEqualToConstant: 160)
        ])
        return view
    }

}

final class ClipboardPreviewTextView: ClipboardPreviewBody {
    enum Mode {
        case plain
        case code
    }

    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private var currentText = ""
    private var mode: Mode = .plain
    private var showsLineNumbers = false

    init(text: String, mode: Mode = .plain, showsLineNumbers: Bool = false) {
        super.init()
        setup()
        configure(text: text, mode: mode, showsLineNumbers: showsLineNumbers)
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    func configure(text: String, mode: Mode = .plain, showsLineNumbers: Bool = false) {
        currentText = text
        self.mode = mode
        self.showsLineNumbers = showsLineNumbers
        textView.textStorage?.setAttributedString(makeAttributedText())
    }

    private func setup() {
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 21, height: 18)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)

        scrollView.documentView = textView

        setContent(scrollView)
    }

    private func makeAttributedText() -> NSAttributedString {
        let font = mode == .code
            ? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            : NSFont.systemFont(ofSize: 14, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = mode == .code ? 3 : 5
        paragraph.lineBreakMode = .byWordWrapping

        let displayText = showsLineNumbers ? numberedText(currentText) : currentText
        let attributed = NSMutableAttributedString(
            string: displayText,
            attributes: [
                .font: font,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph
            ]
        )

        if showsLineNumbers {
            colorLineNumbers(in: attributed)
        }
        if mode == .code {
            applyBasicHighlighting(to: attributed)
        }
        return attributed
    }

    private func numberedText(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let width = max(2, String(lines.count).count)
        return lines.enumerated().map { index, line in
            "\(String(format: "%\(width)d", index + 1))  \(line)"
        }.joined(separator: "\n")
    }

    private func colorLineNumbers(in attributed: NSMutableAttributedString) {
        let nsString = attributed.string as NSString
        nsString.enumerateSubstrings(in: NSRange(location: 0, length: nsString.length), options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            let line = nsString.substring(with: range)
            guard let numberEnd = line.range(of: "  ") else { return }
            let length = line.distance(from: line.startIndex, to: numberEnd.upperBound)
            attributed.addAttributes([
                .foregroundColor: MacAssistantUI.Color.subtleText,
                .backgroundColor: NSColor.labelColor.withAlphaComponent(0.035)
            ], range: NSRange(location: range.location, length: length))
        }
    }

    private func applyBasicHighlighting(to attributed: NSMutableAttributedString) {
        let rules: [(String, NSColor)] = [
            (#""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#, MacAssistantUI.Color.green),
            (#"\b\d+(?:\.\d+)?\b"#, MacAssistantUI.Color.purple),
            (#"\b(class|struct|enum|func|let|var|if|else|for|while|return|import|try|catch|throw|guard|switch|case|default|public|private|final|static|async|await|true|false|null|nil)\b"#, MacAssistantUI.Color.accent)
        ]

        for (pattern, color) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let fullRange = NSRange(location: 0, length: (attributed.string as NSString).length)
            regex.enumerateMatches(in: attributed.string, options: [], range: fullRange) { match, _, _ in
                guard let range = match?.range else { return }
                attributed.addAttribute(.foregroundColor, value: color, range: range)
            }
        }
    }
}

final class ClipboardPreviewTableView: ClipboardPreviewBody {
    private let headerStack = NSStackView()
    private let bodyStack = NSStackView()
    private let scrollView = NSScrollView()
    private var rows: [[String]] = []

    init(rows: [[String]]) {
        super.init()
        setup()
        configure(rows: rows)
    }

    convenience init(text: String, delimiter: Character? = nil) {
        let parsed = Self.parseDelimitedText(text, delimiter: delimiter)
        self.init(rows: parsed)
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    func configure(rows: [[String]]) {
        self.rows = rows
        rebuild()
    }

    private func setup() {
        let container = NSView()
        headerStack.orientation = .horizontal
        headerStack.spacing = 0
        headerStack.distribution = .fillEqually
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        bodyStack.orientation = .vertical
        bodyStack.spacing = 0
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        let documentView = ClipboardPreviewFlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(bodyStack)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = documentView
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(headerStack)
        container.addSubview(scrollView)
        setContent(container)

        NSLayoutConstraint.activate([
            headerStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            headerStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            headerStack.topAnchor.constraint(equalTo: container.topAnchor),
            headerStack.heightAnchor.constraint(equalToConstant: 32),

            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            documentView.heightAnchor.constraint(greaterThanOrEqualTo: bodyStack.heightAnchor),

            bodyStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            bodyStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            bodyStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            bodyStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor)
        ])
    }

    private func rebuild() {
        headerStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        bodyStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        guard let header = rows.first else {
            setContent(ClipboardPreviewBody.emptyState(title: "无表格数据", message: "未检测到可预览的 CSV/TSV 内容", symbolName: "tablecells.badge.ellipsis"))
            return
        }

        let maxColumns = max(1, min(12, rows.map(\.count).max() ?? header.count))
        for index in 0..<maxColumns {
            headerStack.addArrangedSubview(makeCell(header[safe: index] ?? "列 \(index + 1)", isHeader: true))
        }

        for row in rows.dropFirst().prefix(500) {
            let rowStack = NSStackView()
            rowStack.orientation = .horizontal
            rowStack.spacing = 0
            rowStack.distribution = .fillEqually
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.heightAnchor.constraint(equalToConstant: 30).isActive = true
            for index in 0..<maxColumns {
                rowStack.addArrangedSubview(makeCell(row[safe: index] ?? "", isHeader: false))
            }
            bodyStack.addArrangedSubview(rowStack)
            rowStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        }
    }

    private func makeCell(_ text: String, isHeader: Bool) -> NSView {
        let cell = LayerBackedView(backgroundColor: isHeader ? MacAssistantUI.Color.cardHover : NSColor.clear, borderColor: MacAssistantUI.Color.hairline, borderWidth: 0.5)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: isHeader ? .semibold : .regular)
        label.textColor = isHeader ? .labelColor : .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    private static func parseDelimitedText(_ text: String, delimiter: Character?) -> [[String]] {
        let resolvedDelimiter = delimiter ?? (text.contains("\t") ? "\t" : ",")
        if resolvedDelimiter == "\t" {
            return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            }.filter { !$0.allSatisfy(\.isEmpty) }
        }

        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var isQuoted = false
        var iterator = text.makeIterator()

        while let character = iterator.next() {
            if character == "\"" {
                if isQuoted, let next = iterator.next() {
                    if next == "\"" {
                        field.append("\"")
                    } else {
                        isQuoted = false
                        if next == resolvedDelimiter {
                            row.append(field)
                            field = ""
                        } else if next == "\n" {
                            row.append(field)
                            rows.append(row)
                            row = []
                            field = ""
                        } else {
                            field.append(next)
                        }
                    }
                } else {
                    isQuoted.toggle()
                }
            } else if character == resolvedDelimiter, !isQuoted {
                row.append(field)
                field = ""
            } else if character == "\n", !isQuoted {
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            } else if character != "\r" {
                field.append(character)
            }
        }
        row.append(field)
        rows.append(row)
        return rows.filter { !$0.allSatisfy(\.isEmpty) }
    }
}

final class ClipboardPreviewURLCardView: ClipboardPreviewBody {
    private let hostLabel = MacAssistantUI.title("", size: 17, weight: .semibold)
    private let schemeLabel = ClipboardPreviewURLCardView.makeValueLabel()
    private let pathLabel = ClipboardPreviewURLCardView.makeValueLabel()
    private let urlLabel = ClipboardPreviewURLCardView.makeValueLabel()

    init(url: URL) {
        super.init()
        setup()
        configure(url: url)
    }

    convenience init(urlString: String) {
        self.init(url: URL(string: urlString) ?? URL(fileURLWithPath: urlString))
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    func configure(url: URL) {
        hostLabel.stringValue = url.host(percentEncoded: false) ?? url.host ?? "本地路径"
        schemeLabel.stringValue = url.scheme?.uppercased() ?? "FILE"
        pathLabel.stringValue = url.path.isEmpty ? "/" : url.path
        urlLabel.stringValue = url.absoluteString
        urlLabel.toolTip = url.absoluteString
    }

    private func setup() {
        let iconWrap = LayerBackedView(backgroundColor: MacAssistantUI.Color.accent.withAlphaComponent(0.12), cornerRadius: 9)
        let icon = NSImageView()
        icon.image = MacAssistantUI.symbol("link.circle.fill", pointSize: 28, weight: .regular)
        icon.contentTintColor = MacAssistantUI.Color.accent
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWrap.addSubview(icon)

        [hostLabel, schemeLabel, pathLabel, urlLabel].forEach {
            $0.lineBreakMode = .byTruncatingMiddle
            $0.maximumNumberOfLines = 1
            $0.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            $0.isSelectable = true
        }

        let metaStack = NSStackView(views: [
            makeInfoRow(label: "协议", value: schemeLabel),
            makeInfoRow(label: "路径", value: pathLabel),
            makeInfoRow(label: "完整链接", value: urlLabel)
        ])
        metaStack.orientation = .vertical
        metaStack.alignment = .leading
        for field in metaStack.arrangedSubviews {
            field.widthAnchor.constraint(equalTo: metaStack.widthAnchor).isActive = true
        }
        metaStack.spacing = 6

        let textStack = NSStackView(views: [hostLabel, metaStack])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 10
        metaStack.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true
        hostLabel.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor).isActive = true

        let row = NSStackView(views: [iconWrap, textStack])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 12
        let container = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        setContent(container)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            row.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        NSLayoutConstraint.activate([
            iconWrap.widthAnchor.constraint(equalToConstant: 44),
            iconWrap.heightAnchor.constraint(equalToConstant: 44),
            icon.centerXAnchor.constraint(equalTo: iconWrap.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWrap.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 30),
            icon.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    private func makeInfoRow(label: String, value: NSTextField) -> NSView {
        let titleLabel = NSTextField(labelWithString: label)
        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.widthAnchor.constraint(equalToConstant: 52).isActive = true

        let row = NSStackView(views: [titleLabel, value])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private static func makeValueLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 12, weight: .regular)
        label.textColor = MacAssistantUI.Color.mutedText
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }
}

final class ClipboardPreviewFileListView: ClipboardPreviewBody {
    struct Item {
        let url: URL
        let exists: Bool
        let size: Int64?
        let isDirectory: Bool

        init(url: URL, exists: Bool? = nil, size: Int64? = nil) {
            self.url = url
            var directory: ObjCBool = false
            let fileExists = FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
            isDirectory = directory.boolValue
            self.exists = exists ?? fileExists
            self.size = size ?? Self.fileSize(for: url, exists: exists ?? fileExists)
        }

        init(path: String, exists: Bool? = nil, size: Int64? = nil) {
            self.init(url: URL(fileURLWithPath: path), exists: exists, size: size)
        }

        private static func fileSize(for url: URL, exists: Bool) -> Int64? {
            guard exists,
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey]) else { return nil }
            if let fileSize = values.fileSize {
                return Int64(fileSize)
            }
            if let allocatedSize = values.totalFileAllocatedSize {
                return Int64(allocatedSize)
            }
            return nil
        }
    }

    private let stack = NSStackView()
    var rowCount: Int { stack.arrangedSubviews.count }
    private let formatter = ByteCountFormatter()

    init(items: [Item]) {
        super.init()
        setup()
        configure(items: items)
    }

    convenience init(paths: [String]) {
        self.init(items: paths.map { Item(path: $0) })
    }

    convenience init(urls: [URL]) {
        self.init(items: urls.map { Item(url: $0) })
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    func configure(items: [Item]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !items.isEmpty else {
            stack.addArrangedSubview(ClipboardPreviewBody.emptyState(title: "无文件路径", message: "没有可显示的文件或路径", symbolName: "folder.badge.questionmark"))
            return
        }

        for item in items.prefix(200) {
            let row = makeRow(for: item)
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func setup() {
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]

        stack.orientation = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        let documentView = ClipboardPreviewFlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(stack)

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = documentView
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        setContent(scrollView)

        NSLayoutConstraint.activate([
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            documentView.heightAnchor.constraint(greaterThanOrEqualTo: stack.heightAnchor),
            stack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: documentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor)
        ])
    }

    private func makeRow(for item: Item) -> NSView {
        let row = LayerBackedView(backgroundColor: MacAssistantUI.Color.field, cornerRadius: 10)
        row.heightAnchor.constraint(equalToConstant: 56).isActive = true

        let iconView = NSImageView()
        iconView.image = item.exists ? NSWorkspace.shared.icon(forFile: item.url.path) : MacAssistantUI.symbol("doc.badge.questionmark", pointSize: 24, weight: .regular)
        iconView.contentTintColor = item.exists ? nil : MacAssistantUI.Color.mutedText
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = NSTextField(labelWithString: item.url.lastPathComponent.isEmpty ? item.url.path : item.url.lastPathComponent)
        nameLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 1

        let pathLabel = NSTextField(labelWithString: item.url.path)
        pathLabel.font = .systemFont(ofSize: 11, weight: .regular)
        pathLabel.textColor = MacAssistantUI.Color.mutedText
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.maximumNumberOfLines = 1

        let textStack = NSStackView(views: [nameLabel, pathLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        for label in [nameLabel, pathLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor).isActive = true
        }
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let statusLabel = NSTextField(labelWithString: statusText(for: item))
        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = item.exists ? MacAssistantUI.Color.green : MacAssistantUI.Color.amber
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(iconView)
        row.addSubview(textStack)
        row.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),
            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            textStack.trailingAnchor.constraint(equalTo: statusLabel.leadingAnchor, constant: -10),
            textStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 92)
        ])
        return row
    }

    private func statusText(for item: Item) -> String {
        guard item.exists else { return "不存在" }
        if item.isDirectory { return item.url.pathExtension == "app" ? "应用程序" : "文件夹" }
        guard let size = item.size else { return "存在" }
        return formatter.string(fromByteCount: size)
    }
}

private final class ClipboardPreviewFlippedView: NSView {
    override var isFlipped: Bool { true }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Keep the backing surface viewport-sized even for very long screenshots.
final class ClipboardPreviewImageView: NSView {
    let pixels: NSSize
    let controls = NSStackView()
    private let image: NSImage
    private static let transparencyPattern = NSColor(patternImage: NSImage(
        size: NSSize(width: 20, height: 20), flipped: false
    ) { _ in
        NSColor.gray.withAlphaComponent(0.12).setFill()
        NSRect(x: 0, y: 0, width: 10, height: 10).fill()
        NSRect(x: 10, y: 10, width: 10, height: 10).fill()
        return true
    })
    private let minus = MacIconButton(symbolName: "minus")
    private let plus = MacIconButton(symbolName: "plus")
    private let percentage = MacTextButton(title: "100%", role: .plain)
    private let fit = MacIconButton(symbolName: "arrow.down.right.and.arrow.up.left")
    private var offset = NSPoint.zero
    private var manualScale: CGFloat?
    private var previousViewport = NSSize.zero
    override var mouseDownCanMoveWindow: Bool { false }
    private var backing: CGFloat { window?.backingScaleFactor ?? 1 }
    private var fitScale: CGFloat {
        min(1, max(1, bounds.width) * backing / pixels.width, max(1, bounds.height) * backing / pixels.height)
    }
    var scale: CGFloat { manualScale ?? fitScale }
    var imageRect: NSRect {
        let w = pixels.width * scale / backing, h = pixels.height * scale / backing
        return NSRect(x: ((bounds.midX - w / 2 + offset.x) * backing).rounded() / backing,
                      y: ((bounds.midY - h / 2 + offset.y) * backing).rounded() / backing, width: w, height: h)
    }

    init?(image: NSImage?) {
        guard let image, image.isValid, image.size.width > 0, image.size.height > 0 else { return nil }
        self.image = image
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            pixels = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        } else {
            pixels = image.size
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("剪贴板图片")
        toolTip = "双击切换原始大小和适应窗口，放大后可拖动查看"
        controls.spacing = 2
        controls.alignment = .centerY
        controls.translatesAutoresizingMaskIntoConstraints = false
        for (button, label, selector) in [
            (minus, "缩小  ⌘−", #selector(zoomOut)),
            (plus, "放大  ⌘+", #selector(zoomIn)),
            (fit, "适应窗口  ⌘0", #selector(fitToWindow))
        ] {
            button.style = .subtle
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.target = self
            button.action = selector
        }
        percentage.target = self
        percentage.action = #selector(actualSize)
        percentage.toolTip = "原始大小（100%）"
        percentage.widthAnchor.constraint(equalToConstant: 62).isActive = true
        [minus, percentage, plus, fit].forEach { controls.addArrangedSubview($0) }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        if previousViewport != bounds.size {
            previousViewport = bounds.size
            updateViewport()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateViewport()
    }

    @objc func zoomOut() { zoom(to: scale / 1.4) }
    @objc func zoomIn() { zoom(to: scale * 1.4) }
    @objc func actualSize() { zoom(to: 1) }
    @objc func fitToWindow() {
        manualScale = nil
        offset = .zero
        updateViewport()
    }

    func handleZoom(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]) == .command else { return false }
        switch event.charactersIgnoringModifiers {
        case "+", "=": zoomIn()
        case "-": zoomOut()
        case "0": fitToWindow()
        default: return false
        }
        return true
    }

    private func zoom(to proposed: CGFloat, around point: NSPoint? = nil) {
        let next = min(8, max(fitScale, proposed))
        let ratio = next / scale
        let anchor = point ?? NSPoint(x: bounds.midX, y: bounds.midY)
        offset.x = offset.x * ratio + (anchor.x - bounds.midX) * (1 - ratio)
        offset.y = offset.y * ratio + (anchor.y - bounds.midY) * (1 - ratio)
        manualScale = next <= fitScale ? nil : next
        updateViewport()
    }

    private func updateViewport() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        if scale < fitScale { manualScale = nil }
        clampOffset()
        let value = String(format: scale < 0.1 ? "%.1f%%" : "%.0f%%", scale * 100)
        if percentage.title != value { percentage.title = value }
        percentage.setAccessibilityLabel("当前缩放 \(value)，点按切换到原始大小")
        setAccessibilityValue(value)
        minus.isEnabled = scale > fitScale
        plus.isEnabled = scale < 8
        fit.isEnabled = scale > fitScale
        window?.invalidateCursorRects(for: self)
    }

    private func clampOffset() {
        let x = max(0, (imageRect.width - bounds.width) / 2)
        let y = max(0, (imageRect.height - bounds.height) / 2)
        offset = NSPoint(x: min(x, max(-x, offset.x)), y: min(y, max(-y, offset.y)))
        needsDisplay = true
    }

    override func resetCursorRects() {
        if scale > fitScale { addCursorRect(bounds, cursor: .openHand) }
    }

    override func magnify(with event: NSEvent) {
        zoom(to: scale * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2 else { return }
        if scale > fitScale { fitToWindow() }
        else { zoom(to: fitScale < 1 ? 1 : 2, around: convert(event.locationInWindow, from: nil)) }
    }

    override func mouseDragged(with event: NSEvent) {
        offset.x += event.deltaX
        offset.y -= event.deltaY
        clampOffset()
    }

    override func scrollWheel(with event: NSEvent) {
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 14
        offset.x += event.scrollingDeltaX * step
        offset.y -= event.scrollingDeltaY * step
        clampOffset()
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = imageRect
        guard !rect.isEmpty else { return }
        // Only transparent pixels reveal the pattern. Never tile outside the image.
        if image.representations.first?.hasAlpha == true {
            let area = rect.intersection(dirtyRect).intersection(bounds)
            guard !area.isEmpty else { return }
            MacAssistantUI.Color.graphite.setFill()
            area.fill()
            Self.transparencyPattern.setFill()
            area.fill(using: .sourceOver)
        }
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: scale == 1 ? NSImageInterpolation.none : NSImageInterpolation.high])
    }
}
