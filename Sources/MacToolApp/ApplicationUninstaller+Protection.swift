import AppKit
import Darwin
import Foundation

extension ApplicationUninstaller {
    func protectionReason(bundleID: String, appPath: URL, backgroundOnly: Bool) -> String? {
        if backgroundOnly {
            return "后台辅助 App 不作为独立卸载目标，避免误删 Login Item 或嵌套 helper。"
        }
        let path = appPath.standardizedFileURL.path
        if path.hasPrefix(environment.systemApplicationsDirectory.path + "/") {
            return "系统应用目录内的 App 被保护。"
        }
        guard bundleID != "unknown" else { return nil }
        if matchesAny(ApplicationUninstallerRuleData.systemCriticalBundlePatterns, value: bundleID),
           !matchesAny(ApplicationUninstallerRuleData.appleUninstallableBundlePatterns, value: bundleID) {
            return "系统关键组件被保护：\(bundleID)"
        }
        return nil
    }

    func officialUninstallerVendor(bundleID: String, appName: String, appPath: URL) -> String? {
        let normalizedBundle = bundleID.lowercased()
        let normalizedName = appName.lowercased()
        let normalizedPath = appPath.path.lowercased()
        for rule in ApplicationUninstallerRuleData.officialUninstallerRules {
            if rule.bundlePrefixes.contains(where: { normalizedBundle.hasPrefix($0) }) {
                return rule.vendor
            }
            if rule.nameFragments.contains(where: { normalizedName.contains($0) || normalizedPath.contains($0) }) {
                return rule.vendor
            }
        }
        return nil
    }

    func isSensitiveApplication(bundleID: String, appName: String) -> Bool {
        let values = [bundleID, appName, appName.lowercased()]
        return values.contains { value in
            matchesAny(ApplicationUninstallerRuleData.dataProtectedPatterns, value: value)
        }
    }

    func validateDeletionPath(_ url: URL, allowApplicationBundle: Bool) -> Bool {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        guard path.hasPrefix("/"), !path.isEmpty else { return false }
        guard !standardized.pathComponents.contains("..") else { return false }
        guard path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        guard !isCriticalSystemPath(path) else { return false }

        if isSymbolicLink(standardized),
           let target = resolvedSymlinkTarget(standardized),
           isCriticalSystemPath(target.standardizedFileURL.path) {
            return false
        }

        if allowApplicationBundle, standardized.pathExtension == "app" {
            let allowedRoots = (environment.applicationDirectories + environment.receiptApplicationDirectories)
                .map { $0.standardizedFileURL.path + "/" }
            if allowedRoots.contains(where: path.hasPrefix) {
                return true
            }
            var volumePrefix = environment.volumesDirectory.standardizedFileURL.path
            if !volumePrefix.hasSuffix("/") {
                volumePrefix += "/"
            }
            guard path.hasPrefix(volumePrefix) else { return false }
            let relativeComponents = String(path.dropFirst(volumePrefix.count)).split(separator: "/")
            return relativeComponents.count >= 3 && relativeComponents[1] == "Applications"
        }

        let userRoots = [
            userLibrary().path + "/",
            environment.homeDirectory.appendingPathComponent(".config", isDirectory: true).path + "/",
            environment.homeDirectory.appendingPathComponent(".cache", isDirectory: true).path + "/",
            environment.homeDirectory.appendingPathComponent(".local/share", isDirectory: true).path + "/"
        ]
        if userRoots.contains(where: path.hasPrefix) {
            return !isCollapsedRoot(standardized) && !shouldProtectUserPath(standardized, bundleID: nil, appName: nil)
        }
        if isRegenerableDeveloperCachePath(standardized) {
            return true
        }
        return false
    }

    func shouldProtectUserPath(_ url: URL, bundleID: String?, appName: String?) -> Bool {
        let standardized = url.standardizedFileURL
        if pathBelongsToIndependentCLI(standardized) { return true }
        if isProtectedDeveloperDataPath(standardized) { return true }

        let protectedRoots = [
            userLibrary().appendingPathComponent("Keychains", isDirectory: true),
            userLibrary().appendingPathComponent("Accounts", isDirectory: true),
            userLibrary().appendingPathComponent("Mobile Documents", isDirectory: true),
            userLibrary().appendingPathComponent("IdentityServices", isDirectory: true),
            userLibrary().appendingPathComponent("Messages", isDirectory: true),
            userLibrary().appendingPathComponent("Mail", isDirectory: true),
            userLibrary().appendingPathComponent("Calendars", isDirectory: true),
            userLibrary().appendingPathComponent("Safari", isDirectory: true),
            userLibrary().appendingPathComponent("Application Support/com.apple.TCC", isDirectory: true),
            userLibrary().appendingPathComponent("Application Support/CloudDocs", isDirectory: true),
            environment.homeDirectory.appendingPathComponent(".ssh", isDirectory: true),
            environment.homeDirectory.appendingPathComponent(".gnupg", isDirectory: true),
            environment.homeDirectory.appendingPathComponent(".aws", isDirectory: true),
            environment.homeDirectory.appendingPathComponent(".kube", isDirectory: true)
        ]
        if protectedRoots.contains(where: { isSameOrDescendant(standardized, of: $0) }) {
            return true
        }
        if isProtectedSystemUIStatePath(standardized) {
            return true
        }

        let lowerComponents = standardized.pathComponents.map { $0.lowercased() }
        let protectedFragments = [
            "keychain", "credential", "credentials", "secret", "secrets", "token", "tokens",
            "auth", "session", "sessions", "history", "keystore", "adbkey", "provisioning profiles"
        ]
        return lowerComponents.contains { component in
            protectedFragments.contains { fragment in
                component == fragment || component.contains(fragment)
            }
        }
    }

    private func isProtectedSystemUIStatePath(_ url: URL) -> Bool {
        let library = userLibrary()
        let protectedRoots = [
            library.appendingPathComponent("Application Support/com.apple.sharedfilelist", isDirectory: true),
            library.appendingPathComponent("Application Support/Dock", isDirectory: true),
            library.appendingPathComponent("Saved Application State/com.apple.finder.savedState", isDirectory: true),
            library.appendingPathComponent("Saved Application State/com.apple.systemuiserver.savedState", isDirectory: true)
        ]
        if protectedRoots.contains(where: { isSameOrDescendant(url, of: $0) }) {
            return true
        }
        let protectedPreferenceNames = [
            ".GlobalPreferences.plist",
            "com.apple.dock.plist",
            "com.apple.finder.plist",
            "com.apple.systemuiserver.plist",
            "com.apple.controlcenter.plist",
            "com.apple.sidebarlists.plist"
        ]
        return isSameOrDescendant(url, of: library.appendingPathComponent("Preferences", isDirectory: true))
            && protectedPreferenceNames.contains(url.lastPathComponent)
    }

    private func isProtectedDeveloperDataPath(_ url: URL) -> Bool {
        let home = environment.homeDirectory
        let library = userLibrary()
        let roots = [
            home.appendingPathComponent(".android", isDirectory: true),
            library.appendingPathComponent("Android", isDirectory: true),
            library.appendingPathComponent("Developer/Xcode/Archives", isDirectory: true),
            library.appendingPathComponent("Developer/Xcode/UserData", isDirectory: true),
            library.appendingPathComponent("Developer/Xcode/Toolchains", isDirectory: true),
            library.appendingPathComponent("Developer/CoreSimulator/Devices", isDirectory: true),
            library.appendingPathComponent("MobileDevice/Provisioning Profiles", isDirectory: true),
            library.appendingPathComponent("Application Support/JetBrains", isDirectory: true)
        ]
        let allowedAndroidCache = [
            home.appendingPathComponent(".android/cache", isDirectory: true),
            home.appendingPathComponent(".android/build-cache", isDirectory: true),
            home.appendingPathComponent(".android/breakpad", isDirectory: true)
        ]
        if allowedAndroidCache.contains(where: { isSameOrDescendant(url, of: $0) }) {
            return false
        }
        if roots.contains(where: { isSameOrDescendant(url, of: $0) }) {
            return true
        }
        if isSameOrDescendant(url, of: library.appendingPathComponent("Preferences", isDirectory: true)),
           url.lastPathComponent.hasPrefix("com.jetbrains.") {
            return true
        }
        return false
    }

    private func isRegenerableDeveloperCachePath(_ url: URL) -> Bool {
        let roots = [
            environment.homeDirectory.appendingPathComponent(".android/cache", isDirectory: true),
            environment.homeDirectory.appendingPathComponent(".android/build-cache", isDirectory: true),
            environment.homeDirectory.appendingPathComponent(".android/breakpad", isDirectory: true)
        ]
        return roots.contains { isSameOrDescendant(url, of: $0) }
    }

    func receiptApplicationPathIsAllowlisted(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let roots = environment.receiptApplicationDirectories.map { $0.standardizedFileURL.path + "/" }
        return roots.contains(where: path.hasPrefix)
    }

    func isCriticalSystemPath(_ path: String) -> Bool {
        let protected = [
            "/", "/Applications", "/System", "/System/Applications", "/Library", "/Users",
            environment.homeDirectory.path,
            userLibrary().path,
            "/bin", "/sbin", "/usr", "/usr/bin", "/usr/lib", "/private/etc"
        ]
        if protected.contains(path) { return true }
        return path.hasPrefix("/System/")
            || path.hasPrefix("/usr/bin/")
            || path.hasPrefix("/usr/lib/")
            || path.hasPrefix("/bin/")
            || path.hasPrefix("/sbin/")
            || path.hasPrefix("/private/etc/")
    }

    func isCollapsedRoot(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let roots = [
            userLibrary().appendingPathComponent("Application Support").path,
            userLibrary().appendingPathComponent("Caches").path,
            userLibrary().appendingPathComponent("Logs").path,
            userLibrary().appendingPathComponent("Preferences").path,
            userLibrary().appendingPathComponent("Preferences/ByHost").path,
            userLibrary().appendingPathComponent("Containers").path,
            userLibrary().appendingPathComponent("WebKit").path,
            userLibrary().appendingPathComponent("HTTPStorages").path,
            userLibrary().appendingPathComponent("Application Scripts").path,
            userLibrary().appendingPathComponent("Autosave Information").path,
            userLibrary().appendingPathComponent("Group Containers").path,
            environment.homeDirectory.appendingPathComponent(".config").path,
            environment.homeDirectory.appendingPathComponent(".cache").path,
            environment.homeDirectory.appendingPathComponent(".local/share").path,
            environment.homeDirectory.path
        ]
        return roots.contains(path)
    }

    func isCollapsedSystemRoot(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return [
            environment.systemLibraryDirectory.appendingPathComponent("Application Support").path,
            environment.systemLibraryDirectory.appendingPathComponent("Caches").path,
            environment.systemLibraryDirectory.appendingPathComponent("Logs").path,
            environment.systemLibraryDirectory.appendingPathComponent("Preferences").path
        ].contains(path)
    }
}
