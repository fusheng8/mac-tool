import AppKit
import Darwin
import Foundation

extension ApplicationUninstaller {
    private struct PackageReceiptAppCache: Codable {
        let createdAt: Date
        let paths: [String]
    }

    private struct ApplicationMetadataCache: Codable {
        let createdAt: Date
        var entries: [String: ApplicationMetadataCacheEntry]
    }

    private struct ApplicationMetadataCacheEntry: Codable {
        let path: String
        let identity: String
        let contentModificationDate: Date?
        let displayName: String
        let bundleID: String
        let version: String?
        let source: String
        let homebrewCask: String?
        let sizeBytes: Int64
        let lastUsedDate: Date?
        let requiresAdmin: Bool
        let protectedReason: String?
        let officialUninstallerVendor: String?
    }

    func scanApplications() -> [InstalledApplication] {
        var candidates: [URL] = []
        let deadline = Date().addingTimeInterval(environment.scanTimeout)
        for directory in applicationSearchDirectories() {
            guard Date() < deadline else { break }
            candidates.append(contentsOf: appBundles(in: directory, maxDepth: 3, deadline: deadline))
        }
        if Date() < deadline {
            candidates.append(contentsOf: packageReceiptAppPaths(deadline: deadline))
        }

        var byIdentity: [String: URL] = [:]
        for candidate in candidates {
            let normalized = candidate.standardizedFileURL
            guard fileManager.fileExists(atPath: normalized.path) else { continue }
            guard !shouldSkipAppPath(normalized) else { continue }
            byIdentity[pathIdentity(normalized)] = normalized
        }

        let candidatePaths = Set(byIdentity.values.map { $0.standardizedFileURL.path })
        var metadataCache = readApplicationMetadataCache()
        var metadataCacheChanged = false
        let apps = byIdentity.values.compactMap {
            resolveApplication($0, cache: &metadataCache, cacheChanged: &metadataCacheChanged)
        }
        if metadataCacheChanged {
            writeApplicationMetadataCache(metadataCache, validPaths: candidatePaths)
        }
        return dedupeApplications(apps)
            .sorted { lhs, rhs in
                lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
    }

    func applicationSearchDirectories() -> [URL] {
        var directories = environment.applicationDirectories
        if let volumeNames = try? fileManager.contentsOfDirectory(atPath: environment.volumesDirectory.path) {
            for volumeName in volumeNames {
                let volumeApplications = environment.volumesDirectory
                    .appendingPathComponent(volumeName, isDirectory: true)
                    .appendingPathComponent("Applications", isDirectory: true)
                if isReadableDirectory(volumeApplications),
                   !directories.contains(where: { sameFile($0, volumeApplications) }) {
                    directories.append(volumeApplications)
                }
            }
        }
        return directories.filter(isReadableDirectory)
    }

    func appBundles(in directory: URL, maxDepth: Int, deadline: Date) -> [URL] {
        guard isReadableDirectory(directory),
              let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles],
                errorHandler: nil
              ) else {
            return []
        }

        var urls: [URL] = []
        let rootDepth = directory.pathComponents.count
        for case let url as URL in enumerator {
            if Date() >= deadline {
                AppLogger.shared.info("应用卸载：应用扫描超时，停止继续枚举 \(directory.path)")
                break
            }
            let depth = url.pathComponents.count - rootDepth
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            if url.pathExtension == "app" {
                urls.append(url)
                enumerator.skipDescendants()
            }
        }
        return urls
    }

    private func packageReceiptAppPaths(deadline: Date) -> [URL] {
        guard environment.runExternalCommands,
              let pkgutil = firstExecutable(named: "pkgutil", in: ["/usr/sbin", "/usr/bin"]) else {
            return []
        }
        if let cached = readPackageReceiptAppPathCache() {
            return cached
        }
        let packages = (try? runner.run(executable: pkgutil, arguments: ["--pkgs"], timeout: 12))?.stdout
            .split(separator: "\n")
            .map(String.init) ?? []
        guard !packages.isEmpty else { return [] }

        var paths: Set<String> = []
        for package in packages.prefix(400) {
            guard Date() < deadline else {
                AppLogger.shared.info("应用卸载：pkg receipt 扫描超时，停止继续解析")
                break
            }
            guard let info = try? runner.run(executable: pkgutil, arguments: ["--pkg-info-plist", package], timeout: 2),
                  let data = info.stdout.data(using: .utf8),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                continue
            }
            let location = (plist["install-location"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "/"
            guard let files = try? runner.run(executable: pkgutil, arguments: ["--files", package], timeout: 2) else { continue }
            for line in files.stdout.split(separator: "\n").map(String.init) where line.hasSuffix(".app") || line.contains(".app/Contents/Info.plist") {
                let appPathPart = line.components(separatedBy: ".app").first.map { "\($0).app" } ?? line
                let appPath: String
                if appPathPart.hasPrefix("/") {
                    appPath = appPathPart
                } else {
                    appPath = URL(fileURLWithPath: location, isDirectory: true).appendingPathComponent(appPathPart).path
                }
                let appURL = URL(fileURLWithPath: appPath, isDirectory: true).standardizedFileURL
                if fileManager.fileExists(atPath: appURL.path),
                   appURL.pathExtension == "app",
                   receiptApplicationPathIsAllowlisted(appURL),
                   !shouldSkipAppPath(appURL) {
                    paths.insert(appURL.path)
                }
            }
        }
        let urls = paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        writePackageReceiptAppPathCache(urls)
        return urls
    }

    private func readPackageReceiptAppPathCache() -> [URL]? {
        guard environment.pkgReceiptCacheTTL > 0,
              let data = try? Data(contentsOf: environment.pkgReceiptCacheURL),
              let cache = try? JSONDecoder().decode(PackageReceiptAppCache.self, from: data),
              Date().timeIntervalSince(cache.createdAt) <= environment.pkgReceiptCacheTTL else {
            return nil
        }
        let urls = cache.paths
            .map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
            .filter {
                fileManager.fileExists(atPath: $0.path)
                    && $0.pathExtension == "app"
                    && receiptApplicationPathIsAllowlisted($0)
                    && !shouldSkipAppPath($0)
            }
        return urls
    }

    private func writePackageReceiptAppPathCache(_ urls: [URL]) {
        guard environment.pkgReceiptCacheTTL > 0 else { return }
        let cache = PackageReceiptAppCache(createdAt: Date(), paths: urls.map { $0.standardizedFileURL.path }.sorted())
        guard let data = try? JSONEncoder().encode(cache) else { return }
        do {
            try fileManager.createDirectory(at: environment.pkgReceiptCacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: environment.pkgReceiptCacheURL, options: .atomic)
        } catch {
            AppLogger.shared.info("应用卸载：pkg receipt 缓存写入失败 \(error.localizedDescription)")
        }
    }

    private func readApplicationMetadataCache() -> ApplicationMetadataCache {
        guard environment.appMetadataCacheTTL > 0,
              let data = try? Data(contentsOf: environment.appMetadataCacheURL),
              let cache = try? JSONDecoder().decode(ApplicationMetadataCache.self, from: data),
              Date().timeIntervalSince(cache.createdAt) <= environment.appMetadataCacheTTL else {
            return ApplicationMetadataCache(createdAt: Date(), entries: [:])
        }
        return cache
    }

    private func writeApplicationMetadataCache(_ cache: ApplicationMetadataCache, validPaths: Set<String>) {
        guard environment.appMetadataCacheTTL > 0 else { return }
        let pruned = cache.entries.filter { path, _ in
            validPaths.contains(path)
        }
        let updated = ApplicationMetadataCache(createdAt: Date(), entries: pruned)
        guard let data = try? JSONEncoder().encode(updated) else { return }
        do {
            try fileManager.createDirectory(at: environment.appMetadataCacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: environment.appMetadataCacheURL, options: .atomic)
        } catch {
            AppLogger.shared.info("应用卸载：应用元数据缓存写入失败 \(error.localizedDescription)")
        }
    }

    private func resolveApplication(
        _ url: URL,
        cache: inout ApplicationMetadataCache,
        cacheChanged: inout Bool
    ) -> InstalledApplication? {
        let normalized = url.standardizedFileURL
        let identity = pathIdentity(normalized)
        let modificationDate = resourceDate(normalized, key: .contentModificationDateKey)
        if let cached = cache.entries[normalized.path],
           cached.identity == identity,
           cached.contentModificationDate == modificationDate {
            let appName = url.deletingPathExtension().lastPathComponent
            let plist = infoPlist(at: url)
            let liveBundleID = sanitizeMetadata(plist?["CFBundleIdentifier"] as? String) ?? "unknown"
            let liveDisplayName = resolveDisplayName(appURL: url, appName: appName, plist: plist)
            let liveVersion = sanitizeMetadata(plist?["CFBundleShortVersionString"] as? String)
            let isBackgroundOnly = boolValue(plist?["LSBackgroundOnly"])
            let isOneDrive = liveBundleID.hasPrefix("com.microsoft.OneDrive")
                && (url.path == "/Applications/OneDrive.app" || url.path == environment.homeDirectory.appendingPathComponent("Applications/OneDrive.app").path)
            let protectedReason = protectionReason(bundleID: liveBundleID, appPath: url, backgroundOnly: isBackgroundOnly && !isOneDrive)
            let officialVendor = officialUninstallerVendor(bundleID: liveBundleID, appName: liveDisplayName, appPath: url)
            let cask = detectHomebrewCask(for: url)
            let source: InstalledApplication.Source = cask == nil ? .applicationBundle : .homebrewCask
            let requiresAdmin = needsAdminToRemove(url)
            return InstalledApplication(
                id: identity,
                displayName: liveDisplayName,
                bundleID: liveBundleID,
                version: liveVersion ?? cached.version,
                path: normalized,
                source: source,
                homebrewCask: cask,
                sizeBytes: cached.sizeBytes,
                lastUsedDate: cached.lastUsedDate,
                requiresAdmin: requiresAdmin,
                protectedReason: protectedReason,
                officialUninstallerVendor: officialVendor,
                isRunning: isApplicationRunning(bundleID: liveBundleID, appName: liveDisplayName, appPath: normalized)
            )
        }

        let appName = url.deletingPathExtension().lastPathComponent
        let plist = infoPlist(at: url)
        let bundleID = sanitizeMetadata(plist?["CFBundleIdentifier"] as? String) ?? "unknown"
        let displayName = resolveDisplayName(appURL: url, appName: appName, plist: plist)
        let version = sanitizeMetadata(plist?["CFBundleShortVersionString"] as? String)
        let isBackgroundOnly = boolValue(plist?["LSBackgroundOnly"])
        let isOneDrive = bundleID.hasPrefix("com.microsoft.OneDrive")
            && (url.path == "/Applications/OneDrive.app" || url.path == environment.homeDirectory.appendingPathComponent("Applications/OneDrive.app").path)
        let protectedReason = protectionReason(bundleID: bundleID, appPath: url, backgroundOnly: isBackgroundOnly && !isOneDrive)
        let officialVendor = officialUninstallerVendor(bundleID: bundleID, appName: displayName, appPath: url)
        let cask = detectHomebrewCask(for: url)
        let source: InstalledApplication.Source = cask == nil ? .applicationBundle : .homebrewCask
        let size = pathSizeBytes(url)
        let lastUsed = resourceDate(url, key: .contentAccessDateKey)
        let requiresAdmin = needsAdminToRemove(url)
        let running = isApplicationRunning(bundleID: bundleID, appName: displayName, appPath: url)
        cache.entries[normalized.path] = ApplicationMetadataCacheEntry(
            path: normalized.path,
            identity: identity,
            contentModificationDate: modificationDate,
            displayName: displayName,
            bundleID: bundleID,
            version: version,
            source: source.rawValue,
            homebrewCask: cask,
            sizeBytes: size,
            lastUsedDate: lastUsed,
            requiresAdmin: requiresAdmin,
            protectedReason: protectedReason,
            officialUninstallerVendor: officialVendor
        )
        cacheChanged = true
        return InstalledApplication(
            id: identity,
            displayName: displayName,
            bundleID: bundleID,
            version: version,
            path: url,
            source: source,
            homebrewCask: cask,
            sizeBytes: size,
            lastUsedDate: lastUsed,
            requiresAdmin: requiresAdmin,
            protectedReason: protectedReason,
            officialUninstallerVendor: officialVendor,
            isRunning: running
        )
    }

    private func dedupeApplications(_ apps: [InstalledApplication]) -> [InstalledApplication] {
        var keptByBundle: [String: InstalledApplication] = [:]
        var unknown: [InstalledApplication] = []
        for app in apps {
            guard app.bundleID != "unknown", isReverseDNSBundleID(app.bundleID) else {
                unknown.append(app)
                continue
            }
            if let existing = keptByBundle[app.bundleID] {
                if appRank(app) < appRank(existing) {
                    keptByBundle[app.bundleID] = app
                }
            } else {
                keptByBundle[app.bundleID] = app
            }
        }
        return Array(keptByBundle.values) + unknown
    }

    private func appRank(_ app: InstalledApplication) -> Int {
        let path = app.path.standardizedFileURL.path
        if path.hasPrefix("/Applications/") && path.pathDepth == 2 { return 0 }
        let homeApps = environment.homeDirectory.appendingPathComponent("Applications", isDirectory: true).path + "/"
        if path.hasPrefix(homeApps) && path.pathDepth == homeApps.pathDepth { return 1 }
        if path.hasPrefix("/Applications/") { return 2 }
        if path.hasPrefix(homeApps) { return 3 }
        return 4
    }

    private func shouldSkipAppPath(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let parent = url.deletingLastPathComponent().path
        if parent.contains(".app/") || parent.hasSuffix(".app") {
            return true
        }
        if isSymbolicLink(url),
           let target = resolvedSymlinkTarget(url),
           isCriticalSystemPath(target.standardizedFileURL.path) {
            return true
        }
        return path.isEmpty
    }

    private func resolveDisplayName(appURL: URL, appName: String, plist: [String: Any]?) -> String {
        let fileDisplayName = fileManager.displayName(atPath: appURL.path)
        let metadataName = [fileDisplayName, plist?["CFBundleDisplayName"] as? String, plist?["CFBundleName"] as? String]
            .compactMap(sanitizePathComponentName)
            .first { !$0.hasPrefix("/") && $0 != appName && $0 != "\(appName).app" }
        var displayName = metadataName ?? sanitizePathComponentName(appName) ?? appName
        if displayName.hasSuffix(".app") {
            displayName.removeLast(4)
        }
        if appName.hasPrefix(displayName), appName != displayName, appName.contains(where: \.isNumber) {
            displayName = appName
        }
        return displayName.replacingOccurrences(of: "|", with: "-")
    }

    func infoPlist(at appURL: URL) -> [String: Any]? {
        let url = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return plist
    }
}
