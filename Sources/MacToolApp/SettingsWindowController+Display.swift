import AppKit
import ApplicationServices
import CoreGraphics
import CoreServices
import Foundation
import MacToolCore
import UniformTypeIdentifiers

extension SettingsWindowController {
    func emptyState() -> NSView {
        let label = NSTextField(labelWithString: "没有扫描到显示器。请确认显示器已连接，然后点击“刷新显示器”。")
        label.font = .systemFont(ofSize: 15)
        label.textColor = .secondaryLabelColor
        return label
    }

    func settingsSection(display: DisplaySnapshot) -> NSView {
        let rows: [NSView] = [
            switchRow(
                title: "关闭此显示器",
                detail: "保存期望开关状态；安全兜底临时打开后，会在其他显示器可用时自动恢复。",
                control: closeDisplaySwitch
            ),
            switchRow(
                title: "只允许关闭外接显示器",
                detail: "关闭后可操作 MacBook 内置显示屏；仍会确保至少保留一台可用显示器。",
                control: displayExternalOnlySwitch
            ),
            switchRow(title: "关闭前二次确认", detail: "避免误触导致屏幕短暂黑屏。", control: displayConfirmCloseSwitch),
            switchRow(title: "自动恢复", detail: "关闭显示器后按设定时间自动重新打开。", control: displayAutoReconnectSwitch),
            controlRow(title: "恢复倒计时", detail: "自动恢复开启时生效，单位秒。", control: secondsControl(displayReconnectDelayControl)),
            displayTestCloseRow(display: display),
            recoveryStatusRow(display: display),
            displayRecoveryFallbackRow()
        ]
        return section(title: "断开与恢复", rows: rows)
    }

    func displayDetailsSection(display: DisplaySnapshot, profile: DisplayProfile) -> NSView {
        return section(title: "显示器详情", rows: [
            detailGridRow(display: display, profile: profile),
            detailActionsRow(display: display)
        ])
    }

    private func detailGridRow(display: DisplaySnapshot, profile: DisplayProfile) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let fields: [(String, String)] = [
            ("名称", suggestedProfileName(for: display)),
            ("类型", display.isBuiltIn ? "内置显示屏" : "外接显示器"),
            ("连接状态", display.isActive ? "在线" : "已关闭/离线"),
            ("系统 ID", display.runtimeDisplayID == 0 ? "未知" : "\(display.runtimeDisplayID)"),
            ("EDID UUID", normalizedDetail(display.edidUUID)),
            ("厂商 ID", normalizedDetail(display.vendorId)),
            ("型号 ID", normalizedDetail(display.modelId)),
            ("序列号", normalizedDetail(display.serialNumber == "0" ? "" : display.serialNumber)),
            ("厂商", normalizedDetail(display.manufacturer)),
            ("字母序列号", normalizedDetail(display.alphanumericSerial)),
            ("IO 位置", normalizedDetail(display.ioLocation)),
            ("当前模式", currentDisplayModeDescription(display: display)),
            ("运行状态", runtimeStatusText(profile: profile, display: display))
        ]

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        for pair in fields.chunked(into: 2) {
            let line = NSStackView()
            line.orientation = .horizontal
            line.alignment = .top
            line.spacing = 12
            line.translatesAutoresizingMaskIntoConstraints = false
            for field in pair {
                line.addArrangedSubview(detailItem(title: field.0, value: field.1))
            }
            line.distribution = .fillEqually
            stack.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        row.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            stack.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -14)
        ])
        return row
    }

    private func detailItem(title: String, value: String) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let valueLabel = NSTextField(wrappingLabelWithString: value)
        valueLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        valueLabel.textColor = .labelColor
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.maximumNumberOfLines = 2
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [titleLabel, valueLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func detailActionsRow(display: DisplaySnapshot) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 48).isActive = true

        let hint = MacAssistantUI.caption("DDC 控制依赖外接显示器的 EDID 和 DDC/CI 支持；内置屏通常不可用。", size: 12)
        let button = MacTextButton(title: "复制详情", target: self, action: #selector(copyDisplayDetails(_:)))

        row.addSubview(hint)
        row.addSubview(button)
        NSLayoutConstraint.activate([
            hint.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            hint.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -16),
            button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    func ddcQuickControlRows(display: DisplaySnapshot) -> [NSView] {
        cancelPendingDDCWrites()
        ddcSliders.removeAll()
        ddcValueLabels.removeAll()

        guard canUseDDC(display: display) else {
            return [statusRow(MacAssistantUI.caption(ddcAvailabilityMessage(display: display)))]
        }
        var rows = DDCQuickSetting.allCases.map { ddcQuickControlRow(setting: $0, display: display) }
        rows.append(ddcProbeRow(display: display))
        let status = MacAssistantUI.caption(ddcAvailabilityMessage(display: display), size: 12)
        ddcStatusLabel = status
        rows.append(statusRow(status))
        return rows
    }

    func resolutionControlRows(display: DisplaySnapshot) -> [NSView] {
        displayModeOptions = displayModeOptions(for: display)
        let status = MacAssistantUI.caption(resolutionAvailabilityMessage(display: display), size: 12)
        resolutionStatusLabel = status
        return [
            resolutionControlRow(display: display),
            statusRow(status)
        ]
    }

    private func resolutionControlRow(display: DisplaySnapshot) -> NSView {
        resolutionPopup.isEnabled = !displayModeOptions.isEmpty
        resolutionPopup.translatesAutoresizingMaskIntoConstraints = false

        if displayModeOptions.isEmpty {
            resolutionPopup.items = ["没有可用模式"]
        } else {
            resolutionPopup.items = displayModeOptions.map(\.title)
            if let currentIndex = displayModeOptions.firstIndex(where: \.isCurrent) {
                resolutionPopup.selectedIndex = currentIndex
            }
        }

        let applyButton = MacTextButton(title: "应用", target: self, action: #selector(applyDisplayMode(_:)))
        applyButton.isEnabled = !displayModeOptions.isEmpty

        let stack = NSStackView(views: [resolutionPopup, applyButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        return controlRow(
            title: "分辨率",
            detail: "切换系统已暴露的桌面显示模式；带 HiDPI 标记的是 Retina 缩放模式。",
            control: stack
        )
    }

    private func ddcQuickControlRow(setting: DDCQuickSetting, display: DisplaySnapshot) -> NSView {
        let slider = MacSliderControl(value: Double(setting.defaultValue), minValue: 0, maxValue: 100, target: self, action: #selector(ddcSliderChanged(_:)))
        slider.setAccessibilityLabel(setting.title)
        slider.tag = setting.rawValue
        slider.isEnabled = canUseDDC(display: display)
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 190).isActive = true

        let value = NSTextField(labelWithString: "--")
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        value.textColor = .secondaryLabelColor
        value.alignment = .right
        value.translatesAutoresizingMaskIntoConstraints = false
        value.widthAnchor.constraint(equalToConstant: 34).isActive = true

        let readButton = MacTextButton(title: "读取", target: self, action: #selector(readDDCQuickValue(_:)))
        readButton.tag = setting.rawValue
        readButton.isEnabled = canUseDDC(display: display)

        let stack = NSStackView(views: [slider, value, readButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        ddcSliders[setting] = slider
        ddcValueLabels[setting] = value
        return controlRow(title: setting.title, detail: setting.detail, control: stack)
    }

    private func ddcProbeRow(display: DisplaySnapshot) -> NSView {
        let button = MacTextButton(title: "检测 DDC 能力", target: self, action: #selector(probeSelectedDDC))
        button.isEnabled = canUseDDC(display: display)
        return controlRow(title: "DDC 能力检测", detail: "读取亮度 VCP 0x10，不写入显示器；成功后再使用滑块更稳妥。", control: button)
    }

    private func statusRow(_ label: NSTextField) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 38).isActive = true
        row.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func displayTestCloseRow(display: DisplaySnapshot) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 56).isActive = true

        let label = MacAssistantUI.caption("短暂关闭当前显示器，10 秒后自动恢复，用于确认设备兼容性。", size: 12)
        let button = MacTextButton(title: "测试关闭 10 秒", target: self, action: #selector(testCloseSelectedDisplay))
        button.isEnabled = !changingDisplay && display.isActive && display.runtimeDisplayID != 0

        row.addSubview(label)
        row.addSubview(button)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -16),
            button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func recoveryStatusRow(display: DisplaySnapshot) -> NSView {
        let message: String
        if let (_, profile) = selectedDisplayAndProfile(),
           let remaining = recovery.remainingSeconds(profileId: profile.id) {
            message = "自动恢复倒计时：\(remaining) 秒。"
        } else if !display.isActive {
            message = "当前显示器已关闭；如未开启自动恢复，需要手动关闭开关恢复。"
        } else {
            message = "测试关闭会短暂关闭当前显示器并自动恢复，适合先确认设备兼容性。"
        }
        return statusRow(MacAssistantUI.caption(changingDisplay ? "正在切换显示器…" : message, size: 12))
    }

    func loadControls(profile: DisplayProfile, display: DisplaySnapshot) {
        closeDisplaySwitch.state = disconnect.desiredCloseEnabled(profile: profile) ? .on : .off
        closeDisplaySwitch.isEnabled = !changingDisplay && display.runtimeDisplayID != 0 && disconnect.backendAvailability.available
        if let reason = disconnect.backendAvailability.reason, !disconnect.backendAvailability.available {
            closeDisplaySwitch.setAccessibilityHelp(reason)
        }
        displayAutoReconnectSwitch.state = profile.disconnect.autoReconnect ? .on : .off
        displayReconnectDelayControl.value = max(5, profile.disconnect.autoReconnectDelaySeconds)
        displayConfirmCloseSwitch.state = profile.disconnect.confirmBeforeDisconnect ? .on : .off
        displayExternalOnlySwitch.state = profile.disconnect.externalOnly ? .on : .off
    }

    @discardableResult
    func saveSelectedProfile(reload: Bool = true) -> DisplayProfile? {
        guard !isReloadingUI, scannedDisplays.indices.contains(selectedDisplayIndex) else {
            return nil
        }
        let display = scannedDisplays[selectedDisplayIndex]
        let existing = existingProfile(for: display) ?? makeProfile(for: display)
        let closeEnabled = closeDisplaySwitch.state == .on
        var colorLock = existing.colorLock
        colorLock.enabled = false

        let updated = DisplayProfile(
            id: existing.id,
            enabled: closeEnabled,
            name: suggestedProfileName(for: display),
            matchMode: .strict,
            match: matchRule(for: display),
            colorLock: colorLock,
            disconnect: DisconnectConfig(
                enabled: closeEnabled,
                allowSoftDisconnect: closeEnabled,
                autoReconnect: displayAutoReconnectSwitch.state == .on,
                autoReconnectDelaySeconds: displayReconnectDelayControl.value,
                externalOnly: displayExternalOnlySwitch.state == .on,
                confirmBeforeDisconnect: displayConfirmCloseSwitch.state == .on
            ),
            automationEnabled: false
        )

        if let index = profiles.firstIndex(where: { $0.id == updated.id }) {
            profiles[index] = updated
        } else {
            profiles.append(updated)
        }
        store.profiles = profiles
        onSave()
        if reload {
            reloadSelectedDisplay()
        }
        return updated
    }

    private func setCloseSwitch(_ isOn: Bool) {
        isReloadingUI = true
        closeDisplaySwitch.state = isOn ? .on : .off
        isReloadingUI = false
    }

    func handleCloseDisplayChanged() {
        guard !changingDisplay, scannedDisplays.indices.contains(selectedDisplayIndex) else {
            return
        }

        let selectedDisplay = scannedDisplays[selectedDisplayIndex]

        guard let profile = saveSelectedProfile(reload: false) else {
            return
        }

        let closing = closeDisplaySwitch.state == .on
        if closing, profile.disconnect.confirmBeforeDisconnect,
           !confirmCloseDisplay(profile: profile, display: selectedDisplay) {
            setCloseSwitch(false)
            _ = saveSelectedProfile(reload: false)
            reloadSelectedDisplay()
            return
        }
        if !closing { recovery.cancelCountdown(profileId: profile.id) }
        setDisplayBusy(true)
        statuses.set(closing ? .disconnecting : .reconnecting, profileId: profile.id)
        disconnect.operationQueue.async { [self, disconnect, store, profiles] in
            let result = Result { () throws -> DisplaySnapshot in
                if closing {
                    return try disconnect.disconnect(profile: profile, allProfiles: profiles) { display in
                        guard profile.disconnect.autoReconnect else { return }
                        store.addPendingReconnect(PendingReconnect(profileId: profile.id, displaySnapshot: display,
                            reason: "user_requested_disconnect", autoReconnect: true))
                    }
                }
                try disconnect.reconnect(profile: profile, fallbackDisplay: selectedDisplay)
                return selectedDisplay
            }
            DispatchQueue.main.async {
                self.finishDisplayChange(profile: profile, closing: closing, result: result)
            }
        }
    }

    private func setDisplayBusy(_ busy: Bool) {
        changingDisplay = busy
        closeDisplaySwitch.isEnabled = !busy && disconnect.backendAvailability.available
        closeDisplaySwitch.toolTip = busy ? "正在切换显示器…" : nil
        if selectedSettingsPage == .displays { reloadSelectedDisplay() }
    }

    private func finishDisplayChange(profile: DisplayProfile, closing: Bool, result: Result<DisplaySnapshot, Error>) {
        switch result {
        case .success(let display):
            if closing {
                store.rememberDisplays([display])
                if profile.disconnect.autoReconnect {
                    recovery.beginCountdown(profile: profile, display: display)
                } else {
                    statuses.set(.disconnected, profileId: profile.id, message: "已断开")
                }
            } else {
                statuses.set(.detected, profileId: profile.id, message: "已打开")
            }
        case .failure(let error):
            if closing {
                store.clearPendingReconnect(profileId: profile.id)
                if !shouldPreserveDesiredClose(after: error),
                   var current = store.profiles.first(where: { $0.id == profile.id }) {
                    current.enabled = false
                    current.disconnect.enabled = false
                    current.disconnect.allowSoftDisconnect = false
                    store.updateProfile(current)
                    profiles = store.profiles
                }
            }
            statuses.set(closing ? .detected : .reconnectFailed, profileId: profile.id, message: error.localizedDescription)
            AppLogger.shared.error("\(profile.name) 切换显示器失败：\(error.localizedDescription)")
            showAlert(title: closing ? "无法关闭显示器" : "无法打开显示器", message: error.localizedDescription)
        }
        setDisplayBusy(false)
        onSave()
        refreshDisplaysAfterStateChange()
    }

    private func confirmCloseDisplay(profile: DisplayProfile, display: DisplaySnapshot) -> Bool {
        let alert = NSAlert()
        alert.messageText = "关闭 \(suggestedProfileName(for: display))？"
        let recoveryText = profile.disconnect.autoReconnect
            ? "会在 \(profile.disconnect.autoReconnectDelaySeconds) 秒后自动尝试恢复。"
            : "未开启自动恢复，需要手动重新打开。"
        alert.informativeText = "屏幕可能会短暂黑屏。Mac助手会检查至少保留一台可用显示器；\(recoveryText)"
        alert.alertStyle = .warning
        alert.addSafeConfirmation("关闭显示器")
        return alert.runModal() == .alertSecondButtonReturn
    }

    @objc private func testCloseSelectedDisplay() {
        guard !changingDisplay, let (display, profile) = selectedDisplayAndProfile() else {
            return
        }
        let alert = NSAlert()
        alert.messageText = "测试关闭 \(suggestedProfileName(for: display))？"
        alert.informativeText = "会短暂关闭当前显示器，并在 10 秒后自动尝试恢复。请确认还有其他可用显示器。"
        alert.alertStyle = .warning
        alert.addSafeConfirmation("开始测试")
        guard alert.runModal() == .alertSecondButtonReturn else { return }

        let testProfile = DisplayProfile(
            id: profile.id,
            enabled: true,
            name: profile.name,
            matchMode: profile.matchMode,
            match: profile.match,
            colorLock: profile.colorLock,
            disconnect: DisconnectConfig(
                enabled: true,
                allowSoftDisconnect: true,
                autoReconnect: true,
                autoReconnectDelaySeconds: 10,
                externalOnly: false,
                confirmBeforeDisconnect: false
            ),
            automationEnabled: false
        )

        setDisplayBusy(true)
        disconnect.operationQueue.async { [self, disconnect, profiles] in
            let result = Result { try disconnect.disconnect(profile: testProfile, allProfiles: profiles) }
            DispatchQueue.main.async {
                self.setDisplayBusy(false)
                switch result {
                case .success(let closedDisplay):
                    self.recovery.beginCountdown(profile: testProfile, display: closedDisplay)
                case .failure(let error):
                    self.showAlert(title: "无法测试关闭显示器", message: error.localizedDescription)
                }
                self.refreshDisplaysAfterStateChange()
            }
        }
    }

    private func shouldPreserveDesiredClose(after error: Error) -> Bool {
        guard let disconnectError = error as? SoftDisconnectError else {
            return false
        }
        switch disconnectError {
        case .notEnoughActiveDisplays, .allDisplaysWouldBeClosed:
            return true
        default:
            return false
        }
    }

    func existingProfile(for display: DisplaySnapshot) -> DisplayProfile? {
        profiles.first { detector.matchScore(display: display, profile: $0).matches }
    }

    func makeProfile(for display: DisplaySnapshot) -> DisplayProfile {
        DisplayProfile(
            id: profileId(for: display),
            enabled: false,
            name: suggestedProfileName(for: display),
            matchMode: .strict,
            match: matchRule(for: display),
            colorLock: .p3Default,
            disconnect: DisconnectConfig.defaultValue.disabled(),
            automationEnabled: false
        )
    }

    private func matchRule(for display: DisplaySnapshot) -> DisplayMatchRule {
        DisplayMatchRule(
            displayName: display.displayName,
            edidUUID: display.edidUUID,
            vendorId: display.vendorId,
            modelId: display.modelId,
            serialNumber: display.serialNumber == "0" ? "" : display.serialNumber,
            manufacturer: display.manufacturer,
            alphanumericSerial: display.alphanumericSerial,
            ioLocation: display.ioLocation,
            matchThreshold: 80
        )
    }

    private func profileId(for display: DisplaySnapshot) -> String {
        let raw: String
        if !display.edidUUID.isEmpty {
            raw = display.edidUUID
        } else if !display.alphanumericSerial.isEmpty {
            raw = display.alphanumericSerial
        } else if display.serialNumber != "0", !display.vendorId.isEmpty, !display.modelId.isEmpty, !display.serialNumber.isEmpty {
            raw = "\(display.vendorId)-\(display.modelId)-\(display.serialNumber)"
        } else if !display.ioLocation.isEmpty {
            raw = display.ioLocation
        } else {
            raw = "\(display.displayName)-\(display.isBuiltIn ? "built-in" : "external")"
        }
        let safe = raw.lowercased().map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        return "display-\(String(safe))"
    }

    func suggestedProfileName(for display: DisplaySnapshot) -> String {
        if display.isBuiltIn {
            return "MacBook 内置显示器"
        }
        return display.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "外接显示器" : display.displayName
    }

    func normalizedDetail(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "--" : trimmed
    }

    func runtimeStatusText(profile: DisplayProfile, display: DisplaySnapshot) -> String {
        let wantsClosed = disconnect.desiredCloseEnabled(profile: profile)
        if !display.isActive {
            return wantsClosed ? "已按设置关闭" : "已关闭/离线"
        }
        if wantsClosed && !disconnect.canSafelyClose(display: display) {
            return "安全兜底打开，接入其他显示器后会按设置关闭"
        }
        if wantsClosed {
            return "等待按设置关闭"
        }
        let status = statuses.status(for: profile.id)
        if status.status == .unknown {
            return "正常运行"
        }
        return status.message.isEmpty ? status.status.rawValue : "\(status.status.rawValue)：\(status.message)"
    }

    func currentDisplayModeDescription(display: DisplaySnapshot) -> String {
        guard display.runtimeDisplayID != 0,
              let mode = CGDisplayCopyDisplayMode(display.runtimeDisplayID) else {
            return "--"
        }
        return displayModeTitle(mode: mode, current: false)
    }

    private func canUseDisplayModes(display: DisplaySnapshot) -> Bool {
        display.isActive && display.runtimeDisplayID != 0
    }

    private func resolutionAvailabilityMessage(display: DisplaySnapshot) -> String {
        if !display.isActive {
            return "显示器当前不在线，无法切换分辨率。"
        }
        if display.runtimeDisplayID == 0 {
            return "没有拿到系统显示器 ID，无法枚举分辨率。"
        }
        if displayModeOptions.isEmpty {
            return "系统没有返回可用桌面显示模式。"
        }
        let hidpiCount = displayModeOptions.filter(\.isHiDPI).count
        return "共 \(displayModeOptions.count) 个可用模式，其中 \(hidpiCount) 个 HiDPI 模式。切换后 macOS 可能会短暂黑屏。"
    }

    func displayModeOptions(for display: DisplaySnapshot) -> [DisplayModeOption] {
        guard canUseDisplayModes(display: display) else {
            return []
        }
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(display.runtimeDisplayID, options) as? [CGDisplayMode] else {
            return []
        }
        let currentMode = CGDisplayCopyDisplayMode(display.runtimeDisplayID)
        var seen = Set<String>()

        return modes
            .filter { $0.isUsableForDesktopGUI() }
            .compactMap { mode -> DisplayModeOption? in
                let key = displayModeKey(mode)
                guard seen.insert(key).inserted else {
                    return nil
                }
                let current = currentMode.map { displayModeKey($0) == key } ?? false
                return DisplayModeOption(
                    mode: mode,
                    title: displayModeTitle(mode: mode, current: current),
                    isCurrent: current,
                    isHiDPI: isHiDPIMode(mode)
                )
            }
            .sorted { lhs, rhs in
                let lhsArea = lhs.mode.width * lhs.mode.height
                let rhsArea = rhs.mode.width * rhs.mode.height
                if lhsArea != rhsArea {
                    return lhsArea > rhsArea
                }
                if lhs.isHiDPI != rhs.isHiDPI {
                    return lhs.isHiDPI
                }
                return lhs.mode.refreshRate > rhs.mode.refreshRate
            }
    }

    private func displayModeKey(_ mode: CGDisplayMode) -> String {
        let refresh = Int((mode.refreshRate * 100).rounded())
        return "\(mode.width)x\(mode.height)@\(mode.pixelWidth)x\(mode.pixelHeight)@\(refresh)"
    }

    private func displayModeTitle(mode: CGDisplayMode, current: Bool) -> String {
        let logical = "\(mode.width) x \(mode.height)"
        let pixel = "\(mode.pixelWidth) x \(mode.pixelHeight)"
        let refresh = mode.refreshRate > 0 ? " @ \(formatRefreshRate(mode.refreshRate))Hz" : ""
        let hidpi = isHiDPIMode(mode) ? " HiDPI" : ""
        let currentText = current ? " 当前" : ""
        return "\(logical)\(refresh)\(hidpi) (\(pixel))\(currentText)"
    }

    private func isHiDPIMode(_ mode: CGDisplayMode) -> Bool {
        mode.pixelWidth > mode.width || mode.pixelHeight > mode.height
    }

    private func formatRefreshRate(_ refreshRate: Double) -> String {
        let rounded = refreshRate.rounded()
        if abs(refreshRate - rounded) < 0.01 {
            return "\(Int(rounded))"
        }
        return String(format: "%.2f", refreshRate)
    }

    private func canUseDDC(display: DisplaySnapshot) -> Bool {
        !display.isBuiltIn && display.isActive && !display.edidUUID.isEmpty
    }

    private func ddcAvailabilityMessage(display: DisplaySnapshot) -> String {
        if display.isBuiltIn {
            return "内置显示屏不支持 DDC/CI 快捷控制。"
        }
        if !display.isActive {
            return "显示器当前不在线，无法读取或写入 DDC。"
        }
        if display.edidUUID.isEmpty {
            return "没有读取到 EDID UUID，无法定位 DDC 目标显示器。"
        }
        return "拖动滑块时会实时写入对应 VCP 值，方便预览；如果显示器不支持该 VCP，会在这里显示错误。"
    }

    private func selectedDisplayAndProfile() -> (DisplaySnapshot, DisplayProfile)? {
        guard scannedDisplays.indices.contains(selectedDisplayIndex) else {
            return nil
        }
        let display = scannedDisplays[selectedDisplayIndex]
        return (display, existingProfile(for: display) ?? makeProfile(for: display))
    }

    private func diagnosticText(display: DisplaySnapshot, profile: DisplayProfile) -> String {
        [
            "名称: \(suggestedProfileName(for: display))",
            "类型: \(display.isBuiltIn ? "内置显示屏" : "外接显示器")",
            "连接状态: \(display.isActive ? "在线" : "已关闭/离线")",
            "系统 ID: \(display.runtimeDisplayID == 0 ? "未知" : "\(display.runtimeDisplayID)")",
            "EDID UUID: \(normalizedDetail(display.edidUUID))",
            "厂商 ID: \(normalizedDetail(display.vendorId))",
            "型号 ID: \(normalizedDetail(display.modelId))",
            "序列号: \(normalizedDetail(display.serialNumber == "0" ? "" : display.serialNumber))",
            "厂商: \(normalizedDetail(display.manufacturer))",
            "字母序列号: \(normalizedDetail(display.alphanumericSerial))",
            "IO 位置: \(normalizedDetail(display.ioLocation))",
            "运行状态: \(runtimeStatusText(profile: profile, display: display))"
        ].joined(separator: "\n")
    }

    private func setDDCStatus(_ message: String, isError: Bool = false) {
        ddcStatusLabel?.stringValue = message
        ddcStatusLabel?.textColor = isError ? NSColor.systemRed : NSColor.secondaryLabelColor
    }

    private func updateDDCValueLabel(_ value: Int, setting: DDCQuickSetting) {
        ddcValueLabels[setting]?.stringValue = "\(value)"
        ddcValueLabels[setting]?.textColor = .labelColor
    }

    private func applyDDCValue(_ value: Int, setting: DDCQuickSetting) {
        ddcSliders[setting]?.integerValue = value
        updateDDCValueLabel(value, setting: setting)
    }

    private func readDDCValue(setting: DDCQuickSetting, display: DisplaySnapshot, probe: Bool = false) {
        guard pendingDDCWriteValues[setting] == nil else { return }
        let requestID = UUID()
        ddcReadRequestIDs[setting] = requestID
        setDDCStatus(probe ? "正在检测 DDC 能力…" : "正在读取\(setting.title)…")
        ddcQueue.async { [ddc, weak self] in
            let result = Result {
                try probe ? ddc.probe(display: display) : ddc.readVCP(display: display, code: setting.vcpCode)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ddcReadRequestIDs[setting] == requestID else { return }
                self.ddcReadRequestIDs[setting] = nil
                guard self.isSelectedDDCTarget(display) else { return }
                switch result {
                case .success(let value):
                    self.applyDDCValue(value, setting: setting)
                    self.setDDCStatus(probe ? "DDC 可用，已读取亮度：\(value)。" : "已读取 \(setting.title)：\(value)")
                case .failure(let error):
                    let action = probe ? "DDC 检测" : "\(setting.title) 读取"
                    self.setDDCStatus("\(action)失败：\(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    private func writeDDCValue(setting: DDCQuickSetting, display: DisplaySnapshot, value: Int) {
        let clampedValue = min(max(value, 0), 100)
        updateDDCValueLabel(clampedValue, setting: setting)
        ddcReadRequestIDs[setting] = nil
        pendingDDCWriteValues[setting] = clampedValue
        scheduleDDCWriteIfNeeded(setting: setting, display: display)
    }

    private func scheduleDDCWriteIfNeeded(setting: DDCQuickSetting, display: DisplaySnapshot) {
        guard pendingDDCWriteWorkItems[setting] == nil,
              !ddcWriteInFlight.contains(setting),
              pendingDDCWriteValues[setting] != nil else {
            return
        }

        let lastWriteTime = ddcLastWriteTimes[setting] ?? .distantPast
        let elapsed = Date().timeIntervalSince(lastWriteTime)
        let delay = max(0, ddcWriteThrottleInterval - elapsed)

        var workItem: DispatchWorkItem!
        workItem = DispatchWorkItem { [weak self] in
            guard let self, !workItem.isCancelled else { return }
            self.pendingDDCWriteWorkItems[setting] = nil
            self.startPendingDDCWrite(setting: setting, display: display)
        }
        pendingDDCWriteWorkItems[setting] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    @objc private func probeSelectedDDC() {
        guard let (display, _) = selectedDisplayAndProfile() else {
            return
        }
        readDDCValue(setting: .brightness, display: display, probe: true)
    }

    private func startPendingDDCWrite(setting: DDCQuickSetting, display: DisplaySnapshot) {
        guard let value = pendingDDCWriteValues.removeValue(forKey: setting),
              isSelectedDDCTarget(display) else {
            return
        }

        ddcWriteInFlight.insert(setting)
        let requestID = UUID()
        ddcWriteRequestIDs[setting] = requestID

        ddcQueue.async { [weak self] in
            let result = Result {
                try self?.ddc.writeVCP(display: display, code: setting.vcpCode, value: value)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.ddcWriteRequestIDs[setting] == requestID else {
                    return
                }

                self.ddcWriteInFlight.remove(setting)
                self.ddcLastWriteTimes[setting] = Date()

                if self.isSelectedDDCTarget(display) {
                    switch result {
                    case .success:
                        self.updateDDCValueLabel(value, setting: setting)
                        self.setDDCStatus("已写入 \(setting.title)：\(value)")
                    case .failure(let error):
                        self.setDDCStatus("\(setting.title) 写入失败：\(error.localizedDescription)", isError: true)
                    }

                    if self.pendingDDCWriteValues[setting] != nil {
                        self.scheduleDDCWriteIfNeeded(setting: setting, display: display)
                    } else {
                        self.ddcWriteRequestIDs[setting] = nil
                    }
                } else {
                    self.ddcWriteRequestIDs[setting] = nil
                }
            }
        }
    }

    func cancelPendingDDCWrites() {
        pendingDDCWriteWorkItems.values.forEach { $0.cancel() }
        pendingDDCWriteWorkItems.removeAll()
        ddcReadRequestIDs.removeAll()
        ddcWriteRequestIDs.removeAll()
        pendingDDCWriteValues.removeAll()
        ddcWriteInFlight.removeAll()
    }

    private func isSelectedDDCTarget(_ display: DisplaySnapshot) -> Bool {
        guard let (selectedDisplay, _) = selectedDisplayAndProfile() else {
            return false
        }
        return selectedDisplay.hasSameStableIdentity(as: display)
    }

    private func setResolutionStatus(_ message: String, isError: Bool = false) {
        resolutionStatusLabel?.stringValue = message
        resolutionStatusLabel?.textColor = isError ? NSColor.systemRed : NSColor.secondaryLabelColor
    }

    private func displayModeConfirmationMessage(remainingSeconds: Int, confirmation: PendingDisplayModeConfirmation) -> String {
        """
        已切换到：\(confirmation.appliedTitle)
        原模式：\(confirmation.previousTitle)

        如果画面显示正常，请点击“保留”。\(remainingSeconds) 秒后未确认将自动恢复原模式。
        """
    }

    private func beginDisplayModeConfirmation(_ confirmation: PendingDisplayModeConfirmation) {
        pendingDisplayModeConfirmation = confirmation
        displayModeConfirmationTimer?.invalidate()
        displayModeConfirmationTimer = nil

        guard let window else {
            restorePendingDisplayMode(reason: "无法显示确认窗口")
            return
        }

        let alert = NSAlert()
        alert.messageText = "保留这个显示模式？"
        alert.informativeText = displayModeConfirmationMessage(remainingSeconds: 15, confirmation: confirmation)
        alert.alertStyle = .warning
        alert.addButton(withTitle: "保留")
        alert.addButton(withTitle: "恢复")

        let deadline = ProcessInfo.processInfo.systemUptime + 15
        let timer = MainRunLoopTimer.make(timeInterval: 1, repeats: true) { [weak self, weak alert] timer in
            guard let self, let alert else {
                timer.invalidate()
                return
            }
            let remainingSeconds = Int(ceil(deadline - ProcessInfo.processInfo.systemUptime))
            if remainingSeconds <= 0 {
                timer.invalidate()
                window.endSheet(alert.window, returnCode: .alertSecondButtonReturn)
            } else {
                alert.informativeText = self.displayModeConfirmationMessage(remainingSeconds: remainingSeconds, confirmation: confirmation)
            }
        }
        displayModeConfirmationTimer = timer
        RunLoop.main.add(timer, forMode: .common)

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.displayModeConfirmationTimer?.invalidate()
            self.displayModeConfirmationTimer = nil

            if response == .alertFirstButtonReturn {
                self.pendingDisplayModeConfirmation = nil
                self.setResolutionStatus("已保留：\(confirmation.appliedTitle)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.refreshDisplays()
                }
            } else {
                self.restorePendingDisplayMode(reason: ProcessInfo.processInfo.systemUptime >= deadline ? "倒计时结束" : "用户选择恢复")
            }
        }
    }

    func restorePendingDisplayMode(reason: String) {
        guard let confirmation = pendingDisplayModeConfirmation else {
            return
        }
        pendingDisplayModeConfirmation = nil
        displayModeConfirmationTimer?.invalidate()
        displayModeConfirmationTimer = nil

        let error = CGDisplaySetDisplayMode(confirmation.displayID, confirmation.previousMode, nil)
        if error == .success {
            setResolutionStatus("已恢复原显示模式：\(confirmation.previousTitle)（\(reason)）")
            AppLogger.shared.info("显示模式已恢复：displayID=\(confirmation.displayID), reason=\(reason)")
        } else {
            setResolutionStatus("自动恢复显示模式失败：\(error.rawValue)。请在系统设置中手动恢复。", isError: true)
            AppLogger.shared.error("显示模式自动恢复失败：displayID=\(confirmation.displayID), reason=\(reason), error=\(error.rawValue)")
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.refreshDisplays()
        }
    }

    @objc func refreshDisplaysAction() {
        guard refreshDisplaysButton.isEnabled else { return }
        refreshDisplaysButton.isEnabled = false
        refreshDisplays()
        refreshDisplaysButton.spinOnce()
        refreshDisplaysButton.isEnabled = true
    }

    @objc func selectDisplayTab(_ sender: MacSegmentButton) {
        guard sender.tag != selectedDisplayIndex else { return }
        let direction: CGFloat = sender.tag > selectedDisplayIndex ? 1 : -1
        selectedDisplayIndex = sender.tag
        rebuildDisplayTabs()
        reloadSelectedDisplay()
        MacMotion.appear(contentStack, x: direction * 10)
    }

    @objc private func copyDisplayDetails(_ sender: MacTextButton) {
        guard let (display, profile) = selectedDisplayAndProfile() else {
            return
        }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(diagnosticText(display: display, profile: profile), forType: .string) else { return }
        sender.confirmCopy()
        setDDCStatus("显示器详情已复制到剪贴板。")
    }

    @objc private func applyDisplayMode(_ sender: MacTextButton) {
        guard let (display, _) = selectedDisplayAndProfile() else {
            return
        }
        guard pendingDisplayModeConfirmation == nil else {
            setResolutionStatus("请先在弹窗中确认保留或恢复当前显示模式。", isError: true)
            return
        }
        guard canUseDisplayModes(display: display) else {
            setResolutionStatus(resolutionAvailabilityMessage(display: display), isError: true)
            return
        }
        guard let previousMode = CGDisplayCopyDisplayMode(display.runtimeDisplayID) else {
            setResolutionStatus("无法读取当前显示模式，已取消切换以避免无法恢复。", isError: true)
            return
        }
        let index = resolutionPopup.selectedIndex
        guard displayModeOptions.indices.contains(index) else {
            setResolutionStatus("请选择一个有效的显示模式。", isError: true)
            return
        }

        let option = displayModeOptions[index]
        let previousKey = displayModeKey(previousMode)
        guard previousKey != displayModeKey(option.mode) else {
            setResolutionStatus("当前已经是所选显示模式。")
            return
        }

        let error = CGDisplaySetDisplayMode(display.runtimeDisplayID, option.mode, nil)
        guard error == .success else {
            setResolutionStatus("分辨率切换失败：\(error.rawValue)", isError: true)
            return
        }
        setResolutionStatus("已临时应用：\(option.title)。请在弹窗中确认保留。")
        AppLogger.shared.info("显示模式已临时切换：displayID=\(display.runtimeDisplayID), from=\(displayModeTitle(mode: previousMode, current: false)), to=\(option.title)")
        beginDisplayModeConfirmation(PendingDisplayModeConfirmation(
            displayID: display.runtimeDisplayID,
            previousMode: previousMode,
            previousTitle: displayModeTitle(mode: previousMode, current: false),
            appliedTitle: option.title
        ))
    }

    @objc private func readDDCQuickValue(_ sender: MacTextButton) {
        guard let setting = DDCQuickSetting(rawValue: sender.tag),
              let (display, _) = selectedDisplayAndProfile() else {
            return
        }
        guard canUseDDC(display: display) else {
            setDDCStatus(ddcAvailabilityMessage(display: display), isError: true)
            return
        }
        readDDCValue(setting: setting, display: display)
    }

    @objc private func ddcSliderChanged(_ sender: MacSliderControl) {
        guard let setting = DDCQuickSetting(rawValue: sender.tag),
              let (display, _) = selectedDisplayAndProfile() else {
            return
        }
        guard canUseDDC(display: display) else {
            setDDCStatus(ddcAvailabilityMessage(display: display), isError: true)
            return
        }
        writeDDCValue(setting: setting, display: display, value: sender.integerValue)
    }
}
