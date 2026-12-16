import AppKit
import UniformTypeIdentifiers

enum ArchiveConflict: Int { case keepBoth, skip, stop }

extension ArchiveBrowserEntry {
    static func selection(_ entries: [Self], under paths: Set<String>) -> [Self] {
        entries.filter { entry in
            var path = entry.path
            while !path.isEmpty {
                if paths.contains(path) { return true }
                guard let i = path.lastIndex(of: "/") else { break }
                path = String(path[..<i])
            }
            return false
        }
    }

    static func estimate(_ entries: [Self]) -> String {
        let bytes = entries.reduce(Int64(0)) { sum, entry in
            let size = max(0, entry.size ?? 0)
            return sum + min(size, Int64.max - sum)
        }
        return "\(entries.count) 项 · 预计 " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

final class ArchivePromise: NSObject, NSFilePromiseProviderDelegate, Sendable {
    let service: ArchiveBrowserService
    let path: String
    let entries: [ArchiveBrowserEntry]
    let password: String?
    let status: @MainActor @Sendable (String) -> Void
    static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        return queue
    }()
    init(service: ArchiveBrowserService, path: String, entries: [ArchiveBrowserEntry], password: String?,
         status: @escaping @MainActor @Sendable (String) -> Void) {
        self.service = service
        self.path = path
        self.entries = entries
        self.password = password
        self.status = status
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
        (path as NSString).lastPathComponent
    }
    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        DispatchQueue.main.async { self.status("正在提取 \(self.path)…") }
        do {
            try service.export(entries: entries, path: path, to: url, password: password)
            DispatchQueue.main.async { self.status("已提取 \(url.lastPathComponent)") }
            completionHandler(nil)
        } catch {
            DispatchQueue.main.async { self.status(error.localizedDescription) }
            completionHandler(error)
        }
    }
}

enum ArchivePreviewCache {
    private struct Marker: Codable {
        let name: String
        let saved: Date
        let modified: Date
        let size: Int
    }

    static func mark(_ file: URL, in folder: URL, now: Date = Date()) {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let values = try? file.resourceValues(forKeys: keys), values.isSymbolicLink == false,
              values.isRegularFile == true, let modified = values.contentModificationDate, let size = values.fileSize,
              file.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") else { return }
        let name = String(file.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1))
        let marker = Marker(name: name, saved: now, modified: modified, size: size)
        try? JSONEncoder().encode(marker).write(to: folder.appendingPathComponent(".preview.json"), options: .withoutOverwriting)
    }

    static func cleanExpired(root: URL = FileManager.default.temporaryDirectory.appendingPathComponent("MacAssistantArchivePreview"),
                             now: Date = Date()) {
        let fm = FileManager.default
        guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            let marker = folder.appendingPathComponent(".preview.json")
            guard (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  (try? marker.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  let data = try? Data(contentsOf: marker), let record = try? JSONDecoder().decode(Marker.self, from: data),
                  now.timeIntervalSince(record.saved) > 7 * 86400 else { continue }
            let file = folder.appendingPathComponent(record.name)
            guard file.resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path + "/"),
                  let items = fm.enumerator(at: folder, includingPropertiesForKeys: nil),
                  let urls = items.allObjects as? [URL], urls.count <= 128,
                  urls.allSatisfy({ path in
                      guard let flags = try? path.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
                            flags.isSymbolicLink == false else { return false }
                      return path.path == marker.path || path.path == file.path ||
                          (flags.isDirectory == true && file.path.hasPrefix(path.path + "/"))
                  }),
                  let props = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  props.contentModificationDate == record.modified, props.fileSize == record.size else { continue }
            try? fm.removeItem(at: folder)
        }
    }
}
