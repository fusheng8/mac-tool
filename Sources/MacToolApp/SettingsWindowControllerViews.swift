import AppKit
import ApplicationServices
import CoreGraphics
import CoreServices
import Foundation
import MacToolCore
import UniformTypeIdentifiers

final class SystemMetricChartView: NSView {
    let title: String
    let tintColor: NSColor
    private var samples: [Double] = []
    var valueText = "--"
    var detailText = ""
    private let maxSampleCount = 60

    init(title: String, tintColor: NSColor) {
        self.title = title
        self.tintColor = tintColor
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 142).isActive = true
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    func append(sample: Double?, valueText: String, detailText: String) {
        self.valueText = valueText
        self.detailText = detailText
        if let sample {
            samples.append(min(100, max(0, sample)))
            if samples.count > maxSampleCount {
                samples.removeFirst(samples.count - maxSampleCount)
            }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        drawText(title, rect: NSRect(x: 12, y: bounds.height - 25, width: bounds.width - 24, height: 15), font: .systemFont(ofSize: 11, weight: .semibold), color: .secondaryLabelColor)
        drawText(valueText, rect: NSRect(x: 12, y: bounds.height - 54, width: bounds.width - 24, height: 24), font: .monospacedDigitSystemFont(ofSize: 22, weight: .semibold), color: .labelColor)
        drawText(detailText, rect: NSRect(x: 12, y: 12, width: bounds.width - 24, height: 14), font: .systemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor)

        let plotRect = NSRect(x: 12, y: 34, width: bounds.width - 24, height: 44)
        drawGrid(in: plotRect)
        drawSamples(in: plotRect)
    }

    private func drawGrid(in rect: NSRect) {
        MacAssistantUI.Color.hairline.setStroke()
        for index in 0...2 {
            let y = rect.minY + rect.height * CGFloat(index) / 2
            let line = NSBezierPath()
            line.move(to: NSPoint(x: rect.minX, y: y))
            line.line(to: NSPoint(x: rect.maxX, y: y))
            line.lineWidth = 1
            line.stroke()
        }
    }

    private func drawSamples(in rect: NSRect) {
        guard !samples.isEmpty else {
            drawText("等待采样", rect: rect, font: .systemFont(ofSize: 11, weight: .regular), color: .tertiaryLabelColor, alignment: .center)
            return
        }

        if samples.count == 1, let first = samples.first {
            let y = rect.minY + rect.height * first / 100
            tintColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.midX - 3, y: y - 3, width: 6, height: 6)).fill()
            return
        }
        let step = rect.width / CGFloat(samples.count - 1)
        let line = NSBezierPath()
        let fill = NSBezierPath()

        for (index, sample) in samples.enumerated() {
            let x = rect.minX + CGFloat(index) * step
            let y = rect.minY + rect.height * CGFloat(sample / 100)
            let point = NSPoint(x: x, y: y)
            if index == 0 {
                line.move(to: point)
                fill.move(to: NSPoint(x: x, y: rect.minY))
                fill.line(to: point)
            } else {
                line.line(to: point)
                fill.line(to: point)
            }
        }

        fill.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        fill.close()
        NSGradient(starting: tintColor.withAlphaComponent(0.02), ending: tintColor.withAlphaComponent(0.24))?
            .draw(in: fill, angle: 90)

        tintColor.setStroke()
        line.lineWidth = 2
        line.lineJoinStyle = .round
        line.lineCapStyle = .round
        line.stroke()
        tintColor.setFill()
        let end = line.currentPoint
        NSBezierPath(ovalIn: NSRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)).fill()
    }

    private func drawText(
        _ text: String,
        rect: NSRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        text.draw(in: rect, withAttributes: attributes)
    }
}

final class PermissionStatusPill: NSView {
    enum Kind {
        case granted
        case needed
        case manual
    }

    var title: String
    var kind: Kind

    func update(title: String, kind: Kind) {
        self.title = title
        self.kind = kind
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    init(title: String, kind: Kind) {
        self.title = title
        self.kind = kind
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    required init?(coder: NSCoder) {
        fatalError("未实现 init(coder:)")
    }

    override var intrinsicContentSize: NSSize {
        let width = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).width + 18
        return NSSize(width: max(54, width), height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let tint: NSColor
        switch kind {
        case .granted:
            tint = MacAssistantUI.Color.green
        case .needed:
            tint = MacAssistantUI.Color.amber
        case .manual:
            tint = MacAssistantUI.Color.accent
        }

        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        tint.withAlphaComponent(0.14).setFill()
        path.fill()
        tint.withAlphaComponent(0.38).setStroke()
        path.lineWidth = 1
        path.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: tint
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        title.draw(
            in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2 - 0.5, width: size.width, height: size.height),
            withAttributes: attributes
        )
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool {
        true
    }
}

final class ControlCenterWindow: NSWindow {
    var onToolShortcut: ((Int) -> Bool)?
    var onSearch: ((Bool) -> Void)?
    var onToggleSidebar: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command,
           let key = Int(event.charactersIgnoringModifiers ?? ""), onToolShortcut?(key - 1) == true { return true }
        if !(firstResponder is HotKeyRecorderView), event.keyCode == 1,
           event.modifierFlags.intersection([.command, .option, .shift, .control]) == [.command, .option] {
            onToggleSidebar?()
            return true
        }
        if !(firstResponder is HotKeyRecorderView),
           event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command,
           let key = event.charactersIgnoringModifiers?.lowercased(), key == "k" || key == "f" {
            onSearch?(key == "f")
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
