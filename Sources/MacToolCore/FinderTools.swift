import Foundation

public enum FinderTool: String, CaseIterable, Sendable {
    case names, relative, rename, digest, convert, size
    public var title: String {
        switch self {
        case .names: return "复制名称（无扩展名）"
        case .relative: return "复制相对路径…"
        case .rename: return "批量重命名…"
        case .digest: return "计算 SHA-256"
        case .convert: return "批量转换图片…"
        case .size: return "分析占用空间"
        }
    }
    public func visible(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, urls.count <= 100 else { return false }
        switch self {
        case .convert: return urls.allSatisfy { ["png","jpg","jpeg","heic","webp","tiff","tif","bmp"].contains($0.pathExtension.lowercased()) }
        case .digest: return urls.allSatisfy { !$0.hasDirectoryPath }
        default: return true
        }
    }
}

public struct FinderShortcut: Codable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let application: String?
    public let template: String?
    public let extensions: [String]
    public var action: String { "shortcut." + id.uuidString }
    public init(name: String, application: String? = nil, template: String? = nil, extensions: [String] = []) {
        self.id = UUID()
        self.name = name
        self.application = application
        self.template = template
        self.extensions = extensions
    }
    public func visible(_ urls: [URL]) -> Bool {
        if template != nil { return urls.isEmpty || (urls.count == 1 && urls[0].hasDirectoryPath) }
        return urls.count <= 100 && (extensions.isEmpty || (!urls.isEmpty && urls.allSatisfy { extensions.contains($0.pathExtension.lowercased()) }))
    }
}
