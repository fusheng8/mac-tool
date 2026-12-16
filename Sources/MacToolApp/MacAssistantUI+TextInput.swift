import AppKit

final class MacSearchField: NSControl, @preconcurrency NSTextInputClient {
    func resetText() {
        let handler = onChange
        onChange = nil
        text = ""
        onChange = handler
    }

    var embedded = false { didSet { needsDisplay = true } }
    var showsSearchIcon = true { didSet { needsDisplay = true } }
    var isSecure = false { didSet { needsDisplay = true } }
    var placeholder = "" {
        didSet { needsDisplay = true }
    }

    var text = "" {
        didSet {
            cursor = text.utf16.count
            anchor = cursor
            needsDisplay = true
            setAccessibilityValue(isSecure ? "" : text)
            NSAccessibility.post(element: self, notification: .valueChanged)
            if oldValue != text { onChange?(text) }
        }
    }

    var onChange: ((String) -> Void)?
    var onKeyCommand: ((NSEvent) -> Bool)?
    private var isFocused = false
    private var markedText = ""
    private var cursor = 0
    private var anchor = 0
    private var selection: NSRange {
        NSRange(location: min(cursor, anchor), length: abs(cursor - anchor))
    }
    private var inputFont: NSFont { .systemFont(ofSize: embedded ? 15 : 13) }
    private var canClear: Bool { showsSearchIcon && !text.isEmpty && !hasMarkedText() }
    private var clearRect: NSRect { NSRect(x: bounds.width - 26, y: 0, width: 26, height: bounds.height) }
    private var textArea: NSRect {
        let x: CGFloat = showsSearchIcon ? 31 : 10
        return NSRect(x: x, y: floor((bounds.height - 18) / 2), width: max(0, bounds.width - x - (canClear ? 26 : 10)), height: 18)
    }
    private var markedSelectedRange = NSRange(location: 0, length: 0)
    private var showsCaret = false
    private var caretTimer: Timer?

    override var acceptsFirstResponder: Bool { isEnabled }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled, isFocused {
                window?.makeFirstResponder(nil)
            }
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    isolated deinit {
        caretTimer?.invalidate()
    }

    override func becomeFirstResponder() -> Bool {
        if !isFocused { MacMotion.replaceContent(self, duration: 0.12) }
        isFocused = true
        startCaretBlink()
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        isFocused = false
        anchor = cursor
        markedText = ""
        inputContext?.discardMarkedText()
        stopCaretBlink()
        needsDisplay = true
        return true
    }

    func focusForEditing(selectAll: Bool = false) {
        window?.makeFirstResponder(self)
        if selectAll {
            anchor = 0
            cursor = text.utf16.count
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        focusForEditing()
        let point = convert(event.locationInWindow, from: nil)
        if canClear && clearRect.contains(point) { text = ""; return }
        if hasMarkedText() { return }
        if event.clickCount > 1 { focusForEditing(selectAll: true); return }
        move(to: offset(at: point.x), extending: event.modifierFlags.contains(.shift))
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, !hasMarkedText() else { return }
        move(to: offset(at: convert(event.locationInWindow, from: nil).x), extending: true)
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else { return }
        if hasMarkedText() { _ = inputContext?.handleEvent(event); return }
        if onKeyCommand?(event) == true { return }
        if event.keyCode == 48 {
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(self) }
            else { window?.selectNextKeyView(self) }
            return
        }
        if !handleTextInput(from: event) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, !hasMarkedText(), event.modifierFlags.contains(.command),
           handleTextInput(from: event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func move(to position: Int, extending: Bool = false) {
        cursor = min(max(0, position), text.utf16.count)
        if !extending { anchor = cursor }
        showsCaret = true
        needsDisplay = true
    }

    private func boundary(backward: Bool, flags: NSEvent.ModifierFlags) -> Int {
        let string = text as NSString
        if string.length == 0 { return 0 }
        if flags.contains(.command) { return backward ? 0 : string.length }
        if flags.contains(.option) {
            return NSAttributedString(string: text).nextWord(from: cursor, forward: !backward)
        }
        if backward {
            return cursor == 0 ? 0 : string.rangeOfComposedCharacterSequence(at: cursor - 1).location
        }
        return cursor == string.length ? cursor : NSMaxRange(string.rangeOfComposedCharacterSequence(at: cursor))
    }

    @discardableResult
    func handleTextInput(from event: NSEvent) -> Bool {
        guard isEnabled else { return false }
        if hasMarkedText() { return inputContext?.handleEvent(event) == true }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch event.keyCode {
        case 51, 117:
            if selection.length == 0 { move(to: boundary(backward: event.keyCode == 51, flags: flags), extending: true) }
            replace(selection, with: "")
            return true
        case 123, 124:
            let back = event.keyCode == 123
            if selection.length > 0 && flags.isEmpty {
                move(to: back ? selection.location : NSMaxRange(selection))
            } else {
                move(to: boundary(backward: back, flags: flags), extending: flags.contains(.shift))
            }
            return true
        case 53:
            if canClear { text = "" } else { window?.makeFirstResponder(nil) }
            return true
        default: break
        }
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": focusForEditing(selectAll: true)
            case "v":
                if let value = NSPasteboard.general.string(forType: .string) {
                    replace(selection, with: value.components(separatedBy: .newlines).joined(separator: " "))
                }
            case "c", "x":
                guard !isSecure, selection.length > 0 else { return true }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString((text as NSString).substring(with: selection), forType: .string)
                if event.keyCode == 7 { replace(selection, with: "") }
            default: return false
            }
            return true
        }
        guard !flags.contains(.command), !flags.contains(.control) else { return false }
        if inputContext?.handleEvent(event) == true { return true }
        guard let characters = event.characters, !characters.isEmpty,
              !characters.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || (0xF700...0xF8FF).contains($0.value) }) else { return false }
        replace(selection, with: characters)
        return true
    }

    private func replace(_ range: NSRange, with value: String) {
        guard range.location <= text.utf16.count, range.length <= text.utf16.count - range.location else { return }
        text = (text as NSString).replacingCharacters(in: range, with: value)
        move(to: range.location + value.utf16.count)
    }

    private var composed: NSString {
        hasMarkedText() ? (text as NSString).replacingCharacters(in: selection, with: markedText) as NSString : text as NSString
    }

    private func display(_ value: String) -> String {
        isSecure ? String(repeating: "•", count: value.count) : value
    }

    private func width(to index: Int) -> CGFloat {
        let string = composed
        let prefix = display(string.substring(to: min(index, string.length)))
        return (prefix as NSString).size(withAttributes: [.font: inputFont]).width
    }

    private var insertionPoint: Int { hasMarkedText() ? selection.location + markedSelectedRange.location : cursor }
    private var textOrigin: CGFloat {
        textArea.minX - max(0, width(to: insertionPoint) + 2 - textArea.width)
    }

    private func offset(at x: CGFloat) -> Int {
        let origin = textOrigin
        var lower = 0, upper = text.utf16.count
        while lower < upper {
            let range = (text as NSString).rangeOfComposedCharacterSequence(at: (lower + upper) / 2)
            let middle = (width(to: range.location) + width(to: NSMaxRange(range))) / 2
            if x < origin + middle { upper = range.location } else { lower = NSMaxRange(range) }
        }
        return lower
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        let enabledAlpha: CGFloat = isEnabled ? 1 : 0.42
        if !embedded {
            MacAssistantUI.Color.field.withAlphaComponent(0.70 * enabledAlpha).setFill()
            path.fill()
            (isFocused ? MacAssistantUI.Color.accent.withAlphaComponent(0.70) : MacAssistantUI.Color.separator).setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        if showsSearchIcon, let icon = MacAssistantUI.symbol("magnifyingglass", pointSize: 13, weight: .medium) {
            let tintedIcon = NSImage(size: icon.size)
            tintedIcon.lockFocus()
            icon.draw(in: NSRect(origin: .zero, size: icon.size), from: .zero, operation: .sourceOver, fraction: 1)
            NSColor.secondaryLabelColor.setFill()
            NSRect(origin: .zero, size: icon.size).fill(using: .sourceAtop)
            tintedIcon.unlockFocus()

            let iconRect = NSRect(x: 11, y: floor((bounds.height - 14) / 2), width: 14, height: 14)
            tintedIcon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1)
        }

        if canClear, let icon = MacAssistantUI.symbol("xmark.circle.fill", pointSize: 12) {
            let image = icon.withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor])) ?? icon
            image.draw(in: NSRect(x: clearRect.midX - 7, y: bounds.midY - 7, width: 14, height: 14),
                       from: .zero, operation: .sourceOver, fraction: 1)
        }
        let value = display(composed as String)
        let color = value.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor
        let string = NSMutableAttributedString(string: value.isEmpty ? placeholder : value,
            attributes: [.font: inputFont, .foregroundColor: isEnabled ? color : NSColor.disabledControlTextColor])
        if hasMarkedText(), !isSecure {
            string.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: markedRange())
        }
        NSGraphicsContext.saveGraphicsState()
        textArea.clip()
        if isFocused, selection.length > 0, !hasMarkedText() {
            let start = width(to: selection.location)
            NSColor.selectedTextBackgroundColor.setFill()
            NSRect(x: textOrigin + start, y: textArea.minY, width: width(to: NSMaxRange(selection)) - start, height: textArea.height).fill()
        }
        string.draw(at: NSPoint(x: textOrigin, y: floor(bounds.midY - string.size().height / 2)))
        if isFocused, showsCaret, selection.length == 0 || hasMarkedText() {
            MacAssistantUI.Color.accent.setFill()
            caretRect().fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 31).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.textField)
        setAccessibilityLabel("搜索")
        setAccessibilityHelp("输入文字筛选内容")
        setAccessibilityValue("")
    }

    private func startCaretBlink() {
        caretTimer?.invalidate()
        showsCaret = true
        let timer = MainRunLoopTimer.make(timeInterval: 0.52, repeats: true) { [weak self] _ in
            guard let self, self.isFocused else { return }
            self.showsCaret.toggle()
            self.needsDisplay = true
        }
        caretTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopCaretBlink() {
        caretTimer?.invalidate()
        caretTimer = nil
        showsCaret = false
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let range = replacementRange.location == NSNotFound || hasMarkedText() ? selection : replacementRange
        unmarkText()
        replace(range, with: plainString(from: string))
    }

    override func doCommand(by selector: Selector) {
        switch NSStringFromSelector(selector) {
        case "deleteBackward:":
            if selection.length == 0 { move(to: boundary(backward: true, flags: []), extending: true) }
            replace(selection, with: "")
        case "cancelOperation:":
            markedText = ""
            markedSelectedRange = NSRange(location: 0, length: 0)
            needsDisplay = true
        default:
            break
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let replacement = plainString(from: string)
        if !hasMarkedText(), replacementRange.location <= text.utf16.count, replacementRange.length <= text.utf16.count - replacementRange.location {
            anchor = replacementRange.location
            cursor = NSMaxRange(replacementRange)
        }
        markedText = replacement
        markedSelectedRange = selectedRange
        needsDisplay = true
    }

    func unmarkText() {
        markedText = ""
        markedSelectedRange = NSRange(location: 0, length: 0)
        needsDisplay = true
    }

    func selectedRange() -> NSRange {
        hasMarkedText() ? NSRange(location: insertionPoint, length: markedSelectedRange.length) : selection
    }

    func markedRange() -> NSRange {
        guard hasMarkedText() else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: selection.location, length: markedText.utf16.count)
    }

    func hasMarkedText() -> Bool {
        !markedText.isEmpty
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard !isSecure, range.location != NSNotFound else { return nil }
        let nsString = composed
        let validRange = NSIntersectionRange(range, NSRange(location: 0, length: nsString.length))
        guard validRange.length > 0 else { return nil }
        actualRange?.pointee = validRange
        return NSAttributedString(string: nsString.substring(with: validRange))
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        let rect = caretRect()
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int {
        guard let window else { return NSNotFound }
        return offset(at: convert(window.convertPoint(fromScreen: point), from: nil).x)
    }

    private func plainString(from value: Any) -> String {
        if let attributed = value as? NSAttributedString {
            return attributed.string
        }
        return value as? String ?? ""
    }

    private func caretRect() -> NSRect {
        NSRect(x: floor(textOrigin + width(to: insertionPoint)), y: textArea.minY + 1, width: 1, height: textArea.height - 2)
    }
}
