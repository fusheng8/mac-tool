import AppKit

@MainActor
enum MacAssistantUI {
    enum Color {
        static var window: NSColor { graphite }
        static var sidebar: NSColor { graphite }
        static var sidebarSelected: NSColor {
            MacAssistantUI.Color.accent.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.28 : 0.17)
        }
        static var card: NSColor {
            dynamic(light: NSColor(srgbRed: 0.935, green: 0.943, blue: 0.96, alpha: 1),
                    dark: NSColor(srgbRed: 0.185, green: 0.19, blue: 0.207, alpha: 1))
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
        static var field: NSColor { card }
        static var accentText: NSColor {
            dynamic(light: NSColor(srgbRed: 0.015, green: 0.335, blue: 0.82, alpha: 1),
                    dark: NSColor(srgbRed: 0.45, green: 0.74, blue: 1, alpha: 1))
        }
        static var graphite: NSColor {
            dynamic(light: NSColor(srgbRed: 0.981, green: 0.985, blue: 0.998, alpha: 1),
                    dark: NSColor(srgbRed: 0.117, green: 0.12, blue: 0.134, alpha: 1))
        }
        static let accent = NSColor.systemBlue
        static let mutedText = NSColor.secondaryLabelColor
        static let subtleText = NSColor.tertiaryLabelColor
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
        let changed = isHidden || spinner.isHidden == loading
        spinner.isHidden = !loading
        isHidden = false
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        if changed { MacMotion.appear(self, y: 4) }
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
    private let dots = CALayer()
    private var loading = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.addSublayer(dots)
        for _ in 0..<12 { dots.addSublayer(CALayer()) }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateSpin),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    func startAnimating() { loading = true; updateSpin() }
    func stopAnimating() { loading = false; updateSpin() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(updateSpin),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        updateSpin()
    }

    override func viewDidHide() { super.viewDidHide(); dots.removeAnimation(forKey: "spin") }
    override func viewDidUnhide() { super.viewDidUnhide(); updateSpin() }

    @objc private func updateSpin() {
        guard loading, MacMotion.enabled(in: self), window?.occlusionState.contains(.visible) == true else {
            dots.removeAnimation(forKey: "spin")
            return
        }
        guard dots.animation(forKey: "spin") == nil else { return }
        let animation = CABasicAnimation(keyPath: "transform.rotation.z")
        animation.fromValue = 0
        animation.toValue = -2 * Double.pi
        animation.repeatCount = .infinity
        animation.duration = 0.84
        dots.add(animation, forKey: "spin")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        dots.bounds = bounds
        dots.position = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2 - 4
        for (index, dot) in (dots.sublayers ?? []).enumerated() {
            let angle = CGFloat(index) * .pi / 6
            dot.bounds = NSRect(x: 0, y: 0, width: 4, height: 4)
            dot.position = NSPoint(x: bounds.midX + cos(angle) * radius, y: bounds.midY + sin(angle) * radius)
            dot.cornerRadius = 2
            dot.backgroundColor = MacAssistantUI.Color.accent.withAlphaComponent(0.9 - CGFloat(index) * 0.065).cgColor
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
        _ = accessibilityPerformPress()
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
        _ = accessibilityPerformPress()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        state = state == .on ? .off : .on
        sendAction(action, to: target)
        return true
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
        let trackColor = (isOn ? MacAssistantUI.Color.accent : NSColor.systemGray.withAlphaComponent(0.48))
            .withAlphaComponent(enabledAlpha)
            .cgColor
        let knobSize = max(18, bounds.height - 4)
        let knobX = isOn ? bounds.width - knobSize - 2 : 2
        let knobFrame = CGRect(x: knobX, y: 2, width: knobSize, height: knobSize)

        CATransaction.begin()
        CATransaction.setDisableActions(!animated || !MacMotion.enabled(in: self))
        CATransaction.setAnimationTimingFunction(MacMotion.ease)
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

    var tintColor = MacAssistantUI.Color.accent {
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
        MacMotion.pulse(self, scale: bounds.width > 60 ? 0.975 : 0.92)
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
            MacMotion.highlight(layer, color: background.cgColor, animated: MacMotion.enabled(in: self))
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
        _ = accessibilityPerformPress()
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
        return sendAction(action, to: target)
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

/// A single focusable target for a task, including its live status.
final class MacActionTile: NSControl {
    private let detailLabel = MacAssistantUI.title("", size: 12, weight: .regular)
    private let arrow = NSImageView()
    private var hovered = false {
        didSet {
            guard oldValue != hovered else { return }
            needsDisplay = true
            arrow.contentTintColor = hovered ? MacAssistantUI.Color.accentText : .secondaryLabelColor
            if hovered { MacMotion.appear(arrow, x: -5, duration: 0.16) }
        }
    }
    private var pressed = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    var onActivate: (() -> Void)?
    var contextActions: (() -> NSMenu)?
    private var cardBackground = false
    var onReorder: ((MacActionTile) -> Void)?
    private var dragging = false
    override func mouseDragged(with event: NSEvent) {
        guard pressed, onReorder != nil else { return }
        dragging = true
        alphaValue = 0.6
        NSCursor.closedHand.set()
        autoscroll(with: event)
    }
    override func menu(for event: NSEvent) -> NSMenu? { contextActions?() }

    init(title: String, detail: String, symbol: String, compact: Bool = false) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        let icon = NSImageView()
        icon.image = MacAssistantUI.symbol(symbol, pointSize: 22, weight: .regular)
        icon.contentTintColor = .labelColor
        let label = MacAssistantUI.title(title, size: compact ? 14 : 18)
        arrow.image = MacAssistantUI.symbol("chevron.right", pointSize: 14)
        arrow.contentTintColor = .secondaryLabelColor
        for view in [icon, label, detailLabel, arrow] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            let offset: CGFloat = compact ? (view === label ? -10 : view === detailLabel ? 11 : 0) : 0
            view.centerYAnchor.constraint(equalTo: centerYAnchor, constant: offset).isActive = true
        }
        detailLabel.font = .systemFont(ofSize: compact ? 11 : 15)
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setDetail(detail)
        if compact {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            icon.contentTintColor = MacAssistantUI.Color.accentText
            cardBackground = true
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 68),
                icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 26),
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 50),
                label.trailingAnchor.constraint(lessThanOrEqualTo: arrow.leadingAnchor, constant: -6),
                detailLabel.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: arrow.leadingAnchor, constant: -6),
                arrow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
            ])
            return
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 74),
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 62),
            label.trailingAnchor.constraint(lessThanOrEqualTo: detailLabel.leadingAnchor, constant: -14),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 254),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: arrow.leadingAnchor, constant: -14),
            arrow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18)
        ])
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
    override func mouseDown(with event: NSEvent) {
        pressed = isEnabled
        if pressed { MacMotion.pulse(arrow, scale: 0.84) }
    }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        if dragging {
            dragging = false
            alphaValue = 1
            NSCursor.arrow.set()
            if let target = window?.contentView?.hitTest(event.locationInWindow) as? MacActionTile,
               target !== self, target.superview === superview { onReorder?(target) }
            return
        }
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
        if cardBackground {
            MacAssistantUI.Color.card.setFill()
            path.fill()
        }
        if pressed || hovered {
            MacAssistantUI.Color.accent.withAlphaComponent(pressed ? 0.17 : 0.085).setFill()
            path.fill()
        }
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
    }
}

extension MacAssistantUI {
    static func monogram(width: CGFloat, template: Bool = false) -> NSImage {
        let size = NSSize(width: width, height: width * 0.55)
        let image = NSImage(size: size, flipped: true) { _ in
            let scale = width / 40
            let ink = template ? NSColor.black : .labelColor
            func stroke(_ points: [(CGFloat, CGFloat)], alpha: CGFloat = 1) {
                let path = NSBezierPath()
                path.lineWidth = 6.5 * scale
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                for (x, y) in points {
                    let p = NSPoint(x: x * scale, y: y * scale)
                    if path.isEmpty { path.move(to: p) } else { path.line(to: p) }
                }
                ink.withAlphaComponent(alpha).setStroke()
                path.stroke()
            }
            stroke([(11, 3.5), (19, 15)], alpha: 0.53)
            stroke([(3.5, 18.5), (10, 4), (11, 3.5)])
            stroke([(19, 15), (21, 15), (30, 4), (32.5, 3.5)])
            stroke([(32.5, 3.5), (32, 15), (33.5, 18), (36.5, 18.5)], alpha: 0.87)
            return true
        }
        image.isTemplate = template
        return image
    }
}

final class MacPillSelector: NSView {
    private let indicator = CALayer()
    private let buttons: [MacSegmentButton]
    var onSelect: ((Int) -> Void)?
    var selection = -1 {
        didSet {
            guard selection != oldValue else { return }
            for button in buttons { button.selected = button.tag == selection }
            positionIndicator(animated: buttons.indices.contains(oldValue))
        }
    }

    private let grouped: Bool

    init(_ titles: [String], grouped: Bool = true) {
        self.grouped = grouped
        buttons = titles.map { MacSegmentButton(title: $0, compact: true) }
        super.init(frame: .zero)
        wantsLayer = true
        indicator.cornerCurve = .continuous
        layer?.addSublayer(indicator)
        let stack = NSStackView(views: buttons)
        stack.wantsLayer = true
        stack.distribution = .fillEqually
        stack.spacing = grouped ? 0 : 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for (index, button) in buttons.enumerated() {
            button.usesSlidingIndicator = true
            button.tag = index
            button.target = self
            button.action = #selector(choose(_:))
            button.heightAnchor.constraint(equalTo: stack.heightAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leftAnchor.constraint(equalTo: leftAnchor, constant: 1),
            stack.rightAnchor.constraint(equalTo: rightAnchor, constant: -1),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        positionIndicator(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        positionIndicator(animated: false)
    }

    private func positionIndicator(animated: Bool) {
        let previous = indicator.presentation()?.position ?? indicator.position
        let visible = !indicator.isHidden && indicator.bounds.width > 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard buttons.indices.contains(selection), bounds.width > 2, bounds.height > 2 else {
            indicator.isHidden = true
            indicator.removeAllAnimations()
            return
        }
        let gap: CGFloat = grouped ? 0 : 8
        let width = (bounds.width - 2 - gap * CGFloat(buttons.count - 1)) / CGFloat(buttons.count)
        let frame = NSRect(x: 1 + CGFloat(selection) * (width + gap), y: 1, width: width, height: bounds.height - 2)
        let changed = indicator.frame != frame
        indicator.frame = frame
        indicator.isHidden = false
        indicator.cornerRadius = frame.height / 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            indicator.backgroundColor = MacAssistantUI.Color.sidebarSelected.cgColor
        }
        if changed {
            if animated && visible && MacMotion.enabled(in: self) {
                MacMotion.move(indicator, from: previous)
            } else {
                indicator.removeAnimation(forKey: "mac.move")
            }
        }
    }

    @objc private func choose(_ sender: MacSegmentButton) { onSelect?(sender.tag) }

    override func draw(_ dirtyRect: NSRect) {
        guard grouped else { return }
        NSColor.labelColor.withAlphaComponent(0.065).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}

class MacClickableSurface: NSControl {
    var activate: (() -> Void)?
    private(set) var hovered = false { didSet { needsDisplay = true } }

    override var acceptsFirstResponder: Bool { isEnabled }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let activate else { return false }
        activate()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(event.keyCode) { _ = accessibilityPerformPress() }
        else { super.keyDown(with: event) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { _ = accessibilityPerformPress() }
    }
}

/// Resolve the row under the pointer, never a stale selection on empty space.
final class MacActionTableView: NSTableView {
    var rowMenu: ((Int) -> NSMenu?)?
    var openRow: ((Int) -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard index >= 0 else { return nil }
        selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        return rowMenu?(index)
    }

    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(event.keyCode), selectedRow >= 0, let openRow {
            if !event.isARepeat { openRow(selectedRow) }
        } else { super.keyDown(with: event) }
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if responder is NSControl && !(responder is NSTextField) { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }
}

private final class MacMenuAction: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(performAction), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) not supported") }
    @objc private func performAction() { handler() }
}

extension NSMenu {
    func addAction(_ title: String, _ handler: @escaping () -> Void) {
        addItem(MacMenuAction(title, handler: handler))
    }
}

final class MacActionOutlineView: NSOutlineView {
    var selectionMenu: (() -> NSMenu?)?
    var openSelection: (() -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard index >= 0 else { return nil }
        if !selectedRowIndexes.contains(index) {
            selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        return selectionMenu?()
    }

    override func keyDown(with event: NSEvent) {
        if [36, 76].contains(event.keyCode), selectedRowIndexes.count == 1, let openSelection {
            if !event.isARepeat { openSelection() }
        } else { super.keyDown(with: event) }
    }
}

/// Determinate updates animate from the last presented width. Unknown lengths
/// use a moving stripe only while the progress window is actually visible.
final class MacProgressTrack: NSView {
    private let fill = CALayer()
    private(set) var fraction: Double?

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 6).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.masksToBounds = true
        fill.anchorPoint = .zero
        fill.cornerRadius = 3
        layer?.addSublayer(fill)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("处理进度")
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        refresh()
    }

    override func viewDidHide() { super.viewDidHide(); fill.removeAllAnimations() }
    override func viewDidUnhide() { super.viewDidUnhide(); refresh() }
    override func layout() { super.layout(); refresh() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }

    func setProgress(_ value: Double?) {
        let next = value.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        guard fraction != next else { return }
        let from = fraction == nil ? 0 : fill.presentation()?.bounds.width ?? fill.bounds.width
        fraction = next
        setAccessibilityValue(next.map { "\(Int($0 * 100))%" } ?? "正在处理")
        refresh()
        guard next != nil, MacMotion.enabled(in: self), from < fill.bounds.width else {
            fill.removeAnimation(forKey: "advance")
            return
        }
        let advance = CABasicAnimation(keyPath: "bounds.size.width")
        advance.fromValue = from
        advance.toValue = fill.bounds.width
        advance.duration = 0.15
        advance.timingFunction = MacMotion.ease
        fill.add(advance, forKey: "advance")
    }

    @objc private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = MacAssistantUI.Color.hairline.cgColor
            fill.backgroundColor = MacAssistantUI.Color.accent.cgColor
        }
        let width = bounds.width * (fraction ?? 0.3)
        fill.bounds = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        fill.position = .zero
        guard fraction == nil, width > 0, MacMotion.enabled(in: self),
              window?.occlusionState.contains(.visible) == true else {
            fill.removeAnimation(forKey: "pending")
            return
        }
        guard fill.animation(forKey: "pending") == nil else { return }
        let stripe = CABasicAnimation(keyPath: "position.x")
        stripe.fromValue = -width
        stripe.toValue = bounds.width
        stripe.repeatCount = .infinity
        stripe.duration = 1.2
        stripe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fill.add(stripe, forKey: "pending")
    }
}

extension NSAlert {
    /// Return and Escape both cancel. Callers check for the second button.
    @MainActor func addSafeConfirmation(_ verb: String) {
        alertStyle = .warning
        let cancel = addButton(withTitle: "取消")
        let proceed = addButton(withTitle: verb)
        proceed.hasDestructiveAction = true
        proceed.keyEquivalent = ""
        cancel.keyEquivalent = "\u{1b}"
        window.defaultButtonCell = cancel.cell as? NSButtonCell
    }
}

@MainActor enum MacDialog {
    static func message(_ title: String, _ detail: String = "") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    static func input(_ title: String, fields: [(String, String)], detail: String = "", verb: String = "保存") -> [String]? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 342, height: fields.count * 42))
        let controls = fields.enumerated().map { index, pair in
            let field = MacSearchField(frame: NSRect(x: 0, y: (fields.count - index - 1) * 42, width: 342, height: 34))
            field.translatesAutoresizingMaskIntoConstraints = true
            field.showsSearchIcon = false
            field.placeholder = pair.0
            field.text = pair.1
            field.setAccessibilityLabel(pair.0)
            host.addSubview(field)
            return field
        }
        alert.accessoryView = host
        alert.addButton(withTitle: verb)
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = controls.first
        return alert.runModal() == .alertFirstButtonReturn ? controls.map(\.text) : nil
    }

    static func choose(_ title: String, options: [String], message: String = "", verb: String = "继续") -> Int? {
        guard !options.isEmpty else { return nil }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let select = MacSelectControl(frame: NSRect(x: 0, y: 0, width: 362, height: 34))
        select.translatesAutoresizingMaskIntoConstraints = true
        select.items = options
        select.setAccessibilityLabel(title)
        alert.accessoryView = select
        alert.addButton(withTitle: verb)
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn ? select.selectedIndex : nil
    }
}

extension MacDialog {
    static func report(_ text: String) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 220))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        label.lineBreakMode = .byCharWrapping
        label.preferredMaxLayoutWidth = 420
        label.frame = NSRect(x: 0, y: 0, width: 420, height: label.fittingSize.height + 8)
        scroll.documentView = label
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, label.frame.height - 220)))
        return scroll
    }

    static func showReport(_ title: String, _ value: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.accessoryView = report(value)
        alert.addButton(withTitle: "关闭")
        alert.addButton(withTitle: "复制")
        if alert.runModal() == .alertSecondButtonReturn { FileTools.copy(value) }
    }
}

/// The text system handles IME, selection, accessibility and undo inside our custom surface.
final class MacCodeArea: NSControl, NSTextViewDelegate {
    let editor = NSTextView()
    private let viewport = NSScrollView()
    var onChange: (() -> Void)?
    var value: String {
        get { editor.string }
        set { editor.string = newValue; editor.scrollRangeToVisible(NSRange(location: 0, length: 0)) }
    }
    init(editable: Bool, rich: Bool = false, height: CGFloat = 128) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        viewport.drawsBackground = false
        viewport.hasVerticalScroller = true
        viewport.autohidesScrollers = true
        viewport.translatesAutoresizingMaskIntoConstraints = false
        addSubview(viewport)
        editor.isEditable = editable
        editor.isRichText = rich
        editor.importsGraphics = false
        editor.allowsUndo = editable
        editor.usesFindBar = true
        editor.drawsBackground = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 5, height: 6)
        editor.font = rich ? .systemFont(ofSize: 14) : .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.textColor = .labelColor
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.delegate = self
        viewport.documentView = editor
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            viewport.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            viewport.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            viewport.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            viewport.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }
    required init?(coder: NSCoder) { nil }
    func textDidChange(_ notification: Notification) { onChange?() }
    func textDidBeginEditing(_ notification: Notification) { needsDisplay = true }
    func textDidEndEditing(_ notification: Notification) { needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
        MacAssistantUI.Color.field.setFill()
        p.fill()
        let focused = window?.firstResponder === editor
        (focused ? MacAssistantUI.Color.accent : MacAssistantUI.Color.hairline).setStroke()
        p.lineWidth = focused ? 1.5 : 1
        p.stroke()
    }
}

final class MacKeyCapture: NSControl {
    var receive: ((NSEvent) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func keyDown(with event: NSEvent) { receive?(event) }
    override func flagsChanged(with event: NSEvent) { receive?(event) }
    override func draw(_ dirtyRect: NSRect) {
        MacAssistantUI.Color.field.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        "按下任意键".draw(at: NSPoint(x: 18, y: 20), withAttributes: [.foregroundColor:NSColor.labelColor, .font:NSFont.systemFont(ofSize: 15)])
    }
}
