import AppKit
import Darwin
import Foundation

final class ApplicationUninstaller: Sendable {
    struct ExecutionOptions {
        enum Mode: String {
            case commit
            case dryRun = "dry-run"
        }

        let mode: Mode
        let batchID: UUID

        var isDryRun: Bool { mode == .dryRun }

        static func commit(batchID: UUID = UUID()) -> ExecutionOptions {
            ExecutionOptions(mode: .commit, batchID: batchID)
        }

        static func dryRun(batchID: UUID = UUID()) -> ExecutionOptions {
            ExecutionOptions(mode: .dryRun, batchID: batchID)
        }
    }

    struct Environment {
        var homeDirectory: URL
        var applicationDirectories: [URL]
        var volumesDirectory: URL
        var systemLibraryDirectory: URL
        var systemApplicationsDirectory: URL
        var trashDirectory: URL
        var receiptApplicationDirectories: [URL]
        var homebrewBinaryDirectories: [URL]
        var homebrewCaskroomDirectories: [URL]
        var uninstallAuditLogURL: URL
        var pkgReceiptCacheURL: URL
        var appMetadataCacheURL: URL
        var pkgReceiptCacheTTL: TimeInterval
        var appMetadataCacheTTL: TimeInterval
        var scanTimeout: TimeInterval
        var runExternalCommands: Bool
        var useSystemTrash: Bool

        static let live = Environment(
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
            applicationDirectories: [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
                URL(fileURLWithPath: "/Library/Input Methods", isDirectory: true),
                FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library", isDirectory: true)
                    .appendingPathComponent("Input Methods", isDirectory: true)
            ],
            volumesDirectory: URL(fileURLWithPath: "/Volumes", isDirectory: true),
            systemLibraryDirectory: URL(fileURLWithPath: "/Library", isDirectory: true),
            systemApplicationsDirectory: URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            trashDirectory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true),
            receiptApplicationDirectories: [
                URL(fileURLWithPath: "/usr/local", isDirectory: true),
                URL(fileURLWithPath: "/opt", isDirectory: true)
            ],
            homebrewBinaryDirectories: [
                URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
                URL(fileURLWithPath: "/usr/local/bin", isDirectory: true)
            ],
            homebrewCaskroomDirectories: [
                URL(fileURLWithPath: "/opt/homebrew/Caskroom", isDirectory: true),
                URL(fileURLWithPath: "/usr/local/Caskroom", isDirectory: true)
            ],
            uninstallAuditLogURL: AppPaths.uninstallAuditLogURL,
            pkgReceiptCacheURL: AppPaths.applicationSupportDirectory.appendingPathComponent("pkg-receipt-apps.json"),
            appMetadataCacheURL: AppPaths.applicationSupportDirectory.appendingPathComponent("application-metadata-cache.json"),
            pkgReceiptCacheTTL: 86_400,
            appMetadataCacheTTL: 3_600,
            scanTimeout: 8,
            runExternalCommands: true,
            useSystemTrash: true
        )
    }

    struct Progress {
        let title: String
        let detail: String
    }

    struct NameVariants {
        let appName: String
        let nospace: String
        let underscore: String
        let hyphen: String
        let lowercase: String
        let lowercaseNospace: String
        let lowercaseHyphen: String
        let lowercaseUnderscore: String
        let baseName: String
        let baseLowercase: String
    }

    let files: SharedFileManager
    var fileManager: FileManager { files.manager }
    let environment: Environment
    let runner: CommandRunning

    init(
        fileManager: FileManager = .default,
        environment: Environment = .live,
        runner: CommandRunning = ProcessCommandRunner()
    ) {
        self.files = SharedFileManager(manager: fileManager)
        self.environment = environment
        self.runner = runner
    }

    func diagnosticReportPaths(for application: InstalledApplication, under root: URL) -> [URL] {
        guard isReadableDirectory(root) else { return [] }
        let names = Set([
            application.displayName,
            application.path.deletingPathExtension().lastPathComponent,
            (infoPlist(at: application.path)?["CFBundleExecutable"] as? String) ?? ""
        ].filter { !$0.isEmpty })
        return contents(of: root, matching: { url in
            let name = url.lastPathComponent
            return names.contains { name.hasPrefix("\($0)_") || name.hasPrefix("\($0)-") }
        })
    }

    func receiptPayloadPaths(bundleID: String) -> [URL] {
        guard environment.runExternalCommands, isReverseDNSBundleID(bundleID),
              let lsbom = firstExecutable(named: "lsbom", in: ["/usr/bin"]) else { return [] }
        let receipts = contents(of: URL(fileURLWithPath: "/private/var/db/receipts", isDirectory: true), matching: {
            nameStartsWithBundleBoundary($0.lastPathComponent, bundleID) && $0.pathExtension == "bom"
        })
        var paths: [URL] = []
        for receipt in receipts {
            guard let output = try? runner.run(executable: lsbom, arguments: ["-s", receipt.path], timeout: 4) else { continue }
            for raw in output.stdout.split(separator: "\n").map(String.init) {
                guard let url = sanitizeReceiptPayloadPath(raw) else {
                    AppLogger.shared.info("应用卸载：忽略不安全 BOM 路径 \(raw)")
                    continue
                }
                if receiptPayloadPathIsAllowlisted(url, bundleID: bundleID), pathExists(url) {
                    paths.append(url)
                }
            }
        }
        return paths
    }

    func sanitizeReceiptPayloadPath(_ raw: String) -> URL? {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, path.rangeOfCharacter(from: .controlCharacters) == nil else {
            return nil
        }
        while path.hasPrefix("./") {
            path.removeFirst(2)
        }
        let rawComponents = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !rawComponents.contains("..") else {
            return nil
        }
        if !path.hasPrefix("/") {
            path = "/\(path)"
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.path.hasPrefix("/"), !url.pathComponents.contains("..") else {
            return nil
        }
        guard ![
            "/", "/Applications", "/Library", "/System", "/Users",
            "/private", "/private/var", "/private/var/db", "/private/var/db/receipts",
            "/var", "/var/db", "/var/db/receipts"
        ].contains(url.path) else {
            return nil
        }
        return url
    }

    private func receiptPayloadPathIsAllowlisted(_ url: URL, bundleID: String) -> Bool {
        let path = url.path
        let base = url.lastPathComponent
        if path.hasPrefix("/Library/LaunchAgents/") || path.hasPrefix("/Library/LaunchDaemons/") {
            return base == "\(bundleID).plist" || base.hasPrefix("\(bundleID).")
        }
        if path.hasPrefix("/Library/PrivilegedHelperTools/") {
            return nameStartsWithBundleBoundary(base, bundleID)
        }
        if path.hasPrefix("/Library/Receipts/") || path.hasPrefix("/private/var/db/receipts/") {
            return base == "\(bundleID).bom" || base == "\(bundleID).plist" || base.hasPrefix("\(bundleID).")
        }
        return false
    }

    func launchPlistsReferencing(appPath: URL, under directory: URL) -> [URL] {
        contents(of: directory, matching: { plist in
            guard plist.pathExtension == "plist",
                  let data = try? Data(contentsOf: plist),
                  let text = String(data: data, encoding: .utf8) else {
                return false
            }
            return text.contains(appPath.path) || text.contains(appPath.lastPathComponent)
        })
    }

    func vendorNestedPaths(bundleID: String, appName: String, roots: [URL]) -> [URL] {
        guard let (vendor, product) = vendorProductTokens(bundleID: bundleID) else { return [] }
        let productNeedles = Set([
            product.lowercased(),
            appName.lowercased(),
            appName.replacingOccurrences(of: " ", with: "").lowercased(),
            appName.replacingOccurrences(of: " ", with: "-").lowercased()
        ].filter { $0.count >= 3 })
        var paths: [URL] = []
        for root in roots where isReadableDirectory(root) {
            for vendorDir in contents(of: root, matching: { url in
                url.lastPathComponent.lowercased().contains(vendor.lowercased())
            }) {
                paths += contents(of: vendorDir, matching: { child in
                    let lower = child.lastPathComponent.lowercased()
                    return productNeedles.contains(where: lower.contains)
                })
            }
        }
        return paths
    }

    func sharedAppPaths(bundleID: String, appName: String, root: URL) -> [URL] {
        guard isReadableDirectory(root) else { return [] }
        let variants = nameVariants(appName)
        let needles = [variants.lowercase, variants.lowercaseNospace, variants.lowercaseHyphen]
            .filter { $0.count >= 4 }
        return contents(of: root, matching: { url in
            let lower = url.lastPathComponent.lowercased()
            return needles.contains(where: lower.contains) || lower.contains(bundleID.lowercased())
        })
    }

    private func vendorProductTokens(bundleID: String) -> (String, String)? {
        guard isReverseDNSBundleID(bundleID) else { return nil }
        let parts = bundleID.split(separator: ".").map(String.init)
        guard parts.count >= 3, let product = parts.last, let vendor = parts.dropLast().last else { return nil }
        return (vendor, product)
    }

    func pathBelongsToIndependentCLI(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let independent = [
            "git", "ssh", "gnupg", "npm", "pnpm", "yarn", "cargo", "gem", "pip", "gradle", "maven", "docker",
            "claude", "opencode", "codex", "gemini"
        ]
        for name in independent {
            let roots = [
                environment.homeDirectory.appendingPathComponent(".\(name)", isDirectory: true),
                environment.homeDirectory.appendingPathComponent(".config/\(name)", isDirectory: true),
                environment.homeDirectory.appendingPathComponent(".cache/\(name)", isDirectory: true),
                environment.homeDirectory.appendingPathComponent(".local/share/\(name)", isDirectory: true),
                userLibrary().appendingPathComponent("Application Support/\(name)", isDirectory: true)
            ]
            if roots.contains(where: { isSameOrDescendant(standardized, of: $0) }) {
                return true
            }
        }
        return false
    }

    func jetBrainsProductPrefixes(appName: String, bundleID: String) -> [String] {
        let lowerValues = "\(appName) \(bundleID)".lowercased()
        let mapping: [(String, String)] = [
            ("intellij", "IntelliJIdea"),
            ("pycharm", "PyCharm"),
            ("webstorm", "WebStorm"),
            ("goland", "GoLand"),
            ("rubymine", "RubyMine"),
            ("phpstorm", "PhpStorm"),
            ("clion", "CLion"),
            ("datagrip", "DataGrip"),
            ("rider", "Rider"),
            ("appcode", "AppCode"),
            ("dataspell", "DataSpell"),
            ("rustrover", "RustRover"),
            ("aqua", "Aqua"),
            ("fleet", "Fleet"),
            ("mps", "MPS"),
            ("writerside", "Writerside")
        ]
        let prefixes = mapping.compactMap { lowerValues.contains($0.0) ? $0.1 : nil }
        if !prefixes.isEmpty {
            return prefixes
        }
        let fallback = appName.replacingOccurrences(of: " ", with: "")
        return fallback.count >= 4 ? [fallback] : []
    }

    func isSameOrDescendant(_ url: URL, of root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        var rootPath = root.standardizedFileURL.path
        if path == rootPath {
            return true
        }
        if !rootPath.hasSuffix("/") {
            rootPath += "/"
        }
        return path.hasPrefix(rootPath)
    }

    func nameVariants(_ appName: String) -> NameVariants {
        let nospace = appName.replacingOccurrences(of: " ", with: "")
        let underscore = appName.replacingOccurrences(of: " ", with: "_")
        let hyphen = appName.replacingOccurrences(of: " ", with: "-")
        let base = baseName(appName)
        return NameVariants(
            appName: appName,
            nospace: nospace,
            underscore: underscore,
            hyphen: hyphen,
            lowercase: appName.lowercased(),
            lowercaseNospace: nospace.lowercased(),
            lowercaseHyphen: hyphen.lowercased(),
            lowercaseUnderscore: underscore.lowercased(),
            baseName: base,
            baseLowercase: base.lowercased()
        )
    }

    func baseName(_ appName: String) -> String {
        let suffixes = [
            "Nightly", "Beta", "Alpha", "Dev", "Canary", "Preview", "Insider", "Edge",
            "Stable", "Release", "RC", "LTS", "Developer Edition", "Technology Preview"
        ]
        for suffix in suffixes {
            let marker = " \(suffix)"
            if appName.hasSuffix(marker), appName.count > marker.count + 2 {
                return String(appName.dropLast(marker.count))
            }
        }
        return appName
    }

    func isReverseDNSBundleID(_ value: String) -> Bool {
        guard value != "unknown" else { return false }
        return value.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$"#, options: .regularExpression) != nil
            && !value.contains("/")
            && !value.contains("*")
            && !value.contains("?")
            && !value.contains("[")
    }

    func nameStartsWithBundleBoundary(_ name: String, _ bundleID: String) -> Bool {
        name == bundleID
            || name == "\(bundleID).plist"
            || name == "\(bundleID).bom"
            || name.hasPrefix("\(bundleID).")
    }

    func nameHasBundleBoundary(_ name: String, _ bundleID: String) -> Bool {
        name == bundleID
            || name.hasPrefix("\(bundleID).")
            || name.contains(".\(bundleID).")
            || name.contains("-\(bundleID).")
    }

    func matchesAny(_ patterns: [String], value: String) -> Bool {
        patterns.contains { pattern in
            fnmatch(pattern, value, 0) == 0
        }
    }

    func isCommonLaunchAgentName(_ appName: String) -> Bool {
        ApplicationUninstallerRuleData.commonLaunchAgentNames.contains(appName)
    }

    func isCommonAppName(_ appName: String) -> Bool {
        isCommonLaunchAgentName(appName) || appName.count < 5
    }

    func isApplicationRunning(bundleID _: String, appName _: String, appPath: URL) -> Bool {
        !runningApplications(at: appPath).isEmpty
    }

    func runningApplications(at appPath: URL) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            app.bundleURL?.standardizedFileURL == appPath.standardizedFileURL
        }
    }

    func needsAdminToRemove(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        if !fileManager.isWritableFile(atPath: parent.path) {
            return true
        }
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        if let ownerID = attributes?[.ownerAccountID] as? NSNumber {
            return ownerID.uint32Value != getuid()
        }
        if let owner = attributes?[.ownerAccountName] as? String, owner != NSUserName() {
            return true
        }
        return false
    }

    func pathSizeBytes(_ url: URL) -> Int64 {
        guard pathExists(url) else { return 0 }
        if isDirectory(url), !isSymbolicLink(url) {
            var total: Int64 = 0
            if let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey], options: [], errorHandler: nil) {
                for case let child as URL in enumerator {
                    total += fileSize(child)
                }
            }
            return max(total, fileSize(url))
        }
        return fileSize(url)
    }

    private func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
        if let size = values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? values?.fileSize {
            return Int64(size)
        }
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    func resourceDate(_ url: URL, key: URLResourceKey) -> Date? {
        try? url.resourceValues(forKeys: [key]).allValues[key] as? Date
    }

    func userLibrary() -> URL {
        environment.homeDirectory.appendingPathComponent("Library", isDirectory: true)
    }

    func pathExists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path)
    }

    func isReadableDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && fileManager.isReadableFile(atPath: url.path)
    }

    func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func isSymbolicLink(_ url: URL) -> Bool {
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
            return true
        }
        return (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    func resolvedSymlinkTarget(_ url: URL) -> URL? {
        guard let target = try? fileManager.destinationOfSymbolicLink(atPath: url.path) else { return nil }
        if target.hasPrefix("/") {
            return URL(fileURLWithPath: target)
        }
        return url.deletingLastPathComponent().appendingPathComponent(target).standardizedFileURL
    }

    func sameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        if pathExists(lhs), pathExists(rhs) {
            return (try? lhs.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject)
                == (try? rhs.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject)
        }
        return lhs.standardizedFileURL.path == rhs.standardizedFileURL.path
    }

    func pathIdentity(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey])
        if let identity = values?.fileResourceIdentifier {
            return "inode:\(identity)"
        }
        return "path:\(url.standardizedFileURL.path)"
    }

    func contents(of directory: URL, matching predicate: (URL) -> Bool) -> [URL] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls.filter(predicate)
    }

    func recursiveContents(of directory: URL, maxDepth: Int, matching predicate: (URL) -> Bool) -> [URL] {
        guard isReadableDirectory(directory),
              let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles],
                errorHandler: nil
              ) else {
            return []
        }
        let rootDepth = directory.pathComponents.count
        var matches: [URL] = []
        for case let url as URL in enumerator {
            let depth = url.pathComponents.count - rootDepth
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            if predicate(url) {
                matches.append(url)
            }
        }
        return matches
    }

    func dedupeURLs(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        var result: [URL] = []
        for url in urls {
            let path = url.standardizedFileURL.path
            guard !seen.contains(path) else { continue }
            seen.insert(path)
            result.append(url.standardizedFileURL)
        }
        return result
    }

    func dedupeItems(_ items: [ApplicationUninstallItem]) -> [ApplicationUninstallItem] {
        var seen: Set<String> = []
        var result: [ApplicationUninstallItem] = []
        for item in items {
            let key = item.url?.standardizedFileURL.path ?? item.id
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(item)
        }
        return result
    }

    func sanitizeMetadata(_ value: String?) -> String? {
        guard var value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty, value != "(null)" else {
            return nil
        }
        value = value.replacingOccurrences(of: "|", with: "-")
        value.removeAll { $0.isNewline || $0.isASCII && $0.asciiValue.map { $0 < 32 } == true }
        return value
    }

    func sanitizePathComponentName(_ value: String?) -> String? {
        guard let value = sanitizeMetadata(value), value != ".", value != ".." else {
            return nil
        }
        let forbidden = CharacterSet(charactersIn: "/\\:")
        guard value.rangeOfCharacter(from: forbidden) == nil else { return nil }
        return value
    }

    func boolValue(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            return ["1", "yes", "true"].contains(string.lowercased())
        }
        return false
    }

    func escapeAppleScript(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    func shellQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    func runAdminShellCommand(_ command: String) {
        guard environment.runExternalCommands,
              let osascript = firstExecutable(named: "osascript", in: ["/usr/bin"]) else { return }
        let script = "do shell script \"\(escapeAppleScript(command))\" with administrator privileges"
        _ = try? runner.run(executable: osascript, arguments: ["-e", script], timeout: 30)
    }
}

extension String {
    var pathDepth: Int {
        split(separator: "/").count
    }
}
