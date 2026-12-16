import AppKit
import Darwin
import Foundation

extension ApplicationUninstaller {
    enum HomebrewCaskState: Equatable {
        case installed
        case notInstalled
        case unknown(String)
    }

    struct HomebrewUninstallOutcome {
        let success: Bool
        let message: String
        let state: HomebrewCaskState
    }

    private enum CommandPhase {
        case beforeTrash
        case afterApplicationBundle
    }

    @discardableResult
    func execute(
        plan: ApplicationUninstallPlan,
        options: ExecutionOptions = .commit(),
        progress: ((Progress) -> Void)? = nil
    ) throws -> ApplicationUninstallResult {
        if let blockedReason = plan.blockedReason {
            throw ApplicationUninstallerError.blocked(blockedReason)
        }

        let runID = UUID()
        try appendAuditEvent(
            runID: runID,
            batchID: options.batchID,
            mode: options.mode,
            plan: plan,
            item: nil,
            status: "started",
            message: "开始\(options.mode == .dryRun ? " dry-run" : "卸载")",
            path: plan.application.path
        )
        for item in plan.items {
            try appendAuditEvent(
                runID: runID,
                batchID: options.batchID,
                mode: options.mode,
                plan: plan,
                item: item,
                status: "planned",
                message: item.action.rawValue,
                path: item.url
            )
        }

        if options.isDryRun {
            return dryRunResult(plan: plan, runID: runID, options: options)
        }

        if !plan.keepsSharedData && (plan.zap || plan.trashItems.contains(where: { $0.category != .applicationBundle })),
           hasOtherCopy(plan.application) {
            throw ApplicationUninstallerError.blocked("副本状态已变更，请重新扫描后再卸载。")
        }
        let invalidTrashItems = invalidTrashItems(for: plan)
        if !invalidTrashItems.isEmpty {
            var failedResults: [ApplicationUninstallResult.ItemResult] = []
            for (failedItem, error) in invalidTrashItems {
                try? appendAuditEvent(
                    runID: runID,
                    batchID: options.batchID,
                    mode: options.mode,
                    plan: plan,
                    item: failedItem,
                    status: "failed",
                    message: error.localizedDescription,
                    path: failedItem.url
                )
                failedResults.append(ApplicationUninstallResult.ItemResult(
                    item: failedItem,
                    success: false,
                    message: error.localizedDescription
                ))
            }
            return ApplicationUninstallResult(
                plan: plan,
                itemResults: failedResults,
                warnings: plan.warnings + ["预检失败，未执行外部命令或移动文件：发现 \(failedResults.count) 个不安全路径。"],
                recoveredBytes: 0
            )
        }

        do {
            try prepareTrashDirectoryIfNeeded(for: plan)
        } catch {
            let failedItem = plan.trashItems.first ?? ApplicationUninstallItem(
                id: "preflight-\(plan.application.id)",
                url: plan.application.path,
                displayName: plan.application.path.path,
                category: .applicationBundle,
                action: .moveToTrash,
                requiresAdmin: plan.application.requiresAdmin,
                sizeBytes: plan.application.sizeBytes,
                detail: nil
            )
            try? appendAuditEvent(
                runID: runID,
                batchID: options.batchID,
                mode: options.mode,
                plan: plan,
                item: failedItem,
                status: "failed",
                message: error.localizedDescription,
                path: failedItem.url
            )
            return ApplicationUninstallResult(
                plan: plan,
                itemResults: [
                    ApplicationUninstallResult.ItemResult(item: failedItem, success: false, message: error.localizedDescription)
                ],
                warnings: plan.warnings + ["预检失败，未执行外部命令或移动文件：\(error.localizedDescription)"],
                recoveredBytes: 0
            )
        }

        progress?(Progress(title: "准备卸载", detail: plan.application.displayName))
        var results: [ApplicationUninstallResult.ItemResult] = []
        var recoveredBytes: Int64 = 0
        var warnings = plan.warnings

        var appBundleRemovedByHomebrew = false
        for commandItem in plan.commandItems where commandPhase(for: commandItem) == .beforeTrash {
            if commandItem.category == .homebrew, let cask = plan.application.homebrewCask {
                progress?(Progress(title: "Homebrew 卸载", detail: cask))
                let brewResult: HomebrewUninstallOutcome
                do {
                    try appendAuditEvent(
                        runID: runID,
                        batchID: options.batchID,
                        mode: options.mode,
                        plan: plan,
                        item: commandItem,
                        status: "command-started",
                        message: commandItem.displayName,
                        path: nil
                    )
                    brewResult = uninstallHomebrewCask(cask, appPath: plan.application.path, zap: plan.zap)
                } catch {
                    brewResult = HomebrewUninstallOutcome(
                        success: false,
                        message: "审计日志写入失败，已拒绝执行 Homebrew 命令：\(error.localizedDescription)",
                        state: .unknown(error.localizedDescription)
                    )
                }
                if brewResult.success {
                    appBundleRemovedByHomebrew = !fileManager.fileExists(atPath: plan.application.path.path)
                } else {
                    warnings.append(brewResult.message)
                }
                try? appendAuditEvent(
                    runID: runID,
                    batchID: options.batchID,
                    mode: options.mode,
                    plan: plan,
                    item: commandItem,
                    status: brewResult.success ? "command-ok" : "command-failed",
                    message: brewResult.message,
                    path: nil
                )
                results.append(ApplicationUninstallResult.ItemResult(
                    item: commandItem,
                    success: brewResult.success,
                    message: brewResult.message
                ))
                if !brewResult.success {
                    switch brewResult.state {
                    case .installed:
                        return ApplicationUninstallResult(
                            plan: plan,
                            itemResults: results,
                            warnings: warnings + ["Homebrew 仍记录该 cask，已拒绝手动删除 App，避免包管理状态损坏。"],
                            recoveredBytes: recoveredBytes
                        )
                    case .unknown(let message):
                        return ApplicationUninstallResult(
                            plan: plan,
                            itemResults: results,
                            warnings: warnings + ["无法确认 Homebrew cask 状态（\(message)），已拒绝手动删除 App。"],
                            recoveredBytes: recoveredBytes
                        )
                    case .notInstalled:
                        break
                    }
                }
                continue
            }

            do {
                try appendAuditEvent(
                    runID: runID,
                    batchID: options.batchID,
                    mode: options.mode,
                    plan: plan,
                    item: commandItem,
                    status: "command-started",
                    message: commandItem.displayName,
                    path: nil
                )
                let commandResult = executePlannedCommand(commandItem, plan: plan)
                try? appendAuditEvent(
                    runID: runID,
                    batchID: options.batchID,
                    mode: options.mode,
                    plan: plan,
                    item: commandItem,
                    status: commandResult.success ? "command-ok" : "command-failed",
                    message: commandResult.message,
                    path: nil
                )
                results.append(commandResult)
                if !commandResult.success {
                    warnings.append(commandResult.message)
                    if commandItem.id.hasPrefix("quit-") {
                        return ApplicationUninstallResult(
                            plan: plan,
                            itemResults: results,
                            warnings: warnings + ["运行中的应用未正常退出，已停止卸载；未移动任何文件。"],
                            recoveredBytes: recoveredBytes
                        )
                    }
                }
            } catch {
                let message = "审计日志写入失败，已拒绝执行命令：\(error.localizedDescription)"
                results.append(ApplicationUninstallResult.ItemResult(item: commandItem, success: false, message: message))
                warnings.append(message)
                if commandItem.id.hasPrefix("quit-") {
                    return ApplicationUninstallResult(
                        plan: plan,
                        itemResults: results,
                        warnings: warnings + ["运行中应用退出前置命令未执行，已停止卸载；未移动任何文件。"],
                        recoveredBytes: recoveredBytes
                    )
                }
            }
        }

        for item in plan.items {
            guard item.action == .moveToTrash else {
                if item.action == .reviewOnly {
                    results.append(ApplicationUninstallResult.ItemResult(item: item, success: true, message: "仅提示，未删除"))
                    try? appendAuditEvent(
                        runID: runID,
                        batchID: options.batchID,
                        mode: options.mode,
                        plan: plan,
                        item: item,
                        status: "review-only",
                        message: "仅提示，未删除",
                        path: item.url
                    )
                }
                continue
            }
            if appBundleRemovedByHomebrew && item.category == .applicationBundle {
                results.append(ApplicationUninstallResult.ItemResult(item: item, success: true, message: "已由 Homebrew 移除"))
                recoveredBytes += item.sizeBytes
                try? appendAuditEvent(
                    runID: runID,
                    batchID: options.batchID,
                    mode: options.mode,
                    plan: plan,
                    item: item,
                    status: "removed-by-homebrew",
                    message: "已由 Homebrew 移除",
                    path: item.url
                )
                continue
            }
            guard let url = item.url else { continue }
            progress?(Progress(title: "移到废纸篓", detail: url.lastPathComponent))
            do {
                try appendAuditEvent(
                    runID: runID,
                    batchID: options.batchID,
                    mode: options.mode,
                    plan: plan,
                    item: item,
                    status: "trash-started",
                    message: "准备移到废纸篓",
                    path: url
                )
                let destination = try moveToTrash(item, plan: plan)
                if destination == nil && item.category == .applicationBundle { throw ApplicationUninstallerError.invalidPath(url.path) }
                results.append(ApplicationUninstallResult.ItemResult(item: item, success: true, message: "已移到废纸篓"))
                recoveredBytes += item.sizeBytes
                try? appendAuditEvent(
                    runID: runID,
                    batchID: options.batchID,
                    mode: options.mode,
                    plan: plan,
                    item: item,
                    status: destination == nil ? "skipped" : "trashed",
                    message: destination == nil ? "项目已不存在" : "已移到废纸篓",
                    path: url, trashURL: destination
                )
                AppLogger.shared.info("应用卸载：已移到废纸篓 \(url.path)")
            } catch {
                results.append(ApplicationUninstallResult.ItemResult(item: item, success: false, message: error.localizedDescription))
                try? appendAuditEvent(
                    runID: runID,
                    batchID: options.batchID,
                    mode: options.mode,
                    plan: plan,
                    item: item,
                    status: "failed",
                    message: error.localizedDescription,
                    path: url
                )
                AppLogger.shared.error("应用卸载失败：\(url.path) \(error.localizedDescription)")
                if item.category == .applicationBundle { break }
            }
        }

        let appBundleSucceeded = results.contains { $0.item.category == .applicationBundle && $0.success }
            || appBundleRemovedByHomebrew
        if appBundleSucceeded {
            for commandItem in plan.commandItems where commandPhase(for: commandItem) == .afterApplicationBundle {
                try? appendAuditEvent(
                    runID: runID,
                    batchID: options.batchID,
                    mode: options.mode,
                    plan: plan,
                    item: commandItem,
                    status: "command-started",
                    message: commandItem.displayName,
                    path: nil
                )
                let commandResult = executePlannedCommand(commandItem, plan: plan)
                results.append(commandResult)
                try? appendAuditEvent(
                    runID: runID,
                    batchID: options.batchID,
                    mode: options.mode,
                    plan: plan,
                    item: commandItem,
                    status: commandResult.success ? "command-ok" : "command-failed",
                    message: commandResult.message,
                    path: nil
                )
                if !commandResult.success {
                    warnings.append(commandResult.message)
                }
            }

            if backgroundItemsMayRemain(bundleID: plan.application.bundleID) {
                warnings.append("系统后台项目数据库仍包含 \(plan.application.bundleID)，请到“系统设置 > 通用 > 登录项与扩展”中确认残留项。")
            }
            let systemExtensions = systemExtensionsForBundle(plan.application.bundleID)
            if !systemExtensions.isEmpty {
                warnings.append("检测到系统扩展残留：\(systemExtensions.map(\.lastPathComponent).joined(separator: "、"))，需要在系统设置中手动移除。")
            }
        }

        return ApplicationUninstallResult(
            plan: plan,
            itemResults: results,
            warnings: warnings,
            recoveredBytes: recoveredBytes
        )
    }

    func uninstallHistory(limit: Int = 200) -> [ApplicationUninstallAuditEntry] {
        guard limit > 0,
              let data = try? Data(contentsOf: environment.uninstallAuditLogURL),
              let text = String(data: data, encoding: .utf8) else {
            return []
        }
        let decoder = JSONDecoder()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).suffix(limit * 3)
        let entries = lines.compactMap { line -> ApplicationUninstallAuditEntry? in
            guard let lineData = String(line).data(using: .utf8) else { return nil }
            return try? decoder.decode(ApplicationUninstallAuditEntry.self, from: lineData)
        }
        return Array(entries.suffix(limit).reversed())
    }

    func prepareAdministratorAuthorizationIfNeeded(for plans: [ApplicationUninstallPlan]) {
        let needsAdmin = plans.contains { plan in
            plan.trashItems.contains { $0.requiresAdmin }
        }
        guard needsAdmin,
              environment.runExternalCommands,
              let osascript = firstExecutable(named: "osascript", in: ["/usr/bin"]) else {
            return
        }
        let script = "do shell script \"/usr/bin/true\" with administrator privileges"
        _ = try? runner.run(executable: osascript, arguments: ["-e", script], timeout: 60)
    }

    func recordBatchAudit(batchID: UUID, mode: ExecutionOptions.Mode, status: String, message: String) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let record: [String: Any] = [
            "time": formatter.string(from: Date()),
            "batchID": batchID.uuidString,
            "mode": mode.rawValue,
            "status": status,
            "message": message
        ]
        if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
            do {
                let logURL = environment.uninstallAuditLogURL
                try fileManager.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                var line = data
                line.append(Data("\n".utf8))
                if fileManager.fileExists(atPath: logURL.path) {
                    let handle = try FileHandle(forWritingTo: logURL)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: line)
                } else {
                    try line.write(to: logURL, options: .atomic)
                }
            } catch {
                AppLogger.shared.error("应用卸载审计写入失败：\(error.localizedDescription)")
            }
        }
    }

    private func dryRunResult(
        plan: ApplicationUninstallPlan,
        runID: UUID,
        options: ExecutionOptions
    ) -> ApplicationUninstallResult {
        var results: [ApplicationUninstallResult.ItemResult] = []
        for item in plan.items {
            let message: String
            let success: Bool
            switch item.action {
            case .command:
                message = "dry-run：将执行 \(item.displayName)"
                success = true
            case .moveToTrash:
                if let url = item.url {
                    let safe = validateDeletionPath(url, allowApplicationBundle: isApplicationBundleItem(item, in: plan))
                    success = safe
                    message = safe ? "dry-run：将移到废纸篓" : "dry-run：路径被保护，commit 时会拒绝"
                } else {
                    success = false
                    message = "dry-run：缺少路径，commit 时会拒绝"
                }
            case .reviewOnly:
                message = "dry-run：仅提示，不删除"
                success = true
            case .skipped:
                message = "dry-run：跳过"
                success = true
            }
            results.append(ApplicationUninstallResult.ItemResult(item: item, success: success, message: message))
            try? appendAuditEvent(
                runID: runID,
                batchID: options.batchID,
                mode: options.mode,
                plan: plan,
                item: item,
                status: "dry-run",
                message: message,
                path: item.url
            )
        }
        return ApplicationUninstallResult(
            plan: plan,
            itemResults: results,
            warnings: plan.warnings + ["dry-run 未执行任何外部命令，也未移动文件。"],
            recoveredBytes: 0
        )
    }

    private func appendAuditEvent(
        runID: UUID,
        batchID: UUID,
        mode: ExecutionOptions.Mode,
        plan: ApplicationUninstallPlan,
        item: ApplicationUninstallItem?,
        status: String,
        message: String,
        path: URL?, trashURL: URL? = nil
    ) throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var record: [String: Any] = [
            "time": formatter.string(from: Date()),
            "runID": runID.uuidString,
            "batchID": batchID.uuidString,
            "mode": mode.rawValue,
            "status": status,
            "app": plan.application.displayName,
            "bundleID": plan.application.bundleID,
            "appPath": plan.application.path.path,
            "message": message
        ]
        if let trashURL {
            record["trashPath"] = trashURL.path
            record["trashIdentity"] = pathIdentity(trashURL)
        }
        if let item {
            record["itemID"] = item.id
            record["itemCategory"] = item.category.rawValue
            record["itemAction"] = item.action.rawValue
            record["itemDisplayName"] = item.displayName
            record["itemSizeBytes"] = item.sizeBytes
        }
        if let path {
            record["path"] = path.standardizedFileURL.path
        }

        let logURL = environment.uninstallAuditLogURL
        try fileManager.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        data.append(Data("\n".utf8))
        if fileManager.fileExists(atPath: logURL.path) {
            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: logURL, options: .atomic)
        }
    }

    private func invalidTrashItems(for plan: ApplicationUninstallPlan) -> [(ApplicationUninstallItem, ApplicationUninstallerError)] {
        plan.trashItems.compactMap { item in
            guard let url = item.url else {
                return (item, ApplicationUninstallerError.invalidPath(item.displayName))
            }
            guard validateDeletionPath(url, allowApplicationBundle: isApplicationBundleItem(item, in: plan)) else {
                return (item, ApplicationUninstallerError.invalidPath(url.path))
            }
            return nil
        }
    }

    private func prepareTrashDirectoryIfNeeded(for plan: ApplicationUninstallPlan) throws {
        let needsConfiguredTrash = !environment.useSystemTrash || plan.trashItems.contains(where: { item in
            item.requiresAdmin && (item.url.map(pathExists) ?? false)
        })
        if needsConfiguredTrash, plan.trashItems.contains(where: { item in
            item.url.map(pathExists) ?? false
        }) {
            try prepareConfiguredTrashDirectory()
        }
    }

    func isApplicationBundleItem(_ item: ApplicationUninstallItem, in plan: ApplicationUninstallPlan) -> Bool {
        guard item.category == .applicationBundle, let url = item.url else { return false }
        return url.standardizedFileURL.path == plan.application.path.standardizedFileURL.path
    }

    private func commandPhase(for item: ApplicationUninstallItem) -> CommandPhase {
        if item.id.hasPrefix("homebrew-") || item.id.hasPrefix("quit-") {
            return .beforeTrash
        }
        return .afterApplicationBundle
    }

    private func executePlannedCommand(
        _ item: ApplicationUninstallItem,
        plan: ApplicationUninstallPlan
    ) -> ApplicationUninstallResult.ItemResult {
        let message: String
        let success: Bool
        switch item.id {
        case _ where item.id.hasPrefix("quit-"):
            success = terminateApplication(plan.application)
            message = success ? "已请求应用正常退出" : "应用未响应正常退出；未执行强制结束"
        case _ where item.id.hasPrefix("launchservices-"):
            stopLaunchServices(bundleID: plan.application.bundleID, appPath: plan.application.path)
            unregisterAppBundle(plan.application.path)
            refreshLaunchServices()
            success = true
            message = "已处理 LaunchServices 记录"
        case _ where item.id.hasPrefix("helpers-"):
            let rawIDs = String(item.id.dropFirst("helpers-".count))
            let helperIDs = rawIDs.split(separator: ",").map(String.init).filter(isReverseDNSBundleID)
            bootoutLoginItemHelpers(helperIDs)
            success = true
            message = helperIDs.isEmpty ? "没有可处理的 helper Bundle ID" : "已 bootout 登录项 helper"
        case _ where item.id.hasPrefix("dock-"):
            removeAppsFromDock(appPath: plan.application.path, bundleID: plan.application.bundleID)
            success = true
            message = "已处理 Dock 条目"
        default:
            success = false
            message = "未知命令项，已拒绝执行：\(item.displayName)"
        }
        return ApplicationUninstallResult.ItemResult(item: item, success: success, message: message)
    }
}
