import AppKit
import CryptoKit
import ImageIO
import MacToolCore
import UniformTypeIdentifiers

enum FileTools {
    static func renamed(_ urls: [URL], pattern: String) throws -> [(URL, URL)] {
        var seen = Set<String>()
        return try urls.enumerated().map { index, url in
            let ext = url.hasDirectoryPath ? "" : url.pathExtension
            let base = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
            let name = pattern.replacingOccurrences(of: "{n}", with: String(index + 1))
                .replacingOccurrences(of: "{name}", with: base)
            guard !["", ".", ".."].contains(name), !name.contains("/"), !name.contains(":"),
                  name.rangeOfCharacter(from: .controlCharacters) == nil else { throw CocoaError(.fileWriteInvalidFileName) }
            let dest = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? name : name + "." + ext)
            guard seen.insert(dest.path.lowercased()).inserted,
                  dest.path == url.path || !FileManager.default.fileExists(atPath: dest.path) else { throw CocoaError(.fileWriteFileExists) }
            return (url, dest)
        }
    }

    static func rename(_ plan: [(URL, URL)]) throws {
        var moved: [(URL, URL)] = []
        do {
            for pair in plan where pair.0.path != pair.1.path {
                try FileManager.default.moveItem(at: pair.0, to: pair.1)
                moved.append(pair)
            }
        } catch {
            var failed = [String]()
            for pair in moved.reversed() {
                do { try FileManager.default.moveItem(at: pair.1, to: pair.0) }
                catch { failed.append(pair.1.path) }
            }
            if !failed.isEmpty { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "以下文件未能还原\n" + failed.joined(separator: "\n")]) }
            throw error
        }
    }

    static func relative(_ url: URL, to directory: URL) -> String {
        let a = url.standardizedFileURL.pathComponents, b = directory.standardizedFileURL.pathComponents
        let n = zip(a, b).prefix { $0 == $1 }.count
        let path = (Array(repeating: "..", count: b.count - n) + a.dropFirst(n)).joined(separator: "/")
        return path.isEmpty ? "." : path
    }

    static func hash(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 1 << 20), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func footprint(_ url: URL) throws -> String {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey,.isRegularFileKey,.isSymbolicLinkKey]
        var bytes: Int64 = 0
        var count = 0
        var incomplete = false
        func add(_ file: URL) throws {
            let info = try file.resourceValues(forKeys: keys)
            guard info.isRegularFile == true && info.isSymbolicLink != true else { return }
            bytes += Int64(info.totalFileAllocatedSize ?? 0)
            count += 1
        }
        if url.hasDirectoryPath {
            guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), errorHandler: { _,_ in incomplete = true; return true }) else { throw CocoaError(.fileReadNoPermission) }
            for case let file as URL in files { do { try add(file) } catch { incomplete = true } }
        } else { try add(url) }
        return "\(count) 个文件 · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))" + (incomplete ? "（部分不可读）" : "")
    }

    static func convert(_ data: Data, to url: URL, quality: Double = 0.82) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 16384
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let type = url.pathExtension.lowercased()
        let result = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(result, (type == "jpg" ? UTType.jpeg : .png).identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw CocoaError(.fileWriteUnknown) }
        if type == "webp" {
            guard let tool = SystemCapabilities.firstAvailableTool(["cwebp"]) else { throw ArchiveActionError.missingTool("cwebp") }
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: root) }
            let input = root.appendingPathComponent("input.png"), output = root.appendingPathComponent("result.webp")
            try result.write(to: input)
            let process = try BoundedCommandRunner().run(executableURL: tool, arguments: ["-quiet", "-q", String(Int(quality * 100)), input.path, "-o", output.path], timeout: 60, outputLimit: 65536)
            guard process.status == 0 else { throw CocoaError(.fileWriteUnknown) }
            try Data(contentsOf: output).write(to: url, options: .withoutOverwriting)
        } else { try (result as Data).write(to: url, options: .withoutOverwriting) }
    }

    @MainActor static func run(_ tool: FinderTool, urls: [URL]) {
        guard tool.visible(urls) else { return }
        NSApp.activate(ignoringOtherApps: true)
        switch tool {
        case .names: copy(urls.map { $0.hasDirectoryPath ? $0.lastPathComponent : $0.deletingPathExtension().lastPathComponent }.joined(separator: "\n"))
        case .relative:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.directoryURL = urls.first?.deletingLastPathComponent()
            panel.prompt = "选择基准目录"
            if panel.runModal() == .OK, let directory = panel.url { copy(urls.map { relative($0, to: directory) }.joined(separator: "\n")) }
        case .rename:
            guard let pattern = MacDialog.input("批量重命名", fields: [("名称规则", "{name}-{n}")], detail: "{name} 为原名，{n} 从 1 开始，保留扩展名。", verb: "预览")?.first else { return }
            do {
                let pairs = try renamed(urls, pattern: pattern)
                let alert = NSAlert()
                alert.messageText = "重命名 \(pairs.count) 项？"
                alert.accessoryView = MacDialog.report(pairs.map { "\($0.0.lastPathComponent)   →   \($0.1.lastPathComponent)" }.joined(separator: "\n"))
                alert.addSafeConfirmation("确认重命名")
                if alert.runModal() == .alertSecondButtonReturn { try rename(pairs) }
            } catch { MacDialog.message("重命名失败", error.localizedDescription) }
        case .convert, .size, .digest:
            var format: String?
            if tool == .convert {
                let formats = ["png", "jpg", "webp"]
                guard let i = MacDialog.choose("转换副本", options: formats, message: "写入同目录，不覆盖原文件。最长边 16384 像素，WebP 需要 cwebp。") else { return }
                format = formats[i]
            }
            DispatchQueue.global(qos: .userInitiated).async { [format] in
                let report = urls.map { url -> String in
                    do {
                        if let format {
                            let out = url.deletingPathExtension().appendingPathExtension("converted." + format)
                            try convert(Data(contentsOf: url), to: out)
                            return out.lastPathComponent
                        }
                        return url.lastPathComponent + "   " + (try tool == .size ? footprint(url) : hash(url))
                    } catch { return "\(url.lastPathComponent)   \(error.localizedDescription)" }
                }.joined(separator: "\n")
                DispatchQueue.main.async { MacDialog.showReport(tool.title, report) }
            }
        }
    }

    @MainActor static func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    @MainActor static func run(_ shortcut: FinderShortcut, urls: [URL]) {
        guard shortcut.visible(urls), let first = urls.first else { return }
        if let id = shortcut.application, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else if let template = shortcut.template, first.hasDirectoryPath, urls.count == 1 {
            let source = URL(fileURLWithPath: template)
            let target = first.appendingPathComponent(source.lastPathComponent)
            do {
                let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink == false else { throw CocoaError(.fileReadUnsupportedScheme) }
                let alert = NSAlert()
                alert.messageText = "从模板创建副本？"
                alert.informativeText = source.path + "\n→ " + target.path
                alert.addSafeConfirmation("创建")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
                try FileManager.default.copyItem(at: source, to: target)
                NSWorkspace.shared.activateFileViewerSelecting([target])
            } catch { MacDialog.message("无法创建模板副本", error.localizedDescription) }
        } else { MacDialog.message("请重新选择打开方式或模板文件") }
    }
}
