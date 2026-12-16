import AppKit
import Darwin
import Foundation

extension ApplicationUninstaller {
    func moveToTrash(_ item: ApplicationUninstallItem, plan: ApplicationUninstallPlan) throws -> URL? {
        guard let url = item.url else {
            throw ApplicationUninstallerError.invalidPath(item.displayName)
        }
        return try moveToTrashURL(
            url,
            requiresAdmin: item.requiresAdmin,
            allowApplicationBundle: isApplicationBundleItem(item, in: plan)
        )
    }

    private func moveToTrashURL(_ url: URL, requiresAdmin: Bool, allowApplicationBundle: Bool) throws -> URL? {
        guard validateDeletionPath(url, allowApplicationBundle: allowApplicationBundle) else {
            throw ApplicationUninstallerError.invalidPath(url.path)
        }
        guard pathExists(url) else { return nil }

        if !requiresAdmin {
            if environment.useSystemTrash {
                do {
                    var result: NSURL?
                    try fileManager.trashItem(at: url, resultingItemURL: &result)
                    return result as URL?
                } catch {
                    throw ApplicationUninstallerError.trashUnavailable("\(url.path): \(error.localizedDescription)")
                }
            } else {
                return try moveToConfiguredTrash(url, useAdmin: false)
            }
        }

        return try moveToConfiguredTrash(url, useAdmin: true)
    }

    private func moveToConfiguredTrash(_ url: URL, useAdmin: Bool) throws -> URL {
        try prepareConfiguredTrashDirectory()
        let destination = uniqueTrashDestination(for: url)
        if !useAdmin {
            try fileManager.moveItem(at: url, to: destination)
            return destination
        }

        guard environment.runExternalCommands else {
            throw ApplicationUninstallerError.trashUnavailable("测试环境未启用管理员移动：\(url.path)")
        }
        let uid = getuid()
        let gid = getgid()
        let script = """
        set sourcePath to "\(escapeAppleScript(url.path))"
        set destPath to "\(escapeAppleScript(destination.path))"
        set trashPath to "\(escapeAppleScript(environment.trashDirectory.path))"
        do shell script "/usr/bin/test -d " & quoted form of trashPath & " && /usr/bin/test ! -L " & quoted form of trashPath & " && /bin/mv " & quoted form of sourcePath & " " & quoted form of destPath & " && /usr/sbin/chown -R \(uid):\(gid) " & quoted form of destPath & " && /bin/chmod 700 " & quoted form of trashPath with administrator privileges
        """
        guard let osascript = firstExecutable(named: "osascript", in: ["/usr/bin"]) else {
            throw ApplicationUninstallerError.trashUnavailable("找不到 osascript")
        }
        let output = try runner.run(executable: osascript, arguments: ["-e", script], timeout: 120)
        guard output.exitCode == 0 else {
            throw ApplicationUninstallerError.trashUnavailable(output.stderr.isEmpty ? url.path : output.stderr)
        }
        return destination
    }

    func prepareConfiguredTrashDirectory() throws {
        let trash = environment.trashDirectory.standardizedFileURL
        let expectedTrash = environment.homeDirectory
            .appendingPathComponent(".Trash", isDirectory: true)
            .standardizedFileURL
        guard trash.path == expectedTrash.path else {
            throw ApplicationUninstallerError.trashUnavailable("废纸篓路径不安全：\(trash.path)")
        }

        if pathExists(trash) {
            guard isDirectory(trash), !isSymbolicLink(trash) else {
                throw ApplicationUninstallerError.trashUnavailable("废纸篓不是普通目录：\(trash.path)")
            }
        } else {
            try fileManager.createDirectory(at: trash, withIntermediateDirectories: true)
        }

        guard isDirectory(trash), !isSymbolicLink(trash) else {
            throw ApplicationUninstallerError.trashUnavailable("废纸篓不是普通目录：\(trash.path)")
        }
    }

    private func uniqueTrashDestination(for url: URL) -> URL {
        let base = url.lastPathComponent.isEmpty ? "mac-tool-trash-item" : url.lastPathComponent
        var destination = environment.trashDirectory.appendingPathComponent(base)
        if !pathExists(destination) {
            return destination
        }
        let timestamp = Int(Date().timeIntervalSince1970)
        for index in 1...10_000 {
            destination = environment.trashDirectory.appendingPathComponent("\(base).\(timestamp).\(index)")
            if !pathExists(destination) {
                return destination
            }
        }
        return environment.trashDirectory.appendingPathComponent("\(base).\(UUID().uuidString)")
    }

    func stopLaunchServices(bundleID: String, appPath: URL) {
        guard environment.runExternalCommands, isReverseDNSBundleID(bundleID) else { return }
        let uid = getuid()
        if let launchctl = firstExecutable(named: "launchctl", in: ["/bin", "/usr/bin"]) {
            _ = try? runner.run(executable: launchctl, arguments: ["bootout", "gui/\(uid)/\(bundleID)"], timeout: 3)
        }
        let userLaunchAgents = contents(of: userLibrary().appendingPathComponent("LaunchAgents"), matching: {
            $0.lastPathComponent == "\(bundleID).plist" || $0.lastPathComponent.hasPrefix("\(bundleID).")
        })
        for plist in userLaunchAgents {
            unloadLaunchPlist(plist, admin: false)
        }
        for plist in launchPlistsReferencing(appPath: appPath, under: userLibrary().appendingPathComponent("LaunchAgents", isDirectory: true)) {
            unloadLaunchPlist(plist, admin: false)
        }
    }

    private func unloadLaunchPlist(_ plist: URL, admin: Bool) {
        guard environment.runExternalCommands, let launchctl = firstExecutable(named: "launchctl", in: ["/bin", "/usr/bin"]) else { return }
        if admin {
            runAdminShellCommand("/bin/launchctl unload \(shellQuoted(plist.path))")
        } else {
            _ = try? runner.run(executable: launchctl, arguments: ["unload", plist.path], timeout: 4)
        }
    }

    func unregisterAppBundle(_ appPath: URL) {
        guard environment.runExternalCommands else { return }
        let lsregister = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
        guard fileManager.isExecutableFile(atPath: lsregister.path) else { return }
        _ = try? runner.run(executable: lsregister, arguments: ["-u", appPath.path], timeout: 5)
    }

    func refreshLaunchServices() {
        guard environment.runExternalCommands else { return }
        let lsregister = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
        guard fileManager.isExecutableFile(atPath: lsregister.path) else { return }
        _ = try? runner.run(executable: lsregister, arguments: ["-gc"], timeout: 8)
        _ = try? runner.run(executable: lsregister, arguments: ["-r", "-f", "-domain", "local", "-domain", "user", "-domain", "system"], timeout: 15)
    }

    func loginItemHelperBundleIDs(in appPath: URL) -> [String] {
        let loginItems = appPath.appendingPathComponent("Contents/Library/LoginItems", isDirectory: true)
        return contents(of: loginItems, matching: { $0.pathExtension == "app" }).compactMap { helper in
            let bundleID = sanitizeMetadata(infoPlist(at: helper)?["CFBundleIdentifier"] as? String) ?? ""
            return isReverseDNSBundleID(bundleID) ? bundleID : nil
        }
    }

    func bootoutLoginItemHelpers(_ helperBundleIDs: [String]) {
        guard environment.runExternalCommands,
              let launchctl = firstExecutable(named: "launchctl", in: ["/bin", "/usr/bin"]) else { return }
        let uid = getuid()
        for helperID in helperBundleIDs where isReverseDNSBundleID(helperID) {
            _ = try? runner.run(executable: launchctl, arguments: ["bootout", "gui/\(uid)/\(helperID)"], timeout: 4)
        }
    }

    func terminateApplication(_ application: InstalledApplication) -> Bool {
        let executableName = sanitizeMetadata(infoPlist(at: application.path)?["CFBundleExecutable"] as? String) ?? application.displayName
        guard !isProtectedProcessName(application.displayName), !isProtectedProcessName(executableName) else {
            return false
        }
        let targets = runningApplications(at: application.path).filter { running in
            running.processIdentifier != getpid()
                && !isProtectedProcessName(running.localizedName ?? "")
        }
        guard !targets.isEmpty else { return true }

        for app in targets {
            app.terminate()
        }
        return waitForTermination(of: targets, timeout: 3)
    }

    private func waitForTermination(of applications: [NSRunningApplication], timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if applications.allSatisfy({ $0.isTerminated }) { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        return applications.allSatisfy { $0.isTerminated }
    }

    private func isProtectedProcessName(_ name: String) -> Bool {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        let protected = [
            "finder", "dock", "loginwindow", "windowserver", "systemuiserver", "controlcenter",
            "cfprefsd", "launchservicesd", "distnoted", "runningboardd", "kernel_task"
        ]
        return protected.contains(normalized)
    }

    func uninstallHomebrewCask(_ cask: String, appPath: URL, zap: Bool = false) -> HomebrewUninstallOutcome {
        guard environment.runExternalCommands else {
            return HomebrewUninstallOutcome(success: false, message: "测试环境未启用 Homebrew 命令", state: .unknown("未启用外部命令"))
        }
        guard let brew = brewExecutable() else {
            return HomebrewUninstallOutcome(success: false, message: "未找到 Homebrew，无法执行 brew uninstall --cask \(cask)", state: .unknown("未找到 Homebrew"))
        }
        do {
            let output = try runner.run(
                executable: brew,
                arguments: ["uninstall", "--cask"] + (zap ? ["--zap"] : []) + [cask],
                timeout: homebrewUninstallTimeout(for: appPath),
                environment: homebrewWriteEnvironment()
            )
            let appGone = !fileManager.fileExists(atPath: appPath.path)
            let state = homebrewCaskState(cask)
            if output.exitCode == 0 && appGone && state == .notInstalled {
                return HomebrewUninstallOutcome(success: true, message: "Homebrew 已卸载 \(cask)", state: state)
            }
            let text = [output.stdout, output.stderr].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = text.isEmpty ? "Homebrew 卸载未完成：\(cask)" : text
            return HomebrewUninstallOutcome(success: false, message: fallback, state: state)
        } catch {
            return HomebrewUninstallOutcome(success: false, message: error.localizedDescription, state: .unknown(error.localizedDescription))
        }
    }

    private func homebrewCaskState(_ cask: String) -> HomebrewCaskState {
        guard environment.runExternalCommands, let brew = brewExecutable() else {
            return .unknown("未找到 Homebrew 或外部命令未启用")
        }
        do {
            let output = try runner.run(executable: brew, arguments: ["list", "--cask"], timeout: 8, environment: homebrewReadEnvironment())
            guard output.exitCode == 0 else {
                let text = [output.stdout, output.stderr].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return .unknown(text.isEmpty ? "brew list --cask 失败" : text)
            }
            return output.stdout.split(separator: "\n").contains { $0 == cask } ? .installed : .notInstalled
        } catch {
            return .unknown(error.localizedDescription)
        }
    }

    private func isHomebrewCaskInstalled(_ cask: String) -> Bool {
        homebrewCaskState(cask) == .installed
    }

    private func homebrewReadEnvironment() -> [String: String] {
        ["HOMEBREW_NO_ENV_HINTS": "1"]
    }

    private func homebrewWriteEnvironment() -> [String: String] {
        [
            "HOMEBREW_NO_ENV_HINTS": "1",
            "HOMEBREW_NO_AUTO_UPDATE": "1",
            "NONINTERACTIVE": "1"
        ]
    }

    private func homebrewUninstallTimeout(for appPath: URL) -> TimeInterval {
        let sizeInGiB = Double(pathSizeBytes(appPath)) / 1_073_741_824
        if sizeInGiB >= 8 { return 900 }
        if sizeInGiB >= 2 { return 600 }
        return 300
    }

    func backgroundItemsMayRemain(bundleID: String) -> Bool {
        guard environment.runExternalCommands, isReverseDNSBundleID(bundleID),
              let sfltool = firstExecutable(named: "sfltool", in: ["/usr/bin"]) else {
            return false
        }
        guard let output = try? runner.run(executable: sfltool, arguments: ["dumpbtm"], timeout: 8) else {
            return false
        }
        return output.stdout.contains(bundleID) || output.stderr.contains(bundleID)
    }

    func systemExtensionsForBundle(_ bundleID: String) -> [URL] {
        guard isReverseDNSBundleID(bundleID) else { return [] }
        let root = environment.systemLibraryDirectory.appendingPathComponent("SystemExtensions", isDirectory: true)
        return recursiveContents(of: root, maxDepth: 3, matching: { url in
            nameStartsWithBundleBoundary(url.lastPathComponent, bundleID)
                || url.lastPathComponent.hasPrefix(bundleID)
        })
    }

    func removeAppsFromDock(appPath: URL, bundleID: String) {
        guard isReverseDNSBundleID(bundleID) else { return }
        let dockPlist = userLibrary().appendingPathComponent("Preferences/com.apple.dock.plist")
        guard let data = try? Data(contentsOf: dockPlist),
              var plist = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? [String: Any],
              var persistentApps = plist["persistent-apps"] as? [[String: Any]] else {
            return
        }
        let originalCount = persistentApps.count
        persistentApps.removeAll { entry in
            guard let tileData = entry["tile-data"] as? [String: Any] else { return false }
            if let fileData = tileData["file-data"] as? [String: Any],
               let cfURL = fileData["_CFURLString"] as? String {
                return dockFileURL(cfURL, matches: appPath)
            }
            return false
        }
        guard persistentApps.count != originalCount else { return }
        plist["persistent-apps"] = persistentApps
        guard let updated = try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0) else { return }
        try? updated.write(to: dockPlist, options: .atomic)
        if environment.runExternalCommands, let killall = firstExecutable(named: "killall", in: ["/usr/bin"]) {
            _ = try? runner.run(executable: killall, arguments: ["Dock"], timeout: 3)
        }
    }

    private func dockFileURL(_ value: String, matches appPath: URL) -> Bool {
        let targetPath = appPath.standardizedFileURL.path
        if let url = URL(string: value), url.isFileURL {
            return url.standardizedFileURL.path == targetPath
        }
        let decoded = value.removingPercentEncoding ?? value
        if decoded == targetPath {
            return true
        }
        if decoded.hasPrefix("file://"),
           let url = URL(string: decoded),
           url.isFileURL {
            return url.standardizedFileURL.path == targetPath
        }
        return false
    }

    func detectHomebrewCask(for appPath: URL) -> String? {
        guard environment.runExternalCommands, brewExecutable() != nil else { return nil }
        if let resolved = resolvedSymlinkTarget(appPath),
           let cask = extractCaskToken(from: resolved.path),
           isHomebrewCaskInstalled(cask) {
            return cask
        }
        if let cask = extractCaskToken(from: appPath.standardizedFileURL.path),
           isHomebrewCaskInstalled(cask) {
            return cask
        }
        return nil
    }

    func appDeclaresLocalNetworkUsage(_ appPath: URL) -> Bool {
        guard let plist = infoPlist(at: appPath) else { return false }
        if let description = plist["NSLocalNetworkUsageDescription"] as? String,
           !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let bonjour = plist["NSBonjourServices"] as? [Any], !bonjour.isEmpty {
            return true
        }
        return false
    }

    private func extractCaskToken(from path: String) -> String? {
        for root in environment.homebrewCaskroomDirectories {
            var prefix = root.standardizedFileURL.path
            if !prefix.hasSuffix("/") {
                prefix += "/"
            }
            guard path.hasPrefix(prefix) else { continue }
            let rest = String(path.dropFirst(prefix.count))
            guard let token = rest.split(separator: "/").first.map(String.init),
                  token.range(of: #"^[a-z0-9][a-z0-9-]*$"#, options: .regularExpression) != nil else {
                return nil
            }
            return token
        }
        return nil
    }

    private func brewExecutable() -> URL? {
        firstExecutable(named: "brew", in: environment.homebrewBinaryDirectories.map(\.path))
    }

    func firstExecutable(named name: String, in directories: [String]) -> URL? {
        for directory in directories {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if fileManager.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }
}
