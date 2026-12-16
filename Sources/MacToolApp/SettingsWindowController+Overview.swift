import AppKit
import ApplicationServices
import CoreGraphics
import CoreServices
import Foundation
import MacToolCore
import UniformTypeIdentifiers

extension SettingsWindowController {
    func systemBasicInfoSection() -> NSView {
        return section(title: "电脑基本信息", rows: [
            systemInfoGridRow(items: [
                ("computerName", "电脑名称", "—"),
                ("modelIdentifier", "机型标识", "—"),
                ("cpuBrand", "CPU", "—"),
                ("processorCount", "核心", "—"),
                ("physicalMemory", "内存", "—"),
                ("operatingSystem", "macOS", "—"),
                ("hostName", "主机名", "—"),
                ("uptime", "运行时间", "—")
            ])
        ])
    }

    func systemChartsSection() -> NSView {
        let cpuChart = SystemMetricChartView(title: "CPU 使用率", tintColor: MacAssistantUI.Color.accent)
        let loadChart = SystemMetricChartView(title: "系统负载", tintColor: .secondaryLabelColor)
        let memoryChart = SystemMetricChartView(title: "内存使用率", tintColor: MacAssistantUI.Color.accent)
        let diskChart = SystemMetricChartView(title: "系统磁盘", tintColor: .labelColor)
        systemCPUChartView = cpuChart
        systemLoadChartView = loadChart
        systemMemoryChartView = memoryChart
        systemDiskChartView = diskChart

        let charts = NSStackView(views: [cpuChart, loadChart, memoryChart, diskChart])
        charts.distribution = .fillEqually
        charts.spacing = 4
        return section(title: "系统状态", rows: [charts])
    }

    private func systemInfoGridRow(items: [(String, String, String)]) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let grid = NSStackView()
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false

        for pair in items.chunked(into: 2) {
            let line = NSStackView()
            line.orientation = .horizontal
            line.alignment = .top
            line.spacing = 10
            line.translatesAutoresizingMaskIntoConstraints = false
            for item in pair {
                line.addArrangedSubview(systemBasicInfoCard(identifier: item.0, title: item.1, value: item.2))
            }
            line.distribution = .fillEqually
            grid.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        }

        row.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            grid.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            grid.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -14)
        ])
        return row
    }

    private func systemBasicInfoCard(identifier: String, title: String, value: String) -> NSView {
        let card = LayerBackedView()
        card.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true

        let titleLabel = MacAssistantUI.caption(title, size: 13)
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor

        let valueLabel = NSTextField(wrappingLabelWithString: value)
        valueLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        valueLabel.textColor = .labelColor
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.maximumNumberOfLines = 2
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        systemBasicInfoValueLabels[identifier] = valueLabel

        let stack = NSStackView(views: [titleLabel, valueLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10)
        ])
        return card
    }

    func formatBytes(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: Int64(bytes))
    }

    private func formatUptime(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int(seconds / 60))
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return "\(days) 天 \(hours) 小时"
        }
        if hours > 0 {
            return "\(hours) 小时 \(minutes) 分钟"
        }
        return "\(minutes) 分钟"
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateSystemOverviewTimer() }
    func windowDidMiniaturize(_ notification: Notification) { stopSystemOverviewTimer() }
    func windowDidDeminiaturize(_ notification: Notification) { updateSystemOverviewTimer() }

    @objc func screenPowerChanged(_ notification: Notification) {
        screensAsleep = notification.name == NSWorkspace.screensDidSleepNotification
        updateSystemOverviewTimer()
    }

    private var canSample: Bool {
        guard !screensAsleep, let window, window.isVisible, !window.isMiniaturized, window.occlusionState.contains(.visible) else { return false }
        return selectedSettingsPage == .overview || selectedSettingsPage == .activity
    }

    private var samplingInterval: TimeInterval {
        let system = ProcessInfo.processInfo
        return system.isLowPowerModeEnabled || system.thermalState == .serious || system.thermalState == .critical ? 2 : 1
    }

    func updateSystemOverviewTimer() {
        guard canSample else { stopSystemOverviewTimer(); return }
        let interval = samplingInterval
        guard systemOverviewTimer?.timeInterval != interval else { return }
        systemOverviewTimer?.invalidate()
        let timer = MainRunLoopTimer.make(owner: self, timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if timer.timeInterval != self.samplingInterval {
                self.updateSystemOverviewTimer()
            } else {
                self.refreshCurrentSystemOverviewSample()
            }
        }
        timer.tolerance = interval * 0.15
        systemOverviewTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        refreshCurrentSystemOverviewSample()
    }

    func stopSystemOverviewTimer() {
        guard systemOverviewTimer != nil else { return }
        systemOverviewTimer?.invalidate()
        systemOverviewTimer = nil
        sampleGeneration &+= 1
        previousSystemProcessorTicks = nil
        overview.pause()
    }

    private func refreshCurrentSystemOverviewSample() {
        guard canSample else { stopSystemOverviewTimer(); return }
        guard !isSystemOverviewSampling else { return }
        isSystemOverviewSampling = true
        let generation = sampleGeneration
        let showProcesses = selectedSettingsPage == .overview
        systemOverviewQueue.async { [weak self, provider, processes] in
            let snapshot = provider.sample()
            let active = showProcesses ? processes.sample(generation: generation, now: snapshot.uptimeSeconds) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isSystemOverviewSampling = false
                guard self.canSample, generation == self.sampleGeneration else { return }
                self.applySystemOverviewSnapshot(snapshot)
                if let active { self.overview.updateProcesses(active) }
            }
        }
    }

    private func applySystemOverviewSnapshot(_ snapshot: SystemInfoSnapshot) {
        latestSnapshot = snapshot
        overview.update(snapshot)
        let cpuPercent = SystemInfoProvider.cpuUsagePercent(
            previous: previousSystemProcessorTicks, current: snapshot.processorTicks
        )
        previousSystemProcessorTicks = snapshot.processorTicks
        guard selectedSettingsPage == .activity else { return }
        updateSystemBasicInfoLabels(snapshot)

        let loadValue = snapshot.loadAverage.first
        let loadPercent = normalizedLoadPercent(snapshot: snapshot)
        let memoryPercent = snapshot.memory.map { Double($0.usedBytes) / Double(max(1, snapshot.physicalMemoryBytes)) * 100 }
        let diskPercent = snapshot.disk.map { Double($0.usedBytes) / Double(max(1, $0.totalBytes)) * 100 }

        systemCPUChartView?.append(
            sample: cpuPercent,
            valueText: formatChartPercent(cpuPercent),
            detailText: cpuPercent == nil ? "正在采样…" : "最近 60 次采样"
        )
        systemLoadChartView?.append(
            sample: loadPercent,
            valueText: loadValue.map { String(format: "%.2f", $0) } ?? "--",
            detailText: "1 分钟负载 / \(snapshot.activeProcessorCount) 核"
        )
        systemMemoryChartView?.append(
            sample: memoryPercent,
            valueText: formatChartPercent(memoryPercent),
            detailText: snapshot.memory.map { "\(formatBytes($0.usedBytes)) / \(formatBytes(snapshot.physicalMemoryBytes))" } ?? "无法读取内存统计"
        )
        systemDiskChartView?.append(
            sample: diskPercent,
            valueText: formatChartPercent(diskPercent),
            detailText: snapshot.disk.map { "\(formatBytes($0.freeBytes)) 可用" } ?? "无法读取根卷容量"
        )
    }

    func updateSystemBasicInfoLabels(_ snapshot: SystemInfoSnapshot) {
        systemBasicInfoValueLabels["computerName"]?.stringValue = snapshot.computerName
        systemBasicInfoValueLabels["modelIdentifier"]?.stringValue = snapshot.modelIdentifier
        systemBasicInfoValueLabels["cpuBrand"]?.stringValue = snapshot.cpuBrand
        systemBasicInfoValueLabels["processorCount"]?.stringValue = "\(snapshot.activeProcessorCount) 可用 / \(snapshot.processorCount) 总数"
        systemBasicInfoValueLabels["physicalMemory"]?.stringValue = formatBytes(snapshot.physicalMemoryBytes)
        systemBasicInfoValueLabels["operatingSystem"]?.stringValue = snapshot.operatingSystem
        systemBasicInfoValueLabels["hostName"]?.stringValue = snapshot.hostName
        systemBasicInfoValueLabels["uptime"]?.stringValue = formatUptime(snapshot.uptimeSeconds)
    }

    private func normalizedLoadPercent(snapshot: SystemInfoSnapshot) -> Double? {
        guard let load = snapshot.loadAverage.first else {
            return nil
        }
        let cores = max(1, snapshot.activeProcessorCount)
        return min(100, max(0, load / Double(cores) * 100))
    }

    private func formatChartPercent(_ value: Double?) -> String {
        guard let value else {
            return "--"
        }
        return String(format: "%.0f%%", value)
    }
}
