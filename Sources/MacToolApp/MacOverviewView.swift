import AppKit

private let blue = MacAssistantUI.Color.accent

private func card(_ rect: NSRect) {
    MacAssistantUI.Color.card.setFill()
    NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18).fill()
}

private func line(_ rect: NSRect) {
    MacAssistantUI.Color.hairline.setFill()
    rect.fill()
}

@discardableResult
private func write(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                   _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor,
                   width: CGFloat = .greatestFiniteMagnitude, align: NSTextAlignment = .left) -> CGFloat {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let extent = (text as NSString).size(withAttributes: attributes)
    let w = min(width, ceil(extent.width))
    let dx = align == .center ? -w / 2 : align == .right ? -w : 0
    let rect = NSRect(x: x + dx, y: y - extent.height / 2, width: w, height: ceil(extent.height))
    (text as NSString).draw(with: rect, options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attributes)
    return w
}

private func symbol(_ name: String, x: CGFloat, y: CGFloat, size: CGFloat, color: NSColor = .labelColor) -> CGFloat {
    guard let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(.init(paletteColors: [color]))) else { return 0 }
    icon.draw(in: NSRect(x: x, y: y - icon.size.height / 2, width: icon.size.width, height: icon.size.height),
              from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    return icon.size.width
}

private func pill(_ rect: NSRect, _ color: NSColor) {
    color.setFill()
    NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
}

private func memorySize(_ bytes: UInt64) -> String {
    let gb = Double(bytes) / 1_073_741_824
    return String(format: gb == gb.rounded() ? "%.0f GB" : "%.1f GB", gb)
}

private func diskSize(_ bytes: UInt64) -> String {
    let gb = Double(bytes) / 1e9
    return gb >= 999.5 ? String(format: "%.3g TB", gb / 1000) : String(format: "%.0f GB", gb)
}

final class MacOverviewView: NSView {
    let quickActions = MacTextButton(title: "常用操作  ⌄", role: .plain)
    private let device = DeviceSummary()
    private let chart = ActivityPlotView()
    private let range = MacTextButton(title: "最近 15 分钟  ⌄", role: .plain)
    private let periods = ["最近 1 分钟", "最近 15 分钟", "最近 1 小时"]
    private var durationIndex = 1
    private let processes = ProcessSummary()
    private let tiles = [ActivityTile(), ActivityTile(), ActivityTile()]
    private var history = ActivityHistory()
    private(set) var selectedMetric = ActivityMetric.cpu
    private var snapshot: SystemInfoSnapshot?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(device)
        addSubview(quickActions)
        quickActions.translatesAutoresizingMaskIntoConstraints = true
        addSubview(chart)
        addSubview(range)
        addSubview(processes)
        range.translatesAutoresizingMaskIntoConstraints = true
        range.action = #selector(chooseDuration)
        range.target = self
        for tile in tiles {
            addSubview(tile)
            tile.setAccessibilityElement(true)
            tile.setAccessibilityRole(.button)
            tile.focusRingType = .exterior
            tile.activate = { [weak self, weak tile] in
                guard let self, let tile else { return }
                MacMotion.replaceContent(self.chart)
                MacMotion.replaceContent(tile)
                self.selectedMetric = tile.metric
                self.updateTiles()
                self.updatePlot()
            }
        }
        updateTiles()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func chooseDuration() {
        let menu = NSMenu()
        for (index, title) in periods.enumerated() {
            menu.addAction(title) { [weak self] in
                if let self { MacMotion.replaceContent(self.chart) }
                self?.durationIndex = index
                self?.range.title = title + "  ⌄"
                self?.updatePlot()
            }
            menu.items.last?.state = durationIndex == index ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: range.bounds.height), in: range)
    }

    func updateProcesses(_ rows: [ActiveProcess]) {
        processes.update(rows)
    }

    func pause() {
        history.pause()
        processes.update([])
    }

    func update(_ value: SystemInfoSnapshot) {
        snapshot = value
        history.record(value)
        device.update(value)
        updateTiles()
        updatePlot()
    }

    private func updateTiles() {
        for (tile, metric) in zip(tiles, [ActivityMetric.memory, .disk, .network]) {
            tile.update(metric == selectedMetric ? .cpu : metric, snapshot: snapshot, history: history)
        }
    }

    private func updatePlot() {
        let duration = [60.0, 900, 3600][durationIndex]
        let plot = history.plot(selectedMetric, seconds: duration, count: max(40, min(140, Int(chart.bounds.width / 6))))
        chart.update(metric: selectedMetric, plot: plot, current: history.points.last?[selectedMetric])
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let inset = max(18, round(w * 0.02)), gap: CGFloat = 14
        let top = min(112, max(78, round(h * 0.145)))
        let height = floor((h - top - inset - gap) * 0.56)
        device.frame = NSRect(x: inset + 14, y: 0, width: w - 2 * inset - 28, height: top)
        quickActions.frame = NSRect(x: device.frame.maxX - 334, y: (top - 32) / 2 - 4, width: 110, height: 32)
        let oldWidth = chart.bounds.width
        chart.frame = NSRect(x: inset, y: top, width: floor((w - 2 * inset - gap) * 0.61), height: height)
        range.frame = NSRect(x: chart.frame.maxX - 135, y: top + 10, width: 126, height: 30)
        let x = chart.frame.maxX + gap
        let step = (height - 12) / 3
        for (index, tile) in tiles.enumerated() {
            tile.frame = NSRect(x: x + 8, y: top + 6 + CGFloat(index) * step,
                                width: w - x - inset - 16, height: step)
        }
        processes.frame = NSRect(x: inset, y: top + height + gap, width: w - 2 * inset,
                                 height: h - top - height - gap - inset)
        if oldWidth != chart.bounds.width { updatePlot() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let group = tiles[0].frame.union(tiles[2].frame).insetBy(dx: -8, dy: -6)
        card(group)
        for tile in tiles.dropLast() {
            line(NSRect(x: group.minX + 20, y: floor(tile.frame.maxY), width: group.width - 40, height: 1))
        }
    }
}

private final class ProcessSummary: NSView {
    private let more = MacTextButton(title: "查看全部  ›", role: .plain)
    private var rows: [(ActiveProcess, String, NSImage?)] = []
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        more.translatesAutoresizingMaskIntoConstraints = true
        more.target = self
        more.action = #selector(openMonitor)
        more.toolTip = "打开系统活动监视器"
        addSubview(more)
    }
    required init?(coder: NSCoder) { nil }

    @objc private func openMonitor() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else { return }
        NSWorkspace.shared.open(url)
    }

    override func layout() {
        super.layout()
        more.frame = NSRect(x: bounds.width - 115, y: 9, width: 100, height: 30)
    }

    func update(_ values: [ActiveProcess]) {
        if rows.isEmpty && !values.isEmpty { MacMotion.replaceContent(self) }
        rows = values.prefix(3).map { process in
            let app = NSRunningApplication(processIdentifier: process.pid)
            return (process, app?.localizedName ?? process.name, app?.icon)
        }
        setAccessibilityLabel("活跃进程")
        setAccessibilityValue(rows.map { process, name, _ in
            "\(name) PID \(process.pid) CPU \(Int(process.cpu))% " + ByteCountFormatter.string(fromByteCount: Int64(clamping: process.memory), countStyle: .memory)
        }.joined(separator: "，"))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        card(bounds)
        let w = bounds.width, h = bounds.height
        let gray = NSColor.secondaryLabelColor
        let header: CGFloat = h < 195 ? 59 : 72
        write("活跃进程", 25, 24, 18, .semibold)
        write("名称", 28, header - 15, 13, .medium, gray)
        write("PID", w * 0.39, header - 15, 13, .medium, gray)
        write("CPU ↓", w * 0.58, header - 15, 13, .medium, gray, align: .right)
        write("内存", w - 28, header - 15, 13, .medium, gray, align: .right)
        line(NSRect(x: 25, y: header, width: w - 50, height: 1))
        if rows.isEmpty {
            write("正在采样…", w / 2, (h + header) / 2, 14, .regular, gray, align: .center)
        }
        for (i, row) in rows.enumerated() {
            let (process, name, icon) = row
            let y = header + (CGFloat(i) + 0.5) * (h - header - 8) / 3
            if let icon {
                icon.draw(in: NSRect(x: 26, y: y - 14, width: 28, height: 28), from: .zero,
                          operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                _ = symbol("terminal", x: 28, y: y, size: 17, color: gray)
            }
            write(name, 68, y, 15, .medium, width: w * 0.39 - 85)
            write(String(process.pid), w * 0.39, y, 15)
            write(String(format: "%.1f%%", process.cpu), w * 0.58, y, 15, align: .right)
            var bar = NSRect(x: w * 0.6, y: y - 3, width: w * 0.16, height: 6)
            pill(bar, MacAssistantUI.Color.hairline)
            bar.size.width *= min(1, process.cpu / 100)
            if bar.width > 0 { pill(bar, blue) }
            let memory = ByteCountFormatter.string(fromByteCount: Int64(clamping: process.memory), countStyle: .memory)
            write(memory, w - 28, y, 15, align: .right)
        }
    }
}

private final class DeviceSummary: NSView {
    private var model = ""
    private var specs = ""
    private var battery: Int?
    private var uptime = ""
    private var state: ProcessInfo.ThermalState = .nominal
    override var isFlipped: Bool { true }

    func update(_ snapshot: SystemInfoSnapshot) {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let system = "macOS \(version.majorVersion)" + (version.minorVersion > 0 ? ".\(version.minorVersion)" : "")
        let spec = "\(snapshot.cpuBrand)   ·   \(memorySize(snapshot.physicalMemoryBytes))   ·   \(system)"
        let minutes = Int(snapshot.uptimeSeconds / 60)
        let elapsed = minutes >= 1440 ? "\(minutes / 1440) 天 \(minutes / 60 % 24) 小时"
            : minutes >= 60 ? "\(minutes / 60) 小时 \(minutes % 60) 分钟" : "\(minutes) 分钟"
        guard uptime != elapsed || battery != snapshot.battery || model != snapshot.productName ||
              state != snapshot.thermalState || spec != specs else { return }
        model = snapshot.productName
        specs = spec
        battery = snapshot.battery
        state = snapshot.thermalState
        uptime = elapsed
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel([model, specs, status, battery.map { "电量 \($0)%" }, "已运行 " + uptime].compactMap { $0 }.joined(separator: "，"))
        needsDisplay = true
    }

    private var status: String {
        switch state {
        case .nominal: return "温度正常"
        case .fair: return "温度略高"
        case .serious: return "温度较高"
        case .critical: return "温度过高"
        @unknown default: return "状态未知"
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width, y = bounds.midY - 4
        guard !model.isEmpty else {
            write("正在读取设备信息…", 0, y, 18, .medium, .secondaryLabelColor)
            return
        }
        write(model, 0, y - 14, 27, .bold, width: w - 350)
        write(specs, 0, y + 17, 16, .regular, .secondaryLabelColor, width: w - 350)
        let color: NSColor = state == .nominal ? .systemGreen : .systemOrange
        let right = battery == nil ? w : w - 116
        pill(NSRect(x: right - 85, y: y - 5, width: 10, height: 10), color)
        write(status, right - 67, y, 16, .medium)
        if let battery {
            line(NSRect(x: w - 97, y: y - 10, width: 1, height: 20))
            _ = symbol("battery.\(Int((Double(battery) / 25).rounded()) * 25)percent",
                       x: w - 78, y: y, size: 16, color: battery < 15 ? .systemRed : .systemGreen)
            write("\(battery)%", w, y, 16, .medium, align: .right)
        }
    }
}

private final class ActivityPlotView: NSView {
    private var metric = ActivityMetric.cpu
    private var plot = ActivityHistory.Plot(seconds: 60, bars: [])
    private var current: Double?
    private var hovered: Int? { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var chartRect: NSRect {
        let y = max(95, round(bounds.height * 0.42))
        return NSRect(x: 69, y: y, width: max(1, bounds.width - 88), height: max(1, bounds.height - y - 38))
    }
    override var isFlipped: Bool { true }

    func update(metric: ActivityMetric, plot: ActivityHistory.Plot, current: Double?) {
        if self.metric != metric || plot.bars.count != self.plot.bars.count { hovered = nil }
        self.metric = metric
        self.plot = plot
        self.current = current
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(title) \(metric.formatted(current))，平均 \(metric.formatted(plot.average))，峰值 \(metric.formatted(plot.peak))")
        needsDisplay = true
    }

    private var title: String { metric == .network ? "网络下载速度" : metric.title + " 占用率" }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved], owner: self))
    }

    override func mouseExited(with event: NSEvent) { hovered = nil }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hovered = chartRect.contains(point) ? Int(((point.x - chartRect.minX) / chartRect.width * CGFloat(max(0, plot.bars.count - 1))).rounded()) : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width, h = bounds.height
        card(bounds)
        let rect = chartRect
        _ = symbol(metric.symbol, x: 21, y: 27, size: 21, color: blue)
        write(title, 67, 26, 16, .semibold)
        let gray = NSColor.secondaryLabelColor
        let value = metric.formatted(current)
        let number = String(value.dropLast(current == nil || metric == .network ? 0 : 1))
        var left = 67 + write(number, 67, 64, metric == .network ? 28 : 46, .bold)
        if current != nil && metric != .network { left += write("%", left + 3, 71, 25, .semibold) }
        let summary = plot.peak == nil ? "等待采样…" : "平均 " + metric.formatted(plot.average) + "     峰值 " + metric.formatted(plot.peak)
        write(summary, left + 24, 69, 14, .regular, gray, width: max(1, w - left - 34))
        let step = rect.width / CGFloat(max(1, plot.bars.count - 1))
        let maximum = metric == .network ? max(1, plot.peak ?? 0) : max(25, ceil((plot.peak ?? 0) / 25) * 25)
        for i in 0...2 {
            let y = rect.maxY - rect.height * CGFloat(i) / 2
            let grid = NSBezierPath()
            grid.setLineDash([2, 3], count: 2, phase: 0)
            grid.move(to: NSPoint(x: rect.minX, y: y))
            grid.line(to: NSPoint(x: rect.maxX, y: y))
            MacAssistantUI.Color.hairline.setStroke()
            grid.stroke()
            let label = metric == .network ? ["0", "", "峰值"][i] : metric.formatted(maximum * Double(i) / 2)
            write(label, rect.minX - 10, y, 12, .regular, gray, align: .right)
        }
        drawTrend(plot.bars.map { $0?[metric] }, in: rect, maximum: maximum, color: blue)
        let end = plot.bars.compactMap { $0?.time }.last ?? Date()
        for i in 0...3 {
            let time = end.addingTimeInterval(-plot.seconds * Double(3 - i) / 3)
            let label = time.formatted(date: .omitted, time: plot.seconds < 120 ? .standard : .shortened)
            write(label, rect.minX + rect.width * CGFloat(i) / 3, h - 18, 12, .regular, gray,
                  align: i == 0 ? .left : i == 3 ? .right : .center)
        }
        if let i = hovered, plot.bars.indices.contains(i), let point = plot.bars[i], let v = point[metric] {
            let time = point.time.formatted(date: .omitted, time: .standard)
            let text = time + "  ·  " + metric.formatted(v)
            let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width + 24
            let x = min(w - width / 2, max(width / 2, rect.minX + CGFloat(i) * step))
            let y = rect.maxY - v / maximum * rect.height - 17
            pill(NSRect(x: x - width / 2, y: y - 13, width: width, height: 26), .darkGray)
            write(text, x, y, 13, .medium, .white, align: .center)
        }
    }
}

private final class ActivityTile: MacClickableSurface {
    private(set) var metric = ActivityMetric.cpu
    private var value = "—"
    private var capacity = ""
    private var percent: Double?
    private var rates: [ActivityPoint] = []
    override var isFlipped: Bool { true }

    func update(_ kind: ActivityMetric, snapshot: SystemInfoSnapshot?, history: ActivityHistory) {
        let previous = history.points.last
        let old = (metric, value, capacity, percent)
        metric = kind
        percent = previous?[metric]
        value = "—"
        capacity = ""
        switch metric {
        case .memory:
            if let snapshot, let memory = snapshot.memory {
                value = memorySize(memory.usedBytes).replacingOccurrences(of: " GB", with: "")
                capacity = memorySize(snapshot.physicalMemoryBytes)
            }
        case .disk:
            if let disk = snapshot?.disk {
                value = diskSize(disk.usedBytes)
                capacity = diskSize(disk.totalBytes)
            }
        case .cpu: value = metric.formatted(percent)
        case .network:
            rates = Array(history.points.suffix(60))
            value = ActivityMetric.rate(previous?.download)
            capacity = ActivityMetric.rate(previous?.upload)
        }
        guard old != (metric, value, capacity, percent) || kind == .network else { return }
        let detail = metric == .network ? "下载 \(value)，上传 \(capacity)" : value + (capacity.isEmpty ? "" : " / " + capacity)
        toolTip = detail + " · 查看\(metric.title)趋势"
        setAccessibilityLabel(metric.title + "，" + detail)
        setAccessibilityHelp(toolTip)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width, y = bounds.midY
        if hovered { pillBackground() }
        _ = symbol(metric == .network ? "wifi" : metric.symbol, x: 14, y: y, size: 19)
        write(metric == .disk ? "磁盘" : metric.title, 59, y - 13, 14, .medium)
        if metric == .network {
            write(value, 59, y + 11, 19, .semibold)
            drawTrend(rates.map(\.download), in: NSRect(x: w * 0.6, y: y - 15, width: w * 0.4 - 15, height: 30),
                      maximum: max(1, rates.compactMap(\.download).max() ?? 0), color: .systemGreen)
        } else {
            let width = write(value, 59, y + 11, 18, .semibold)
            if !capacity.isEmpty { write(" / " + capacity, 59 + width, y + 12, 14, .regular, .secondaryLabelColor) }
            let x = max(w * 0.6, 59 + width + 85)
            var bar = NSRect(x: x, y: y - 5, width: max(1, w - x - 15), height: 10)
            pill(bar, MacAssistantUI.Color.hairline)
            bar.size.width *= min(1, max(0, (percent ?? 0) / 100))
            if bar.width > 0 { pill(bar, metric == .disk ? .systemOrange : blue) }
        }
    }

    private func pillBackground() {
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
    }

}

private func drawTrend(_ values: [Double?], in rect: NSRect, maximum: Double, color: NSColor) {
    let path = NSBezierPath()
    let fill = NSBezierPath()
    var last: NSPoint?
    func finishSegment() {
        if let last {
            fill.line(to: NSPoint(x: last.x, y: rect.maxY))
            fill.close()
        }
        last = nil
    }
    for (index, sample) in values.enumerated() {
        guard let sample else { finishSegment(); continue }
        let point = NSPoint(x: rect.minX + CGFloat(index) * rect.width / CGFloat(max(1, values.count - 1)),
                            y: rect.maxY - rect.height * min(1, sample / maximum))
        if let last {
            let mid = (point.x + last.x) / 2
            for curve in [path, fill] {
                curve.curve(to: point, controlPoint1: NSPoint(x: mid, y: last.y), controlPoint2: NSPoint(x: mid, y: point.y))
            }
        } else {
            path.move(to: point)
            path.line(to: point)
            fill.move(to: NSPoint(x: point.x, y: rect.maxY))
            fill.line(to: point)
        }
        last = point
    }
    finishSegment()
    guard !path.isEmpty else { return }
    NSGradient(starting: color.withAlphaComponent(0.28), ending: color.withAlphaComponent(0.02))?.draw(in: fill, angle: 90)
    color.setStroke()
    path.lineCapStyle = .round
    path.lineWidth = 2
    path.stroke()
}
