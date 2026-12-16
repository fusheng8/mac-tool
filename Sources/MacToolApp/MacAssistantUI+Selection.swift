import AppKit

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
        _ = accessibilityPerformPress()
    }

    func select(title: String) {
        if let index = items.firstIndex(of: title) {
            selectedIndex = index
        }
    }

    override func mouseDown(with event: NSEvent) {
        _ = accessibilityPerformPress()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !items.isEmpty, window != nil else { return false }
        showMenu()
        return true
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
        let width = max(bounds.width, 160)
        menuView.setFrameSize(NSSize(width: width, height: menuView.frame.height))
        if menuView.frame.height > 360 {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 360))
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = menuView
            controller.view = scroll
            scroll.contentView.scroll(to: NSPoint(x: 0, y: menuView.frame.height - 360))
        } else {
            controller.view = menuView
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = MacMotion.enabled(in: self)
        popover.contentViewController = controller
        popover.contentSize = controller.view.frame.size
        self.popover = popover
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        if let row = menuView.selectedRow {
            menuView.window?.makeFirstResponder(row)
            row.scrollToVisible(row.bounds)
        }
    }
}

private final class MacSelectMenuView: NSView {
    private(set) weak var selectedRow: MacSelectMenuItemControl?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = MacAssistantUI.Color.card.cgColor
            layer?.borderColor = MacAssistantUI.Color.hairline.cgColor
        }
    }

    init(items: [String], selectedIndex: Int, onSelect: @escaping (Int) -> Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: 140, height: CGFloat(items.count * 30 + 6)))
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
            if index == selectedIndex { selectedRow = row }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -8).isActive = true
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

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onSelect()
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49, 36, 76: _ = accessibilityPerformPress()
        case 125, 126:
            guard let stack = superview as? NSStackView,
                  let index = stack.arrangedSubviews.firstIndex(of: self) else { return }
            let next = index + (event.keyCode == 125 ? 1 : -1)
            if stack.arrangedSubviews.indices.contains(next) {
                window?.makeFirstResponder(stack.arrangedSubviews[next])
            }
        default: super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        MacMotion.pulse(self, scale: bounds.width > 60 ? 0.975 : 0.92)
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
            MacAssistantUI.Color.accent.withAlphaComponent(isPressed ? 0.15 : 0.10).setFill()
            path.fill()
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .medium),
            .foregroundColor: selected ? MacAssistantUI.Color.accent : NSColor.labelColor
        ]
        let textSize = (title as NSString).size(withAttributes: attributes)
        title.draw(
            in: NSRect(x: 10, y: floor((bounds.height - textSize.height) / 2) - 0.5, width: bounds.width - 32, height: textSize.height),
            withAttributes: attributes
        )

        if selected, let icon = MacAssistantUI.symbol("checkmark", pointSize: 11, weight: .bold) {
            let rect = NSRect(x: bounds.width - 20, y: floor((bounds.height - 12) / 2), width: 12, height: 12)
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            MacAssistantUI.Color.accent.setFill()
            rect.fill(using: .sourceAtop)
        }
    }
}
