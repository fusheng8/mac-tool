import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

enum SpotlightActionIdentifier {
    static let domain = "com.fusheng.mac-tool.actions"
    static let portManagement = "settings.portManagement"
}

@MainActor final class SpotlightActionIndexer {
    static let shared = SpotlightActionIndexer()
    private let index = CSSearchableIndex(name: "MacAssistantActions")

    func indexActions(completion: (@MainActor @Sendable (String?) -> Void)? = nil) {
        let attributeSet = CSSearchableItemAttributeSet(contentType: .item)
        attributeSet.title = "端口管理"
        attributeSet.displayName = "Mac助手 - 端口管理"
        attributeSet.contentDescription = "查看端口占用、进程、应用和路径，并管理本机端口使用情况。"
        attributeSet.keywords = [
            "Mac助手",
            "端口管理",
            "端口",
            "端口占用",
            "进程",
            "应用",
            "路径",
            "port",
            "pid",
            "process"
        ]

        let item = CSSearchableItem(
            uniqueIdentifier: SpotlightActionIdentifier.portManagement,
            domainIdentifier: SpotlightActionIdentifier.domain,
            attributeSet: attributeSet
        )
        item.expirationDate = .distantFuture

        guard !DeveloperTool.all.isEmpty, CSSearchableIndex.isIndexingAvailable() else {
            completion?("当前无法读取工具目录或 Spotlight 索引不可用。")
            return
        }
        index.indexSearchableItems([item] + DeveloperTool.all.map { $0.searchItem }) { error in
            let message = error?.localizedDescription
            DispatchQueue.main.async { completion?(message) }
            if let error {
                AppLogger.shared.error("Spotlight 功能索引失败：\(error.localizedDescription)")
            } else {
                AppLogger.shared.info("Spotlight 功能索引已更新")
            }
        }
    }
}
