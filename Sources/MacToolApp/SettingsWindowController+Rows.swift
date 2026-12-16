import AppKit
import ApplicationServices
import CoreGraphics
import CoreServices
import Foundation
import MacToolCore
import UniformTypeIdentifiers

extension SettingsWindowController {
    func maxHistoryControl() -> NSView {
        let unit = NSTextField(labelWithString: "条")
        unit.font = .systemFont(ofSize: 13)
        unit.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [maxHistoryCountControl, unit])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    func daysControl(_ control: MacNumberControl) -> NSView {
        let unit = NSTextField(labelWithString: "天")
        unit.font = .systemFont(ofSize: 13)
        unit.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [control, unit])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    func kilobytesControl(_ control: MacNumberControl) -> NSView {
        let unit = NSTextField(labelWithString: "KB")
        unit.font = .systemFont(ofSize: 13)
        unit.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [control, unit])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    func millisecondsControl(_ control: MacNumberControl) -> NSView {
        let unit = NSTextField(labelWithString: "毫秒")
        unit.font = .systemFont(ofSize: 13)
        unit.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [control, unit])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    func secondsControl(_ control: MacNumberControl) -> NSView {
        let unit = NSTextField(labelWithString: "秒")
        unit.font = .systemFont(ofSize: 13)
        unit.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [control, unit])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    func excludedAppsControl() -> NSView {
        let add = MacIconButton(symbolName: "plus.circle")
        add.target = self
        add.action = #selector(pickExclusions)
        add.toolTip = "选择排除的应用"
        add.setAccessibilityLabel(add.toolTip)
        return NSStackView(views: [clipboardExcludedAppsField, add])
    }

    @objc private func pickExclusions() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.applicationBundle]
        guard panel.runModal() == .OK else { return }
        var ids = Set(clipboardExcludedAppsField.text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        ids.formUnion(panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier?.lowercased() })
        clipboardExcludedAppsField.text = ids.sorted().joined(separator: ", ")
        saveClipboardConfig()
    }

    func shortcutControl(enabledSwitch: MacSwitchControl, recorder: HotKeyRecorderView) -> NSView {
        let stack = NSStackView(views: [enabledSwitch, recorder])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    func section(title: String, rows: [NSView]) -> NSView {
        let box = LayerBackedView(backgroundColor: MacAssistantUI.Color.card, cornerRadius: 18)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)

        for (index, row) in rows.enumerated() {
            if index > 0 {
                let separator = MacAssistantUI.separator()
                stack.addArrangedSubview(separator)
                separator.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6)
        ])
        guard !title.isEmpty else { return box }
        let label = MacAssistantUI.title(title, size: 18, weight: .semibold)
        let group = NSStackView(views: [label, box])
        group.orientation = .vertical
        group.alignment = .leading
        group.spacing = 8
        group.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        return group
    }

    func switchRow(title: String, detail: String? = nil, control: MacSwitchControl) -> NSView {
        control.target = self
        control.action = #selector(controlChanged(_:))
        return controlRow(title: title, detail: detail, control: control)
    }

    private func popupRow(title: String, popup: MacSelectControl) -> NSView {
        popup.target = self
        popup.action = #selector(controlChanged(_:))
        return controlRow(title: title, detail: nil, control: popup)
    }

    func hintRow(_ text: String, compact: Bool = false) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: compact ? 36 : 52).isActive = true

        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = compact ? 1 : 2
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    func settingsActionButton(title: String, symbolName: String, action: GeneralSettingsAction) -> MacTextButton {
        let button = MacTextButton(title: title, symbolName: symbolName, role: action == .clearUndecryptableClipboard ? .destructive : .neutral)
        button.target = self
        button.action = #selector(generalSettingsActionPressed(_:))
        button.tag = action.rawValue
        return button
    }

    func settingsActionRow(title: String, detail: String, buttons: [MacTextButton],
                                   configureDetail: ((NSTextField) -> Void)? = nil) -> NSView {
        let stack = NSStackView(views: buttons)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return controlRow(title: title, detail: detail, control: stack, configureDetail: configureDetail)
    }

    func controlRow(title: String, detail: String? = nil, control: NSView,
                            configureDetail: ((NSTextField) -> Void)? = nil) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: detail == nil ? 52 : 74).isActive = true

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        control.translatesAutoresizingMaskIntoConstraints = false
        if let accessibleControl = control as? NSControl {
            accessibleControl.setAccessibilityLabel(title)
            if let detail {
                accessibleControl.setAccessibilityHelp(detail)
            }
        }

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.addArrangedSubview(label)
        if let detail {
            let detailLabel = MacAssistantUI.caption(detail, size: 13)
            configureDetail?(detailLabel)
            detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 510).isActive = true
            textStack.addArrangedSubview(detailLabel)
        }

        row.addSubview(textStack)
        row.addSubview(control)
        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            textStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 9),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -18)
        ])
        return row
    }
}
