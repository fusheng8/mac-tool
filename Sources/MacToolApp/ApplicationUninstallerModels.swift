import AppKit
import Darwin
import Foundation

struct InstalledApplication: Identifiable, Hashable {
    enum Source: String {
        case applicationBundle = "App"
        case homebrewCask = "Homebrew"
    }

    let id: String
    let displayName: String
    let bundleID: String
    let version: String?
    let path: URL
    let source: Source
    let homebrewCask: String?
    let sizeBytes: Int64
    let lastUsedDate: Date?
    let requiresAdmin: Bool
    let protectedReason: String?
    let officialUninstallerVendor: String?
    let isRunning: Bool

    var canUninstall: Bool {
        protectedReason == nil && officialUninstallerVendor == nil
    }
}

struct ApplicationUninstallPlan {
    let id: UUID
    let application: InstalledApplication
    let items: [ApplicationUninstallItem]
    let warnings: [String]
    let blockedReason: String?
    let estimatedRecoverableBytes: Int64
    let estimatedReviewOnlyBytes: Int64

    var keepsSharedData = false
    var zap = false

    var isBlocked: Bool { blockedReason != nil }

    var trashItems: [ApplicationUninstallItem] {
        items.filter { $0.action == .moveToTrash }
    }

    var reviewOnlyItems: [ApplicationUninstallItem] {
        items.filter { $0.action == .reviewOnly }
    }

    var commandItems: [ApplicationUninstallItem] {
        items.filter { $0.action == .command }
    }
}

struct ApplicationUninstallItem: Identifiable, Hashable {
    enum Category: String {
        case applicationBundle = "应用本体"
        case userSupport = "应用支持"
        case cache = "缓存"
        case logs = "日志"
        case preferences = "偏好设置"
        case container = "容器"
        case webData = "Web 数据"
        case launchAgent = "启动代理"
        case appExtension = "扩展数据"
        case diagnosticReport = "诊断报告"
        case systemReview = "系统级残留"
        case receipt = "安装收据"
        case sharedData = "共享数据"
        case homebrew = "Homebrew"
        case launchServices = "LaunchServices"
        case loginItem = "登录项"
        case runningProcess = "运行进程"
        case defaultsDomain = "Defaults"
        case dockEntry = "Dock"
        case warning = "提示"
    }

    enum Action: String {
        case moveToTrash = "移到废纸篓"
        case reviewOnly = "仅提示"
        case command = "执行命令"
        case skipped = "跳过"
    }

    let id: String
    let url: URL?
    let displayName: String
    let category: Category
    let action: Action
    let requiresAdmin: Bool
    let sizeBytes: Int64
    let detail: String?
}

struct ApplicationUninstallResult {
    struct ItemResult {
        let item: ApplicationUninstallItem
        let success: Bool
        let message: String
    }

    let plan: ApplicationUninstallPlan
    let itemResults: [ItemResult]
    let warnings: [String]
    let recoveredBytes: Int64

    var succeeded: Bool {
        itemResults.allSatisfy(\.success)
    }
}

struct ApplicationUninstallAuditEntry: Identifiable, Decodable {
    let id = UUID()
    let time: String?
    let runID: String?
    let batchID: String?
    let mode: String?
    let status: String?
    let app: String?
    let bundleID: String?
    let appPath: String?
    let path: String?
    let message: String?
    let itemCategory: String?
    let itemAction: String?
    let itemDisplayName: String?
    let itemSizeBytes: Int64?
    let trashPath: String?
    let trashIdentity: String?

    enum CodingKeys: String, CodingKey {
        case time
        case runID
        case batchID
        case mode
        case status
        case app
        case bundleID
        case appPath
        case path
        case message
        case itemCategory
        case itemAction
        case itemDisplayName
        case itemSizeBytes, trashPath, trashIdentity
    }
}

enum ApplicationUninstallerError: LocalizedError {
    case blocked(String)
    case invalidPath(String)
    case trashUnavailable(String)
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .blocked(let reason):
            return reason
        case .invalidPath(let path):
            return "路径不安全，已拒绝处理：\(path)"
        case .trashUnavailable(let path):
            return "无法移到废纸篓，已拒绝永久删除：\(path)"
        case .commandFailed(let message):
            return message
        }
    }
}
