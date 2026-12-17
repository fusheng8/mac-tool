import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import MacToolApp

final class PortCommandRunnerTests: XCTestCase {
    func testDrainsLargeStdoutAndStderrWithoutDeadlock() throws {
        let result = try PortCommandRunner().run(
            executableURL: URL(fileURLWithPath: "/usr/bin/awk"),
            arguments: ["BEGIN { for (i = 0; i < 20000; i++) { print \"stdout-\" i; print \"stderr-\" i > \"/dev/stderr\" } }"],
            timeout: 10,
            outputLimit: 2 * 1_024 * 1_024
        )

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertGreaterThan(result.stdout.count, 64 * 1_024)
        XCTAssertGreaterThan(result.stderr.count, 64 * 1_024)
    }

    func testTimeoutTerminatesChildPromptly() {
        let started = Date()
        XCTAssertThrowsError(try PortCommandRunner().run(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["5"],
            timeout: 0.1,
            outputLimit: 1_024
        )) { error in
            XCTAssertTrue(error.localizedDescription.contains("超时"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testOutputLimitFailsInsteadOfGrowingWithoutBound() {
        XCTAssertThrowsError(try PortCommandRunner().run(
            executableURL: URL(fileURLWithPath: "/usr/bin/awk"),
            arguments: ["BEGIN { for (i = 0; i < 10000; i++) print \"entry-\" i }"],
            timeout: 10,
            outputLimit: 1_024
        )) { error in
            XCTAssertTrue(error.localizedDescription.contains("安全限制"))
        }
    }

    func testChildKeepingPipeOpenFailsWithoutHanging() {
        let started = Date()
        XCTAssertThrowsError(try PortCommandRunner().run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "sleep 5 &"],
            timeout: 10,
            outputLimit: 1_024
        )) { error in
            XCTAssertTrue(error.localizedDescription.contains("输出管道"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }
}

final class DisplayMatchingTests: XCTestCase {
    func testActiveRuntimeAliasIsMergedIntoUniquePhysicalDisplay() {
        let physical = display(id: 2, edid: "EDID-A", name: "Studio", serial: "0", active: false)
        let alias = display(id: 33, edid: "", name: "外接显示器", serial: "0", active: true)

        let reconciled = DisplayDetector.reconciledDisplays(
            online: [physical],
            active: [alias]
        )

        XCTAssertEqual(reconciled.count, 1)
        XCTAssertEqual(reconciled[0].runtimeDisplayID, physical.runtimeDisplayID)
        XCTAssertTrue(reconciled[0].isActive)
        XCTAssertEqual(reconciled[0].edidUUID, physical.edidUUID)
    }

    func testActiveRuntimeAliasIsNotMergedWhenHardwareIdentityIsAmbiguous() {
        let first = display(id: 2, edid: "EDID-A", name: "Studio A", serial: "0", active: false)
        let second = display(id: 3, edid: "EDID-B", name: "Studio B", serial: "0", active: false)
        let alias = display(id: 33, edid: "", name: "外接显示器", serial: "0", active: true)

        let reconciled = DisplayDetector.reconciledDisplays(
            online: [first, second],
            active: [alias]
        )

        XCTAssertEqual(reconciled.count, 3)
        XCTAssertFalse(reconciled[0].isActive)
        XCTAssertFalse(reconciled[1].isActive)
    }

    func testSafetyReconciliationDropsOrphanActiveAliasAfterPhysicalDisplayRemoval() {
        let builtIn = display(id: 1, edid: "BUILT-IN", name: "内置显示屏", serial: "1", active: false)
        var removedExternalAlias = display(
            id: 49,
            edid: "",
            name: "外接显示器",
            serial: "0",
            active: true
        )
        removedExternalAlias.vendorId = "0xabcd"
        removedExternalAlias.modelId = "0xef01"

        let reconciled = DisplayDetector.reconciledDisplays(
            online: [builtIn],
            active: [removedExternalAlias],
            includeUnmatchedActiveAliases: false
        )

        XCTAssertEqual(reconciled.count, 1)
        XCTAssertEqual(reconciled[0].runtimeDisplayID, builtIn.runtimeDisplayID)
        XCTAssertFalse(reconciled[0].isActive)
    }

    func testHistoryReconciliationRemovesWeakAliasForUniquePhysicalDisplay() {
        let physical = display(id: 2, edid: "EDID-A", name: "DM73u pro", serial: "0", active: false)
        let alias = display(id: 49, edid: "", name: "外接显示器", serial: "0", active: true)

        let reconciliation = DisplayIdentityReconciler.reconcile([physical, alias])

        XCTAssertEqual(reconciliation.displays.count, 1)
        XCTAssertEqual(reconciliation.displays[0].runtimeDisplayID, physical.runtimeDisplayID)
        XCTAssertTrue(reconciliation.displays[0].isActive)
        XCTAssertEqual(reconciliation.removedAliases.map(\.runtimeDisplayID), [alias.runtimeDisplayID])
        XCTAssertEqual(
            reconciliation.canonicalDisplayByAliasRuntimeID[alias.runtimeDisplayID]?.runtimeDisplayID,
            physical.runtimeDisplayID
        )
    }

    func testHistoryReconciliationPreservesWeakAliasWhenPhysicalMatchIsAmbiguous() {
        let first = display(id: 2, edid: "EDID-A", name: "Studio A", serial: "0")
        let second = display(id: 3, edid: "EDID-B", name: "Studio B", serial: "0")
        let alias = display(id: 49, edid: "", name: "外接显示器", serial: "0")

        let reconciliation = DisplayIdentityReconciler.reconcile([first, second, alias])

        XCTAssertEqual(reconciliation.displays.count, 3)
        XCTAssertTrue(reconciliation.removedAliases.isEmpty)
    }

    func testStrictModeDoesNotFallBackToNameAfterEDIDMismatch() {
        let detector = DisplayDetector()
        let candidate = display(id: 1, edid: "EDID-B", name: "Same Model", serial: "200")
        let profile = profile(mode: .strict, edid: "EDID-A", name: "Same Model", serial: "100")

        XCTAssertFalse(detector.matchScore(display: candidate, profile: profile).matches)
        XCTAssertFalse(candidate.hasSameStableIdentity(as: display(id: 2, edid: "EDID-A", name: "Same Model", serial: "100")))
    }

    func testWeightedModeUsesThresholdAndIgnoresPlaceholderSerial() {
        let detector = DisplayDetector()
        let candidate = display(id: 1, edid: "", name: "Studio", serial: "123")
        let matching = profile(mode: .weighted, edid: "different", name: "Studio", serial: "123")
        XCTAssertTrue(detector.matchScore(display: candidate, profile: matching).matches)

        let placeholder = display(id: 2, edid: "", name: "Studio", serial: "0")
        let placeholderProfile = profile(mode: .weighted, edid: "", name: "Studio", serial: "0")
        XCTAssertEqual(detector.matchScore(display: placeholder, profile: placeholderProfile).score, 20)
        XCTAssertFalse(detector.matchScore(display: placeholder, profile: placeholderProfile).matches)
    }

    func testAmbiguousHighestScoreReturnsNoDisplay() {
        let displays = [
            display(id: 1, edid: "A", name: "Studio", serial: "123"),
            display(id: 2, edid: "B", name: "Studio", serial: "123")
        ]
        let detector = DisplayDetector(displayProvider: { displays })
        let ambiguous = profile(mode: .weighted, edid: "", name: "Studio", serial: "123")
        XCTAssertNil(detector.findDisplay(for: ambiguous))
    }

    private func display(
        id: UInt32,
        edid: String,
        name: String,
        serial: String,
        active: Bool = true
    ) -> DisplaySnapshot {
        DisplaySnapshot(
            runtimeDisplayID: id,
            displayName: name,
            edidUUID: edid,
            vendorId: "0x1234",
            modelId: "0x5678",
            serialNumber: serial,
            manufacturer: "Test",
            alphanumericSerial: "",
            isBuiltIn: false,
            isActive: active,
            ioLocation: ""
        )
    }

    private func profile(mode: MatchMode, edid: String, name: String, serial: String) -> DisplayProfile {
        DisplayProfile(
            id: "profile",
            enabled: true,
            name: name,
            matchMode: mode,
            match: DisplayMatchRule(
                displayName: name,
                edidUUID: edid,
                vendorId: "0x1234",
                modelId: "0x5678",
                serialNumber: serial,
                manufacturer: "Test",
                alphanumericSerial: "",
                matchThreshold: 80
            ),
            colorLock: .p3Default,
            disconnect: .defaultValue,
            automationEnabled: false
        )
    }
}

final class DisplayDisconnectSafetyTests: XCTestCase {
    func testReconnectTreatsAnAlreadyActiveLiveDisplayAsSuccess() throws {
        let staleBuiltIn = display(id: 1, name: "内置显示屏", builtIn: true, active: false)
        var liveBuiltIn = staleBuiltIn
        liveBuiltIn.runtimeDisplayID = 9
        liveBuiltIn.isActive = true
        let detector = DisplayDetector(displayProvider: { [liveBuiltIn] })
        let backend = RecordingDisplayBackend()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(
            configURL: root.appendingPathComponent("config.json"),
            stateURL: root.appendingPathComponent("state.json"),
            finderSyncConfigURL: nil
        )
        try store.rememberAppDisconnectedDisplay(staleBuiltIn.runtimeDisplayID)
        let controller = SoftDisconnectController(detector: detector, backend: backend, store: store)

        try controller.reconnect(
            profile: profile(for: staleBuiltIn),
            fallbackDisplay: staleBuiltIn
        )

        XCTAssertTrue(backend.mutations.isEmpty)
        XCTAssertTrue(store.state.appDisconnectedDisplayIDs.isEmpty)
    }

    func testPersistedDesiredCloseDoesNotRequireAutomationConsent() {
        XCTAssertTrue(DisplayBackgroundWorkPolicy.shouldMonitor(
            displayAutomationAllowed: false,
            hasDesiredClose: true,
            hasPendingReconnect: false,
            hasAppDisconnectedDisplays: true
        ))
        XCTAssertTrue(DisplayBackgroundWorkPolicy.shouldApplyAutomation(
            displayAutomationAllowed: false,
            hasDesiredClose: true,
            hasPendingReconnect: false
        ))
        XCTAssertTrue(DisplayBackgroundWorkPolicy.shouldMonitor(
            displayAutomationAllowed: false,
            hasDesiredClose: true,
            hasPendingReconnect: false,
            hasAppDisconnectedDisplays: false
        ))
        XCTAssertFalse(DisplayBackgroundWorkPolicy.shouldMonitor(
            displayAutomationAllowed: false,
            hasDesiredClose: false,
            hasPendingReconnect: false,
            hasAppDisconnectedDisplays: false
        ))
    }

    func testTopologyChangesAreNotSuppressedByRecentAppMutation() {
        XCTAssertTrue(DisplayReconfigurationPolicy.shouldHandle(
            flags: [.removeFlag],
            shouldSuppressRecentMutation: true
        ))
        XCTAssertTrue(DisplayReconfigurationPolicy.shouldHandle(
            flags: [.addFlag],
            shouldSuppressRecentMutation: true
        ))
        XCTAssertFalse(DisplayReconfigurationPolicy.shouldHandle(
            flags: [.disabledFlag],
            shouldSuppressRecentMutation: true
        ))
        for flag: CGDisplayChangeSummaryFlags in [
            .movedFlag, .setMainFlag, .desktopShapeChangedFlag, .mirrorFlag, .unMirrorFlag
        ] {
            XCTAssertTrue(DisplayReconfigurationPolicy.shouldHandle(flags: flag, shouldSuppressRecentMutation: true))
        }
        XCTAssertTrue(DisplayReconfigurationPolicy.requiresSettledSafetyCheck(flags: [.removeFlag]))
        XCTAssertFalse(DisplayReconfigurationPolicy.requiresSettledSafetyCheck(flags: [.addFlag]))
    }

    func testManualBuiltInCloseUsesCurrentActiveDisplaysInsteadOfOtherDesiredProfiles() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true)
        let external = display(id: 3, name: "外接显示器", builtIn: false)
        let detector = DisplayDetector(displayProvider: { [builtIn, external] })
        let controller = SoftDisconnectController(detector: detector, backend: AvailableDisplayBackend())
        let builtInProfile = profile(for: builtIn)
        let externalProfile = profile(for: external)

        let selected = try controller.validateCanDisconnect(
            profile: builtInProfile,
            allProfiles: [builtInProfile, externalProfile]
        )

        XCTAssertEqual(selected.runtimeDisplayID, builtIn.runtimeDisplayID)
    }

    func testManualCloseStillRejectsTheLastActiveDisplay() {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true)
        let detector = DisplayDetector(displayProvider: { [builtIn] })
        let controller = SoftDisconnectController(detector: detector, backend: AvailableDisplayBackend())
        let builtInProfile = profile(for: builtIn)

        XCTAssertThrowsError(try controller.validateCanDisconnect(
            profile: builtInProfile,
            allProfiles: [builtInProfile]
        )) { error in
            guard case SoftDisconnectError.notEnoughActiveDisplays = error else {
                return XCTFail("Expected notEnoughActiveDisplays, got \(error)")
            }
        }
    }

    func testSafetyGuardDoesNotReopenClosedBuiltInDisplayWhileExternalDisplayIsActive() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true, active: false)
        let external = display(id: 3, name: "外接显示器", builtIn: false)
        let detector = DisplayDetector(displayProvider: { [builtIn, external] })
        let backend = RecordingDisplayBackend()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(
            configURL: root.appendingPathComponent("config.json"),
            stateURL: root.appendingPathComponent("state.json"),
            finderSyncConfigURL: nil
        )
        store.profiles = [profile(for: builtIn), profile(for: external)]
        let controller = SoftDisconnectController(detector: detector, backend: backend)

        controller.enforceDisplaySafety(store: store, reason: "test")

        XCTAssertTrue(backend.mutations.isEmpty)
    }

    func testSafetyGuardReopensBuiltInDisplayAfterExternalDisplayIsRemoved() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true, active: false)
        let detector = DisplayDetector(displayProvider: { [builtIn] })
        let backend = RecordingDisplayBackend()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(
            configURL: root.appendingPathComponent("config.json"),
            stateURL: root.appendingPathComponent("state.json"),
            finderSyncConfigURL: nil
        )
        store.profiles = [profile(for: builtIn)]
        try store.rememberAppDisconnectedDisplay(builtIn.runtimeDisplayID)
        let controller = SoftDisconnectController(detector: detector, backend: backend, store: store)

        controller.enforceDisplaySafety(store: store, reason: "external-removed")

        XCTAssertEqual(backend.mutations.count, 1)
        XCTAssertEqual(backend.mutations.first?.0, builtIn.runtimeDisplayID)
        XCTAssertEqual(backend.mutations.first?.1, true)
    }

    func testSafetyGuardDoesNotTrustRememberedActiveStateForOwnedDisplay() throws {
        let rememberedBuiltIn = display(id: 1, name: "内置显示屏", builtIn: true, active: true)
        let detector = DisplayDetector(
            displayProvider: { [] },
            safetyDisplayProvider: { [] }
        )
        let backend = RecordingDisplayBackend()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(
            configURL: root.appendingPathComponent("config.json"),
            stateURL: root.appendingPathComponent("state.json"),
            finderSyncConfigURL: nil
        )
        store.rememberDisplays([rememberedBuiltIn])
        try store.rememberAppDisconnectedDisplay(rememberedBuiltIn.runtimeDisplayID)
        let controller = SoftDisconnectController(detector: detector, backend: backend, store: store)

        controller.enforceDisplaySafety(store: store, reason: "external-removed")

        XCTAssertEqual(backend.mutations.count, 1)
        XCTAssertEqual(backend.mutations.first?.0, rememberedBuiltIn.runtimeDisplayID)
        XCTAssertEqual(backend.mutations.first?.1, true)
    }

    func testSafetyOverrideKeepsDesiredCloseAndReappliesItAfterExternalReturns() throws {
        var builtIn = display(id: 1, name: "内置显示屏", builtIn: true, active: false)
        let external = display(id: 3, name: "外接显示器", builtIn: false, active: true)
        let environment = MutableDisplayEnvironment(displays: [builtIn, external])
        let detector = DisplayDetector(
            displayProvider: { environment.snapshot() },
            safetyDisplayProvider: { environment.snapshot() },
            boundsProvider: Self.frame
        )
        let backend = MutatingDisplayBackend(environment: environment)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(
            configURL: root.appendingPathComponent("config.json"),
            stateURL: root.appendingPathComponent("state.json"),
            finderSyncConfigURL: nil
        )
        let desiredClosedProfile = profile(for: builtIn)
        store.profiles = [desiredClosedProfile]
        store.rememberDisplays([builtIn, external])
        try store.rememberAppDisconnectedDisplay(builtIn.runtimeDisplayID)
        let controller = SoftDisconnectController(detector: detector, backend: backend, store: store)

        environment.replaceDisplays([builtIn])
        controller.enforceDisplaySafety(store: store, reason: "external-removed")

        XCTAssertTrue(environment.display(id: builtIn.runtimeDisplayID)?.isActive == true)
        XCTAssertTrue(controller.desiredCloseEnabled(profile: store.profiles[0]))
        XCTAssertEqual(store.state.appDisconnectedDisplayIDs, [builtIn.runtimeDisplayID])

        builtIn.isActive = true
        environment.replaceDisplays([builtIn, external])
        guard case .waitForStability(let observed) = controller.applyDesiredDisplayStates(
            store: store, reason: "external-returned"
        ) else { return XCTFail("Expected to wait for the external display") }
        XCTAssertEqual(backend.mutations.map(\.1), [true])
        XCTAssertEqual(controller.applyDesiredDisplayStates(
            store: store, reason: "external-returned", previousLayout: observed
        ), .complete)

        XCTAssertTrue(environment.display(id: builtIn.runtimeDisplayID)?.isActive == false)
        XCTAssertTrue(controller.desiredCloseEnabled(profile: store.profiles[0]))
        XCTAssertEqual(backend.mutations.map(\.1), [true, false])
    }

    func testRecoveryNeverReclosesBuiltInWhenExternalReturnsDuringEnable() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true, active: false)
        let external = display(id: 3, name: "外接显示器", builtIn: false)
        let store = try makeDisplayStore(closing: builtIn)
        let environment = MutableDisplayEnvironment(displays: [builtIn])
        let detector = DisplayDetector(displayProvider: {
            let current = environment.snapshot()
            return current[0].isActive ? current + [external] : current
        }, boundsProvider: Self.frame)
        let backend = MutatingDisplayBackend(environment: environment)
        let controller = SoftDisconnectController(detector: detector, backend: backend, store: store)
        let oldLayout = try XCTUnwrap(detector.activeLayout(in: [
            display(id: 1, name: "内置显示屏", builtIn: true), external
        ]))

        XCTAssertEqual(controller.applyDesiredDisplayStates(
            store: store, reason: "wake", previousLayout: oldLayout
        ), .recheck)
        XCTAssertEqual(backend.mutations.map(\.1), [true])
        XCTAssertEqual(controller.applyDesiredDisplayStates(store: store, reason: "recheck"), .waitForStability(oldLayout))
        XCTAssertEqual(backend.mutations.map(\.1), [true])
    }

    func testTransientEmptyScanDoesNotEnableBuiltInIfPhysicalExternalAlreadyReturned() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true, active: false)
        let external = display(id: 3, name: "外接显示器", builtIn: false)
        let store = try makeDisplayStore(closing: builtIn)
        var scans = 0
        let detector = DisplayDetector(displayProvider: {
            scans += 1
            return scans == 1 ? [builtIn] : [builtIn, external]
        }, boundsProvider: Self.frame)
        let backend = RecordingDisplayBackend()
        let controller = SoftDisconnectController(detector: detector, backend: backend, store: store)

        XCTAssertEqual(controller.applyDesiredDisplayStates(store: store, reason: "wake"), .recheck)
        XCTAssertTrue(backend.mutations.isEmpty)
    }

    func testChangedOriginOrInvalidGeometryCannotConfirmPendingClose() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true)
        let external = display(id: 3, name: "外接显示器", builtIn: false)
        let store = try makeDisplayStore(closing: builtIn)
        let environment = MutableDisplayEnvironment(displays: [builtIn, external])
        var externalFrame = Self.frame(3)
        let detector = DisplayDetector(displayProvider: { environment.snapshot() }, boundsProvider: {
            $0 == 3 ? externalFrame : Self.frame($0)
        })
        let backend = MutatingDisplayBackend(environment: environment)
        let controller = SoftDisconnectController(detector: detector, backend: backend, store: store)
        let oldLayout = try XCTUnwrap(detector.activeLayout(in: environment.snapshot()))

        externalFrame = .zero
        XCTAssertEqual(controller.applyDesiredDisplayStates(
            store: store, reason: "invalid", previousLayout: oldLayout
        ), .recheck)
        externalFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        guard case .waitForStability(let updated) = controller.applyDesiredDisplayStates(
            store: store, reason: "moved", previousLayout: oldLayout
        ) else { return XCTFail("Origin change must restart observation") }
        XCTAssertNotEqual(updated, oldLayout)
        XCTAssertTrue(backend.mutations.isEmpty)
        environment.replaceDisplays([external, builtIn])
        XCTAssertEqual(controller.applyDesiredDisplayStates(
            store: store, reason: "stable", previousLayout: updated
        ), .complete)
        XCTAssertEqual(backend.mutations.map(\.1), [false])
    }

    func testRemovedExternalAliasCannotAuthorizeClosingTheLastPhysicalScreen() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true)
        let external = display(id: 3, name: "外接显示器", builtIn: false)
        let store = try makeDisplayStore(closing: builtIn)
        let detector = DisplayDetector(displayProvider: { [builtIn, external] },
                                       safetyDisplayProvider: { [builtIn] }, boundsProvider: Self.frame)
        let backend = RecordingDisplayBackend()
        let controller = SoftDisconnectController(detector: detector, backend: backend, store: store)
        let oldLayout = try XCTUnwrap(detector.activeLayout(in: [builtIn, external]))

        XCTAssertFalse(controller.canSafelyClose(display: builtIn))
        XCTAssertEqual(controller.applyDesiredDisplayStates(
            store: store, reason: "removed", previousLayout: oldLayout
        ), .complete)
        XCTAssertTrue(backend.mutations.isEmpty)
    }

    func testLayoutCallbackInvalidatesTimerAndStopCancelsReplacement() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true)
        let external = display(id: 3, name: "外接显示器", builtIn: false)
        let store = try makeDisplayStore(closing: builtIn)
        let environment = MutableDisplayEnvironment(displays: [builtIn, external])
        let detector = DisplayDetector(displayProvider: { environment.snapshot() }, boundsProvider: Self.frame)
        let backend = MutatingDisplayBackend(environment: environment)
        let controller = SoftDisconnectController(detector: detector, backend: backend, store: store)
        let automation = AutomationController(store: store, disconnect: controller, layoutStabilityInterval: 0.1)
        automation.applyAll(reason: "wake")
        automation.handleDisplayReconfiguration(display: 3, flags: [.movedFlag])
        let afterFirstDeadline = expectation(description: "old timer invalidated")
        controller.operationQueue.asyncAfter(deadline: .now() + 0.25) { afterFirstDeadline.fulfill() }
        wait(for: [afterFirstDeadline], timeout: 2)
        XCTAssertTrue(backend.mutations.isEmpty)
        automation.stop()
        let afterReplacement = expectation(description: "replacement cancelled")
        controller.operationQueue.asyncAfter(deadline: .now() + 0.8) { afterReplacement.fulfill() }
        wait(for: [afterReplacement], timeout: 2)
        XCTAssertTrue(backend.mutations.isEmpty)
    }

    func testDesiredCloseIsReappliedOnLaunchWithoutDisplayAutomationConsent() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true, active: true)
        let external = display(id: 3, name: "外接显示器", builtIn: false, active: true)
        let environment = MutableDisplayEnvironment(displays: [builtIn, external])
        let detector = DisplayDetector(displayProvider: { environment.snapshot() }, boundsProvider: Self.frame)
        let backend = MutatingDisplayBackend(environment: environment)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("config.json")
        let stateURL = root.appendingPathComponent("state.json")
        var store: ProfileStore? = ProfileStore(
            configURL: configURL,
            stateURL: stateURL,
            finderSyncConfigURL: nil
        )
        store?.profiles = [profile(for: builtIn)]
        try store?.completeOnboarding(clipboardEnabled: false, displayAutomationApproved: false)
        store = nil

        let reloadedStore = ProfileStore(
            configURL: configURL,
            stateURL: stateURL,
            finderSyncConfigURL: nil
        )
        XCTAssertFalse(reloadedStore.displayAutomationAllowed)
        let controller = SoftDisconnectController(detector: detector, backend: backend, store: reloadedStore)

        let automation = AutomationController(store: reloadedStore, disconnect: controller, layoutStabilityInterval: 0.1)
        let applied = expectation(description: "background display reconciliation")
        automation.onChange = { applied.fulfill() }
        automation.applyAll(reason: "app-start")
        controller.operationQueue.sync {}
        XCTAssertTrue(backend.mutations.isEmpty)
        wait(for: [applied], timeout: 3)

        XCTAssertTrue(environment.display(id: builtIn.runtimeDisplayID)?.isActive == false)
        XCTAssertTrue(reloadedStore.lastSeenDisplays.first {
            $0.runtimeDisplayID == builtIn.runtimeDisplayID
        }?.isActive == false)
        XCTAssertEqual(backend.mutations.map(\.1), [false])
    }

    func testSchemaFiveMigrationRemovesPersistedDisplayAlias() throws {
        var physical = display(id: 2, name: "DM73u pro", builtIn: false, active: true)
        physical.vendorId = "0x4c23"
        physical.modelId = "0x2765"
        physical.serialNumber = "0"
        physical.alphanumericSerial = "0000000000000"
        physical.ioLocation = "physical-display-path"

        var alias = physical
        alias.runtimeDisplayID = 49
        alias.displayName = "外接显示器"
        alias.edidUUID = ""
        alias.alphanumericSerial = ""
        alias.ioLocation = ""

        let physicalProfile = profile(for: physical)
        var aliasProfile = profile(for: alias)
        aliasProfile.id = "display-外接显示器-external"
        aliasProfile.enabled = false
        aliasProfile.disconnect = DisconnectConfig(
            enabled: false,
            allowSoftDisconnect: false,
            autoReconnect: false,
            autoReconnectDelaySeconds: 30,
            externalOnly: false,
            confirmBeforeDisconnect: true
        )
        let legacyConfig = AppConfig(
            schemaVersion: 4,
            profiles: [physicalProfile, aliasProfile],
            clipboard: .defaultValue,
            archive: .defaultValue,
            contextMenu: .defaultValue
        )
        let legacyState = AppState(
            pendingReconnects: [PendingReconnect(
                profileId: physicalProfile.id,
                displaySnapshot: alias,
                reason: "legacy-alias",
                autoReconnect: true
            )],
            lastSeenDisplays: [physical, alias],
            onboardingVersion: ProfileStore.onboardingVersion,
            privacyNoticeVersion: ProfileStore.privacyNoticeVersion,
            appDisconnectedDisplayIDs: [alias.runtimeDisplayID]
        )
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("config.json")
        let stateURL = root.appendingPathComponent("state.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(legacyConfig).write(to: configURL)
        try encoder.encode(legacyState).write(to: stateURL)

        let store = ProfileStore(configURL: configURL, stateURL: stateURL, finderSyncConfigURL: nil)

        XCTAssertEqual(store.config.schemaVersion, 5)
        XCTAssertEqual(store.lastSeenDisplays.map(\.runtimeDisplayID), [physical.runtimeDisplayID])
        XCTAssertEqual(store.state.appDisconnectedDisplayIDs, [physical.runtimeDisplayID])
        XCTAssertEqual(store.pendingReconnects.first?.displaySnapshot.runtimeDisplayID, physical.runtimeDisplayID)
        XCTAssertEqual(store.profiles.map(\.id), [physicalProfile.id])
    }

    func testSchemaFiveMigrationKeepsTheOwnedDesiredCloseWhenLegacyProfilesConflict() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true, active: false)
        let external = display(id: 2, name: "DM73u pro", builtIn: false, active: true)
        let builtInProfile = profile(for: builtIn)
        let externalProfile = profile(for: external)
        let legacyConfig = AppConfig(
            schemaVersion: 4,
            profiles: [externalProfile, builtInProfile],
            clipboard: .defaultValue,
            archive: .defaultValue,
            contextMenu: .defaultValue
        )
        let legacyState = AppState(
            pendingReconnects: [],
            lastSeenDisplays: [builtIn, external],
            onboardingVersion: ProfileStore.onboardingVersion,
            privacyNoticeVersion: ProfileStore.privacyNoticeVersion,
            appDisconnectedDisplayIDs: [builtIn.runtimeDisplayID]
        )
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("config.json")
        let stateURL = root.appendingPathComponent("state.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(legacyConfig).write(to: configURL)
        try encoder.encode(legacyState).write(to: stateURL)

        let store = ProfileStore(configURL: configURL, stateURL: stateURL, finderSyncConfigURL: nil)
        let migratedBuiltIn = try XCTUnwrap(store.profiles.first { $0.id == builtInProfile.id })
        let migratedExternal = try XCTUnwrap(store.profiles.first { $0.id == externalProfile.id })
        let controller = SoftDisconnectController(
            detector: DisplayDetector(displayProvider: { [builtIn, external] }),
            backend: AvailableDisplayBackend()
        )

        XCTAssertTrue(controller.desiredCloseEnabled(profile: migratedBuiltIn))
        XCTAssertFalse(controller.desiredCloseEnabled(profile: migratedExternal))
    }

    func testSchemaFiveMigrationUsesLastClosedDisplayAfterCleanShutdownClearsOwnership() throws {
        let builtIn = display(id: 1, name: "内置显示屏", builtIn: true, active: false)
        let external = display(id: 2, name: "DM73u pro", builtIn: false, active: true)
        let builtInProfile = profile(for: builtIn)
        let externalProfile = profile(for: external)
        let legacyConfig = AppConfig(
            schemaVersion: 4,
            profiles: [externalProfile, builtInProfile],
            clipboard: .defaultValue,
            archive: .defaultValue,
            contextMenu: .defaultValue
        )
        let legacyState = AppState(
            pendingReconnects: [],
            lastSeenDisplays: [builtIn, external],
            onboardingVersion: ProfileStore.onboardingVersion,
            privacyNoticeVersion: ProfileStore.privacyNoticeVersion,
            appDisconnectedDisplayIDs: []
        )
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("config.json")
        let stateURL = root.appendingPathComponent("state.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(legacyConfig).write(to: configURL)
        try encoder.encode(legacyState).write(to: stateURL)

        let store = ProfileStore(configURL: configURL, stateURL: stateURL, finderSyncConfigURL: nil)
        let migratedBuiltIn = try XCTUnwrap(store.profiles.first { $0.id == builtInProfile.id })
        let migratedExternal = try XCTUnwrap(store.profiles.first { $0.id == externalProfile.id })
        let controller = SoftDisconnectController(
            detector: DisplayDetector(displayProvider: { [builtIn, external] }),
            backend: AvailableDisplayBackend()
        )

        XCTAssertTrue(controller.desiredCloseEnabled(profile: migratedBuiltIn))
        XCTAssertFalse(controller.desiredCloseEnabled(profile: migratedExternal))
    }

    func testDDCRejectsInvalidInputsBeforeCallingHardware() {
        var screen = display(id: 7, name: "Demo", builtIn: false)
        screen.edidUUID = ""
        let ddc = DDCController()
        XCTAssertThrowsError(try ddc.readVCP(display: screen, code: "invalid"))
        XCTAssertThrowsError(try ddc.probe(display: screen))
        XCTAssertThrowsError(try ddc.writeVCP(display: screen, code: "bad!", value: 40))
        XCTAssertThrowsError(try ddc.writeVCP(display: screen, code: "0x10", value: 256))
        XCTAssertThrowsError(try ddc.writeVCP(display: screen, code: "0x10", value: 50))
    }

    func testRecoveryRetryDoesNotBlockOtherDisplaysAndCanBeCancelled() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(configURL: root.appendingPathComponent("config.json"),
                                 stateURL: root.appendingPathComponent("state.json"), finderSyncConfigURL: nil)
        let missing = profile(for: display(id: 10, name: "Missing", builtIn: false))
        let screen = display(id: 11, name: "Available", builtIn: false)
        let available = profile(for: screen)
        let controller = SoftDisconnectController(detector: DisplayDetector(displayProvider: { [screen] }),
                                                  backend: RecordingDisplayBackend(), store: store)
        let statuses = RuntimeStatusStore()
        let recovery = RecoveryManager(store: store, disconnect: controller,
            automation: AutomationController(store: store, disconnect: controller), statuses: statuses, retryInterval: 0.2)
        recovery.attemptReconnect(profile: missing, maxAttempts: 3)
        recovery.attemptReconnect(profile: available)
        let done = expectation(description: "both first attempts")
        controller.operationQueue.async { done.fulfill() }
        wait(for: [done], timeout: 1)
        XCTAssertEqual(statuses.status(for: missing.id).status, .reconnectFailed)
        XCTAssertEqual(statuses.status(for: available.id).status, .detected)
        recovery.cancelCountdown(profileId: missing.id)
        let settled = expectation(description: "cancelled retry")
        controller.operationQueue.asyncAfter(deadline: .now() + 0.3) { settled.fulfill() }
        wait(for: [settled], timeout: 1)
        XCTAssertEqual(statuses.status(for: missing.id).status, .disconnected)
    }

    private func makeDisplayStore(closing screen: DisplaySnapshot) throws -> ProfileStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(configURL: root.appendingPathComponent("config.json"),
                                 stateURL: root.appendingPathComponent("state.json"), finderSyncConfigURL: nil)
        store.profiles = [profile(for: screen)]
        if !screen.isActive { try store.rememberAppDisconnectedDisplay(screen.runtimeDisplayID) }
        return store
    }

    private static func frame(_ id: CGDirectDisplayID) -> CGRect {
        id == 1 ? CGRect(x: 0, y: 0, width: 1728, height: 1117) : CGRect(x: 1728, y: 0, width: 1920, height: 1080)
    }

    private func display(id: UInt32, name: String, builtIn: Bool, active: Bool = true) -> DisplaySnapshot {
        DisplaySnapshot(
            runtimeDisplayID: id,
            displayName: name,
            edidUUID: "EDID-\(id)",
            vendorId: "0x1234",
            modelId: "0x\(id)",
            serialNumber: "\(id)",
            manufacturer: "Test",
            alphanumericSerial: "SERIAL-\(id)",
            isBuiltIn: builtIn,
            isActive: active,
            ioLocation: "display-\(id)"
        )
    }

    private func profile(for display: DisplaySnapshot) -> DisplayProfile {
        DisplayProfile(
            id: "profile-\(display.runtimeDisplayID)",
            enabled: true,
            name: display.displayName,
            matchMode: .strict,
            match: DisplayMatchRule(
                displayName: display.displayName,
                edidUUID: display.edidUUID,
                vendorId: display.vendorId,
                modelId: display.modelId,
                serialNumber: display.serialNumber,
                manufacturer: display.manufacturer,
                alphanumericSerial: display.alphanumericSerial,
                ioLocation: display.ioLocation,
                matchThreshold: 80
            ),
            colorLock: .p3Default,
            disconnect: DisconnectConfig(
                enabled: true,
                allowSoftDisconnect: true,
                autoReconnect: false,
                autoReconnectDelaySeconds: 30,
                externalOnly: false,
                confirmBeforeDisconnect: false
            ),
            automationEnabled: false
        )
    }
}

private struct AvailableDisplayBackend: DisplayBackend {
    let isAvailable = true
    let unavailableReason: String? = nil

    func setDisplayEnabled(_ displayID: UInt32, enabled: Bool) throws {}
}

private final class RecordingDisplayBackend: DisplayBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedMutations: [(UInt32, Bool)] = []
    let isAvailable = true
    let unavailableReason: String? = nil

    var mutations: [(UInt32, Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return recordedMutations
    }

    func setDisplayEnabled(_ displayID: UInt32, enabled: Bool) throws {
        lock.lock()
        recordedMutations.append((displayID, enabled))
        lock.unlock()
    }
}

private final class MutableDisplayEnvironment: @unchecked Sendable {
    private let lock = NSLock()
    private var displays: [DisplaySnapshot]

    init(displays: [DisplaySnapshot]) {
        self.displays = displays
    }

    func snapshot() -> [DisplaySnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return displays
    }

    func replaceDisplays(_ displays: [DisplaySnapshot]) {
        lock.lock()
        self.displays = displays
        lock.unlock()
    }

    func setDisplay(id: UInt32, enabled: Bool) {
        lock.lock()
        if let index = displays.firstIndex(where: { $0.runtimeDisplayID == id }) {
            displays[index].isActive = enabled
        }
        lock.unlock()
    }

    func display(id: UInt32) -> DisplaySnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return displays.first { $0.runtimeDisplayID == id }
    }
}

private final class MutatingDisplayBackend: DisplayBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedMutations: [(UInt32, Bool)] = []
    private let environment: MutableDisplayEnvironment
    let isAvailable = true
    let unavailableReason: String? = nil

    init(environment: MutableDisplayEnvironment) {
        self.environment = environment
    }

    var mutations: [(UInt32, Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return recordedMutations
    }

    func setDisplayEnabled(_ displayID: UInt32, enabled: Bool) throws {
        lock.lock()
        recordedMutations.append((displayID, enabled))
        lock.unlock()
        environment.setDisplay(id: displayID, enabled: enabled)
    }
}

final class PortSafetyTests: XCTestCase {
    func testPartialUDPFailurePreservesTCPResultsWithWarning() throws {
        struct Runner: PortCommandRunning {
            func run(executableURL: URL, arguments: [String], timeout: TimeInterval, outputLimit: Int) throws -> PortCommandOutput {
                if arguments.contains("-iUDP") { throw PortManagerError.commandFailed("timeout") }
                return PortCommandOutput(exitCode: 0, stdout: Data("p987650\nctest\nLuser\nPTCP\nn*:8080\n".utf8), stderr: Data())
            }
        }
        let manager = PortManager(commandRunner: Runner())
        let scan = try manager.scanListeningPorts()
        XCTAssertEqual(scan.usages.map(\.port), [8080])
        XCTAssertTrue(scan.udpError?.contains("UDP") == true)
        XCTAssertThrowsError(try manager.listListeningPorts())
    }

    func testConnectedUDPSocketIsNotReportedAsListening() throws {
        let identity = PortProcessIdentity(pid: 100, startTimeMicroseconds: 1, executablePath: "/tmp/test")
        let runner = StubPortCommandRunner(
            tcpOutput: "",
            udpOutput: "p100\nctest\nLuser\nPUDP\nn127.0.0.1:50000->1.1.1.1:443\nn*:5353\n"
        )
        let manager = PortManager(commandRunner: runner, processInspector: StubPortProcessInspector(identity: identity))

        let usages = try manager.listListeningPorts()
        XCTAssertEqual(usages.map(\.port), [5353])
        XCTAssertEqual(usages.first?.endpoint, "*:5353")
    }

    @MainActor
    func testForceStopMenuCanBeCancelled() async throws {
        _ = NSApplication.shared
        let identity = PortProcessIdentity(pid: 987650, startTimeMicroseconds: 1, executablePath: "/tmp/test")
        let runner = StubPortCommandRunner(tcpOutput: "p987650\ncDemo\nLuser\nPTCP\nn127.0.0.1:8080\n", udpOutput: "")
        let signals = StubPortSignalSender()
        let manager = PortManager(commandRunner: runner, processInspector: StubPortProcessInspector(identity: identity),
                                  signalSender: signals)
        let view = PortManagementView(manager: manager)
        let window = NSPanel(contentRect: NSRect(x: -15000, y: -15000, width: 950, height: 500),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.refresh()
        func table(in root: NSView) -> MacActionTableView? {
            if let root = root as? MacActionTableView { return root }
            for child in root.subviews {
                if let table = table(in: child) { return table }
            }
            return nil
        }
        let list = try XCTUnwrap(table(in: view))
        for _ in 0..<100 where list.numberOfRows == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        let menu = try XCTUnwrap(list.rowMenu?(0))
        let item = try XCTUnwrap(menu.item(withTitle: "强行停止…"))
        XCTAssertTrue(item.isEnabled)
        menu.performActionForItem(at: menu.index(of: item))
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertEqual(sheet.defaultButtonCell?.title, "取消")
        XCTAssertTrue(signals.sent.isEmpty)
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(signals.sent.isEmpty)
    }

    func testForceStopRechecksPortBeforeSendingKill() throws {
        let identity = PortProcessIdentity(pid: 100, startTimeMicroseconds: 1, executablePath: "/tmp/test")
        let inspector = StubPortProcessInspector(identity: identity)
        let output = "p100\nctest\nLuser\nPUDP\nn*:3722\n"
        let signals = StubPortSignalSender()
        let stale = PortManager(commandRunner: StubPortCommandRunner(tcpOutput: "", udpOutput: output, validationOutput: ""),
                                processInspector: inspector, signalSender: signals)
        let usage = try XCTUnwrap(stale.listListeningPorts().first)
        XCTAssertThrowsError(try stale.stop(usage, method: .kill))
        XCTAssertTrue(signals.sent.isEmpty)
        let active = PortManager(commandRunner: StubPortCommandRunner(tcpOutput: "", udpOutput: output, validationOutput: output),
                                 processInspector: inspector, signalSender: signals)
        try active.stop(usage, method: .kill)
        XCTAssertEqual(signals.sent.count, 1)
        XCTAssertEqual(signals.sent.first?.signal, SIGKILL)
        XCTAssertEqual(signals.sent.first?.pid, 100)
    }

    func testStopRejectsReusedPIDAndAllowsUnchangedIdentity() throws {
        let original = PortProcessIdentity(pid: 100, startTimeMicroseconds: 1, executablePath: "/tmp/test")
        let inspector = StubPortProcessInspector(identity: original)
        let output = "p100\nctest\nLuser\nPTCP\nn127.0.0.1:8080\n"
        let runner = StubPortCommandRunner(tcpOutput: output, udpOutput: "", validationOutput: output)
        let signals = StubPortSignalSender()
        let manager = PortManager(commandRunner: runner, processInspector: inspector, signalSender: signals)
        let usage = try XCTUnwrap(manager.listListeningPorts().first)

        inspector.currentIdentity = PortProcessIdentity(pid: 100, startTimeMicroseconds: 2, executablePath: "/tmp/other")
        XCTAssertThrowsError(try manager.stop(usage, method: .terminate))
        XCTAssertTrue(signals.sent.isEmpty)

        inspector.currentIdentity = original
        try manager.stop(usage, method: .terminate)
        XCTAssertEqual(signals.sent.count, 1)
        XCTAssertEqual(signals.sent.first?.pid, 100)
    }
}

private final class StubPortCommandRunner: PortCommandRunning {
    let tcpOutput: String
    let udpOutput: String
    let validationOutput: String

    init(tcpOutput: String, udpOutput: String, validationOutput: String? = nil) {
        self.tcpOutput = tcpOutput
        self.udpOutput = udpOutput
        self.validationOutput = validationOutput ?? tcpOutput
    }

    func run(executableURL: URL, arguments: [String], timeout: TimeInterval, outputLimit: Int) throws -> PortCommandOutput {
        let output: String
        if arguments.contains("-p") {
            output = validationOutput
        } else if arguments.contains("-iUDP") {
            output = udpOutput
        } else {
            output = tcpOutput
        }
        return PortCommandOutput(exitCode: 0, stdout: Data(output.utf8), stderr: Data())
    }
}

private final class StubPortProcessInspector: PortProcessInspecting, @unchecked Sendable {
    var currentIdentity: PortProcessIdentity?
    init(identity: PortProcessIdentity?) { currentIdentity = identity }
    func identity(pid: Int32) -> PortProcessIdentity? { currentIdentity }
}

private final class StubPortSignalSender: PortSignalSending, @unchecked Sendable {
    private(set) var sent: [(signal: Int32, pid: Int32)] = []
    func send(_ signal: Int32, to pid: Int32) throws { sent.append((signal, pid)) }
}

final class RecoveryCountdownRegistryTests: XCTestCase {
    func testReplacementTokenInvalidatesPreviousTimer() {
        let registry = RecoveryCountdownRegistry()
        let first = DispatchSource.makeTimerSource()
        let second = DispatchSource.makeTimerSource()
        first.schedule(deadline: .now() + 60)
        second.schedule(deadline: .now() + 60)
        let firstToken = UUID()
        let secondToken = UUID()

        XCTAssertNil(registry.install(profileID: "display", deadline: Date(), timer: first, token: firstToken))
        let replaced = registry.install(profileID: "display", deadline: Date(), timer: second, token: secondToken)
        replaced?.cancel()

        XCTAssertFalse(registry.isCurrent(profileID: "display", token: firstToken))
        XCTAssertTrue(registry.isCurrent(profileID: "display", token: secondToken))
        registry.remove(profileID: "display")?.cancel()
    }

    func testConcurrentReplaceReadAndRemoveLeavesConsistentState() {
        let registry = RecoveryCountdownRegistry()
        let queue = DispatchQueue(label: "recovery-countdown-test", attributes: .concurrent)
        let group = DispatchGroup()

        for index in 0..<200 {
            group.enter()
            queue.async {
                let timer = DispatchSource.makeTimerSource()
                timer.schedule(deadline: .now() + 60)
                registry.install(
                    profileID: "display-\(index % 4)",
                    deadline: Date().addingTimeInterval(60),
                    timer: timer,
                    token: UUID()
                )?.cancel()
                _ = registry.deadline(profileID: "display-\(index % 4)")
                if index.isMultiple(of: 3) {
                    registry.remove(profileID: "display-\(index % 4)")?.cancel()
                }
                group.leave()
            }
        }

        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        registry.removeAll().forEach { $0.cancel() }
        for index in 0..<4 {
            XCTAssertNil(registry.deadline(profileID: "display-\(index)"))
        }
    }
}
