import AppKit

final class MacNumberControl: NSControl {
    var value = 1000 {
        didSet {
            value = min(maxValue, max(minValue, value))
            needsDisplay = true
            setAccessibilityValue(value)
            if oldValue != value {
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }

    var minValue = 10
    var maxValue = 10000
    var increment = 10
    var onChange: ((Int) -> Void)?
    private var isFocused = false
    private var showsCaret = false
    private var caretTimer: Timer?

    override var acceptsFirstResponder: Bool { isEnabled }

    override func accessibilityPerformIncrement() -> Bool { adjust(by: increment) }
    override func accessibilityPerformDecrement() -> Bool { adjust(by: -increment) }

    private func adjust(by delta: Int) -> Bool {
        guard isEnabled else { return false }
        let old = value
        commit(value + delta)
        return old != value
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
        if let draft { commit(Int(draft) ?? value) }
        stopCaretBlink()
        needsDisplay = true
        return true
    }

    private var draft: String?

    private func commit(_ proposed: Int) {
        draft = nil
        let previous = value
        value = proposed
        if value != previous { onChange?(value) }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if point.x > bounds.width - 22 {
            commit(value + (point.y > bounds.midY ? increment : -increment))
        } else {
            draft = nil
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else { return }
        switch event.keyCode {
        case 51: draft = String((draft ?? "").dropLast())
        case 126: commit(value + increment)
        case 125: commit(value - increment)
        case 53: draft = nil; window?.makeFirstResponder(nil)
        case 36, 76: window?.makeFirstResponder(nil)
        case 48: window?.selectNextKeyView(self)
        case 0 where event.modifierFlags.contains(.command): draft = nil
        default:
            guard let chars = event.characters, chars.allSatisfy({ $0.isASCII && $0.isNumber }) else { return }
            let input = (draft ?? "") + chars
            if input.count <= String(maxValue).count { draft = input }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        MacAssistantUI.Color.field.withAlphaComponent(0.85).setFill()
        path.fill()
        (isFocused ? MacAssistantUI.Color.accent.withAlphaComponent(0.65) : MacAssistantUI.Color.hairline).setStroke()
        path.lineWidth = isFocused ? 1.5 : 1
        path.stroke()

        let text = draft ?? "\(value)"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let textRect = NSRect(
            x: bounds.width - 30 - size.width,
            y: (bounds.height - size.height) / 2 - 0.5,
            width: size.width,
            height: size.height
        )
        if isFocused && draft == nil {
            NSColor.selectedTextBackgroundColor.setFill()
            textRect.insetBy(dx: -2, dy: -1).fill()
        }
        text.draw(in: textRect, withAttributes: attributes)

        if isFocused && showsCaret && draft != nil {
            let caretX = min(textRect.maxX + 2, bounds.width - 24)
            let caret = NSBezierPath()
            caret.move(to: NSPoint(x: caretX, y: textRect.minY + 2))
            caret.line(to: NSPoint(x: caretX, y: textRect.maxY - 2))
            MacAssistantUI.Color.accent.setStroke()
            caret.lineWidth = 1
            caret.stroke()
        }

        if let icon = MacAssistantUI.symbol("chevron.up.chevron.down", pointSize: 10, weight: .semibold) {
            let image = icon.withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor])) ?? icon
            image.draw(in: NSRect(x: bounds.width - 18, y: (bounds.height - 12) / 2, width: 12, height: 12))
        }
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 84).isActive = true
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.incrementor)
        setAccessibilityLabel("数字输入")
        setAccessibilityHelp("输入数字，或用上下箭头调整")
        setAccessibilityValue(value)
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
}

final class MacSliderControl: NSControl {
    var minValue: Double = 0 { didSet { value = max(value, minValue); needsDisplay = true } }
    var maxValue: Double = 100 { didSet { value = min(value, maxValue); needsDisplay = true } }
    var value: Double = 0 {
        didSet {
            value = min(maxValue, max(minValue, value))
            needsDisplay = true
            setAccessibilityValue(value)
            if value != oldValue { NSAccessibility.post(element: self, notification: .valueChanged) }
        }
    }
    override var integerValue: Int {
        get { Int(value.rounded()) }
        set { value = Double(newValue) }
    }
    var increment: Double = 1
    private var isDragging = false

    convenience init(value: Double, minValue: Double, maxValue: Double, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.minValue = minValue
        self.maxValue = maxValue
        self.value = value
        self.target = target
        self.action = action
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 180, height: 28) }
    override var acceptsFirstResponder: Bool { isEnabled }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        isDragging = true
        needsDisplay = true
        updateValue(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        updateValue(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        updateValue(with: event)
        isDragging = false
        needsDisplay = true
    }

    override func accessibilityPerformIncrement() -> Bool { adjust(by: increment) }
    override func accessibilityPerformDecrement() -> Bool { adjust(by: -increment) }

    private func adjust(by delta: Double) -> Bool {
        guard isEnabled else { return false }
        let old = value
        value += delta
        guard old != value else { return false }
        sendAction(action, to: target)
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 125: _ = accessibilityPerformDecrement()
        case 124, 126: _ = accessibilityPerformIncrement()
        default:
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let trackRect = NSRect(x: 7, y: bounds.midY - 2, width: max(1, bounds.width - 14), height: 4)
        let track = NSBezierPath(roundedRect: trackRect, xRadius: 2, yRadius: 2)
        NSColor.separatorColor.withAlphaComponent(isEnabled ? 0.5 : 0.25).setFill()
        track.fill()
        let progress = maxValue == minValue ? 0 : CGFloat((value - minValue) / (maxValue - minValue))
        let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY, width: trackRect.width * progress, height: trackRect.height)
        MacAssistantUI.Color.accent.withAlphaComponent(isEnabled ? 0.9 : 0.35).setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: 2, yRadius: 2).fill()
        let knobCenter = NSPoint(x: trackRect.minX + trackRect.width * progress, y: bounds.midY)
        let knobRect = NSRect(x: knobCenter.x - 7, y: knobCenter.y - 7, width: 14, height: 14)
        if isDragging {
            MacAssistantUI.Color.accent.withAlphaComponent(0.16).setFill()
            NSBezierPath(ovalIn: knobRect.insetBy(dx: -5, dy: -5)).fill()
        }
        NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.6).setFill()
        NSBezierPath(ovalIn: knobRect).fill()
        MacAssistantUI.Color.accent.withAlphaComponent(isEnabled ? 0.85 : 0.35).setStroke()
        let outline = NSBezierPath(ovalIn: knobRect.insetBy(dx: 0.5, dy: 0.5))
        outline.lineWidth = 1
        outline.stroke()
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("滑块")
        setAccessibilityHelp("使用左右或上下箭头调整")
        setAccessibilityValue(value)
    }

    private func updateValue(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let fraction = min(1, max(0, (point.x - 7) / max(1, bounds.width - 14)))
        value = minValue + Double(fraction) * (maxValue - minValue)
        sendAction(action, to: target)
    }
}
