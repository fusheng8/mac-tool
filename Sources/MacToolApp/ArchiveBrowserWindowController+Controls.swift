import AppKit
import UniformTypeIdentifiers

extension ArchiveBrowserWindowController {
    final class SidebarRowView: NSTableRowView {
        override func drawBackground(in dirtyRect: NSRect) {
            NSColor.clear.setFill()
            dirtyRect.fill()
        }

        override func drawSelection(in dirtyRect: NSRect) {
            guard selectionHighlightStyle != .none else { return }
            let selectedRect = bounds.insetBy(dx: 2, dy: 3)
            MacAssistantUI.Color.sidebarSelected.setFill()
            NSBezierPath(roundedRect: selectedRect, xRadius: 7, yRadius: 7).fill()
        }
    }

    final class ArchiveToolbarButton: NSControl {
        private let iconView = NSImageView()
        private let titleLabel = NSTextField(labelWithString: "")
        private var tintColor: NSColor = MacAssistantUI.Color.accent
        private var isPressed = false

        override var isEnabled: Bool {
            didSet { updateAppearance() }
        }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setup()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            setup()
        }

        func configure(title: String, image: NSImage, tint: NSColor) {
            setAccessibilityLabel(title)
            titleLabel.stringValue = title
            titleLabel.isHidden = title.isEmpty
            iconView.image = image
            tintColor = tint
            toolTip = title.isEmpty ? nil : title
            updateAppearance()
        }

        func setTitle(_ title: String) {
            setAccessibilityLabel(title)
            titleLabel.stringValue = title
            titleLabel.isHidden = title.isEmpty
            toolTip = title.isEmpty ? toolTip : title
        }

        func setImage(_ image: NSImage) {
            iconView.image = image
        }

        func setTint(_ tint: NSColor) {
            tintColor = tint
            updateAppearance()
        }

        override var acceptsFirstResponder: Bool { isEnabled }

        override func keyDown(with event: NSEvent) {
            guard isEnabled, [36, 49, 76].contains(event.keyCode) else { return super.keyDown(with: event) }
            sendAction(action, to: target)
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            setPressed(true)
            MacMotion.pulse(self, scale: 0.96)

            var shouldSendAction = true
            while let nextEvent = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let point = convert(nextEvent.locationInWindow, from: nil)
                let isInside = bounds.contains(point)
                if nextEvent.type == .leftMouseDragged {
                    setPressed(isInside)
                } else {
                    shouldSendAction = isInside
                    break
                }
            }

            setPressed(false)
            if shouldSendAction {
                sendAction(action, to: target)
            }
        }

        private func setup() {
            wantsLayer = true
            layer?.cornerRadius = 17
            focusRingType = .exterior
            setAccessibilityElement(true)
            setAccessibilityRole(.button)

            iconView.imageScaling = .scaleProportionallyDown
            iconView.translatesAutoresizingMaskIntoConstraints = false

            titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
            titleLabel.alignment = .center
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.translatesAutoresizingMaskIntoConstraints = false

            let contentStack = NSStackView(views: [iconView, titleLabel])
            contentStack.orientation = .horizontal
            contentStack.alignment = .centerY
            contentStack.spacing = 6
            contentStack.translatesAutoresizingMaskIntoConstraints = false

            addSubview(contentStack)
            NSLayoutConstraint.activate([
                iconView.widthAnchor.constraint(equalToConstant: 16),
                iconView.heightAnchor.constraint(equalToConstant: 16),

                contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
                contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
                contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
                contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
            ])

            updateAppearance()
        }

        private func setPressed(_ pressed: Bool) {
            guard isPressed != pressed else { return }
            isPressed = pressed
            updateAppearance()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            effectiveAppearance.performAsCurrentDrawingAppearance { updateAppearance() }
        }

        private func updateAppearance() {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(isPressed ? 0.12 : 0).cgColor
            let color: NSColor = tintColor == .systemRed ? .systemRed : .labelColor
            iconView.contentTintColor = isEnabled ? color : .disabledControlTextColor
            titleLabel.textColor = isEnabled ? color : .disabledControlTextColor
        }
    }
}
