import AppKit
import Darwin
import Foundation

extension ApplicationUninstaller {
    func makePlan(for application: InstalledApplication) -> ApplicationUninstallPlan {
        var items: [ApplicationUninstallItem] = []
        var warnings: [String] = []

        if let reason = application.protectedReason {
            return ApplicationUninstallPlan(
                id: UUID(),
                application: application,
                items: [
                    ApplicationUninstallItem(
                        id: "protected-\(application.id)",
                        url: application.path,
                        displayName: application.path.path,
                        category: .warning,
                        action: .skipped,
                        requiresAdmin: false,
                        sizeBytes: 0,
                        detail: reason
                    )
                ],
                warnings: [reason],
                blockedReason: reason,
                estimatedRecoverableBytes: 0,
                estimatedReviewOnlyBytes: 0
            )
        }

        if let vendor = application.officialUninstallerVendor {
            let reason = "\(application.displayName) 需要使用 \(vendor) 官方卸载器。"
            return ApplicationUninstallPlan(
                id: UUID(),
                application: application,
                items: [
                    ApplicationUninstallItem(
                        id: "official-\(application.id)",
                        url: application.path,
                        displayName: application.path.path,
                        category: .warning,
                        action: .skipped,
                        requiresAdmin: false,
                        sizeBytes: 0,
                        detail: reason
                    )
                ],
                warnings: [reason],
                blockedReason: reason,
                estimatedRecoverableBytes: 0,
                estimatedReviewOnlyBytes: 0
            )
        }

        if application.isRunning {
            warnings.append("应用正在运行，会请求正常退出；如果拒绝退出，不会强制结束进程。")
        }

        guard validateDeletionPath(application.path, allowApplicationBundle: true) else {
            let reason = "应用路径不在允许的卸载范围内，已拒绝只清理残留：\(application.path.path)"
            return ApplicationUninstallPlan(
                id: UUID(),
                application: application,
                items: [
                    ApplicationUninstallItem(
                        id: "unsafe-path-\(application.id)",
                        url: application.path,
                        displayName: application.path.path,
                        category: .warning,
                        action: .skipped,
                        requiresAdmin: false,
                        sizeBytes: 0,
                        detail: reason
                    )
                ],
                warnings: [reason],
                blockedReason: reason,
                estimatedRecoverableBytes: 0,
                estimatedReviewOnlyBytes: 0
            )
        }

        if isSensitiveApplication(bundleID: application.bundleID, appName: application.displayName) {
            warnings.append("检测到该应用可能包含账号、开发、代理或数据库等敏感数据；卸载前请确认已经备份。")
        }

        if application.source == .homebrewCask, let cask = application.homebrewCask {
            items.append(ApplicationUninstallItem(
                id: "homebrew-\(cask)",
                url: nil,
                displayName: "brew uninstall --cask \(cask)",
                category: .homebrew,
                action: .command,
                requiresAdmin: false,
                sizeBytes: 0,
                detail: "默认普通卸载，不附加 --zap。Homebrew 命令无法从此处撤销。"
            ))
        }

        if application.isRunning {
            items.append(ApplicationUninstallItem(
                id: "quit-\(application.id)",
                url: nil,
                displayName: "请求正常退出 \(application.displayName)",
                category: .runningProcess,
                action: .command,
                requiresAdmin: false,
                sizeBytes: 0,
                detail: "只发送正常退出请求；不会执行 kill 或强制结束。"
            ))
        }

        if appDeclaresLocalNetworkUsage(application.path) {
            warnings.append("该应用声明过 Local Network/Bonjour 权限；macOS 15+ 可能在应用移除后仍保留网络权限记录，需要在系统设置中手动清理。")
        }

        let helperBundleIDs = loginItemHelperBundleIDs(in: application.path)
        if !helperBundleIDs.isEmpty {
            warnings.append("检测到登录项 helper：\(helperBundleIDs.joined(separator: "、"))；卸载成功后只按 helper Bundle ID 尝试 bootout，不按名称删除同名登录项。")
        }

        items.append(ApplicationUninstallItem(
            id: "app-\(application.path.path)",
            url: application.path,
            displayName: application.path.path,
            category: .applicationBundle,
            action: .moveToTrash,
            requiresAdmin: application.requiresAdmin,
            sizeBytes: application.sizeBytes,
            detail: application.requiresAdmin ? "需要管理员授权移动到当前用户废纸篓。" : nil
        ))

        let shared = hasOtherCopy(application)
        if shared { warnings.append("检测到其他副本或扫描未完成，保留用户数据、登录项和 Dock 配置。") }
        for (url, reason) in extraCandidates(application) {
            items.append(makeItem(url: url, category: .appExtension, action: .reviewOnly, reviewDetail: reason))
        }
        let userItems = findUserRemnants(bundleID: application.bundleID, appName: application.displayName)
            .map { url -> ApplicationUninstallItem in
                if shared || url.pathComponents.contains("Group Containers") {
                    return makeItem(url: url, category: .sharedData, action: .reviewOnly, reviewDetail: "可能与其他副本共用")
                }
                if shouldProtectUserPath(url, bundleID: application.bundleID, appName: application.displayName) {
                    return makeItem(
                        url: url,
                        category: category(for: url, userLevel: true),
                        action: .reviewOnly,
                        reviewDetail: "高价值用户数据默认仅提示，不自动移到废纸篓。"
                    )
                }
                return makeItem(url: url, category: category(for: url, userLevel: true), action: .moveToTrash)
            }
        items.append(contentsOf: userItems)

        let userDiagnostics = diagnosticReportPaths(for: application, under: userLibrary().appendingPathComponent("Logs/DiagnosticReports", isDirectory: true))
            .map { makeItem(url: $0, category: .diagnosticReport, action: shared ? .reviewOnly : .moveToTrash) }
        items.append(contentsOf: userDiagnostics)

        let systemItems = findSystemRemnants(bundleID: application.bundleID, appName: application.displayName)
            .map { makeItem(url: $0, category: category(for: $0, userLevel: false), action: .reviewOnly, reviewDetail: "系统级残留默认只提示，不自动删除。") }
        items.append(contentsOf: systemItems)

        let systemDiagnostics = diagnosticReportPaths(for: application, under: URL(fileURLWithPath: "/Library/Logs/DiagnosticReports", isDirectory: true))
            .map { makeItem(url: $0, category: .diagnosticReport, action: .reviewOnly, reviewDetail: "系统级诊断报告默认只提示，不自动删除。") }
        items.append(contentsOf: systemDiagnostics)

        if isReverseDNSBundleID(application.bundleID) {
            items.append(contentsOf: [
                ApplicationUninstallItem(
                    id: "launchservices-\(application.id)",
                    url: nil,
                    displayName: "刷新 LaunchServices 和目标用户 LaunchAgent 状态",
                    category: .launchServices,
                    action: .command,
                    requiresAdmin: false,
                    sizeBytes: 0,
                    detail: "仅在应用本体移到废纸篓成功后执行。"
                ),
                ApplicationUninstallItem(
                    id: "dock-\(application.bundleID)",
                    url: nil,
                    displayName: "从 Dock 移除目标应用条目",
                    category: .dockEntry,
                    action: .command,
                    requiresAdmin: false,
                    sizeBytes: 0,
                    detail: "会改写 Dock 配置并重启 Dock。"
                )
            ])
        }
        if !helperBundleIDs.isEmpty {
            items.append(ApplicationUninstallItem(
                id: "helpers-\(helperBundleIDs.joined(separator: ","))",
                url: nil,
                displayName: "bootout 登录项 helper：\(helperBundleIDs.joined(separator: "、"))",
                category: .loginItem,
                action: .command,
                requiresAdmin: false,
                sizeBytes: 0,
                detail: "仅在应用本体移到废纸篓成功后执行。"
            ))
        }

        let uniqueItems = dedupeItems(items).filter { item in
            if shared && [.launchServices, .loginItem, .dockEntry].contains(item.category) { return false }
            guard item.action == .moveToTrash, let url = item.url else { return true }
            let isPlannedAppBundle = url.standardizedFileURL.path == application.path.standardizedFileURL.path
            return validateDeletionPath(url, allowApplicationBundle: isPlannedAppBundle)
        }

        let recoverable = uniqueItems
            .filter { $0.action == .moveToTrash }
            .reduce(Int64(0)) { $0 + $1.sizeBytes }
        let reviewOnly = uniqueItems
            .filter { $0.action == .reviewOnly }
            .reduce(Int64(0)) { $0 + $1.sizeBytes }

        return ApplicationUninstallPlan(
            id: UUID(),
            application: application,
            items: uniqueItems,
            warnings: warnings,
            blockedReason: nil,
            estimatedRecoverableBytes: recoverable,
            estimatedReviewOnlyBytes: reviewOnly, keepsSharedData: shared
        )
    }

    private func findUserRemnants(bundleID: String, appName: String) -> [URL] {
        guard let safeAppName = sanitizePathComponentName(appName),
              bundleID != "unknown" || safeAppName.count >= 2 else { return [] }
        let home = environment.homeDirectory
        let library = userLibrary()
        let variants = nameVariants(safeAppName)
        let bundleIDValid = isReverseDNSBundleID(bundleID)
        var candidates: [URL] = []

        if safeAppName.count >= 2 {
            candidates += [
                library.appendingPathComponent("Application Support/\(safeAppName)"),
                library.appendingPathComponent("Caches/\(safeAppName)"),
                library.appendingPathComponent("Logs/\(safeAppName)"),
                library.appendingPathComponent("Preferences/\(safeAppName)"),
                library.appendingPathComponent("Preferences/\(safeAppName).plist"),
                library.appendingPathComponent("Saved Application State/\(safeAppName).savedState"),
                library.appendingPathComponent("Services/\(safeAppName).workflow"),
                library.appendingPathComponent("QuickLook/\(safeAppName).qlgenerator"),
                library.appendingPathComponent("Internet Plug-Ins/\(safeAppName).plugin"),
                library.appendingPathComponent("Audio/Plug-Ins/Components/\(safeAppName).component"),
                library.appendingPathComponent("Audio/Plug-Ins/VST/\(safeAppName).vst"),
                library.appendingPathComponent("Audio/Plug-Ins/VST3/\(safeAppName).vst3"),
                library.appendingPathComponent("Audio/Plug-Ins/Digidesign/\(safeAppName).dpm"),
                library.appendingPathComponent("PreferencePanes/\(safeAppName).prefPane"),
                library.appendingPathComponent("Input Methods/\(safeAppName).app"),
                library.appendingPathComponent("Screen Savers/\(safeAppName).saver"),
                library.appendingPathComponent("Frameworks/\(safeAppName).framework"),
                library.appendingPathComponent("Contextual Menu Items/\(safeAppName).plugin"),
                library.appendingPathComponent("Spotlight/\(safeAppName).mdimporter"),
                library.appendingPathComponent("ColorPickers/\(safeAppName).colorPicker"),
                library.appendingPathComponent("Workflows/\(safeAppName).workflow"),
                home.appendingPathComponent(".config/\(safeAppName)"),
                home.appendingPathComponent(".cache/\(safeAppName)"),
                home.appendingPathComponent(".cache/\(variants.lowercase)"),
                home.appendingPathComponent(".local/share/\(safeAppName)"),
                home.appendingPathComponent(".\(safeAppName)"),
                home.appendingPathComponent(".\(safeAppName)rc"),
                library.appendingPathComponent("Address Book Plug-Ins/\(safeAppName).bundle"),
                library.appendingPathComponent("Accessibility/\(safeAppName).bundle"),
                library.appendingPathComponent("Mail/Bundles/\(safeAppName).mailbundle")
            ]
        }

        if bundleIDValid {
            candidates += [
                library.appendingPathComponent("Application Support/\(bundleID)"),
                library.appendingPathComponent("Caches/\(bundleID)"),
                library.appendingPathComponent("Logs/\(bundleID)"),
                library.appendingPathComponent("Saved Application State/\(bundleID).savedState"),
                library.appendingPathComponent("Containers/\(bundleID)"),
                library.appendingPathComponent("WebKit/\(bundleID)"),
                library.appendingPathComponent("WebKit/com.apple.WebKit.WebContent/\(bundleID)"),
                library.appendingPathComponent("HTTPStorages/\(bundleID)"),
                library.appendingPathComponent("HTTPStorages/\(bundleID).binarycookies"),
                library.appendingPathComponent("Cookies/\(bundleID).binarycookies"),
                library.appendingPathComponent("Application Scripts/\(bundleID)"),
                library.appendingPathComponent("Input Methods/\(bundleID).app"),
                library.appendingPathComponent("Autosave Information/\(bundleID)"),
                library.appendingPathComponent("SyncedPreferences/\(bundleID).plist"),
                library.appendingPathComponent("Preferences/\(bundleID).plist"),
                library.appendingPathComponent("Preferences/\(bundleID)")
            ]
        }

        if safeAppName.count > 3, safeAppName.contains(" ") {
            candidates += [
                library.appendingPathComponent("Application Support/\(variants.nospace)"),
                library.appendingPathComponent("Caches/\(variants.nospace)"),
                library.appendingPathComponent("Logs/\(variants.nospace)"),
                library.appendingPathComponent("Preferences/\(variants.nospace)"),
                library.appendingPathComponent("Preferences/\(variants.nospace).plist"),
                library.appendingPathComponent("Saved Application State/\(variants.nospace).savedState"),
                library.appendingPathComponent("Application Support/\(variants.underscore)"),
                library.appendingPathComponent("Application Support/\(variants.hyphen)"),
                library.appendingPathComponent("Preferences/\(variants.underscore)"),
                library.appendingPathComponent("Preferences/\(variants.underscore).plist"),
                library.appendingPathComponent("Preferences/\(variants.hyphen)"),
                library.appendingPathComponent("Preferences/\(variants.hyphen).plist"),
                home.appendingPathComponent(".config/\(variants.lowercaseNospace)"),
                home.appendingPathComponent(".config/\(variants.lowercaseHyphen)"),
                home.appendingPathComponent(".config/\(variants.lowercaseUnderscore)"),
                home.appendingPathComponent(".cache/\(variants.lowercaseNospace)"),
                home.appendingPathComponent(".cache/\(variants.lowercaseHyphen)"),
                home.appendingPathComponent(".cache/\(variants.lowercaseUnderscore)"),
                home.appendingPathComponent(".local/share/\(variants.lowercaseNospace)"),
                home.appendingPathComponent(".local/share/\(variants.lowercaseHyphen)"),
                home.appendingPathComponent(".local/share/\(variants.lowercaseUnderscore)")
            ]
        }

        if variants.baseName != safeAppName, variants.baseName.count > 2 {
            candidates += [
                library.appendingPathComponent("Application Support/\(variants.baseName)"),
                library.appendingPathComponent("Caches/\(variants.baseName)"),
                library.appendingPathComponent("Logs/\(variants.baseName)"),
                library.appendingPathComponent("Preferences/\(variants.baseName)"),
                library.appendingPathComponent("Preferences/\(variants.baseName).plist"),
                library.appendingPathComponent("Saved Application State/\(variants.baseName).savedState"),
                home.appendingPathComponent(".config/\(variants.baseLowercase)"),
                home.appendingPathComponent(".cache/\(variants.baseLowercase)"),
                home.appendingPathComponent(".local/share/\(variants.baseLowercase)"),
                home.appendingPathComponent(".\(variants.baseLowercase)")
            ]
        }

        if bundleIDValid, bundleID.hasPrefix("dev.zed.Zed-") {
            candidates += contents(of: library.appendingPathComponent("HTTPStorages"), matching: { $0.lastPathComponent.hasPrefix("dev.zed.Zed-") })
        }

        candidates = candidates.filter { pathExists($0) && !isCollapsedRoot($0) && !pathBelongsToIndependentCLI($0) }

        if bundleIDValid {
            candidates += contents(of: library.appendingPathComponent("Preferences/ByHost"), matching: {
                $0.pathExtension == "plist" && nameStartsWithBundleBoundary($0.lastPathComponent, bundleID)
            })
            candidates += contents(of: library.appendingPathComponent("LaunchAgents"), matching: {
                $0.lastPathComponent == "\(bundleID).plist" || $0.lastPathComponent.hasPrefix("\(bundleID).")
            })
            let nsURLSession = library.appendingPathComponent("Caches/com.apple.nsurlsessiond/Downloads/\(bundleID)")
            if pathExists(nsURLSession) { candidates.append(nsURLSession) }
            candidates += contents(of: library.appendingPathComponent("Group Containers"), matching: {
                nameHasBundleBoundary($0.lastPathComponent, bundleID)
            })
            for root in [
                library.appendingPathComponent("Application Scripts"),
                library.appendingPathComponent("Containers"),
                library.appendingPathComponent("Application Support/FileProvider")
            ] {
                candidates += contents(of: root, matching: { nameHasBundleBoundary($0.lastPathComponent, bundleID) })
            }
            candidates += recursiveContents(
                of: library.appendingPathComponent("Application Support/com.apple.sharedfilelist"),
                maxDepth: 4,
                matching: { $0.lastPathComponent == "\(bundleID).sfl4" }
            )
            candidates += vendorNestedPaths(bundleID: bundleID, appName: appName, roots: [
                library.appendingPathComponent("Application Support"),
                library.appendingPathComponent("Caches"),
                library.appendingPathComponent("Logs")
            ])
        }

        if appName.count >= 5, !isCommonLaunchAgentName(appName) {
            candidates += contents(of: library.appendingPathComponent("LaunchAgents"), matching: {
                $0.lastPathComponent.contains(appName) && $0.pathExtension == "plist"
            })
        }

        candidates += specialUserRemnants(bundleID: bundleID, appName: appName)

        return dedupeURLs(candidates)
    }

    private func findSystemRemnants(bundleID: String, appName: String) -> [URL] {
        let library = environment.systemLibraryDirectory
        let variants = nameVariants(appName)
        let bundleIDValid = isReverseDNSBundleID(bundleID)
        var candidates: [URL] = [
            library.appendingPathComponent("Application Support/\(appName)"),
            library.appendingPathComponent("Application Support/\(bundleID)"),
            library.appendingPathComponent("LaunchAgents/\(bundleID).plist"),
            library.appendingPathComponent("LaunchDaemons/\(bundleID).plist"),
            library.appendingPathComponent("Preferences/\(bundleID).plist"),
            library.appendingPathComponent("Preferences/\(appName)"),
            library.appendingPathComponent("Preferences/\(appName).plist"),
            library.appendingPathComponent("Receipts/\(bundleID).bom"),
            library.appendingPathComponent("Receipts/\(bundleID).plist"),
            library.appendingPathComponent("Frameworks/\(appName).framework"),
            library.appendingPathComponent("Internet Plug-Ins/\(appName).plugin"),
            library.appendingPathComponent("Input Methods/\(appName).app"),
            library.appendingPathComponent("Input Methods/\(bundleID).app"),
            library.appendingPathComponent("Audio/Plug-Ins/Components/\(appName).component"),
            library.appendingPathComponent("Audio/Plug-Ins/VST/\(appName).vst"),
            library.appendingPathComponent("Audio/Plug-Ins/VST3/\(appName).vst3"),
            library.appendingPathComponent("Audio/Plug-Ins/Digidesign/\(appName).dpm"),
            library.appendingPathComponent("QuickLook/\(appName).qlgenerator"),
            library.appendingPathComponent("PreferencePanes/\(appName).prefPane"),
            library.appendingPathComponent("Screen Savers/\(appName).saver"),
            library.appendingPathComponent("Caches/\(bundleID)"),
            library.appendingPathComponent("Caches/\(appName)"),
            library.appendingPathComponent("Extensions/\(appName).kext"),
            library.appendingPathComponent("StartupItems/\(appName)"),
            library.appendingPathComponent("Logs/\(appName)"),
            library.appendingPathComponent("Logs/\(bundleID)")
        ]

        if appName.count > 3, appName.contains(" ") {
            candidates += [
                library.appendingPathComponent("Application Support/\(variants.nospace)"),
                library.appendingPathComponent("Caches/\(variants.nospace)"),
                library.appendingPathComponent("Logs/\(variants.nospace)"),
                library.appendingPathComponent("Application Support/\(variants.underscore)"),
                library.appendingPathComponent("Application Support/\(variants.hyphen)"),
                library.appendingPathComponent("Preferences/\(variants.nospace)"),
                library.appendingPathComponent("Preferences/\(variants.nospace).plist"),
                library.appendingPathComponent("Preferences/\(variants.underscore)"),
                library.appendingPathComponent("Preferences/\(variants.underscore).plist"),
                library.appendingPathComponent("Preferences/\(variants.hyphen)"),
                library.appendingPathComponent("Preferences/\(variants.hyphen).plist"),
                library.appendingPathComponent("Caches/\(variants.hyphen)"),
                library.appendingPathComponent("Caches/\(variants.lowercaseHyphen)")
            ]
        }

        candidates = candidates.filter { pathExists($0) && !isCollapsedSystemRoot($0) }

        if bundleIDValid {
            for base in [
                library.appendingPathComponent("LaunchAgents"),
                library.appendingPathComponent("LaunchDaemons")
            ] {
                candidates += contents(of: base, matching: {
                    $0.lastPathComponent == "\(bundleID).plist" || $0.lastPathComponent.hasPrefix("\(bundleID).")
                })
            }
            candidates += contents(of: library.appendingPathComponent("PrivilegedHelperTools"), matching: {
                nameStartsWithBundleBoundary($0.lastPathComponent, bundleID)
            })
            candidates += contents(of: URL(fileURLWithPath: "/private/var/db/receipts", isDirectory: true), matching: {
                nameStartsWithBundleBoundary($0.lastPathComponent, bundleID)
            })
            candidates += receiptPayloadPaths(bundleID: bundleID)
            candidates += vendorNestedPaths(bundleID: bundleID, appName: appName, roots: [
                library.appendingPathComponent("Application Support"),
                library.appendingPathComponent("Caches"),
                library.appendingPathComponent("Logs")
            ])
        }

        if appName.count >= 5, !isCommonLaunchAgentName(appName) {
            for base in [
                library.appendingPathComponent("LaunchAgents"),
                library.appendingPathComponent("LaunchDaemons")
            ] {
                candidates += contents(of: base, matching: {
                    !$0.lastPathComponent.hasPrefix("com.apple.")
                        && $0.lastPathComponent.contains(appName)
                        && $0.pathExtension == "plist"
                })
            }
        }

        if !isCommonAppName(appName) {
            let helperVariants = [variants.lowercase, variants.lowercaseNospace, variants.lowercaseHyphen, variants.lowercaseUnderscore]
                .filter { $0.count >= 5 }
            candidates += contents(of: library.appendingPathComponent("PrivilegedHelperTools"), matching: {
                let lower = $0.lastPathComponent.lowercased()
                return !$0.lastPathComponent.hasPrefix("com.apple.")
                    && helperVariants.contains(where: { lower.contains($0) })
            })
        }

        candidates += sharedAppPaths(bundleID: bundleID, appName: appName, root: URL(fileURLWithPath: "/Users/Shared", isDirectory: true))
        if bundleID == "com.raycast.macos" {
            candidates += contents(of: library.appendingPathComponent("Application Support"), matching: {
                $0.lastPathComponent.localizedCaseInsensitiveContains("raycast")
            })
        }

        return dedupeURLs(candidates)
    }

    private func specialUserRemnants(bundleID: String, appName: String) -> [URL] {
        let library = userLibrary()
        var candidates: [URL] = []
        let lower = appName.lowercased()
        if lower.contains("android studio") || bundleID.lowercased().contains("android") {
            candidates += [
                environment.homeDirectory.appendingPathComponent(".android/cache", isDirectory: true),
                environment.homeDirectory.appendingPathComponent(".android/build-cache", isDirectory: true),
                environment.homeDirectory.appendingPathComponent(".android/breakpad", isDirectory: true)
            ].filter(pathExists)
            candidates += contents(of: library.appendingPathComponent("Caches/Google"), matching: {
                $0.lastPathComponent.hasPrefix("AndroidStudio")
            })
            candidates += contents(of: library.appendingPathComponent("Logs/Google"), matching: {
                $0.lastPathComponent.hasPrefix("AndroidStudio")
            })
        }
        if lower.contains("xcode") || bundleID.lowercased().contains("xcode") {
            candidates += [
                library.appendingPathComponent("Developer/Xcode/DerivedData"),
                library.appendingPathComponent("Developer/CoreSimulator/Caches")
            ].filter(pathExists)
            for platform in ["iOS", "macOS", "watchOS", "tvOS", "xrOS"] {
                let deviceSupport = library.appendingPathComponent("Developer/Xcode/\(platform) DeviceSupport", isDirectory: true)
                if pathExists(deviceSupport) {
                    candidates.append(deviceSupport)
                }
            }
        }
        if bundleID.lowercased().contains("jetbrains")
            || ["IntelliJ", "PyCharm", "WebStorm", "GoLand", "RubyMine", "PhpStorm", "CLion", "DataGrip", "Rider"].contains(where: appName.contains) {
            let prefixes = jetBrainsProductPrefixes(appName: appName, bundleID: bundleID)
            candidates += contents(of: library.appendingPathComponent("Caches/JetBrains"), matching: { url in
                prefixes.contains { url.lastPathComponent.hasPrefix($0) }
            })
            candidates += contents(of: library.appendingPathComponent("Logs/JetBrains"), matching: { url in
                prefixes.contains { url.lastPathComponent.hasPrefix($0) }
            })
        }
        if bundleID == "com.raycast.macos" {
            candidates += contents(of: library.appendingPathComponent("Application Support"), matching: {
                $0.lastPathComponent.localizedCaseInsensitiveContains("raycast")
            })
        }
        return candidates
    }

    private func makeItem(
        url: URL,
        category: ApplicationUninstallItem.Category,
        action: ApplicationUninstallItem.Action,
        reviewDetail: String? = nil
    ) -> ApplicationUninstallItem {
        ApplicationUninstallItem(
            id: "\(action.rawValue)-\(url.standardizedFileURL.path)",
            url: url.standardizedFileURL,
            displayName: url.standardizedFileURL.path.replacingOccurrences(of: environment.homeDirectory.path, with: "~"),
            category: category,
            action: action,
            requiresAdmin: needsAdminToRemove(url),
            sizeBytes: pathSizeBytes(url),
            detail: reviewDetail ?? ((try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.formatted(date: .numeric, time: .omitted))
        )
    }

    func category(for url: URL, userLevel: Bool) -> ApplicationUninstallItem.Category {
        let path = url.path
        if path.contains("/LaunchAgents/") || path.contains("/LaunchDaemons/") { return .launchAgent }
        if path.contains("/Caches/") || path.contains("/.cache/") { return .cache }
        if path.contains("/Logs/") { return .logs }
        if path.contains("/Preferences/") || path.hasSuffix(".plist") { return .preferences }
        if path.contains("/Containers/") || path.contains("/Group Containers/") { return .container }
        if path.contains("/WebKit/") || path.contains("/HTTPStorages/") || path.contains("/Cookies/") { return .webData }
        if path.contains("/DiagnosticReports/") { return .diagnosticReport }
        if path.contains("/Receipts/") || path.contains("/private/var/db/receipts/") { return .receipt }
        if path.contains("/Users/Shared/") { return .sharedData }
        if !userLevel { return .systemReview }
        if path.contains("/Application Scripts/") || path.contains("/Plug-Ins/") || path.contains("/QuickLook/") { return .appExtension }
        return .userSupport
    }
}
