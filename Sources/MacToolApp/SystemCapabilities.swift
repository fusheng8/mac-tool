import AppKit
import CoreServices
import Foundation
import UniformTypeIdentifiers
import UserNotifications

enum MacAssistantNotifier {
    static func notify(title: String, message: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, error in
                    if let error { AppLogger.shared.error("通知权限请求失败：\(error.localizedDescription)") }
                    if granted { deliver(center: UNUserNotificationCenter.current(), title: title, message: message) }
                }
            } else if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                deliver(center: UNUserNotificationCenter.current(), title: title, message: message)
            }
        }
    }

    private static func deliver(center: UNUserNotificationCenter, title: String, message: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request) { error in
            if let error { AppLogger.shared.error("本地通知发送失败：\(error.localizedDescription)") }
        }
    }
}

enum SystemCapabilities {
    static let finderExtensionBundleIdentifier = "com.fusheng.mac-tool.FinderSyncExtension"
    static let appBundleIdentifier = "com.fusheng.mac-tool"
    static let archiveDocumentContentTypeIdentifiers = [
        "public.zip-archive",
        "public.tar-archive",
        "org.gnu.gnu-zip-archive",
        "org.gnu.gnu-tar-archive",
        "org.bzip.bzip2-archive",
        "org.bzip.bzip2-tar-archive",
        "org.tukaani.xz-archive",
        "org.tukaani.xz-tar-archive",
        "org.7-zip.7-zip-archive",
        "com.rarlab.rar-archive",
        "com.rarlab.rar-archive-v4"
    ]
    private static let legacyAppBundleIdentifiers = [
        "local.fusheng.displaycolorlock"
    ]
    private static let archiveDocumentFileExtensions = [
        "zip", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "7z", "rar"
    ]

    static func firstAvailableTool(_ names: [String]) -> URL? {
        let searchDirectories = ["/usr/bin", "/bin", "/usr/local/bin", "/opt/homebrew/bin"]
        for directory in searchDirectories {
            for name in names {
                let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: url.path) {
                    return url
                }
            }
        }
        return nil
    }

    static func toolStatus(title: String, names: [String]) -> String {
        if let url = firstAvailableTool(names) {
            return "\(title)：已安装（\(url.path)）"
        }
        return "\(title)：未找到（搜索 /usr/bin、/bin、/usr/local/bin、/opt/homebrew/bin）"
    }

    private static let pluginQueue = DispatchQueue(label: "mac-tool.finder-extension", qos: .utility)
    @MainActor private static var lastCheck: (time: TimeInterval, enabled: Bool?)?
    @MainActor private static var pendingChecks: [@MainActor (Bool?) -> Void] = []

    @MainActor
    static func finderExtensionStatus(refresh: Bool = false, completion: @escaping @MainActor (Bool?) -> Void) {
        if !refresh, let cached = lastCheck, ProcessInfo.processInfo.systemUptime - cached.time < 15 {
            completion(cached.enabled)
            return
        }
        pendingChecks.append(completion)
        guard pendingChecks.count == 1 else { return }
        pluginQueue.async {
            let result = runPluginKit(arguments: ["-m", "-A", "-i", finderExtensionBundleIdentifier])
            let enabled = result.flatMap { parseFinderStatus($0.stdoutString) }
            DispatchQueue.main.async {
                lastCheck = (ProcessInfo.processInfo.systemUptime, enabled)
                let callbacks = pendingChecks
                pendingChecks.removeAll()
                callbacks.forEach { $0(enabled) }
            }
        }
    }

    static func parseFinderStatus(_ output: String) -> Bool? {
        // A hyphen inside the bundle identifier is not a disabled marker.
        var disabled = false
        for line in output.split(whereSeparator: \.isNewline) where line.contains(finderExtensionBundleIdentifier) {
            switch line.trimmingCharacters(in: .whitespaces).first {
            case "+": return true
            case "-": disabled = true
            default: continue
            }
        }
        return disabled ? false : nil
    }

    static func registerArchiveDocumentHandlers() {
        let bundleIdentifier = appBundleIdentifier as CFString
        for contentType in archiveDocumentContentTypes() {
            LSSetDefaultRoleHandlerForContentType(contentType as CFString, .all, bundleIdentifier)
        }
        AppLogger.shared.info("压缩包默认打开方式已注册到当前应用。")
    }

    static func migrateLegacyArchiveDocumentHandlersIfNeeded() {
        let legacyBundleIdentifiers = Set(legacyAppBundleIdentifiers.map { $0.lowercased() })
        let bundleIdentifier = appBundleIdentifier as CFString
        var migratedCount = 0

        for contentType in archiveDocumentContentTypes() {
            guard let currentHandler = LSCopyDefaultRoleHandlerForContentType(contentType as CFString, .all)?
                .takeRetainedValue() as String?,
                legacyBundleIdentifiers.contains(currentHandler.lowercased()) else {
                continue
            }
            LSSetDefaultRoleHandlerForContentType(contentType as CFString, .all, bundleIdentifier)
            migratedCount += 1
        }

        if migratedCount > 0 {
            AppLogger.shared.info("已迁移旧版压缩包默认打开方式：\(migratedCount) 项。")
        }
    }

    private static func archiveDocumentContentTypes() -> Set<String> {
        var contentTypes = Set(archiveDocumentContentTypeIdentifiers)
        for fileExtension in archiveDocumentFileExtensions {
            if let type = UTType(filenameExtension: fileExtension) {
                contentTypes.insert(type.identifier)
            }
        }
        return contentTypes
    }

    static func registerBundledFinderExtensionIfAvailable() {
        let extensionURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("PlugIns", isDirectory: true)
            .appendingPathComponent("mac-tool-finder-sync.appex", isDirectory: true)
        guard FileManager.default.fileExists(atPath: extensionURL.path) else {
            return
        }

        pluginQueue.async {
            guard runPluginKit(arguments: ["-a", extensionURL.path]) != nil,
                  runPluginKit(arguments: ["-e", "use", "-i", finderExtensionBundleIdentifier]) != nil else {
                AppLogger.shared.error("Finder Sync 扩展重新注册失败。")
                return
            }
            DispatchQueue.main.async { lastCheck = nil }
            AppLogger.shared.info("Finder Sync 扩展已重新注册。")
        }
    }

    private static func runPluginKit(arguments: [String]) -> BoundedCommandRunner.Result? {
        do {
            let result = try BoundedCommandRunner().run(executableURL: URL(fileURLWithPath: "/usr/bin/pluginkit"),
                                                        arguments: arguments, timeout: 5, outputLimit: 256 * 1024)
            guard result.status == 0 else { return nil }
            return result
        } catch {
            AppLogger.shared.error("无法运行 pluginkit：\(error.localizedDescription)")
            return nil
        }
    }
}
