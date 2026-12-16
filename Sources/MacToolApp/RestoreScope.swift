import Foundation

enum RestoreScope: String, CaseIterable, Sendable {
    case keepDisplays = "保留本机显示器，恢复其余配置"
    case all = "全部配置"
    case clipboard = "剪贴板"
    case archive = "压缩与解压"
    case finder = "Finder 右键菜单"
    case displays = "显示器"

    func merge(_ incoming: AppConfig, into local: AppConfig) -> AppConfig {
        var result = local
        switch self {
        case .all: return incoming
        case .keepDisplays:
            result = incoming
            result.profiles = local.profiles
        case .clipboard: result.clipboard = incoming.clipboard
        case .archive: result.archive = incoming.archive
        case .finder: result.contextMenu = incoming.contextMenu
        case .displays: result.profiles = incoming.profiles
        }
        return result
    }

    static func difference(_ a: AppConfig, _ b: AppConfig) -> String {
        func line(_ title: String, _ changed: Bool, _ detail: String) -> String {
            title + "  ·  " + (changed ? "有变化  " + detail : "相同")
        }
        func clipboard(_ config: ClipboardConfig) -> String {
            (config.enabled ? "开" : "关") + " / \(config.retentionDays) 天"
        }
        return [
            line("显示器", a.profiles != b.profiles, "\(a.profiles.count) → \(b.profiles.count) 项"),
            line("剪贴板", a.clipboard != b.clipboard, "\(clipboard(a.clipboard)) → \(clipboard(b.clipboard))"),
            line("压缩", a.archive != b.archive, "级别 \(a.archive.defaultCompressionLevel) → \(b.archive.defaultCompressionLevel)"),
            line("Finder", a.contextMenu != b.contextMenu, "\(a.contextMenu.items.count) → \(b.contextMenu.items.count) 项")
        ].joined(separator: "\n")
    }
}
