import Foundation

enum ActivityMetric: CaseIterable {
    case cpu, memory, disk, network

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "内存"
        case .disk: return "存储空间"
        case .network: return "网络"
        }
    }

    var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "network"
        }
    }

    func formatted(_ value: Double?) -> String {
        guard let value else { return "—" }
        return self == .network ? Self.rate(value) : "\(Int(value.rounded()))%"
    }

    static func rate(_ bytes: Double?) -> String {
        guard var number = bytes else { return "—" }
        var unit = "B"
        for next in ["KB", "MB", "GB"] where number >= 1000 {
            number /= 1000
            unit = next
        }
        return String(format: number >= 100 || unit == "B" ? "%.0f" : "%.1f", number) + " " + unit + "/s"
    }
}

struct ActivityPoint {
    let time: Date
    let cpu: Double?
    let memory: Double?
    let disk: Double?
    let download: Double?
    let upload: Double?

    subscript(metric: ActivityMetric) -> Double? {
        switch metric {
        case .cpu: return cpu
        case .memory: return memory
        case .disk: return disk
        case .network: return download
        }
    }
}

struct ActivityHistory {
    private(set) var points: ArraySlice<ActivityPoint> = []
    private var baseline: SystemInfoSnapshot?

    mutating func pause() { baseline = nil }

    mutating func record(_ snapshot: SystemInfoSnapshot) {
        let elapsed = snapshot.uptimeSeconds - (baseline?.uptimeSeconds ?? snapshot.uptimeSeconds)
        let previous = elapsed > 0 && elapsed < 6 ? baseline : nil
        var download: Double?
        var upload: Double?
        for (key, current) in snapshot.interfaces {
            guard let last = previous?.interfaces[key], current.received >= last.received, current.sent >= last.sent else { continue }
            download = (download ?? 0) + Double(current.received - last.received) / elapsed
            upload = (upload ?? 0) + Double(current.sent - last.sent) / elapsed
        }
        baseline = snapshot
        append(ActivityPoint(time: snapshot.generatedAt,
            cpu: SystemInfoProvider.cpuUsagePercent(previous: previous?.processorTicks, current: snapshot.processorTicks),
            memory: snapshot.memory.map { min(100, Double($0.usedBytes) / Double(max(1, snapshot.physicalMemoryBytes)) * 100) },
            disk: snapshot.disk.map { Double($0.usedBytes) / Double(max(1, $0.totalBytes)) * 100 },
            download: download, upload: upload))
    }

    mutating func append(_ point: ActivityPoint) {
        if let last = points.last, point.time < last.time { points = [] }
        while let first = points.first, points.count >= 3601 || point.time.timeIntervalSince(first.time) > 3600 {
            points.removeFirst()
        }
        // ArraySlice retains its discarded prefix. Compact periodically.
        if points.startIndex >= 512 { points = ArraySlice(Array(points)) }
        points.append(point)
    }

    struct Plot {
        let seconds: Double
        var bars: [ActivityPoint?]
        var average: Double?
        var peak: Double?
    }

    func plot(_ metric: ActivityMetric, seconds: Double, count: Int) -> Plot {
        let end = points.last?.time ?? Date()
        let span = min(seconds, max(10, ceil(end.timeIntervalSince(points.first?.time ?? end))))
        let slots = max(1, min(count, Int(span) + 1))
        var plot = Plot(seconds: span, bars: Array(repeating: nil, count: slots))
        var sum = 0.0
        var n = 0
        for point in points.reversed() {
            let age = end.timeIntervalSince(point.time)
            if age > span { break }
            guard let value = point[metric] else { continue }
            let index = slots - 1 - Int((age / span * Double(slots - 1)).rounded())
            if value > (plot.bars[index]?[metric] ?? -1) { plot.bars[index] = point }
            sum += value
            n += 1
            plot.peak = max(plot.peak ?? 0, value)
        }
        if n > 0 { plot.average = sum / Double(n) }
        return plot
    }
}
