import AppKit
import Security

enum RemovalScope: Int, CaseIterable {
    case app, caches, full
    var title: String { ["仅应用", "应用与缓存", "完整清理"][rawValue] }
}

extension ApplicationUninstallPlan {
    func selecting(_ scope: RemovalScope, excluding ids: Set<String> = [], zap: Bool = false) -> Self {
        let selected = items.compactMap { item -> ApplicationUninstallItem? in
            if item.category == .applicationBundle || item.action == .reviewOnly || item.category == .runningProcess { return item }
            if item.category == .homebrew {
                guard zap && scope == .full && !keepsSharedData, let cask = application.homebrewCask else { return item }
                return ApplicationUninstallItem(id: item.id, url: nil, displayName: "brew uninstall --cask --zap \(cask)",
                    category: item.category, action: .command, requiresAdmin: false, sizeBytes: 0,
                    detail: "Homebrew 可能额外清除共享资源，无法通过废纸篓恢复。")
            }
            guard !ids.contains(item.id) else { return nil }
            if scope == .full || (scope == .caches && [.cache, .logs, .diagnosticReport].contains(item.category)) { return item }
            return nil
        }
        return Self(id: id, application: application, items: selected, warnings: warnings, blockedReason: blockedReason,
                    estimatedRecoverableBytes: selected.filter { $0.action == .moveToTrash }.reduce(0) { $0 + $1.sizeBytes },
                    estimatedReviewOnlyBytes: estimatedReviewOnlyBytes, keepsSharedData: keepsSharedData,
                    zap: zap && scope == .full && !keepsSharedData)
    }
}

extension ApplicationUninstaller {
    func embeddedIDs(_ url: URL) -> Set<String> {
        var result = Set<String>()
        for root in ["PlugIns", "XPCServices", "Library/LoginItems", "Helpers", "Frameworks"] {
            let directory = url.appendingPathComponent("Contents/" + root)
            for child in contents(of: directory, matching: { ["app", "appex", "xpc", "framework"].contains($0.pathExtension) }) {
                if let id = infoPlist(at: child)?["CFBundleIdentifier"] as? String ?? Bundle(url: child)?.bundleIdentifier,
                   isReverseDNSBundleID(id) { result.insert(id) }
            }
        }
        return result
    }

    func applicationGroups(_ url: URL) -> [String] {
        guard environment.runExternalCommands else { return [] }
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let entitlements = (info as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else { return [] }
        return groups.filter { isReverseDNSBundleID($0) }
    }

    func extraCandidates(_ app: InstalledApplication) -> [(URL, String)] {
        var result: [(URL, String)] = []
        for id in embeddedIDs(app.path).sorted() {
            for path in ["Caches/" + id, "Preferences/" + id + ".plist", "Containers/" + id, "Application Support/" + id, "HTTPStorages/" + id] {
                let url = userLibrary().appendingPathComponent(path)
                if pathExists(url) { result.append((url, "内嵌组件 \(id)，可能由多个应用共用")) }
            }
        }
        for group in applicationGroups(app.path) {
            let url = userLibrary().appendingPathComponent("Group Containers/" + group)
            if pathExists(url) { result.append((url, "签名声明的 App Group，保留共享数据")) }
        }
        return result
    }

    func hasOtherCopy(_ app: InstalledApplication) -> Bool {
        guard isReverseDNSBundleID(app.bundleID) else { return false }
        if environment.useSystemTrash && NSWorkspace.shared.urlsForApplications(withBundleIdentifier: app.bundleID).contains(where: {
            pathExists($0) && !sameFile($0, app.path) && !$0.pathComponents.contains(".Trash")
        }) { return true }
        let deadline = Date().addingTimeInterval(environment.scanTimeout)
        for root in applicationSearchDirectories() {
            for other in appBundles(in: root, maxDepth: 3, deadline: deadline) where !sameFile(app.path, other) {
                if let id = infoPlist(at: other)?["CFBundleIdentifier"] as? String,
                   id.caseInsensitiveCompare(app.bundleID) == .orderedSame { return true }
            }
        }
        return Date() >= deadline
    }

    // No installed owner is only a hint. Never feed this list into execute().
    func orphanCandidates(installed: [InstalledApplication]) -> [URL] {
        var known = Set(installed.map { $0.bundleID.lowercased() })
        // The application list collapses duplicate bundle identifiers. Other copies may embed different helpers.
        let deadline = Date().addingTimeInterval(environment.scanTimeout)
        var paths = Set(installed.map { $0.path.standardizedFileURL })
        for directory in applicationSearchDirectories() {
            paths.formUnion(appBundles(in: directory, maxDepth: 3, deadline: deadline))
        }
        for url in paths {
            if let id = infoPlist(at: url)?["CFBundleIdentifier"] as? String { known.insert(id.lowercased()) }
            known.formUnion(embeddedIDs(url).map { $0.lowercased() })
        }
        if Date() >= deadline { return [] }
        if environment.useSystemTrash {
            known.formUnion(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
        }
        var candidates: [URL] = []
        for base in ["Caches", "HTTPStorages", "Preferences", "Saved Application State", "Logs", "Application Support", "Containers"] {
            let directory = userLibrary().appendingPathComponent(base)
            guard !isSymbolicLink(directory) else { continue }
            for url in contents(of: directory, matching: { _ in true }) {
                let id = (["plist", "savedState", "binarycookies"].contains(url.pathExtension) ? url.deletingPathExtension() : url).lastPathComponent.lowercased()
                guard isReverseDNSBundleID(id), id.split(separator: ".").count >= 3, !id.hasPrefix("com.apple."),
                      !id.hasPrefix("group."), !isSymbolicLink(url),
                      !shouldProtectUserPath(url, bundleID: id, appName: nil),
                      !known.contains(where: { nameStartsWithBundleBoundary(id, $0) || nameStartsWithBundleBoundary($0, id) }) else { continue }
                if environment.useSystemTrash, NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil { continue }
                candidates.append(url)
            }
        }
        return candidates.sorted { $0.path < $1.path }
    }

    func restore(_ entry: ApplicationUninstallAuditEntry) throws {
        guard entry.status == "trashed", let path = entry.path, let source = entry.trashPath, let identity = entry.trashIdentity else {
            throw ApplicationUninstallerError.blocked("此记录无法恢复。")
        }
        let from = URL(fileURLWithPath: source).standardizedFileURL
        let to = URL(fileURLWithPath: path).standardizedFileURL
        let parent = to.deletingLastPathComponent()
        guard from.deletingLastPathComponent().path == environment.trashDirectory.standardizedFileURL.path,
              !isSymbolicLink(environment.trashDirectory), !isSymbolicLink(from), pathExists(from),
              pathIdentity(from) == identity, identity.hasPrefix("inode:"),
              validateDeletionPath(to, allowApplicationBundle: path == entry.appPath),
              parent.resolvingSymlinksInPath().path == parent.path, isDirectory(parent), !pathExists(to), !isSymbolicLink(to) else {
            throw ApplicationUninstallerError.blocked("原位置已占用、路径已变更或废纸篓中的项目不可用。请在 Finder 中检查。")
        }
        try fileManager.moveItem(at: from, to: to)
        recordBatchAudit(batchID: UUID(uuidString: entry.batchID ?? "") ?? UUID(), mode: .commit, status: "restored", message: "已恢复 \(to.lastPathComponent)")
    }
}
