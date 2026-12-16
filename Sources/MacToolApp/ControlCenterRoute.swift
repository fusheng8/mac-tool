import Foundation

enum ControlCenterRoute: String, CaseIterable, Codable {
    case overview, tools, developer, activity, clipboard, archive, finder, displays, ports, uninstall, preferences

    var title: String {
        switch self {
        case .tools: return "工具"
        case .developer: return "开发者工具"
        case .activity: return "活动"
        case .overview: return "概览"
        case .clipboard: return "剪贴板设置"
        case .archive: return "压缩与解压"
        case .finder: return "Finder 右键菜单"
        case .displays: return "显示器"
        case .ports: return "端口管理"
        case .uninstall: return "应用卸载"
        case .preferences: return "偏好设置"
        }
    }

    var symbolName: String {
        switch self {
        case .tools: return "square.grid.2x2"
        case .developer: return "chevron.left.forwardslash.chevron.right"
        case .activity: return "waveform.path.ecg"
        case .overview: return "rectangle.grid.2x2"
        case .clipboard: return "doc.on.clipboard"
        case .archive: return "archivebox"
        case .finder: return "folder"
        case .displays: return "display"
        case .ports: return "point.3.connected.trianglepath.dotted"
        case .uninstall: return "trash"
        case .preferences: return "gearshape"
        }
    }

    private var keywords: String {
        switch self {
        case .tools: return "常用工具 tools"
        case .developer: return "开发者工具 it-tools developer json base64 uuid 正则 二维码"
        case .activity: return "运行时间 活动监视器 activity uptime"
        case .overview: return "系统概览 电脑 信息 状态 本机 负载 内存 磁盘 cpu system overview load memory disk status"
        case .clipboard: return "剪切 复制 粘贴 收藏 历史 快捷键 暂停 记录 隐私 clipboard paste"
        case .archive: return "压缩 解压 归档 zip tar rar 7z archive extract compress"
        case .finder: return "右键 菜单 扩展 打开方式 终端 新建文件 复制路径 context menu"
        case .displays: return "显示 屏幕 亮度 对比度 音量 分辨率 恢复 外接 关闭 ddc display monitor hidpi"
        case .ports: return "端口 占用 进程 应用 路径 监听 网络 port pid process tcp udp localhost"
        case .uninstall: return "卸载 应用 残留 废纸篓 bundle app application uninstall trash"
        case .preferences: return "设置 通用 配置 导入 导出 备份 同步 诊断 更新 icloud 权限 授权 辅助功能 自动化 扩展 完全磁盘访问 privacy permission accessibility automation full disk files settings"
        }
    }

    static func matches(_ query: String) -> [Self] {
        if portNumber(query) != nil { return [.ports] }
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return allCases.filter { route in
            if route == .developer && !words.isEmpty && DeveloperTool.all.contains(where: { $0.matches(query) }) { return true }
            let index = "\(route.title) \(route.keywords)".lowercased()
            return words.allSatisfy { index.contains($0) }
        }
    }

    static func portNumber(_ query: String) -> Int? {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = input.hasPrefix(":") ? input.dropFirst() : input[...]
        guard digits.allSatisfy(\.isNumber), let port = UInt16(digits), port > 0 else { return nil }
        return Int(port)
    }

    static func deepLink(_ page: String) -> Self? {
        page == "port-management" ? .ports : Self(rawValue: page)
    }
}
