import AppKit
import XCTest
import GRDB
import MacToolCore
@testable import MacToolApp

final class ClipboardHistoryStoreTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDownWithError() throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try super.tearDownWithError()
    }

    func testInsertReadsStoredTypesAndSplitsInlineAndBlobStorage() throws {
        let fixture = try makeStoreFixture()
        let smallText = ClipboardStoredType(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("hello".utf8))
        let largeHTML = ClipboardStoredType(type: NSPasteboard.PasteboardType.html.rawValue, data: Data(repeating: 65, count: 40_000))
        let item = makeItem(
            preview: "hello",
            plainText: "hello",
            storedTypes: [smallText, largeHTML],
            metadata: makeMetadata(contentType: "富文本", pasteboardTypes: [smallText.type, largeHTML.type])
        )

        let loaded = try fixture.store.insert(item, maxHistoryCount: 20, retentionDays: 30)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].storedTypes.count, 0)
        XCTAssertEqual(try fixture.store.loadStoredTypes(itemID: item.id), [smallText, largeHTML])
        XCTAssertTrue(try containsFile(in: fixture.blobDirectory))
    }

    func testMultiplePasteboardItemsRoundTripAndAffectDuplicateHash() throws {
        let fixture = try makeStoreFixture()
        let firstType = ClipboardStoredType(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("first".utf8), itemIndex: 0)
        let secondType = ClipboardStoredType(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("second".utf8), itemIndex: 1)
        let firstItem = makeItem(preview: "two items", plainText: "first\nsecond", storedTypes: [firstType, secondType])
        _ = try fixture.store.insert(firstItem, maxHistoryCount: 20, retentionDays: 30)

        XCTAssertEqual(try fixture.store.loadStoredTypes(itemID: firstItem.id), [firstType, secondType])

        let regrouped = makeItem(
            preview: "one item",
            plainText: "first\nsecond",
            storedTypes: [firstType, ClipboardStoredType(type: secondType.type, data: secondType.data, itemIndex: 0)]
        )
        let loaded = try fixture.store.insert(regrouped, maxHistoryCount: 20, retentionDays: 30)
        XCTAssertEqual(loaded.count, 2)
    }

    func testLegacyStoredTypeDefaultsToFirstPasteboardItem() throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "type": NSPasteboard.PasteboardType.string.rawValue,
            "data": Data("legacy".utf8).base64EncodedString()
        ])
        let decoded = try JSONDecoder().decode(ClipboardStoredType.self, from: payload)
        XCTAssertEqual(decoded.itemIndex, 0)
    }

    func testNegativeSearchLimitReturnsEmptyInsteadOfCrashing() throws {
        let fixture = try makeStoreFixture()
        let storedType = ClipboardStoredType(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("safe".utf8))
        _ = try fixture.store.insert(
            makeItem(preview: "safe", plainText: "safe", storedTypes: [storedType]),
            maxHistoryCount: 20,
            retentionDays: 30
        )
        XCTAssertTrue(try fixture.store.search("", limit: -1).isEmpty)
    }

    func testFavoriteGroupsAndOCRSurviveIndependentLimitsAndDuplicate() throws {
        let store = try makeStoreFixture().store
        func item(_ value: String, saved: Bool = false) -> ClipboardHistoryItem {
            makeItem(preview: value, plainText: value, storedTypes: [
                ClipboardStoredType(type: "public.utf8-plain-text", data: Data(value.utf8))
            ], isFavorite: saved)
        }
        let first = item("sample", saved: true)
        _ = try store.insert(first, maxHistoryCount: 1, retentionDays: 30)
        _ = try store.annotate(first.id, group: "My Group", text: "截图识别")
        for value in ["old", "new", "sample"] {
            _ = try store.insert(item(value), maxHistoryCount: 1, retentionDays: 30)
        }
        let all = try store.loadHistory(maxHistoryCount: 1, retentionDays: 30)
        XCTAssertEqual(Set(all.map(\.previewText)), ["sample", "new"])
        for query in ["group:My Group", "截图识别"] {
            XCTAssertEqual(try store.search(query, limit: 10).map(\.previewText), ["sample"])
        }
    }

    func testDuplicateInsertKeepsFavoriteState() throws {
        let fixture = try makeStoreFixture()
        let storedType = ClipboardStoredType(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("same".utf8))
        let first = makeItem(preview: "same", plainText: "same", storedTypes: [storedType], isFavorite: true)
        let second = makeItem(preview: "same", plainText: "same", storedTypes: [storedType], isFavorite: false)

        _ = try fixture.store.insert(first, maxHistoryCount: 20, retentionDays: 30)
        let loaded = try fixture.store.insert(second, maxHistoryCount: 20, retentionDays: 30)

        XCTAssertEqual(loaded.map(\.id), [second.id])
        XCTAssertTrue(loaded[0].isFavorite)
    }

    func testFTSSearchFindsPreviewPlainTextFilePathAndSourceApp() throws {
        let fixture = try makeStoreFixture()
        let storedType = ClipboardStoredType(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("Quarterly budget notes".utf8))
        let item = makeItem(
            sourceApplicationName: "Google Chrome",
            preview: "Quarterly budget",
            plainText: "Quarterly budget notes",
            storedTypes: [storedType],
            metadata: makeMetadata(
                contentType: "文件",
                detailText: "文件 · budget.txt",
                sourcePaths: ["/Users/example/Documents/budget.txt"],
                fileNames: ["budget.txt"],
                pasteboardTypes: [storedType.type]
            )
        )
        _ = try fixture.store.insert(item, maxHistoryCount: 20, retentionDays: 30)

        XCTAssertEqual(try fixture.store.search("Quarterly", limit: 10).map(\.id), [item.id])
        XCTAssertEqual(try fixture.store.search("budget", limit: 10).map(\.id), [item.id])
        XCTAssertEqual(try fixture.store.search("Chrome", limit: 10).map(\.id), [item.id])
        XCTAssertEqual(
            try fixture.store.search(
                "budget",
                filter: ClipboardHistorySearchFilter(applicationKey: "app:com.example.test"),
                limit: 10
            ).map(\.id),
            [item.id]
        )
        XCTAssertTrue(
            try fixture.store.search(
                "budget",
                filter: ClipboardHistorySearchFilter(favoritesOnly: true),
                limit: 10
            ).isEmpty
        )
    }

    func testDeleteAndClearRemoveBlobAndThumbnailFiles() throws {
        let fixture = try makeStoreFixture()
        let imageType = ClipboardStoredType(type: NSPasteboard.PasteboardType.png.rawValue, data: try makePNGData())
        let largeType = ClipboardStoredType(type: "public.html", data: Data(repeating: 66, count: 40_000))
        let item = makeItem(
            preview: "图片",
            plainText: "",
            storedTypes: [imageType, largeType],
            metadata: makeMetadata(contentType: "图片", pasteboardTypes: [imageType.type, largeType.type], imagePixelWidth: 2, imagePixelHeight: 2)
        )

        _ = try fixture.store.insert(item, maxHistoryCount: 20, retentionDays: 30)
        XCTAssertNotNil(try fixture.store.ensureThumbnail(for: item.id))
        XCTAssertTrue(try containsFile(in: fixture.blobDirectory))
        XCTAssertTrue(try containsFile(in: fixture.thumbnailDirectory))

        _ = try fixture.store.delete(item.id)
        XCTAssertFalse(try containsFile(in: fixture.blobDirectory))
        XCTAssertFalse(try containsFile(in: fixture.thumbnailDirectory))
    }

    func testLegacyJSONMigrationPreservesMetadataAndStoredTypes() throws {
        let root = try makeTemporaryDirectory()
        let legacyURL = root.appendingPathComponent("clipboard-history.json")
        let storedType = ClipboardStoredType(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("legacy".utf8))
        let item = makeItem(
            preview: "legacy",
            plainText: "legacy",
            storedTypes: [storedType],
            isFavorite: true,
            metadata: makeMetadata(contentType: "文本", detailText: "文本 · 纯文本", pasteboardTypes: [storedType.type])
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([item]).write(to: legacyURL, options: .atomic)

        let fixture = try makeStoreFixture(rootDirectory: root, legacyHistoryURL: legacyURL)
        let loaded = try fixture.store.loadHistory(maxHistoryCount: 20, retentionDays: 30)

        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].id, item.id)
        XCTAssertTrue(loaded[0].isFavorite)
        XCTAssertEqual(loaded[0].metadata.detailText, "文本 · 纯文本")
        XCTAssertEqual(try fixture.store.loadStoredTypes(itemID: item.id), [storedType])
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("clipboard-history.json.migrated").path))
    }

    func testDatabaseAndBlobDoNotContainPlaintext() throws {
        let fixture = try makeStoreFixture()
        let secret = "TOP-SECRET-CLIPBOARD-VALUE"
        let storedType = ClipboardStoredType(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(secret.utf8))
        _ = try fixture.store.insert(
            makeItem(preview: secret, plainText: secret, storedTypes: [storedType]),
            maxHistoryCount: 20,
            retentionDays: 30
        )

        let allFiles = try FileManager.default.subpathsOfDirectory(atPath: fixture.rootDirectory.path)
        for relativePath in allFiles {
            let url = fixture.rootDirectory.appendingPathComponent(relativePath)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            let data = try Data(contentsOf: url)
            XCTAssertNil(data.range(of: Data(secret.utf8)), "明文出现在 \(relativePath)")
        }
    }

    func testWrongEncryptionKeyCannotReadHistory() throws {
        let root = try makeTemporaryDirectory()
        let fixture = try makeStoreFixture(rootDirectory: root)
        let storedType = ClipboardStoredType(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("encrypted".utf8))
        _ = try fixture.store.insert(
            makeItem(preview: "encrypted", plainText: "encrypted", storedTypes: [storedType]),
            maxHistoryCount: 20,
            retentionDays: 30
        )
        let clipboardDirectory = root.appendingPathComponent("Clipboard", isDirectory: true)
        let reopened = ClipboardHistoryStore(
            rootDirectory: clipboardDirectory,
            databaseURL: clipboardDirectory.appendingPathComponent("clipboard-v2.sqlite"),
            blobDirectory: fixture.blobDirectory,
            thumbnailDirectory: fixture.thumbnailDirectory,
            thumbnailCacheDirectory: clipboardDirectory.appendingPathComponent("cache-2"),
            legacyHistoryURL: nil,
            cryptoProvider: EphemeralClipboardCryptoProvider(keyData: Data(repeating: 0x3C, count: 32))
        )
        XCTAssertThrowsError(try reopened.loadHistory(maxHistoryCount: 20, retentionDays: 30))
        XCTAssertThrowsError(try reopened.loadHistory(maxHistoryCount: 0, retentionDays: 30))
        XCTAssertEqual(try fixture.store.loadHistory(maxHistoryCount: 20, retentionDays: 30).count, 1)
    }

    func testRetryOpensDatabaseAfterInitialDirectoryFailure() throws {
        let root = try makeTemporaryDirectory()
        let blocked = root.appendingPathComponent("Clipboard")
        try Data("blocked".utf8).write(to: blocked)
        let fixture = try makeStoreFixture(rootDirectory: root)
        XCTAssertNotNil(fixture.store.initializationError)
        try FileManager.default.removeItem(at: blocked)
        try fixture.store.retryKeyAccess()
        XCTAssertNil(fixture.store.initializationError)
        XCTAssertTrue(try fixture.store.loadHistory(maxHistoryCount: 20, retentionDays: 30).isEmpty)
    }

    func testFailedDuplicateInsertKeepsOriginalBlobReadable() throws {
        let crypto = ControllableClipboardCryptoProvider()
        let fixture = try makeStoreFixture(cryptoProvider: crypto)
        let storedType = ClipboardStoredType(type: "public.html", data: Data(repeating: 65, count: 40_000))
        let original = makeItem(preview: "same", plainText: "same", storedTypes: [storedType], isFavorite: true)
        _ = try fixture.store.insert(original, maxHistoryCount: 20, retentionDays: 30)

        crypto.failAfterSuccessfulSeals(1)
        let replacement = makeItem(preview: "same", plainText: "same", storedTypes: [storedType])
        XCTAssertThrowsError(try fixture.store.insert(replacement, maxHistoryCount: 20, retentionDays: 30))

        crypto.disableFailure()
        let loaded = try fixture.store.loadHistory(maxHistoryCount: 20, retentionDays: 30)
        XCTAssertEqual(loaded.map(\.id), [original.id])
        XCTAssertEqual(try fixture.store.loadStoredTypes(itemID: original.id), [storedType])
        XCTAssertTrue(try containsFile(in: fixture.blobDirectory))
    }

    func testFailedInsertRemovesNewBlobDirectory() throws {
        let crypto = ControllableClipboardCryptoProvider()
        let fixture = try makeStoreFixture(cryptoProvider: crypto)
        let firstBlob = ClipboardStoredType(type: "public.html", data: Data(repeating: 65, count: 40_000))
        let secondBlob = ClipboardStoredType(type: "public.rtf", data: Data(repeating: 66, count: 40_000))
        crypto.failAfterSuccessfulSeals(2)

        XCTAssertThrowsError(try fixture.store.insert(
            makeItem(preview: "failure", plainText: "", storedTypes: [firstBlob, secondBlob]),
            maxHistoryCount: 20,
            retentionDays: 30
        ))
        XCTAssertFalse(try containsFile(in: fixture.blobDirectory))
    }

    func testLoadHistoryRemovesOrphanedBlobDirectory() throws {
        let fixture = try makeStoreFixture()
        let orphan = fixture.blobDirectory.appendingPathComponent("orphan", isDirectory: true)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        try Data("orphan".utf8).write(to: orphan.appendingPathComponent("0.blob"))

        _ = try fixture.store.loadHistory(maxHistoryCount: 20, retentionDays: 30)

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    func testLegacySQLiteRollbackMergeAndRetry() throws {
        let root = try makeTemporaryDirectory()
        let legacy = root.appendingPathComponent("legacy.sqlite")
        let crypto = ControllableClipboardCryptoProvider()
        let fixture = try makeStoreFixture(rootDirectory: root, legacyDatabaseURL: legacy, cryptoProvider: crypto)
        let favorite = makeItem(preview: "new", plainText: "new",
            storedTypes: [.init(type: "public.html", data: Data("new".utf8))], isFavorite: true)
        _ = try fixture.store.insert(favorite, maxHistoryCount: 10, retentionDays: 0)
        let legacyID = UUID()
        let attachmentID = UUID()
        let legacyBlobs = root.appendingPathComponent("Clipboard/blobs")
        try FileManager.default.createDirectory(at: legacyBlobs, withIntermediateDirectories: true)
        let attachment = Data(repeating: 42, count: 40_000)
        try attachment.write(to: legacyBlobs.appendingPathComponent("test.blob"))
        do {
            let queue = try DatabaseQueue(path: legacy.path)
            try queue.write { db in
                try db.execute(sql: """
                    CREATE TABLE clipboard_items AS SELECT ? id, '2025-01-01T00:00:00.000Z' createdAt,
                    '[]' sourcePathsJson, '[]' fileNamesJson, '[]' pasteboardTypesJson, '文本' contentType,
                    'text' detailText, NULL imagePixelWidth, NULL imagePixelHeight, 3 byteCount,
                    'Test' sourceApplicationName, 'test' sourceBundleIdentifier, 'old' plainText, 'old' previewText, 0 isFavorite
                    """, arguments: [legacyID.uuidString])
                try db.execute(sql: """
                    CREATE TABLE clipboard_contents AS SELECT id itemId, 'public.utf8-plain-text' pasteboardType,
                    'inline' storageMode, X'6F6C64' inlineData, NULL blobFileName, 0 sortOrder FROM clipboard_items
                    """)
                try db.execute(sql: """
                    INSERT INTO clipboard_items SELECT ?, '2024-01-01T00:00:00.000Z',
                    '[]', '[]', '[]', 'HTML', 'attachment', NULL, NULL, 40000,
                    'Test', 'test', 'attachment', 'attachment', 0
                    """, arguments: [attachmentID.uuidString.lowercased()])
                try db.execute(sql: """
                    INSERT INTO clipboard_contents VALUES (?, 'public.html', 'blob', NULL, 'test.blob', 0)
                    """, arguments: [attachmentID.uuidString.lowercased()])
            }
            try queue.close()
        }
        let copy = try Data(contentsOf: legacy)
        // Fail on the second record after the first has already written a blob.
        crypto.failAfterSuccessfulSeals(3)
        XCTAssertThrowsError(try fixture.store.loadHistory(maxHistoryCount: 10, retentionDays: 0))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertEqual(try fixture.store.search("", limit: 10).map(\.id), [favorite.id])
        XCTAssertEqual(try fixture.store.loadStoredTypes(itemID: favorite.id), favorite.storedTypes)
        crypto.disableFailure()
        let merged = try fixture.store.loadHistory(maxHistoryCount: 10, retentionDays: 0)
        XCTAssertEqual(merged.map(\.id), [favorite.id, legacyID, attachmentID])
        XCTAssertEqual(try fixture.store.loadStoredTypes(itemID: attachmentID).first?.data, attachment)
        XCTAssertTrue(merged[0].isFavorite)
        _ = try fixture.store.delete(legacyID)
        try copy.write(to: legacy)
        try FileManager.default.createDirectory(at: legacyBlobs, withIntermediateDirectories: true)
        try attachment.write(to: legacyBlobs.appendingPathComponent("test.blob"))
        let reopened = try makeStoreFixture(rootDirectory: root, legacyDatabaseURL: legacy, cryptoProvider: crypto)
        XCTAssertEqual(try reopened.store.loadHistory(maxHistoryCount: 10, retentionDays: 0).map(\.id), [favorite.id, attachmentID])
    }

    func testPagedHistoryAndIncrementalWritesDoNotDecryptSnapshotAgain() throws {
        let root = try makeTemporaryDirectory()
        let source = root.appendingPathComponent("legacy.json")
        let records = (0..<300).map { index in
            makeItem(preview: "record", plainText: "record", storedTypes: [.init(type: "text", data: Data("\(index)".utf8))])
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(records).write(to: source)
        let crypto = ControllableClipboardCryptoProvider()
        let fixture = try makeStoreFixture(rootDirectory: root, legacyHistoryURL: source, cryptoProvider: crypto)
        let page = expectation(description: "first page")
        let all = try fixture.store.loadHistory(maxHistoryCount: 300, retentionDays: 0) { items in
            XCTAssertEqual(items.count, 128)
            page.fulfill()
        }
        wait(for: [page], timeout: 1)
        XCTAssertEqual(Set(all.map(\.id)), Set(records.map(\.id)))
        let before = crypto.openCount
        let pinned = try fixture.store.toggleFavorite(all.last!.id)
        XCTAssertTrue(pinned.last!.isFavorite)
        let added = makeItem(preview: "new", plainText: "new", storedTypes: [.init(type: "text", data: Data("new".utf8))])
        let latest = try fixture.store.insert(added, maxHistoryCount: 300, retentionDays: 0)
        XCTAssertEqual(latest.count, 301)
        XCTAssertEqual(latest.first?.id, added.id)
        XCTAssertTrue(latest.last!.isFavorite)
        XCTAssertEqual(try fixture.store.countItems(kind: .text), 300)
        XCTAssertEqual(try fixture.store.delete(added.id).count, 300)
        XCTAssertEqual(crypto.openCount, before)
        let reopened = try makeStoreFixture(rootDirectory: root, cryptoProvider: crypto)
        XCTAssertEqual(try reopened.store.loadHistory(maxHistoryCount: 300, retentionDays: 0), Array(latest.dropFirst()))
    }

    func testRestoredJSONWithNewRowsAndCollidingIDPreservesNewHistory() throws {
        let root = try makeTemporaryDirectory()
        let source = root.appendingPathComponent("legacy.json")
        let fixture = try makeStoreFixture(rootDirectory: root, legacyHistoryURL: source)
        let favorite = makeItem(preview: "current", plainText: "current", storedTypes: [.init(type: "text", data: Data([1]))], isFavorite: true)
        _ = try fixture.store.insert(favorite, maxHistoryCount: 10, retentionDays: 0)
        var old = makeItem(preview: "old", plainText: "old", storedTypes: [.init(type: "text", data: Data([2]))])
        old.id = favorite.id
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([old]).write(to: source)
        let merged = try fixture.store.loadHistory(maxHistoryCount: 10, retentionDays: 0)
        XCTAssertEqual(merged.count, 2)
        let more = makeItem(preview: "more", plainText: "more", storedTypes: [.init(type: "text", data: Data([3]))])
        try encoder.encode([old, more]).write(to: source)
        let replay = try fixture.store.loadHistory(maxHistoryCount: 10, retentionDays: 0)
        XCTAssertEqual(Set(replay.map(\.id)), Set(merged.map(\.id) + [more.id]))
        XCTAssertEqual(replay.first(where: { $0.id == favorite.id })?.isFavorite, true)
    }

    func testTrimImmediatelyRemovesInsertedBlob() throws {
        let fixture = try makeStoreFixture()
        let item = makeItem(preview: "image", plainText: "", storedTypes: [.init(type: "public.png", data: Data([42]))])
        XCTAssertTrue(try fixture.store.insert(item, maxHistoryCount: 0, retentionDays: 0).isEmpty)
        XCTAssertFalse(try containsFile(in: fixture.blobDirectory))
    }

    func testKeychainFailureDoesNotReplaceAnExistingKey() throws {
        for result: Result<Data, Error> in [.failure(ClipboardCryptoError.keyMissing),
                                           .failure(ClipboardCryptoError.keychain(-1)), .success(Data([1]))] {
            XCTAssertThrowsError(try KeychainClipboardCryptoProvider(createIfMissing: false, read: { result },
                                                                      save: { _ in XCTFail("unexpected key replacement") }))
        }
        var key = Data()
        let provider = try KeychainClipboardCryptoProvider(createIfMissing: true, read: { .failure(ClipboardCryptoError.keyMissing) },
                                                           save: { key = $0 })
        XCTAssertEqual(key.count, 32)
        let existing = try KeychainClipboardCryptoProvider(createIfMissing: false, read: { .success(key) },
                                                           save: { _ in XCTFail("unexpected key replacement") })
        let data = Data("test".utf8)
        XCTAssertEqual(try existing.open(provider.seal(data)), data)
        XCTAssertEqual(existing.authenticationHash(data), provider.authenticationHash(data))
    }

    func testPasswordManagerExclusionsIgnoreCase() {
        for id in ClipboardPrivacyPolicy.knownPasswordManagerBundleIdentifiers.union(["io.enpass.Enpass", "com.lastpass.LastPass"]) {
            XCTAssertTrue(ClipboardPrivacyPolicy.excludes(id.uppercased(), custom: [], skipPasswordManagers: true))
            XCTAssertFalse(ClipboardPrivacyPolicy.excludes(id, custom: [], skipPasswordManagers: false))
            XCTAssertTrue(ClipboardPrivacyPolicy.excludes(id, custom: ["  " + id.uppercased()], skipPasswordManagers: false))
        }
        XCTAssertFalse(ClipboardPrivacyPolicy.excludes("com.example.notes", custom: [], skipPasswordManagers: true))
    }

    func testDeferredOpeningPrecedesFirstQueuedLoad() throws {
        let queue = DispatchQueue(label: "test.clipboard.open")
        let store = try queue.sync {
            let store = try makeStoreFixture(openingQueue: queue).store
            XCTAssertEqual(store.encryptionStatus, "正在初始化…")
            return store
        }
        try queue.sync {
            XCTAssertNil(store.initializationError)
            XCTAssertNotEqual(store.encryptionStatus, "正在初始化…")
            XCTAssertTrue(try store.loadHistory(maxHistoryCount: 10, retentionDays: 30).isEmpty)
        }
    }

    private func makeStoreFixture(
        rootDirectory: URL? = nil,
        legacyHistoryURL: URL? = nil,
        legacyDatabaseURL: URL? = nil,
        cryptoProvider: any ClipboardCryptoProviding = EphemeralClipboardCryptoProvider(),
        openingQueue: DispatchQueue? = nil
    ) throws -> (store: ClipboardHistoryStore, rootDirectory: URL, blobDirectory: URL, thumbnailDirectory: URL) {
        let root = try rootDirectory ?? makeTemporaryDirectory()
        let clipboardDirectory = root.appendingPathComponent("Clipboard", isDirectory: true)
        let blobDirectory = clipboardDirectory.appendingPathComponent("encrypted-blobs", isDirectory: true)
        let thumbnailDirectory = clipboardDirectory.appendingPathComponent("encrypted-thumbnails", isDirectory: true)
        let store = ClipboardHistoryStore(
            rootDirectory: clipboardDirectory,
            databaseURL: clipboardDirectory.appendingPathComponent("clipboard-v2.sqlite"),
            legacyDatabaseURL: legacyDatabaseURL,
            blobDirectory: blobDirectory,
            thumbnailDirectory: thumbnailDirectory,
            thumbnailCacheDirectory: clipboardDirectory.appendingPathComponent("thumbnail-cache", isDirectory: true),
            legacyHistoryURL: legacyHistoryURL,
            cryptoProvider: cryptoProvider,
            openingQueue: openingQueue
        )
        return (store, root, blobDirectory, thumbnailDirectory)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        return directory
    }

    private func makeItem(
        sourceApplicationName: String = "Unit Test",
        preview: String,
        plainText: String,
        storedTypes: [ClipboardStoredType],
        isFavorite: Bool = false,
        metadata: ClipboardContentMetadata? = nil
    ) -> ClipboardHistoryItem {
        ClipboardHistoryItem(
            sourceApplicationName: sourceApplicationName,
            sourceBundleIdentifier: "com.example.test",
            plainText: plainText,
            previewText: preview,
            storedTypes: storedTypes,
            isFavorite: isFavorite,
            metadata: metadata ?? makeMetadata(pasteboardTypes: storedTypes.map(\.type))
        )
    }

    private func makeMetadata(
        contentType: String = "文本",
        detailText: String = "文本 · 纯文本",
        sourcePaths: [String] = [],
        fileNames: [String] = [],
        pasteboardTypes: [String] = [],
        imagePixelWidth: Int? = nil,
        imagePixelHeight: Int? = nil
    ) -> ClipboardContentMetadata {
        ClipboardContentMetadata(
            contentType: contentType,
            detailText: detailText,
            sourcePaths: sourcePaths,
            fileNames: fileNames,
            pasteboardTypes: pasteboardTypes,
            imagePixelWidth: imagePixelWidth,
            imagePixelHeight: imagePixelHeight,
            thumbnailFileName: nil,
            contentByteCount: nil
        )
    }

    private func containsFile(in directory: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: directory.path) else { return false }
        let contents = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
        return contents.contains { !$0.hasSuffix("/") }
    }

    private func makePNGData() throws -> Data {
        let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2,
            pixelsHigh: 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let representation,
              let data = representation.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ClipboardHistoryStoreTests", code: 1)
        }
        return data
    }
}

private enum TestClipboardCryptoError: Error {
    case forcedFailure
}

private final class ControllableClipboardCryptoProvider: ClipboardCryptoProviding, @unchecked Sendable {
    private let provider = EphemeralClipboardCryptoProvider()
    private let lock = NSLock()
    private var remainingSuccessfulSeals: Int?

    var statusDescription: String { provider.statusDescription }

    func failAfterSuccessfulSeals(_ count: Int) {
        lock.lock()
        remainingSuccessfulSeals = count
        lock.unlock()
    }

    func disableFailure() {
        lock.lock()
        remainingSuccessfulSeals = nil
        lock.unlock()
    }

    func seal(_ data: Data) throws -> Data {
        lock.lock()
        if let remaining = remainingSuccessfulSeals {
            if remaining == 0 {
                lock.unlock()
                throw TestClipboardCryptoError.forcedFailure
            }
            remainingSuccessfulSeals = remaining - 1
        }
        lock.unlock()
        return try provider.seal(data)
    }

    private var opens = 0
    var openCount: Int { lock.withLock { opens } }
    func open(_ data: Data) throws -> Data {
        lock.withLock { opens += 1 }
        return try provider.open(data)
    }
    func authenticationHash(_ data: Data) -> String { provider.authenticationHash(data) }
}
