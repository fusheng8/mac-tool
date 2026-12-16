import XCTest
import MacToolCore
@testable import MacToolApp

final class FeatureRegressionTests: XCTestCase {
    @MainActor func testRepeatingTimerStopsWhenItsOwnerGoesAway() {
        var owner: NSObject? = NSObject()
        weak var retainedOwner: NSObject?
        retainedOwner = owner
        var firings = 0
        let timer = MainRunLoopTimer.make(owner: owner!, timeInterval: 1, repeats: true) { _ in
            firings += 1
        }
        timer.fire()
        XCTAssertEqual(firings, 1)
        owner = nil
        XCTAssertNil(retainedOwner)
        timer.fire()
        XCTAssertFalse(timer.isValid)
        XCTAssertEqual(firings, 1)
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testModuleRestoreAndHistoryRotation() throws {
        let root = try folder()
        let store = ProfileStore(configURL: root.appendingPathComponent("local.json"),
                                 stateURL: root.appendingPathComponent("state.json"), finderSyncConfigURL: nil)
        let file = root.appendingPathComponent("import.json")
        try store.exportConfig(to: file)
        let previous = try store.readBackup(file)
        var incoming = previous
        incoming.clipboard.enabled.toggle()
        incoming.archive.defaultCompressionLevel = 2
        incoming.contextMenu.enabled.toggle()
        XCTAssertTrue(RestoreScope.difference(previous, incoming).contains("有变化"))
        try store.restore(incoming, scope: .archive)
        XCTAssertEqual(store.config.clipboard, previous.clipboard)
        XCTAssertEqual(store.archive.defaultCompressionLevel, 2)
        try store.restore(incoming, scope: .finder)
        XCTAssertEqual(store.contextMenu.enabled, incoming.contextMenu.enabled)
        try store.restore(incoming, scope: .clipboard)
        XCTAssertEqual(store.clipboard.enabled, incoming.clipboard.enabled)
        try store.restore(previous, scope: .displays)
        XCTAssertEqual(store.archive.defaultCompressionLevel, 2)
        try store.restore(previous, scope: .keepDisplays)
        let rollback = try XCTUnwrap(try store.backupHistory().first)
        try store.importConfig(from: rollback)
        XCTAssertEqual(store.clipboard.enabled, incoming.clipboard.enabled)
        for _ in 0..<12 { try store.importConfig(from: file) }
        let versions = try store.backupHistory()
        XCTAssertEqual(versions.count, 10)
        let attrs = try FileManager.default.attributesOfItem(atPath: versions[0].path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try Data(#"{"schemaVersion":999,"profiles":[]}"#.utf8).write(to: file)
        XCTAssertThrowsError(try store.importConfig(from: file))
        XCTAssertEqual(try store.backupHistory(), versions)
        XCTAssertEqual(store.clipboard, previous.clipboard)
    }

    func testFileToolsNoOverwriteAndRollback() throws {
        let root = try folder()
        let file = root.appendingPathComponent("example.txt")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try FileTools.hash(file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(FileTools.relative(file, to: root), "example.txt")
        XCTAssertEqual(FileTools.relative(file, to: root.appendingPathComponent("a")), "../example.txt")
        XCTAssertFalse(try FileTools.footprint(root).isEmpty)
        let missing = root.appendingPathComponent("missing.txt")
        XCTAssertThrowsError(try FileTools.renamed([file], pattern: "../x"))
        XCTAssertThrowsError(try FileTools.renamed([file,missing], pattern: "collision"))
        let plan = try FileTools.renamed([file,missing], pattern: "test-{n}-{name}")
        XCTAssertThrowsError(try FileTools.rename(plan))
        XCTAssertEqual(try Data(contentsOf: file), Data("abc".utf8))
        try FileTools.rename([plan[0]])
        XCTAssertEqual(plan[0].1.lastPathComponent, "test-1-example.txt")
        XCTAssertThrowsError(try FileTools.renamed([missing], pattern: "test-1-example"))
        XCTAssertFalse(FinderTool.convert.visible([file]))
        XCTAssertTrue(FinderTool.convert.visible([root.appendingPathComponent("x.HEIC")]))
        let shortcut = FinderShortcut(name: "编辑", application: "com.example.app", extensions: ["txt"])
        XCTAssertTrue(shortcut.visible([file]))
        XCTAssertFalse(shortcut.visible([root]))
    }

    func testOnlyExpiredUneditedPreviewsAreRemoved() throws {
        let root = try folder()
        let now = Date()
        func mark(days: Double) throws -> URL {
            let folder = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("sample")
            try Data("original".utf8).write(to: file)
            ArchivePreviewCache.mark(file, in: folder, now: now.addingTimeInterval(-days * 86400))
            return file
        }
        let stale = try mark(days: 8), live = try mark(days: 6), edited = try mark(days: 9)
        try Data("edited".utf8).write(to: edited)
        ArchivePreviewCache.cleanExpired(root: root, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.path))
        XCTAssertEqual(try Data(contentsOf: edited), Data("edited".utf8))
    }

    func testPortDeltasAndVerification() {
        func service(_ pid: Int32) -> PortUsage {
            PortUsage(port: 8000, protocolName: "TCP", endpoint: "127.0.0.1:8000", pid: pid, command: "test",
                      user: "test", executablePath: "/example", bundlePath: nil, processIdentity: nil)
        }
        let a = service(1), b = service(2)
        XCTAssertTrue(PortChanges.summary([], [a]).contains("新增"))
        XCTAssertTrue(PortChanges.summary([a], [b]).contains("变更"))
        XCTAssertTrue(PortChanges.summary([a], []).contains("释放"))
        XCTAssertTrue(PortChanges.summary([a], [a]).isEmpty)
        XCTAssertTrue(PortChanges.verification(a, after: []).contains("已释放"))
        XCTAssertTrue(PortChanges.verification(a, after: [b]).contains("其他进程"))
        XCTAssertTrue(PortChanges.verification(a, after: [a]).contains("未知"))
    }

    func testClipActionsAndToolOrder() {
        let clean = ClipboardActions.suggestions("https://example.org/?id=2&utm_source=abc")
        XCTAssertTrue(clean.contains { $0.1 == "https://example.org/?id=2" })
        XCTAssertTrue(ClipboardActions.suggestions("SGVsbG8=").contains { $0.1 == "Hello" })
        XCTAssertTrue(ClipboardActions.suggestions("1700000000").contains { $0.1.hasSuffix("Z") })
        XCTAssertTrue(ClipboardActions.suggestions("{ \"n\": 1 }").contains { $0.1 == "{\"n\":1}" })
        var placement = ToolArrangement()
        placement.hidden.insert(.ports)
        placement.pinned.insert(.finder)
        XCTAssertEqual(placement.visible.first, .finder)
        placement.move(.archive, to: .finder)
        XCTAssertEqual(placement.visible.first, .archive)
        XCTAssertFalse(placement.visible.contains(.ports))
        for route in ToolArrangement.routes { placement.record(route) }
        XCTAssertEqual(placement.recent.count, 3)
    }
}
