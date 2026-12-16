import AppKit
import Foundation
import GRDB
import ImageIO
import MacToolCore

struct ClipboardHistorySearchFilter {
    static let empty = ClipboardHistorySearchFilter()
    var applicationKey: String?
    var favoritesOnly: Bool

    init(applicationKey: String? = nil, favoritesOnly: Bool = false) {
        self.applicationKey = applicationKey
        self.favoritesOnly = favoritesOnly
    }
}

final class ClipboardHistoryStore: @unchecked Sendable {
    private enum Constants {
        static let inlineDataLimit = 32 * 1024
        static let thumbnailMaxPixelSize = 108
    }

    // Publish a validated key and database together. The UI reads status and
    // search results while the processing queue retries keychain access.
    private struct StorageState {
        var databaseQueue: DatabaseQueue?
        var crypto: (any ClipboardCryptoProviding)?
        var error: Error?
    }

    // Access only inside the active GRDB queue. Values omit the lazy clipboard payloads.
    private var cachedItems: [ClipboardHistoryItem]?
    private let stateLock = NSLock()
    private var storageState = StorageState()
    private var snapshot: StorageState { stateLock.withLock { storageState } }
    private let rootDirectory: URL
    private let databaseURL: URL
    private let legacyDatabaseURL: URL?
    private let blobDirectory: URL
    private let thumbnailDirectory: URL
    private let thumbnailCacheDirectory: URL
    private let legacyHistoryURL: URL?
    private let fileManager: FileManager
    private let managesKeychain: Bool
    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()
    var initializationError: Error? { snapshot.error }

    private final class FileMutationJournal {
        var createdBlobDirectories: [URL] = []
        var deletedBlobDirectories: Set<URL> = []
        var deletedItemIDs: Set<String> = []
        var inserted: [ClipboardHistoryItem] = []
        var toggledFavorite: UUID?
    }

    var encryptionStatus: String {
        let state = snapshot
        if let initializationError = state.error { return "已暂停 · \(initializationError.localizedDescription)" }
        guard state.databaseQueue != nil else { return "正在初始化…" }
        return state.crypto?.statusDescription ?? "已暂停"
    }

    init(
        rootDirectory: URL = AppPaths.clipboardDirectory,
        databaseURL: URL = AppPaths.clipboardDatabaseURL,
        legacyDatabaseURL: URL? = nil,
        blobDirectory: URL = AppPaths.clipboardBlobDirectory,
        thumbnailDirectory: URL = AppPaths.clipboardThumbnailDirectory,
        thumbnailCacheDirectory: URL = AppPaths.clipboardThumbnailCacheDirectory,
        legacyHistoryURL: URL? = AppPaths.clipboardHistoryURL,
        fileManager: FileManager = .default,
        cryptoProvider: (any ClipboardCryptoProviding)? = nil,
        openingQueue: DispatchQueue? = nil
    ) {
        self.rootDirectory = rootDirectory
        self.databaseURL = databaseURL
        self.legacyDatabaseURL = legacyDatabaseURL ?? (
            databaseURL.standardizedFileURL == AppPaths.clipboardDatabaseURL.standardizedFileURL
                ? AppPaths.legacyClipboardDatabaseURL
                : nil
        )
        self.blobDirectory = blobDirectory
        self.thumbnailDirectory = thumbnailDirectory
        self.thumbnailCacheDirectory = thumbnailCacheDirectory
        self.legacyHistoryURL = legacyHistoryURL
        self.fileManager = fileManager
        managesKeychain = cryptoProvider == nil
        jsonEncoder.dateEncodingStrategy = .iso8601
        jsonDecoder.dateDecodingStrategy = .iso8601

        storageState.crypto = cryptoProvider
        if let openingQueue {
            // The controller queues all subsequent loads on this same serial queue.
            openingQueue.async { self.openStorage() }
        } else {
            openStorage()
        }
    }

    private func openStorage() {
        clearThumbnailCache()
        do {
            try retryKeyAccess()
        } catch {
            AppLogger.shared.error("剪贴板加密存储初始化失败，已暂停记录：\(error.localizedDescription)")
        }
    }

    deinit {
        clearThumbnailCache()
    }

    func retryKeyAccess() throws {
        var candidate = snapshot
        do {
            try createSecureDirectory(rootDirectory)
            try createSecureDirectory(blobDirectory)
            try createSecureDirectory(thumbnailDirectory)
            try createSecureDirectory(thumbnailCacheDirectory)
            if managesKeychain {
                candidate.crypto = try KeychainClipboardCryptoProvider(createIfMissing: !fileManager.fileExists(atPath: databaseURL.path))
            }
            // Initial keychain denial happens before the database is opened.
            if candidate.databaseQueue == nil {
                var configuration = Configuration()
                configuration.prepareDatabase { db in
                    try db.execute(sql: "PRAGMA journal_mode = WAL")
                    try db.execute(sql: "PRAGMA foreign_keys = ON")
                }
                let queue = try DatabaseQueue(path: databaseURL.path, configuration: configuration)
                try Self.migrator.migrate(queue)
                candidate.databaseQueue = queue
            }
            try secureDatabaseFiles()
            // Verify key continuity before retention or deduplication can delete an existing row.
            if let payload = try candidate.databaseQueue?.read({ db in
                try Data.fetchOne(db, sql: "SELECT encryptedItem FROM clipboard_items ORDER BY sortKey DESC LIMIT 1")
            }) {
                guard let crypto = candidate.crypto else { throw ClipboardCryptoError.keyMissing }
                _ = try crypto.open(payload)
            }
            candidate.error = nil
            stateLock.withLock { storageState = candidate }
        } catch {
            candidate.error = error
            stateLock.withLock { storageState = candidate }
            throw error
        }
    }

    func clearUndecryptableHistory() throws {
        guard let databaseQueue = snapshot.databaseQueue else {
            for url in [databaseURL, URL(fileURLWithPath: databaseURL.path + "-wal"), URL(fileURLWithPath: databaseURL.path + "-shm")] {
                if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
            }
            for directory in [blobDirectory, thumbnailDirectory, thumbnailCacheDirectory] {
                if fileManager.fileExists(atPath: directory.path) { try fileManager.removeItem(at: directory) }
            }
            if managesKeychain { try KeychainClipboardCryptoProvider.resetKey() }
            try retryKeyAccess()
            return
        }
        try databaseQueue.write { db in
            cachedItems = nil
            try db.execute(sql: "DELETE FROM clipboard_contents")
            try db.execute(sql: "DELETE FROM clipboard_items")
        }
        for directory in [blobDirectory, thumbnailDirectory, thumbnailCacheDirectory] {
            if fileManager.fileExists(atPath: directory.path) { try fileManager.removeItem(at: directory) }
        }
        try retryKeyAccess()
    }

    func storageSize() -> Int64 {
        let urls = [databaseURL, URL(fileURLWithPath: databaseURL.path + "-wal"),
                    URL(fileURLWithPath: databaseURL.path + "-shm"), blobDirectory, thumbnailDirectory]
        return urls.reduce(0) { total, url in
            total + (Self.allocatedSize(at: url, fileManager: fileManager) ?? 0)
        }
    }

    func loadHistory(maxHistoryCount: Int, retentionDays: Int,
                     byteLimit: Int64 = .max, firstPage: (@Sendable ([ClipboardHistoryItem]) -> Void)? = nil) throws -> [ClipboardHistoryItem] {
        _ = try requireCrypto()
        try migrateLegacySQLiteIfNeeded()
        try migrateLegacyJSONIfNeeded()
        try removeOrphanedBlobDirectories()
        try performWrite { db, journal in
            try enforceLimits(db, journal: journal, retentionDays: retentionDays, maximum: maxHistoryCount, byteLimit: byteLimit)
        }
        return try fetchItems(firstPage: firstPage)
    }

    func insert(_ item: ClipboardHistoryItem, maxHistoryCount: Int, retentionDays: Int, byteLimit: Int64 = .max) throws -> [ClipboardHistoryItem] {
        let crypto = try requireCrypto()
        let databaseQueue = try requireDatabase()
        try performWrite(databaseQueue: databaseQueue) { db, journal in
            let hash = contentHash(for: item.storedTypes, crypto: crypto)
            let duplicatedFavorite = try Bool.fetchOne(
                db,
                sql: "SELECT MAX(isFavorite) FROM clipboard_items WHERE contentHash = ?",
                arguments: [hash]
            ) ?? false
            var storedItem = item
            if duplicatedFavorite { storedItem.isFavorite = true }
            let duplicateIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM clipboard_items WHERE contentHash = ?",
                arguments: [hash]
            )
            if let id = duplicateIDs.first, let payload = try Data.fetchOne(db, sql: "SELECT encryptedItem FROM clipboard_items WHERE id = ?", arguments: [id]) {
                let old = try jsonDecoder.decode(ClipboardHistoryItem.self, from: crypto.open(payload))
                storedItem.group = storedItem.group ?? old.group
                storedItem.recognizedText = storedItem.recognizedText ?? old.recognizedText
            }
            try deleteItems(db, ids: duplicateIDs, journal: journal)
            try insertItem(db, storedItem, crypto: crypto, contentHash: hash, journal: journal)
            try enforceLimits(db, journal: journal, retentionDays: retentionDays, maximum: maxHistoryCount, byteLimit: byteLimit)
        }
        try secureDatabaseFiles()
        return try fetchItems()
    }

    func search(_ query: String, filter: ClipboardHistorySearchFilter = .empty, limit: Int) throws -> [ClipboardHistoryItem] {
        Self.matching(try fetchItems(), query: query, filter: filter, limit: limit)
    }

    static func matching(_ items: [ClipboardHistoryItem], query: String, filter: ClipboardHistorySearchFilter = .empty, limit: Int) -> [ClipboardHistoryItem] {
        let safeLimit = max(0, limit)
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let tokens = normalizedQuery.split(separator: " ").map(String.init)
        let day = DateFormatter()
        day.calendar = Calendar(identifier: .gregorian)
        day.dateFormat = "yyyy-MM-dd"
        return items.lazy.filter { item in
            if filter.favoritesOnly && !item.isFavorite { return false }
            if let key = filter.applicationKey {
                if key.hasPrefix("app:"), item.sourceBundleIdentifier != String(key.dropFirst(4)) { return false }
                if key.hasPrefix("app-name:"), item.sourceApplicationName != String(key.dropFirst(9)) { return false }
            }
            guard !normalizedQuery.isEmpty else { return true }
            let searchable = ([
                item.previewText, item.recognizedText ?? "", item.group ?? "",
                item.plainText,
                item.metadata.detailText,
                item.sourceApplicationName
            ] + item.metadata.fileNames + item.metadata.sourcePaths)
                .joined(separator: "\n")
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            if normalizedQuery.hasPrefix("group:"), item.isFavorite,
               item.group?.lowercased() == String(normalizedQuery.dropFirst(6)) { return true }
            if searchable.contains(normalizedQuery) { return true }
            return tokens.allSatisfy { word in
                if word.hasPrefix("date:") { return day.string(from: item.createdAt) == word.dropFirst(5) }
                if word.hasPrefix("app:") { return (item.sourceApplicationName + item.sourceBundleIdentifier).lowercased().contains(String(word.dropFirst(4))) }
                if word.hasPrefix("type:") { return item.metadata.contentType.contains(String(word.dropFirst(5))) }
                if word.hasPrefix("group:") { return item.isFavorite && item.group?.lowercased() == String(word.dropFirst(6)) }
                return searchable.contains(word)
            }
        }.prefix(safeLimit).map { $0 }
    }

    func loadStoredTypes(itemID: UUID) throws -> [ClipboardStoredType] {
        let crypto = try requireCrypto()
        return try requireDatabase().read { db in
            try loadStoredTypes(db, itemID: itemID, crypto: crypto)
        }
    }

    private func loadStoredTypes(_ db: Database, itemID: UUID, crypto: any ClipboardCryptoProviding) throws -> [ClipboardStoredType] {
        let rows = try Row.fetchAll(
            db,
            sql: "SELECT storageMode, encryptedData, blobFileName FROM clipboard_contents WHERE itemId = ? ORDER BY sortOrder",
            arguments: [itemID.uuidString]
        )
        return try rows.map { row in
            let mode: String = row["storageMode"]
            let encrypted: Data
            if mode == "inline" {
                guard let data: Data = row["encryptedData"] else { throw ClipboardCryptoError.invalidCiphertext }
                encrypted = data
            } else {
                guard let fileName: String = row["blobFileName"] else { throw ClipboardCryptoError.invalidCiphertext }
                encrypted = try Data(contentsOf: blobDirectory.appendingPathComponent(fileName))
            }
            return try jsonDecoder.decode(ClipboardStoredType.self, from: crypto.open(encrypted))
        }
    }

    func delete(_ itemID: UUID) throws -> [ClipboardHistoryItem] {
        try performWrite { db, journal in
            try deleteItems(db, ids: [itemID.uuidString], journal: journal)
        }
        return try fetchItems()
    }

    func toggleFavorite(_ itemID: UUID) throws -> [ClipboardHistoryItem] {
        try performWrite { db, journal in
            journal.toggledFavorite = itemID
            try db.execute(
                sql: "UPDATE clipboard_items SET isFavorite = CASE isFavorite WHEN 1 THEN 0 ELSE 1 END WHERE id = ?",
                arguments: [itemID.uuidString]
            )
        }
        return try fetchItems()
    }

    func clearUnfavorited() throws -> [ClipboardHistoryItem] {
        try performWrite { db, journal in
            try deleteItems(
                db,
                ids: String.fetchAll(db, sql: "SELECT id FROM clipboard_items WHERE isFavorite = 0"),
                journal: journal
            )
        }
        return try fetchItems()
    }

    func clearAll() throws -> [ClipboardHistoryItem] {
        try performWrite { db, journal in
            try deleteItems(db, ids: String.fetchAll(db, sql: "SELECT id FROM clipboard_items"), journal: journal)
        }
        clearThumbnailCache()
        return []
    }

    func clearItems(kind: ClipboardContentKind) throws -> [ClipboardHistoryItem] {
        let ids = try fetchItems().filter { $0.metadata.contentType == kind.title && !$0.isFavorite }.map { $0.id.uuidString }
        try performWrite { db, journal in try deleteItems(db, ids: ids, journal: journal) }
        return try fetchItems()
    }

    func countItems(kind: ClipboardContentKind) throws -> Int {
        try fetchItems().filter { $0.metadata.contentType == kind.title && !$0.isFavorite }.count
    }

    func thumbnailURL(for item: ClipboardHistoryItem) -> URL? {
        let url = thumbnailCacheDirectory.appendingPathComponent("\(item.id.uuidString).jpg")
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func ensureThumbnail(for itemID: UUID) throws -> URL? {
        let crypto = try requireCrypto()
        let cacheURL = thumbnailCacheDirectory.appendingPathComponent("\(itemID.uuidString).jpg")
        if fileManager.fileExists(atPath: cacheURL.path) { return cacheURL }
        let encryptedURL = thumbnailDirectory.appendingPathComponent("\(itemID.uuidString).thumb")
        if fileManager.fileExists(atPath: encryptedURL.path) {
            let data = try crypto.open(Data(contentsOf: encryptedURL))
            try secureWrite(data, to: cacheURL)
            return cacheURL
        }
        guard let imageData = try imageData(for: itemID),
              let thumbnailData = Self.makeThumbnailData(from: imageData) else { return nil }
        try secureWrite(crypto.seal(thumbnailData), to: encryptedURL)
        try secureWrite(thumbnailData, to: cacheURL)
        return cacheURL
    }

    func clearThumbnailCache() {
        try? fileManager.removeItem(at: thumbnailCacheDirectory)
    }

    func fetchItems(firstPage: (@Sendable ([ClipboardHistoryItem]) -> Void)? = nil) throws -> [ClipboardHistoryItem] {
        let crypto = try requireCrypto()
        return try requireDatabase().read { db in
            if let cachedItems { return cachedItems }
            // One consistent read snapshot, keyset pagination avoids OFFSET and bounds ciphertext memory.
            var items: [ClipboardHistoryItem] = []
            let pageSize = 128
            var cursor: (Double, String)?
            while true {
                let fields = "SELECT id, sortKey, encryptedItem, isFavorite FROM clipboard_items"
                let order = " ORDER BY sortKey DESC, id DESC LIMIT ?"
                let rows: [Row]
                if let cursor {
                    rows = try Row.fetchAll(db, sql: fields + " WHERE (sortKey, id) < (?, ?)" + order,
                                            arguments: [cursor.0, cursor.1, pageSize])
                } else {
                    rows = try Row.fetchAll(db, sql: fields + order, arguments: [pageSize])
                }
                for row in rows {
                    let encrypted: Data = row["encryptedItem"]
                    var item = try jsonDecoder.decode(ClipboardHistoryItem.self, from: crypto.open(encrypted))
                    item.createdAt = Date(timeIntervalSince1970: row["sortKey"])
                    item.storedTypes = []
                    item.isFavorite = row["isFavorite"]
                    items.append(item)
                }
                guard rows.count == pageSize, let last = rows.last else { break }
                if cursor == nil { firstPage?(items) }
                cursor = (last["sortKey"], last["id"])
            }
            cachedItems = items
            return items
        }
    }

    private func enforceLimits(_ db: Database, journal: FileMutationJournal, retentionDays: Int, maximum: Int, byteLimit: Int64) throws {
        if retentionDays > 0, let cutoff = Calendar.current.date(byAdding: .day, value: -retentionDays, to: Date()) {
            let ids = try String.fetchAll(db, sql: "SELECT id FROM clipboard_items WHERE isFavorite = 0 AND sortKey < ?",
                                          arguments: [cutoff.timeIntervalSince1970])
            try deleteItems(db, ids: ids, journal: journal)
        }
        let totals = try Row.fetchOne(db, sql: "SELECT COUNT(*) AS n, COALESCE(SUM(byteCount),0) AS bytes FROM clipboard_items WHERE isFavorite = 0")
        var count: Int = totals?["n"] ?? 0
        var bytes: Int64 = totals?["bytes"] ?? 0
        guard count > maximum || bytes > byteLimit else { return }
        var ids: [String] = []
        let rows = try Row.fetchCursor(db, sql: "SELECT id, byteCount FROM clipboard_items WHERE isFavorite = 0 ORDER BY sortKey, id")
        while count > maximum || bytes > byteLimit, let row = try rows.next() {
            ids.append(row["id"])
            let size: Int64 = row["byteCount"]
            bytes -= size
            count -= 1
        }
        try deleteItems(db, ids: ids, journal: journal)
    }

    func annotate(_ id: UUID, group: String? = nil, text: String? = nil) throws -> [ClipboardHistoryItem] {
        let crypto = try requireCrypto()
        try requireDatabase().write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT encryptedItem, isFavorite FROM clipboard_items WHERE id = ?", arguments: [id.uuidString]) else { return }
            var item = try jsonDecoder.decode(ClipboardHistoryItem.self, from: crypto.open(row["encryptedItem"]))
            item.isFavorite = row["isFavorite"]
            if let group { item.group = group; item.isFavorite = true }
            if let text { item.recognizedText = text }
            let value = try crypto.seal(jsonEncoder.encode(item))
            try db.execute(sql: "UPDATE clipboard_items SET encryptedItem = ?, isFavorite = ? WHERE id = ?", arguments: [value, item.isFavorite, id.uuidString])
        }
        try requireDatabase().read { _ in cachedItems = nil }
        return try fetchItems()
    }

    private func insertItem(
        _ db: Database,
        _ item: ClipboardHistoryItem,
        crypto: any ClipboardCryptoProviding,
        contentHash: String,
        journal: FileMutationJournal
    ) throws {
        let totalBytes = item.storedTypes.reduce(0) { $0 + $1.data.count }
        var metadata = item.metadata
        metadata.contentByteCount = totalBytes
        var encryptedItem = item
        encryptedItem.metadata = metadata
        encryptedItem.storedTypes = []
        journal.inserted.append(encryptedItem)
        let payload = try crypto.seal(jsonEncoder.encode(encryptedItem))
        try db.execute(
            sql: "INSERT INTO clipboard_items (id, sortKey, isFavorite, contentHash, encryptedItem, byteCount) VALUES (?, ?, ?, ?, ?, ?)",
            arguments: [item.id.uuidString, item.createdAt.timeIntervalSince1970, item.isFavorite, contentHash, payload, totalBytes]
        )

        let blobFolderName = "object-\(UUID().uuidString)"
        let blobFolderURL = blobDirectory.appendingPathComponent(blobFolderName, isDirectory: true)
        var registeredBlobFolder = false
        for (index, storedType) in item.storedTypes.enumerated() {
            let sealed = try crypto.seal(jsonEncoder.encode(storedType))
            let useBlob = storedType.data.count > Constants.inlineDataLimit || Self.isRichOrImageType(storedType.type)
            let fileName: String?
            let inlineData: Data?
            if useBlob {
                if !registeredBlobFolder {
                    journal.createdBlobDirectories.append(blobFolderURL)
                    registeredBlobFolder = true
                }
                fileName = "\(blobFolderName)/\(index).blob"
                inlineData = nil
                try secureWrite(sealed, to: blobDirectory.appendingPathComponent(fileName!))
            } else {
                fileName = nil
                inlineData = sealed
            }
            try db.execute(
                sql: "INSERT INTO clipboard_contents (itemId, sortOrder, storageMode, encryptedData, blobFileName, byteCount) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: [item.id.uuidString, index, useBlob ? "blob" : "inline", inlineData, fileName, storedType.data.count]
            )
        }
    }

    private func deleteItems(_ db: Database, ids: [String], journal: FileMutationJournal) throws {
        for id in ids {
            let fileNames = try String.fetchAll(
                db,
                sql: "SELECT blobFileName FROM clipboard_contents WHERE itemId = ? AND blobFileName IS NOT NULL",
                arguments: [id]
            )
            for fileName in fileNames {
                guard let directoryName = Self.blobDirectoryName(from: fileName) else { continue }
                journal.deletedBlobDirectories.insert(blobDirectory.appendingPathComponent(directoryName, isDirectory: true))
            }
            journal.deletedItemIDs.insert(id)
            if !journal.inserted.isEmpty { journal.inserted.removeAll { $0.id.uuidString == id } }
            try db.execute(sql: "DELETE FROM clipboard_contents WHERE itemId = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM clipboard_items WHERE id = ?", arguments: [id])
        }
    }

    private func imageData(for itemID: UUID) throws -> Data? {
        try loadStoredTypes(itemID: itemID).first { Self.isImageType($0.type) }?.data
    }

    private func migrateLegacyJSONIfNeeded() throws {
        guard let legacyHistoryURL, fileManager.fileExists(atPath: legacyHistoryURL.path) else { return }
        let items = try jsonDecoder.decode([ClipboardHistoryItem].self, from: Data(contentsOf: legacyHistoryURL))
        try importLegacy(items, source: "json")
        try? fileManager.removeItem(at: legacyHistoryURL)
    }

    private func importLegacy(_ items: [ClipboardHistoryItem], source: String) throws {
        let crypto = try requireCrypto()
        try performWrite { db, journal in
            for range in ClipboardPrivacyPolicy.batchRanges(itemCount: items.count) {
                for item in items[range] {
                    try importLegacyItem(item, source: source, crypto: crypto, db: db, journal: journal)
                }
            }
        }
    }

    private func importLegacyItem(_ original: ClipboardHistoryItem, source: String,
                                  crypto: any ClipboardCryptoProviding, db: Database,
                                  journal: FileMutationJournal) throws {
        var item = original
        let hash = contentHash(for: item.storedTypes, crypto: crypto)
        // A restored legacy file may contain additional rows. Track verified imports individually.
        let marker = crypto.authenticationHash(Data("\(source):\(item.id.uuidString):\(hash)".utf8))
        try db.execute(sql: "INSERT OR IGNORE INTO clipboard_imports(token) VALUES (?)", arguments: [marker])
        guard db.changesCount == 1 else { return }
        if let existing = try String.fetchOne(db, sql: "SELECT contentHash FROM clipboard_items WHERE id = ?",
                                               arguments: [item.id.uuidString]) {
            // Keep edits to a previously imported item. Preserve both on a UUID collision.
            if existing == hash {
                guard try loadStoredTypes(db, itemID: item.id, crypto: crypto) == item.storedTypes else {
                    throw ClipboardMigrationError.validationFailed
                }
                return
            }
            item.id = UUID()
        }
        try insertItem(db, item, crypto: crypto, contentHash: hash, journal: journal)
        guard let payload = try Data.fetchOne(db, sql: "SELECT encryptedItem FROM clipboard_items WHERE id = ?",
                                              arguments: [item.id.uuidString]),
              try jsonDecoder.decode(ClipboardHistoryItem.self, from: crypto.open(payload)).id == item.id,
              try loadStoredTypes(db, itemID: item.id, crypto: crypto) == item.storedTypes else {
            throw ClipboardMigrationError.validationFailed
        }
    }

    private func migrateLegacySQLiteIfNeeded() throws {
        guard let legacyDatabaseURL,
              legacyDatabaseURL.standardizedFileURL != databaseURL.standardizedFileURL,
              fileManager.fileExists(atPath: legacyDatabaseURL.path) else { return }
        var configuration = Configuration()
        configuration.readonly = true
        let legacyQueue = try DatabaseQueue(path: legacyDatabaseURL.path, configuration: configuration)
        let legacyBlobDirectory = rootDirectory.appendingPathComponent("blobs", isDirectory: true)
        let crypto = try requireCrypto()
        var hasItems = false
        try performWrite { destination, journal in
            // Keep the source snapshot open for the transaction. At most one record's
            // attachments need to be resident while it is encrypted and verified.
            try legacyQueue.read { source in
                guard try source.tableExists("clipboard_items") else { return }
                let cursor = try Row.fetchCursor(source, sql: "SELECT * FROM clipboard_items ORDER BY createdAt ASC")
                let formatter = ISO8601DateFormatter.clipboardStore
                while let row = try cursor.next() {
                    var item = try Self.legacyItem(from: row, formatter: formatter)
                    let contentRows = try Row.fetchAll(
                        source,
                        sql: "SELECT pasteboardType, storageMode, inlineData, blobFileName FROM clipboard_contents WHERE itemId = ? ORDER BY sortOrder",
                        arguments: [row["id"] as String]
                    )
                    guard !contentRows.isEmpty else { throw ClipboardMigrationError.invalidLegacyContent }
                    item.storedTypes = try contentRows.map { contentRow in
                        let type: String = contentRow["pasteboardType"]
                        let mode: String = contentRow["storageMode"]
                        if mode == "inline", let data: Data = contentRow["inlineData"] {
                            return ClipboardStoredType(type: type, data: data)
                        }
                        guard mode == "blob", let name: String = contentRow["blobFileName"] else {
                            throw ClipboardMigrationError.invalidLegacyContent
                        }
                        let url = legacyBlobDirectory.appendingPathComponent(name)
                        return ClipboardStoredType(type: type, data: try Data(contentsOf: url))
                    }
                    try importLegacyItem(item, source: "sqlite", crypto: crypto, db: destination, journal: journal)
                    hasItems = true
                }
            }
        }
        try legacyQueue.close()
        if hasItems { cleanupLegacySQLite(legacyDatabaseURL) }
    }

    private func cleanupLegacySQLite(_ legacyDatabaseURL: URL) {
        let legacyBlobDirectory = rootDirectory.appendingPathComponent("blobs", isDirectory: true)
        do {
            try fileManager.removeItem(at: legacyDatabaseURL)
        } catch {
            AppLogger.shared.error("旧剪贴板库清理失败，将在下次加载时重试。")
            return
        }
        for suffix in ["-wal", "-shm"] {
            try? fileManager.removeItem(at: URL(fileURLWithPath: legacyDatabaseURL.path + suffix))
        }
        try? fileManager.removeItem(at: legacyBlobDirectory)
        try? fileManager.removeItem(at: rootDirectory.appendingPathComponent("thumbnails", isDirectory: true))
    }

    private func requireCrypto() throws -> any ClipboardCryptoProviding {
        let state = snapshot
        if let error = state.error { throw error }
        guard let crypto = state.crypto else { throw ClipboardCryptoError.keyMissing }
        return crypto
    }

    private func requireDatabase() throws -> DatabaseQueue {
        let state = snapshot
        if let error = state.error { throw error }
        guard let databaseQueue = state.databaseQueue else { throw ClipboardMigrationError.databaseUnavailable }
        return databaseQueue
    }

    private func performWrite(
        databaseQueue: DatabaseQueue? = nil,
        _ updates: (Database, FileMutationJournal) throws -> Void
    ) throws {
        let queue = try databaseQueue ?? requireDatabase()
        let journal = FileMutationJournal()
        do {
            try queue.writeWithoutTransaction { db in
                try db.inTransaction {
                    try updates(db, journal)
                    return .commit
                }
                // Publish the delta only after COMMIT and before another reader enters the queue.
                applyCommittedChanges(journal)
            }
            cleanupCommittedFileDeletions(journal)
        } catch {
            for directory in journal.createdBlobDirectories {
                try? fileManager.removeItem(at: directory)
            }
            throw error
        }
    }

    private func applyCommittedChanges(_ journal: FileMutationJournal) {
        guard cachedItems != nil else { return }
        if !journal.deletedItemIDs.isEmpty {
            let removed = Set(journal.deletedItemIDs.compactMap(UUID.init(uuidString:)))
            cachedItems?.removeAll { removed.contains($0.id) }
        }
        if let id = journal.toggledFavorite, let index = cachedItems?.firstIndex(where: { $0.id == id }) {
            cachedItems?[index].isFavorite.toggle()
        }
        if journal.inserted.count > 1 {
            cachedItems?.append(contentsOf: journal.inserted)
            cachedItems?.sort { lhs, rhs in
                lhs.createdAt == rhs.createdAt ? lhs.id.uuidString > rhs.id.uuidString : lhs.createdAt > rhs.createdAt
            }
            return
        }
        for item in journal.inserted {
            let index = cachedItems?.firstIndex {
                $0.createdAt < item.createdAt || ($0.createdAt == item.createdAt && $0.id.uuidString < item.id.uuidString)
            } ?? cachedItems?.count ?? 0
            cachedItems?.insert(item, at: index)
        }
    }

    private func cleanupCommittedFileDeletions(_ journal: FileMutationJournal) {
        // Each insertion uses a new object UUID. A freshly created item may also be trimmed in this transaction.
        for directory in journal.deletedBlobDirectories {
            try? fileManager.removeItem(at: directory)
        }
        for id in journal.deletedItemIDs {
            try? fileManager.removeItem(at: thumbnailDirectory.appendingPathComponent("\(id).thumb"))
            try? fileManager.removeItem(at: thumbnailCacheDirectory.appendingPathComponent("\(id).jpg"))
        }
    }

    private func removeOrphanedBlobDirectories() throws {
        let referencedNames = try requireDatabase().read { db in
            try String.fetchAll(
                db,
                sql: "SELECT blobFileName FROM clipboard_contents WHERE blobFileName IS NOT NULL"
            )
        }
        let referencedDirectories = Set(referencedNames.compactMap(Self.blobDirectoryName(from:)))
        let directories = try fileManager.contentsOfDirectory(
            at: blobDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        for directory in directories {
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true && !referencedDirectories.contains(directory.lastPathComponent) {
                try? fileManager.removeItem(at: directory)
            }
        }
    }

    private static func blobDirectoryName(from fileName: String) -> String? {
        let normalized = fileName.replacingOccurrences(of: "\\", with: "/")
        guard let first = normalized.split(separator: "/", omittingEmptySubsequences: true).first else { return nil }
        let name = String(first)
        return name == "." || name == ".." ? nil : name
    }

    private func contentHash(for types: [ClipboardStoredType], crypto: any ClipboardCryptoProviding) -> String {
        var data = Data()
        let includesMultipleItems = types.contains { $0.itemIndex != 0 }
        for type in types.sorted(by: {
            $0.itemIndex == $1.itemIndex ? $0.type < $1.type : $0.itemIndex < $1.itemIndex
        }) {
            if includesMultipleItems {
                data.append(Data("\(type.itemIndex)".utf8)); data.append(0)
            }
            data.append(Data(type.type.utf8)); data.append(0); data.append(type.data); data.append(0)
        }
        return crypto.authenticationHash(data)
    }

    private func createSecureDirectory(_ url: URL) throws {
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private func secureWrite(_ data: Data, to url: URL) throws {
        try createSecureDirectory(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func secureDatabaseFiles() throws {
        for suffix in ["", "-wal", "-shm"] {
            let url = URL(fileURLWithPath: databaseURL.path + suffix)
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
    }

    private static let migrator: DatabaseMigrator = {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("createEncryptedClipboardHistoryV2") { db in
            try db.create(table: "clipboard_items", ifNotExists: true) { table in
                table.column("id", .text).primaryKey()
                table.column("sortKey", .double).notNull().indexed()
                table.column("isFavorite", .boolean).notNull().defaults(to: false).indexed()
                table.column("contentHash", .text).notNull().indexed()
                table.column("encryptedItem", .blob).notNull()
                table.column("byteCount", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "clipboard_contents", ifNotExists: true) { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("itemId", .text).notNull().indexed()
                table.column("sortOrder", .integer).notNull()
                table.column("storageMode", .text).notNull()
                table.column("encryptedData", .blob)
                table.column("blobFileName", .text)
                table.column("byteCount", .integer).notNull()
                table.foreignKey(["itemId"], references: "clipboard_items", columns: ["id"], onDelete: .cascade)
            }
        }
        migrator.registerMigration("trackLegacyClipboardImports") { db in
            try db.execute(sql: "CREATE TABLE clipboard_imports (token TEXT PRIMARY KEY NOT NULL)")
            try db.execute(sql: "CREATE INDEX clipboard_page ON clipboard_items(sortKey, id)")
        }
        return migrator
    }()

    private static func legacyItem(from row: Row, formatter: ISO8601DateFormatter) throws -> ClipboardHistoryItem {
        guard let id = UUID(uuidString: row["id"]) else { throw ClipboardMigrationError.invalidLegacyContent }
        let created: String = row["createdAt"]
        let sourcePaths: String = row["sourcePathsJson"]
        let fileNames: String = row["fileNamesJson"]
        let pasteboardTypes: String = row["pasteboardTypesJson"]
        let metadata = ClipboardContentMetadata(
            contentType: row["contentType"],
            detailText: row["detailText"],
            sourcePaths: decodeLegacyArray(sourcePaths),
            fileNames: decodeLegacyArray(fileNames),
            pasteboardTypes: decodeLegacyArray(pasteboardTypes),
            imagePixelWidth: row["imagePixelWidth"],
            imagePixelHeight: row["imagePixelHeight"],
            thumbnailFileName: nil,
            contentByteCount: row["byteCount"]
        )
        return ClipboardHistoryItem(
            id: id,
            createdAt: formatter.date(from: created) ?? ISO8601DateFormatter().date(from: created) ?? Date(),
            sourceApplicationName: row["sourceApplicationName"],
            sourceBundleIdentifier: row["sourceBundleIdentifier"],
            plainText: row["plainText"],
            previewText: row["previewText"],
            storedTypes: [],
            isFavorite: row["isFavorite"],
            metadata: metadata
        )
    }

    private static func decodeLegacyArray(_ string: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(string.utf8))) ?? []
    }

    private static func isRichOrImageType(_ type: String) -> Bool {
        let lower = type.lowercased()
        return ["image", "png", "tiff", "jpeg", "jpg", "heic", "rtf", "html", "webarchive"].contains { lower.contains($0) }
    }

    private static func isImageType(_ type: String) -> Bool {
        let lower = type.lowercased()
        return ["image", "png", "tiff", "jpeg", "jpg", "heic"].contains { lower.contains($0) }
    }

    private static func makeThumbnailData(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: Constants.thumbnailMaxPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }

    private static func allocatedSize(at url: URL, fileManager: FileManager) -> Int64? {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            return (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize).map(Int64.init)
        }
        let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey])
        var total: Int64 = 0
        while let fileURL = enumerator?.nextObject() as? URL {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey]), values.isRegularFile == true {
                total += Int64(values.totalFileAllocatedSize ?? 0)
            }
        }
        return total
    }
}

private enum ClipboardMigrationError: LocalizedError {
    case validationFailed
    case invalidLegacyContent
    case databaseUnavailable

    var errorDescription: String? {
        switch self {
        case .validationFailed: return "旧剪贴板历史迁移校验失败，未删除原数据库，可稍后重试。"
        case .invalidLegacyContent: return "旧剪贴板历史包含无法读取的内容，原数据库已保留。"
        case .databaseUnavailable: return "剪贴板数据库不可用。"
        }
    }
}

private extension ISO8601DateFormatter {
    static var clipboardStore: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}
