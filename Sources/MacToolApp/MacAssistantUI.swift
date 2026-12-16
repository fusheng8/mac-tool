import AppKit

enum MacAssistantUI {
    enum Color {
        static var window: NSColor {
            dynamic(light: NSColor(white: 0.975, alpha: 1), dark: NSColor(white: 0.115, alpha: 1))
        }
        static var sidebar: NSColor {
            dynamic(light: NSColor(white: 0.92, alpha: 1), dark: NSColor(white: 0.17, alpha: 1))
        }
        static var sidebarSelected: NSColor {
            NSColor.controlAccentColor.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.28 : 0.17)
        }
        static var card: NSColor {
            dynamic(light: .white, dark: NSColor(white: 0.165, alpha: 1))
        }
        static var cardHover: NSColor {
            dynamic(light: NSColor(white: 0.945, alpha: 1), dark: NSColor(white: 0.215, alpha: 1))
        }

        static var separator: NSColor {
            let alpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.38 : 0.085
            return NSColor.labelColor.withAlphaComponent(alpha)
        }

        static var hairline: NSColor {
            let alpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.5 : 0.115
            return NSColor.labelColor.withAlphaComponent(alpha)
        }
        static var field: NSColor { dynamic(light: .white, dark: NSColor(white: 0.205, alpha: 1)) }
        static var accentText: NSColor {
            NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return NSColor.controlAccentColor.blended(withFraction: dark ? 0.44 : 0.36,
                                                         of: dark ? .white : .black) ?? .labelColor
            }
        }
        static let mutedText = NSColor.secondaryLabelColor
        static let subtleText = NSColor.tertiaryLabelColor
        static let blue = NSColor.systemBlue
        static let amber = NSColor.systemOrange
        static let purple = NSColor.systemPurple
        static let green = NSColor.systemGreen

        private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            }
        }
    }

    static func symbol(_ name: String, pointSize: CGFloat = 15, weight: NSFont.Weight = .medium) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    static func title(_ text: String, size: CGFloat = 14, weight: NSFont.Weight = .semibold) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    static func caption(_ text: String, size: CGFloat = 12) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size, weight: .regular)
        label.textColor = Color.mutedText
        label.lineBreakMode = .byWordWrapping
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    static func separator() -> NSView {
        let view = LayerBackedView(backgroundColor: Color.separator)
        view.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return view
    }

}

/// Material belongs to navigation, floating panels and actions. Keep dense content
/// on a quiet surface and let the custom controls retain focus and hit testing.
final class MacGlassSurface: NSView {
    enum Placement { case sidebar, panel, action }

    private let placement: Placement
    private let host = NSView()
    private let material: NSView

    init(_ content: NSView, placement: Placement, radius: CGFloat? = nil, inset: CGFloat = 0) {
        self.placement = placement
        let radius = radius ?? (placement == .panel ? 20 : placement == .sidebar ? 0 : 17)
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = radius
            glass.contentView = host
            material = glass
        } else {
            material = Self.legacyMaterial(placement)
        }
        #else
        material = Self.legacyMaterial(placement)
        #endif
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        material.translatesAutoresizingMaskIntoConstraints = false
        addSubview(material)
        if let effect = material as? NSVisualEffectView {
            effect.wantsLayer = true
            effect.layer?.cornerRadius = radius
            effect.layer?.masksToBounds = true
            effect.addSubview(host)
            host.frame = effect.bounds
            host.autoresizingMask = [.width, .height]
        }
        host.wantsLayer = true
        host.layer?.cornerCurve = .continuous
        host.layer?.cornerRadius = radius
        host.layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(content)
        NSLayoutConstraint.activate([
            material.leadingAnchor.constraint(equalTo: leadingAnchor),
            material.trailingAnchor.constraint(equalTo: trailingAnchor),
            material.topAnchor.constraint(equalTo: topAnchor),
            material.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            content.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset)
        ])
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMaterial),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateMaterial()
    }

    required init?(coder: NSCoder) { nil }

    static func installPanel(in window: NSWindow, content: NSView, radius: CGFloat = 0) {
        let surface = MacGlassSurface(content, placement: .panel, radius: radius)
        surface.translatesAutoresizingMaskIntoConstraints = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = surface
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMaterial()
    }

    @objc private func updateMaterial() {
        let workspace = NSWorkspace.shared
        let solid = workspace.accessibilityDisplayShouldReduceTransparency || workspace.accessibilityDisplayShouldIncreaseContrast
        let base = placement == .sidebar ? MacAssistantUI.Color.sidebar : MacAssistantUI.Color.window
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let opacity: CGFloat = placement == .panel ? 0.46 : placement == .sidebar ? 0.32 : 0
            host.layer?.backgroundColor = base.withAlphaComponent(solid ? 1 : opacity).cgColor
            host.layer?.borderColor = NSColor.separatorColor.cgColor
            host.layer?.borderWidth = solid ? 1 : 0
        }
        #if compiler(>=6.2)
        if #available(macOS 27, *), let glass = material as? NSGlassEffectView {
            let interactive = placement == .action && !workspace.accessibilityDisplayShouldReduceMotion && !solid
            #if compiler(>=6.4)
            glass.effectIsInteractive = interactive
            #else
            // The public macOS 27 setter isn't declared in the macOS 26 SDK.
            if glass.responds(to: NSSelectorFromString("setEffectIsInteractive:")) {
                glass.setValue(interactive, forKey: "effectIsInteractive")
            }
            #endif
        }
        #endif
    }

    private static func legacyMaterial(_ placement: Placement) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = placement == .sidebar ? .sidebar : .popover
        view.blendingMode = placement == .action ? .withinWindow : .behindWindow
        return view
    }
}

class LayerBackedView: NSView {
    private let storedBackgroundColor: NSColor
    private let storedBorderColor: NSColor?

    init(
        backgroundColor: NSColor = .clear,
        cornerRadius: CGFloat = 0,
        borderColor: NSColor? = nil,
        borderWidth: CGFloat = 0
    ) {
        storedBackgroundColor = backgroundColor
        storedBorderColor = borderColor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = borderWidth
        updateResolvedColors()
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateResolvedColors()
        needsDisplay = true
    }

    private func updateResolvedColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = storedBackgroundColor.cgColor
            layer?.borderColor = storedBorderColor?.cgColor
        }
    }
}

final class MacFlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class MacLoadingPlaceholderView: NSView {
    private let spinner = MacLoadingSpinnerView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")

    init(title: String, detail: String) {
        super.init(frame: .zero)
        setup(title: title, detail: detail)
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    func showMessage(title: String, detail: String, loading: Bool) {
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        spinner.isHidden = !loading
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        isHidden = false
    }

    func startAnimating() {
        spinner.startAnimating()
    }

    func stopAnimating() {
        spinner.stopAnimating()
    }

    private func setup(title: String, detail: String) {
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.stringValue = detail
        detailLabel.font = .systemFont(ofSize: 12, weight: .regular)
        detailLabel.textColor = .tertiaryLabelColor
        detailLabel.alignment = .center
        detailLabel.maximumNumberOfLines = 2
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [spinner, titleLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            spinner.widthAnchor.constraint(equalToConstant: 30),
            spinner.heightAnchor.constraint(equalToConstant: 30),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24)
        ])
    }
}

private final class MacLoadingSpinnerView: NSView {
    private var timer: Timer?
    private var phase = 0 {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    deinit {
        timer?.invalidate()
    }

    func startAnimating() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 18.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.phase = (self.phase + 1) % 12
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stopAnimating() {
        timer?.invalidate()
        timer = nil
        phase = 0
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopAnimating()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let radius = min(bounds.width, bounds.height) / 2 - 4
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        for index in 0..<12 {
            let progress = CGFloat((index - phase + 12) % 12) / 11
            let alpha = 0.18 + (1 - progress) * 0.70
            let angle = CGFloat(index) * (.pi * 2 / 12) - .pi / 2
            let dotRadius: CGFloat = 2.0
            let point = NSPoint(
                x: center.x + cos(angle) * radius,
                y: center.y + sin(angle) * radius
            )
            let rect = NSRect(x: point.x - dotRadius, y: point.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)
            MacAssistantUI.Color.blue.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: rect).fill()
        }
    }
}

final class MacSwitchControl: NSControl {
    var state: NSControl.StateValue = .off {
        didSet {
            updateLayers(animated: true)
            setAccessibilityValue(state == .on)
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    private let trackLayer = CALayer()
    private let thumbLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 42, height: 24)
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 else {
            super.keyDown(with: event)
            return
        }
        state = state == .on ? .off : .on
        sendAction(action, to: target)
    }

    override var isEnabled: Bool {
        didSet { updateLayers(animated: false) }
    }

    override func layout() {
        super.layout()
        trackLayer.frame = bounds
        trackLayer.cornerRadius = bounds.height / 2
        updateLayers(animated: false)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        state = state == .on ? .off : .on
        sendAction(action, to: target)
    }

    private func setup() {
        wantsLayer = true
        layer?.addSublayer(trackLayer)
        trackLayer.addSublayer(thumbLayer)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 42).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true

        trackLayer.cornerCurve = .continuous
        thumbLayer.backgroundColor = NSColor.white.cgColor
        thumbLayer.shadowColor = NSColor.black.cgColor
        thumbLayer.shadowOpacity = 0.18
        thumbLayer.shadowRadius = 2
        thumbLayer.shadowOffset = NSSize(width: 0, height: 1)
        updateLayers(animated: false)
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel("开关")
        setAccessibilityHelp("按空格键或回车键切换")
        setAccessibilityValue(false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { updateLayers(animated: false) }
    }

    private func updateLayers(animated: Bool) {
        let isOn = state == .on
        let enabledAlpha: CGFloat = isEnabled ? 1 : 0.45
        let trackColor = (isOn ? MacAssistantUI.Color.green : NSColor.systemGray.withAlphaComponent(0.48))
            .withAlphaComponent(enabledAlpha)
            .cgColor
        let knobSize = max(18, bounds.height - 4)
        let knobX = isOn ? bounds.width - knobSize - 2 : 2
        let knobFrame = CGRect(x: knobX, y: 2, width: knobSize, height: knobSize)

        CATransaction.begin()
        CATransaction.setDisableActions(!animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        CATransaction.setAnimationDuration(0.16)
        trackLayer.backgroundColor = trackColor
        thumbLayer.frame = knobFrame
        thumbLayer.cornerRadius = knobSize / 2
        CATransaction.commit()
    }
}

final class MacCheckboxControl: NSControl {
    var state: NSControl.StateValue = .off {
        didSet {
            needsDisplay = true
            setAccessibilityValue(state == .on)
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    var tintColor = NSColor.controlAccentColor {
        didSet { needsDisplay = true }
    }

    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 18, height: 18)
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 else {
            super.keyDown(with: event)
            return
        }
        _ = accessibilityPerformPress()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        state = state == .on ? .off : .on
        return sendAction(action, to: target)
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { isPressed = false }
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let shouldToggle = isPressed && bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if shouldToggle { _ = accessibilityPerformPress() }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let enabledAlpha: CGFloat = isEnabled ? 1 : 0.42
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        let selected = state == .on
        (selected ? tintColor.withAlphaComponent(isPressed ? 0.24 : 0.18) : MacAssistantUI.Color.field.withAlphaComponent(0.86 * enabledAlpha)).setFill()
        path.fill()
        (selected ? tintColor.withAlphaComponent(enabledAlpha) : MacAssistantUI.Color.hairline).setStroke()
        path.lineWidth = 1.5
        path.stroke()

        if selected, let icon = MacAssistantUI.symbol("checkmark", pointSize: 11, weight: .bold) {
            let iconRect = NSRect(x: floor((bounds.width - 12) / 2), y: floor((bounds.height - 12) / 2), width: 12, height: 12)
            let tintedIcon = NSImage(size: iconRect.size)
            tintedIcon.lockFocus()
            icon.draw(in: NSRect(origin: .zero, size: iconRect.size), from: .zero, operation: .sourceOver, fraction: 1)
            tintColor.withAlphaComponent(enabledAlpha).setFill()
            NSRect(origin: .zero, size: iconRect.size).fill(using: .sourceIn)
            tintedIcon.unlockFocus()
            tintedIcon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1)
        }
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 18).isActive = true
        heightAnchor.constraint(equalToConstant: 18).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel("复选框")
        setAccessibilityHelp("按空格键或回车键切换")
        setAccessibilityValue(false)
    }
}

final class SidebarNavItem: NSControl {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let normalTint = NSColor.labelColor
    private var hovering = false { didSet { updateBackground() } }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    private var selected = false

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let background = selected ? MacAssistantUI.Color.sidebarSelected : NSColor.labelColor.withAlphaComponent(hovering ? 0.06 : 0)
            layer?.backgroundColor = background.cgColor
        }
    }

    init(title: String, symbolName: String) {
        super.init(frame: .zero)
        setup(title: title, symbolName: symbolName)
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override func mouseDown(with event: NSEvent) {
        sendAction(action, to: target)
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 else {
            super.keyDown(with: event)
            return
        }
        sendAction(action, to: target)
    }

    func setSelected(_ selected: Bool, accentColor: NSColor) {
        self.selected = selected
        setAccessibilitySelected(selected)
        updateBackground()
        iconView.contentTintColor = selected ? MacAssistantUI.Color.accentText : accentColor
        titleLabel.textColor = selected ? MacAssistantUI.Color.accentText : normalTint
        titleLabel.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .medium)
    }

    private func setup(title: String, symbolName: String) {
        wantsLayer = true
        layer?.cornerRadius = 18
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self))
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 36).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilityHelp("打开\(title)")

        iconView.image = MacAssistantUI.symbol(symbolName, pointSize: 15, weight: .regular)
        iconView.contentTintColor = normalTint
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = normalTint
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
}

final class MacSearchField: NSControl, NSTextInputClient {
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
    private var inputFont: NSFont { .systemFont(ofSize: 13) }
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

    deinit {
        caretTimer?.invalidate()
    }

    override func becomeFirstResponder() -> Bool {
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
        MacAssistantUI.Color.field.withAlphaComponent(0.70 * enabledAlpha).setFill()
        path.fill()
        (isFocused ? NSColor.controlAccentColor.withAlphaComponent(0.70) : MacAssistantUI.Color.separator).setStroke()
        path.lineWidth = 1
        path.stroke()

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
            MacAssistantUI.Color.blue.setFill()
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
        let timer = Timer(timeInterval: 0.52, repeats: true) { [weak self] _ in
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

final class MacIconButton: NSControl {
    enum Style {
        case filled
        case subtle
    }

    var symbolName: String {
        didSet { needsDisplay = true }
    }
    var tintColor = NSColor.secondaryLabelColor {
        didSet { needsDisplay = true }
    }
    var style: Style = .filled {
        didSet { needsDisplay = true }
    }
    private var rotationAngle: CGFloat = 0
    private var spinTimer: Timer?
    private var spinStartTime: TimeInterval = 0
    private var spinDuration: TimeInterval = 0.55
    private var spinCompletion: (() -> Void)?
    private var trackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet { needsDisplay = true }
    }
    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    init(symbolName: String) {
        self.symbolName = symbolName
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 else {
            super.keyDown(with: event)
            return
        }
        _ = accessibilityPerformPress()
    }

    override func accessibilityPerformPress() -> Bool {
        isEnabled && sendAction(action, to: target)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        trackingArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let shouldSendAction = isPressed && bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if shouldSendAction {
            sendAction(action, to: target)
        }
    }

    func spinOnce(duration: TimeInterval = 0.55, completion: (() -> Void)? = nil) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            completion?()
            return
        }
        spinTimer?.invalidate()
        spinDuration = duration
        spinStartTime = Date.timeIntervalSinceReferenceDate
        spinCompletion = completion
        rotationAngle = 0

        spinTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }

            let elapsed = Date.timeIntervalSinceReferenceDate - self.spinStartTime
            let progress = min(1, elapsed / self.spinDuration)
            let eased = 1 - pow(1 - progress, 3)
            self.rotationAngle = CGFloat(eased * .pi * 2)
            self.needsDisplay = true

            if progress >= 1 {
                timer.invalidate()
                self.spinTimer = nil
                self.rotationAngle = 0
                self.needsDisplay = true
                let completion = self.spinCompletion
                self.spinCompletion = nil
                completion?()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let icon = MacAssistantUI.symbol(symbolName, pointSize: 14, weight: .semibold) else { return }
        let chrome = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        switch style {
        case .filled:
            (isPressed ? MacAssistantUI.Color.blue.withAlphaComponent(0.13) : MacAssistantUI.Color.field.withAlphaComponent(0.78)).setFill()
            chrome.fill()
            MacAssistantUI.Color.hairline.setStroke()
            chrome.lineWidth = 1
            chrome.stroke()
        case .subtle:
            if isPressed || isHovered {
                (isPressed ? MacAssistantUI.Color.blue.withAlphaComponent(0.14) : NSColor.labelColor.withAlphaComponent(0.06)).setFill()
                chrome.fill()
            }
        }

        let rect = NSRect(x: (bounds.width - 16) / 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: bounds.midX, yBy: bounds.midY)
        transform.rotate(byRadians: rotationAngle)
        transform.translateX(by: -bounds.midX, yBy: -bounds.midY)
        transform.concat()
        drawTintedIcon(icon, in: rect, tint: tintColor, fraction: isEnabled ? 1 : 0.35)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 30).isActive = true
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(Self.accessibleName(for: symbolName))
        setAccessibilityHelp("按空格键或回车键执行")
    }

    private static func accessibleName(for symbol: String) -> String {
        let names = [
            "trash": "清理", "pin": "固定", "xmark": "关闭", "plus": "添加",
            "minus": "移除", "arrow.clockwise": "刷新", "ellipsis": "更多操作",
            "gearshape": "设置", "magnifyingglass": "搜索"
        ]
        return names[symbol] ?? symbol.replacingOccurrences(of: ".", with: " ")
    }

    private func drawTintedIcon(_ icon: NSImage, in rect: NSRect, tint: NSColor, fraction: CGFloat) {
        let image = NSImage(size: rect.size)
        image.lockFocus()
        icon.draw(
            in: NSRect(origin: .zero, size: rect.size),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        tint.setFill()
        NSRect(origin: .zero, size: rect.size).fill(using: .sourceIn)
        image.unlockFocus()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction)
    }
}

final class MacTextButton: NSControl {
    private var glassBacked = false
    private var hovered = false { didSet { needsDisplay = true } }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func accessibilityPerformPress() -> Bool {
        isEnabled && sendAction(action, to: target)
    }

    func glassAction() -> NSView {
        glassBacked = true
        return MacGlassSurface(self, placement: .action, radius: 15)
    }

    enum Role {
        case neutral
        case primary
        case destructive
    }

    var title: String {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
            setAccessibilityLabel(title)
        }
    }

    var symbolName: String? {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var role: Role {
        didSet { needsDisplay = true }
    }

    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    convenience init(title: String, target: AnyObject?, action: Selector?) {
        self.init(title: title)
        self.target = target
        self.action = action
    }

    init(title: String, symbolName: String? = nil, role: Role = .neutral) {
        self.title = title
        self.symbolName = symbolName
        self.role = role
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 else {
            super.keyDown(with: event)
            return
        }
        sendAction(action, to: target)
    }

    override var intrinsicContentSize: NSSize {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let textWidth = (title as NSString).size(withAttributes: [.font: font]).width
        let iconWidth: CGFloat = symbolName == nil ? 0 : 18
        return NSSize(width: max(64, ceil(textWidth + iconWidth + 24)), height: 30)
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isPressed = false
            }
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let shouldSendAction = isPressed && bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if shouldSendAction {
            sendAction(action, to: target)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let tint = roleTint
        let enabledAlpha: CGFloat = isEnabled ? 1 : 0.42
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)

        switch role {
        case .neutral where glassBacked:
            NSColor.labelColor.withAlphaComponent(isPressed ? 0.12 : (hovered && isEnabled ? 0.055 : 0)).setFill()
        case .neutral where hovered && isEnabled && !isPressed:
            MacAssistantUI.Color.cardHover.setFill()
        case .neutral:
            (isPressed ? tint.withAlphaComponent(0.12) : MacAssistantUI.Color.field.withAlphaComponent(0.84 * enabledAlpha)).setFill()
        case .primary:
            NSColor.controlAccentColor.withAlphaComponent(isPressed ? 0.72 : enabledAlpha).setFill()
        case .destructive:
            (isPressed ? tint.withAlphaComponent(0.22) : tint.withAlphaComponent(0.11 * enabledAlpha)).setFill()
        }
        path.fill()
        if !glassBacked && role != .primary {
            MacAssistantUI.Color.hairline.setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let textColor = role == .primary ? NSColor.alternateSelectedControlTextColor : (isEnabled ? tint : .tertiaryLabelColor)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]
        let textSize = (title as NSString).size(withAttributes: attributes)
        let iconSize: CGFloat = symbolName == nil ? 0 : 14
        let gap: CGFloat = symbolName == nil ? 0 : 6
        let totalWidth = iconSize + gap + textSize.width
        var x = floor((bounds.width - totalWidth) / 2)

        if let symbolName, let icon = MacAssistantUI.symbol(symbolName, pointSize: 12, weight: .semibold) {
            let iconRect = NSRect(x: x, y: floor((bounds.height - 14) / 2), width: 14, height: 14)
            let tintedIcon = NSImage(size: iconRect.size)
            tintedIcon.lockFocus()
            icon.draw(in: NSRect(origin: .zero, size: iconRect.size), from: .zero, operation: .sourceOver, fraction: 1)
            textColor.withAlphaComponent(isEnabled ? 1 : 0.42).setFill()
            NSRect(origin: .zero, size: iconRect.size).fill(using: .sourceIn)
            tintedIcon.unlockFocus()
            tintedIcon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1)
            x += iconSize + gap
        }

        title.draw(
            in: NSRect(x: x, y: floor((bounds.height - textSize.height) / 2) - 0.5, width: textSize.width, height: textSize.height),
            withAttributes: attributes
        )
    }

    private var roleTint: NSColor {
        switch role {
        case .neutral:
            return NSColor.labelColor
        case .primary:
            return MacAssistantUI.Color.accentText
        case .destructive:
            return NSColor.systemRed
        }
    }

    private func setup() {
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self))
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilityHelp("按空格键或回车键执行")
    }
}

final class MacSegmentButton: NSControl {
    var title: String {
        didSet {
            needsDisplay = true
            setAccessibilityLabel(title)
        }
    }

    var selected = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(selected)
            if selected != oldValue {
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 else {
            super.keyDown(with: event)
            return
        }
        sendAction(action, to: target)
    }

    override func mouseDown(with event: NSEvent) {
        sendAction(action, to: target)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if selected {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            MacAssistantUI.Color.field.setFill()
            path.fill()
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .medium),
            .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor
        ]
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        paragraphStyle.lineBreakMode = .byTruncatingTail

        var drawingAttributes = attributes
        drawingAttributes[.paragraphStyle] = paragraphStyle
        let textHeight = (title as NSString).size(withAttributes: attributes).height
        let rect = bounds.insetBy(dx: 8, dy: max(0, (bounds.height - textHeight) / 2 - 0.5))
        title.draw(in: rect, withAttributes: drawingAttributes)
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: 118).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        setAccessibilityValue(selected)
    }
}

final class MacSelectControl: NSControl {
    var items: [String] = [] {
        didSet { selectedIndex = min(selectedIndex, max(0, items.count - 1)); needsDisplay = true }
    }

    var selectedIndex = 0 {
        didSet {
            needsDisplay = true
            setAccessibilityValue(selectedTitle)
            if selectedIndex != oldValue {
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }

    var selectedTitle: String {
        guard items.indices.contains(selectedIndex) else { return "" }
        return items[selectedIndex]
    }

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    private var popover: NSPopover?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 125 else {
            super.keyDown(with: event)
            return
        }
        guard !items.isEmpty else { return }
        showMenu()
    }

    func select(title: String) {
        if let index = items.firstIndex(of: title) {
            selectedIndex = index
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, !items.isEmpty else { return }
        showMenu()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        MacAssistantUI.Color.field.withAlphaComponent(isEnabled ? 0.85 : 0.45).setFill()
        path.fill()
        MacAssistantUI.Color.hairline.setStroke()
        path.lineWidth = 1
        path.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: isEnabled ? NSColor.labelColor : NSColor.secondaryLabelColor
        ]
        let textSize = (selectedTitle as NSString).size(withAttributes: attributes)
        selectedTitle.draw(
            in: NSRect(x: 10, y: floor((bounds.height - textSize.height) / 2) - 0.5, width: bounds.width - 38, height: ceil(textSize.height)),
            withAttributes: attributes
        )

        if let icon = MacAssistantUI.symbol("chevron.up.chevron.down", pointSize: 11, weight: .semibold) {
            let iconRect = NSRect(x: bounds.width - 24, y: floor((bounds.height - 14) / 2), width: 14, height: 14)
            let iconTint = isEnabled ? NSColor.labelColor : NSColor.secondaryLabelColor
            let tintedIcon = NSImage(size: iconRect.size)
            tintedIcon.lockFocus()
            icon.draw(in: NSRect(origin: .zero, size: iconRect.size), from: .zero, operation: .sourceOver, fraction: 1)
            iconTint.withAlphaComponent(isEnabled ? 1 : 0.4).setFill()
            NSRect(origin: .zero, size: iconRect.size).fill(using: .sourceIn)
            tintedIcon.unlockFocus()
            tintedIcon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1)
        }
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel("选择")
        setAccessibilityHelp("按空格键、回车键或下箭头打开选项")
        setAccessibilityValue(selectedTitle)
    }

    private func showMenu() {
        popover?.close()

        let menuView = MacSelectMenuView(items: items, selectedIndex: selectedIndex) { [weak self] index in
            guard let self else { return }
            self.selectedIndex = index
            self.popover?.close()
            self.sendAction(self.action, to: self.target)
        }
        let controller = NSViewController()
        controller.view = menuView

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = controller
        popover.contentSize = NSSize(width: max(bounds.width, 120), height: CGFloat(items.count * 30 + 8))
        self.popover = popover
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    }
}

private final class MacSelectMenuView: NSView {
    init(items: [String], selectedIndex: Int, onSelect: @escaping (Int) -> Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: 140, height: CGFloat(items.count * 30 + 8)))
        wantsLayer = true
        layer?.backgroundColor = MacAssistantUI.Color.card.cgColor
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.borderColor = MacAssistantUI.Color.hairline.cgColor
        layer?.borderWidth = 1

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        for (index, item) in items.enumerated() {
            let row = MacSelectMenuItemControl(title: item, selected: index == selectedIndex) {
                onSelect(index)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }
}

private final class MacSelectMenuItemControl: NSControl {
    private let title: String
    private let selected: Bool
    private let onSelect: () -> Void
    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    init(title: String, selected: Bool, onSelect: @escaping () -> Void) {
        self.title = title
        self.selected = selected
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(title)
        setAccessibilityValue(selected)
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 { onSelect() }
        else { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let shouldSelect = isPressed && bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if shouldSelect {
            onSelect()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if selected || isPressed {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            MacAssistantUI.Color.blue.withAlphaComponent(isPressed ? 0.15 : 0.10).setFill()
            path.fill()
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .medium),
            .foregroundColor: selected ? MacAssistantUI.Color.blue : NSColor.labelColor
        ]
        let textSize = (title as NSString).size(withAttributes: attributes)
        title.draw(
            in: NSRect(x: 10, y: floor((bounds.height - textSize.height) / 2) - 0.5, width: bounds.width - 32, height: textSize.height),
            withAttributes: attributes
        )

        if selected, let icon = MacAssistantUI.symbol("checkmark", pointSize: 11, weight: .bold) {
            let rect = NSRect(x: bounds.width - 20, y: floor((bounds.height - 12) / 2), width: 12, height: 12)
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            MacAssistantUI.Color.blue.setFill()
            rect.fill(using: .sourceAtop)
        }
    }
}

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

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    deinit {
        caretTimer?.invalidate()
    }

    override func becomeFirstResponder() -> Bool {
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
        (isFocused ? NSColor.controlAccentColor.withAlphaComponent(0.65) : MacAssistantUI.Color.hairline).setStroke()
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
            MacAssistantUI.Color.blue.setStroke()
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
        let timer = Timer(timeInterval: 0.52, repeats: true) { [weak self] _ in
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
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 125: value -= increment
        case 124, 126: value += increment
        default:
            super.keyDown(with: event)
            return
        }
        sendAction(action, to: target)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let trackRect = NSRect(x: 7, y: bounds.midY - 2, width: max(1, bounds.width - 14), height: 4)
        let track = NSBezierPath(roundedRect: trackRect, xRadius: 2, yRadius: 2)
        NSColor.separatorColor.withAlphaComponent(isEnabled ? 0.5 : 0.25).setFill()
        track.fill()
        let progress = maxValue == minValue ? 0 : CGFloat((value - minValue) / (maxValue - minValue))
        let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY, width: trackRect.width * progress, height: trackRect.height)
        MacAssistantUI.Color.blue.withAlphaComponent(isEnabled ? 0.9 : 0.35).setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: 2, yRadius: 2).fill()
        let knobCenter = NSPoint(x: trackRect.minX + trackRect.width * progress, y: bounds.midY)
        let knobRect = NSRect(x: knobCenter.x - 7, y: knobCenter.y - 7, width: 14, height: 14)
        NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.6).setFill()
        NSBezierPath(ovalIn: knobRect).fill()
        MacAssistantUI.Color.blue.withAlphaComponent(isEnabled ? 0.85 : 0.35).setStroke()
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

/// A single focusable target for a task, including its live status.
final class MacActionTile: NSControl {
    private let detailLabel = MacAssistantUI.title("", size: 12, weight: .regular)
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    var onActivate: (() -> Void)?

    init(title: String, detail: String, symbol: String, tint: NSColor, compact: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        let badge = LayerBackedView(backgroundColor: tint.withAlphaComponent(0.12), cornerRadius: 10)
        let icon = NSImageView()
        icon.image = MacAssistantUI.symbol(symbol, pointSize: 18)
        icon.contentTintColor = tint
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        let label = MacAssistantUI.title(title)
        let arrow = NSImageView()
        arrow.image = MacAssistantUI.symbol("chevron.right", pointSize: 11)
        arrow.contentTintColor = .tertiaryLabelColor
        arrow.translatesAutoresizingMaskIntoConstraints = false
        for view in [badge, label, detailLabel, arrow] { addSubview(view) }
        for field in [label, detailLabel] {
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        detailLabel.textColor = .secondaryLabelColor
        setDetail(detail)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: compact ? 112 : 82),
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            badge.widthAnchor.constraint(equalToConstant: compact ? 32 : 42),
            badge.heightAnchor.constraint(equalTo: badge.widthAnchor),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            arrow.widthAnchor.constraint(equalToConstant: 12),
            arrow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            arrow.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            label.trailingAnchor.constraint(equalTo: compact ? trailingAnchor : arrow.leadingAnchor, constant: -12),
            detailLabel.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: label.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4)
        ])
        if compact {
            NSLayoutConstraint.activate([
                badge.topAnchor.constraint(equalTo: topAnchor, constant: 14),
                label.leadingAnchor.constraint(equalTo: badge.leadingAnchor),
                label.topAnchor.constraint(equalTo: badge.bottomAnchor, constant: 12)
            ])
        } else {
            label.font = .systemFont(ofSize: 16, weight: .semibold)
            NSLayoutConstraint.activate([
                badge.centerYAnchor.constraint(equalTo: centerYAnchor),
                label.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 12),
                label.bottomAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
    }

    required init?(coder: NSCoder) { nil }

    func setDetail(_ detail: String) {
        detailLabel.stringValue = detail
        toolTip = detail
        setAccessibilityHelp(detail)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onActivate?()
        return true
    }
    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(event.keyCode) { _ = accessibilityPerformPress() }
        else { super.keyDown(with: event) }
    }
    override func mouseDown(with event: NSEvent) { pressed = isEnabled }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        if pressed && bounds.contains(convert(event.locationInWindow, from: nil)) {
            _ = accessibilityPerformPress()
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 16, yRadius: 16)
        let palette = MacAssistantUI.Color.self
        (pressed ? palette.sidebarSelected : hovered ? palette.cardHover : palette.card).setFill()
        path.fill()
        (hovered ? palette.blue.withAlphaComponent(0.55) : palette.separator).setStroke()
        path.stroke()
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
    }
}
