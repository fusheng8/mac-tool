import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

struct DeveloperTool: Codable, Hashable, Sendable {
    let id: String
    let name: String
    let english: String
    let category: String
    let keywords: [String]

    // Resolve beside the installed app or SwiftPM product. Generated bundle
    // accessors also embed a fallback path from the build machine.
    private final class ResourceMarker {}
    static let resourceRoot: URL = {
        if Bundle.main.bundleURL.pathExtension == "app", let resources = Bundle.main.resourceURL {
            return resources
        }
        let container = Bundle(for: ResourceMarker.self).bundleURL
        return container.pathExtension == "xctest" ? container.deletingLastPathComponent() : container
    }()
    static let directory = resourceRoot.appendingPathComponent("mac-tool_MacToolApp.bundle/DeveloperTools", isDirectory: true)
    static let all: [DeveloperTool] = {
        do {
            let text = try String(contentsOf: directory.appendingPathComponent("catalog.txt"), encoding: .utf8)
            var category = ""
            var items = [DeveloperTool]()
            for line in text.split(separator: "\n") {
                if line.hasPrefix("[") {
                    category = String(line.dropFirst().dropLast())
                    continue
                }
                let fields = line.split(separator: "|").map(String.init)
                guard fields.count == 4, !category.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                items.append(
                    Self(
                        id: fields[0], name: fields[1], english: fields[2], category: category,
                        keywords: fields[3].split(separator: " ").map(String.init)))
            }
            return items
        } catch {
            AppLogger.shared.error("开发者工具目录加载失败：\(error.localizedDescription)")
            return []
        }
    }()

    var spotlightID: String { "developer.tool." + id }
    static func spotlight(_ identifier: String) -> Self? {
        all.first { $0.spotlightID == identifier }
    }
    var searchItem: CSSearchableItem {
        let attrs = CSSearchableItemAttributeSet(contentType: .item)
        attrs.title = name
        attrs.displayName = name + " · Mac助手"
        attrs.contentDescription = english + " · 开发者工具 / " + category
        attrs.keywords = keywords + [name, english, category, id, "开发者工具", "Mac助手", "developer"]
        let item = CSSearchableItem(
            uniqueIdentifier: spotlightID,
            domainIdentifier: SpotlightActionIdentifier.domain + ".developer",
            attributeSet: attrs)
        item.expirationDate = .distantFuture
        return item
    }

    func matches(_ query: String) -> Bool {
        let text = ([name, english, category, id] + keywords).joined(separator: " ").lowercased()
        return query.lowercased().split(whereSeparator: \.isWhitespace).allSatisfy { text.contains($0) }
    }
    static func search(_ query: String, in tools: [Self] = all) -> [Self] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return tools }
        func rank(_ tool: Self) -> Int {
            let names = [tool.id, tool.name.lowercased(), tool.english.lowercased()]
            if names.contains(needle) { return 0 }
            if names.contains(where: { $0.hasPrefix(needle) }) { return 1 }
            return 2
        }
        return tools.filter { $0.matches(needle) }.sorted { rank($0) < rank($1) }
    }

    var symbol: String {
        switch category {
        case "加密": "lock.shield"
        case "转换器": "arrow.left.arrow.right"
        case "Web": "globe"
        case "图片和视频": "photo"
        case "开发": "chevron.left.forwardslash.chevron.right"
        case "网络": "network"
        case "数学": "function"
        case "测量": "stopwatch"
        case "文本": "textformat"
        default: "tablecells"
        }
    }
}
