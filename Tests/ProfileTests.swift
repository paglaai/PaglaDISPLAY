import Carbon
import XCTest
@testable import PaglaDISPLAY

private let externalHardware = Hardware(vendor: 0x1e6d, model: 0x5b11, serial: 1, uuid: "external")
private let internalHardware = Hardware(vendor: 0x610, model: 2, serial: 0, uuid: "internal")
private let nativeMode = Mode(id: 1, width: 1600, height: 900, pixelsWide: 1600, pixelsHigh: 900, hz: 60)
private let smallerMode = Mode(id: 2, width: 1280, height: 720, pixelsWide: 1280, pixelsHigh: 720, hz: 60)

@MainActor
private final class MockDriver: DisplayDriver {
    var writes = 0
    var lastPermanent: Bool?
    var reject = false
    var ignoreNextWrite = false
    var externalID: UInt32 = 10
    var externalPresent = true
    var state = [Placement(hardware: externalHardware, mode: nativeMode, origin: .zero, mirror: nil)]
    func inventory() -> [Display] {
        state.filter { externalPresent || $0.hardware != externalHardware }.map { p in
            Display(id: p.hardware == externalHardware ? externalID : 1, hardware: p.hardware, name: "Fixture",
                    builtIn: p.hardware == internalHardware, active: p.mirror == nil, primary: p.origin == .zero && p.mirror == nil,
                    mirrored: state.contains(where: { $0.mirror != nil }),
                    mirrorSource: p.mirror.map { $0 == externalHardware ? externalID : 1 } ?? 0, origin: p.origin, mode: p.mode, modes: [nativeMode, smallerMode])
        }
    }
    func apply(_ layout: Layout, from snapshot: Layout) throws {
        try apply(layout, from: snapshot, permanent: false)
    }
    func apply(_ layout: Layout, from snapshot: Layout, permanent: Bool) throws {
        guard !reject else { throw DisplayIssue("Mocked Quartz failure") }
        guard try Layout(displays: inventory(), selected: snapshot.anchor) == snapshot else { throw DisplayIssue("Stale snapshot") }
        writes += 1
        lastPermanent = permanent
        if ignoreNextWrite { ignoreNextWrite = false; return }
        state = layout.placements
    }
}

final class ProfileTests: XCTestCase {
    @MainActor func testLoginReversesExistingMirrorAndCanRestoreIt() throws {
        let driver = MockDriver()
        driver.state.append(PaglaDISPLAY.Placement(hardware: internalHardware, mode: nativeMode, origin: .zero, mirror: externalHardware))
        let initialDisplays = driver.inventory()
        let before = try Layout(displays: initialDisplays, selected: nil, protected: externalHardware)
        let desired = try before.recommended(displays: initialDisplays, protected: externalHardware)
        XCTAssertEqual(desired.placements[0].mirror, internalHardware)
        XCTAssertNil(desired.placements[1].mirror)
        let tx = DisplayTransaction(driver: driver)
        try tx.begin(before: before, desired: desired)
        XCTAssertNotNil(tx.preview)
        XCTAssertTrue(driver.inventory().contains { $0.hardware == externalHardware && !$0.active && $0.mirrorSource == 1 })
        tx.revert(reason: "Timeout")
        XCTAssertEqual(driver.state, before.placements)
        XCTAssertEqual(driver.writes, 2)
    }

    @MainActor func testLoginMovesExtendedPrimaryAndExistingManualProfilesStillWork() throws {
        let driver = MockDriver()
        driver.state.append(PaglaDISPLAY.Placement(hardware: internalHardware, mode: nativeMode, origin: CGPoint(x: 1600, y: 0), mirror: nil))
        let initialDisplays = driver.inventory()
        let before = try Layout(displays: initialDisplays, selected: nil, protected: externalHardware)
        let desired = try before.recommended(displays: initialDisplays, protected: externalHardware)
        let tx = DisplayTransaction(driver: driver)
        try tx.begin(before: before, desired: desired)
        tx.confirm()
        XCTAssertEqual(tx.previous, before)
        let mirroredDisplays = driver.inventory()
        let mirrored = try Layout(displays: mirroredDisplays, selected: nil, protected: externalHardware)
        XCTAssertTrue(mirrored.matches(try mirrored.recommended(displays: mirroredDisplays, protected: externalHardware)))
        for action in [Action.mirror, .preferred, .restore] {
            let (_, next) = try tx.plan(action, selected: externalHardware, mode: nil)
            XCTAssertNil(next.placements[0].mirror)
            XCTAssertEqual(next.placements[0].origin, .zero)
        }
    }

    @MainActor func testLoginUsesProtectedExternalForAbsentOrNonparticipatingPanel() throws {
        let driver = MockDriver()
        let external = driver.inventory()
        let sleeping = Display(id: 1, hardware: internalHardware, name: "Built-in", builtIn: true,
                               active: false, primary: false, mirrored: false, mirrorSource: 0, origin: .zero,
                               mode: nil, modes: [], asleep: true)
        for displays in [external, external + [sleeping]] {
            let before = try Layout(displays: displays, selected: nil, protected: externalHardware)
            let recommended = try before.recommended(displays: displays, protected: externalHardware)
            XCTAssertTrue(recommended.matches(before))
            XCTAssertEqual(recommended.placements.count, 1)
            XCTAssertNil(recommended.placements[0].mirror)
            XCTAssertEqual(before.anchor, externalHardware)
        }
        XCTAssertThrowsError(try Layout(displays: [sleeping], selected: nil))
        XCTAssertThrowsError(try Layout(displays: [sleeping], selected: nil, protected: externalHardware))
    }

    @MainActor func testLoginWaitsForStablePairAfterTransientExternalOnlySample() async throws {
        let driver = MockDriver()
        let solo = driver.inventory()
        driver.state.append(PaglaDISPLAY.Placement(hardware: internalHardware, mode: nativeMode, origin: .zero, mirror: externalHardware))
        let pair = driver.inventory()
        var samples = [[], solo, pair, pair, pair]
        let stable = try await LoginLayout.stableSnapshot(read: { samples.removeFirst() }, pause: {})
        XCTAssertTrue(samples.isEmpty)
        let recommended = try stable.recommended(displays: pair, protected: externalHardware)
        XCTAssertEqual(recommended.placements.first(where: { $0.hardware == externalHardware })?.mirror, internalHardware)
        XCTAssertNil(recommended.placements.first(where: { $0.hardware == internalHardware })?.mirror)
        XCTAssertEqual(driver.writes, 0)
    }

    @MainActor func testLayoutInitAndRecommendedWithGenericProtectedHardware() throws {
        let builtIn = Display(id: 1, hardware: internalHardware, name: "Built-in", builtIn: true,
                              active: true, primary: true, mirrored: false, mirrorSource: 0, origin: .zero,
                              mode: nativeMode, modes: [nativeMode])
        let ext = Display(id: 20, hardware: externalHardware, name: "External Monitor", builtIn: false,
                          active: true, primary: false, mirrored: false, mirrorSource: 0, origin: CGPoint(x: 1600, y: 0),
                          mode: smallerMode, modes: [smallerMode])
        let displays = [builtIn, ext]

        // Protected display becomes fallback anchor when selected is nil; explicit selected still takes precedence.
        let protectedAnchor = try Layout(displays: displays, selected: nil, protected: externalHardware)
        XCTAssertEqual(protectedAnchor.anchor, externalHardware)
        let explicitAnchor = try Layout(displays: displays, selected: internalHardware, protected: externalHardware)
        XCTAssertEqual(explicitAnchor.anchor, internalHardware)

        // Missing or asleep protected display throws on init and recommended.
        let missing = Hardware(vendor: 0x9999, model: 0x8888, serial: 99, uuid: "missing")
        XCTAssertThrowsError(try Layout(displays: displays, selected: nil, protected: missing))
        var asleepExt = ext
        asleepExt.asleep = true
        XCTAssertThrowsError(try Layout(displays: [builtIn, asleepExt], selected: nil, protected: externalHardware))
        XCTAssertThrowsError(try protectedAnchor.recommended(displays: displays, protected: missing))

        // recommended(protected: nil) delegates to target(.preferred) around anchor (shifts relative origins).
        let preferredRecommended = try protectedAnchor.recommended(displays: displays, protected: nil)
        XCTAssertEqual(preferredRecommended.placements.first(where: { $0.hardware == externalHardware })?.origin, .zero)
        XCTAssertNil(preferredRecommended.placements.first(where: { $0.hardware == externalHardware })?.mirror)
        XCTAssertEqual(preferredRecommended.placements.first(where: { $0.hardware == internalHardware })?.origin, CGPoint(x: -1600, y: 0))

        // recommended(protected: ext) keeps built-in primary and mirrors protected external onto built-in.
        let safeRecommended = try protectedAnchor.recommended(displays: displays, protected: externalHardware)
        XCTAssertEqual(safeRecommended.placements.first(where: { $0.hardware == internalHardware })?.origin, .zero)
        XCTAssertNil(safeRecommended.placements.first(where: { $0.hardware == internalHardware })?.mirror)
        XCTAssertEqual(safeRecommended.placements.first(where: { $0.hardware == externalHardware })?.mirror, internalHardware)
    }

    @MainActor func testOnlyLoginOpenEventCanTriggerPolicy() {
        let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication,
                                           targetDescriptor: nil, returnID: -1, transactionID: 0)
        XCTAssertFalse(LoginLayout.isLoginLaunch(nil))
        XCTAssertFalse(LoginLayout.isLoginLaunch(event))
        event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
        XCTAssertTrue(LoginLayout.isLoginLaunch(event))
    }
    func testProfileRoundTripAndValidation() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProfileStore(file: root.appending(path: "profile.json"))
        var profile = Profile()
        XCTAssertEqual(Set(profile.shortcuts.values).count, 4)
        profile.selected = externalHardware
        profile.mode = nativeMode
        try store.save(profile)
        XCTAssertEqual(try store.load(), profile)
        profile.shortcuts["restore"] = profile.shortcuts["preferred"]
        XCTAssertThrowsError(try store.save(profile))
        XCTAssertNotEqual(try store.load(), profile)
        profile = Profile()
        profile.mode = nativeMode
        XCTAssertThrowsError(try profile.validate())
        profile = Profile()
        profile.version = 99
        XCTAssertThrowsError(try profile.validate())
    }

    @MainActor func testMissingExternalAndUnsupportedModeBlockAllWrites() throws {
        let driver = MockDriver()
        let tx = DisplayTransaction(driver: driver)
        let invalid = Mode(id: 8, width: 99, height: 99, pixelsWide: 99, pixelsHigh: 99, hz: 999)
        XCTAssertThrowsError(try tx.plan(.preferred, selected: externalHardware, mode: invalid))
        XCTAssertThrowsError(try tx.plan(.mirror, selected: externalHardware, mode: nil))
        driver.externalPresent = false
        XCTAssertThrowsError(try tx.plan(.preferred, selected: externalHardware, mode: smallerMode))
        XCTAssertEqual(driver.writes, 0)
    }

    @MainActor func testTimeoutRestoresLayoutAndRejectsLateConfirmation() throws {
        let driver = MockDriver()
        var time = ContinuousClock.now
        let tx = DisplayTransaction(driver: driver, now: { time })
        let (before, next) = try tx.plan(.preferred, selected: externalHardware, mode: smallerMode)
        try tx.begin(before: before, desired: next)
        XCTAssertNotNil(tx.preview)
        time = time.advanced(by: .seconds(16))
        tx.confirm()
        XCTAssertEqual(driver.state, before.placements)
        XCTAssertEqual(driver.writes, 2)
        XCTAssertNil(tx.preview)
        XCTAssertNil(tx.previous)
    }

    @MainActor func testRestoreResolvesHardwareAfterDisplayIDChange() throws {
        let driver = MockDriver()
        let builtIn = PaglaDISPLAY.Placement(hardware: internalHardware, mode: nativeMode, origin: CGPoint(x: 1600, y: 0), mirror: nil)
        driver.state.append(builtIn)
        let tx = DisplayTransaction(driver: driver)
        let (before, next) = try tx.plan(.mirror, selected: externalHardware, mode: nil)
        try tx.begin(before: before, desired: next)
        tx.confirm()
        driver.externalID = 32
        let (current, restore) = try tx.plan(.restore, selected: externalHardware, mode: nil)
        try tx.begin(before: current, desired: restore)
        tx.confirm()
        XCTAssertEqual(driver.state, before.placements)
    }

    @MainActor func testRejectedTransactionNeverStartsPreview() throws {
        let driver = MockDriver()
        let tx = DisplayTransaction(driver: driver)
        let (before, next) = try tx.plan(.preferred, selected: externalHardware, mode: smallerMode)
        driver.reject = true
        XCTAssertThrowsError(try tx.begin(before: before, desired: next))
        XCTAssertNil(tx.preview)
        XCTAssertEqual(driver.writes, 0)
    }

    @MainActor func testExternalRemovedDuringPreviewStopsRecoveryWrites() throws {
        let driver = MockDriver()
        let tx = DisplayTransaction(driver: driver)
        var message = ""
        tx.onFinish = { message = $0 }
        let (before, next) = try tx.plan(.preferred, selected: externalHardware, mode: smallerMode)
        try tx.begin(before: before, desired: next)
        driver.externalPresent = false
        tx.revert(reason: "Cancelled.")
        XCTAssertTrue(message.contains("could not be verified"))
        XCTAssertEqual(driver.writes, 1)
    }

    @MainActor func testVerificationCatchesAcceptedButIneffectiveWrite() throws {
        let driver = MockDriver()
        let tx = DisplayTransaction(driver: driver)
        driver.ignoreNextWrite = true
        var message = ""
        tx.onFinish = { message = $0 }
        let (before, next) = try tx.plan(.preferred, selected: externalHardware, mode: smallerMode)
        try tx.begin(before: before, desired: next)
        XCTAssertNil(tx.preview)
        XCTAssertNil(tx.previous)
        XCTAssertTrue(message.contains("verification failed"))
        XCTAssertTrue(message.contains("Previous layout verified"))
    }

    @MainActor func testTimerExpiryRestoresWithoutConfirmation() throws {
        let driver = MockDriver()
        var time = ContinuousClock.now
        let tx = DisplayTransaction(driver: driver, now: { time })
        let (before, next) = try tx.plan(.preferred, selected: externalHardware, mode: smallerMode)
        try tx.begin(before: before, desired: next)
        time = time.advanced(by: .seconds(14))
        tx.expire()
        XCTAssertNotNil(tx.preview)
        time = time.advanced(by: .seconds(1))
        tx.expire()
        XCTAssertEqual(driver.state, before.placements)
        XCTAssertNil(tx.preview)
    }

    @MainActor func testHeadlessMirrorPromotesAnyExternalFromExtendedBuiltInPrimary() throws {
        let externalTV = Hardware(vendor: 0x4c2d, model: 0x1234, serial: 42, uuid: "external-tv")
        let builtIn = Display(id: 1, hardware: internalHardware, name: "Built-in", builtIn: true,
                              active: true, primary: true, mirrored: false, mirrorSource: 0, origin: .zero,
                              mode: nativeMode, modes: [nativeMode])
        let tv = Display(id: 20, hardware: externalTV, name: "External TV", builtIn: false,
                         active: true, primary: false, mirrored: false, mirrorSource: 0, origin: CGPoint(x: 1600, y: 0),
                         mode: smallerMode, modes: [smallerMode])
        let desired = try XCTUnwrap(Layout.headlessMirror(displays: [builtIn, tv]))
        XCTAssertEqual(desired.anchor, externalTV)
        XCTAssertEqual(desired.placements.first(where: { $0.hardware == externalTV })?.origin, .zero)
        XCTAssertNil(desired.placements.first(where: { $0.hardware == externalTV })?.mirror)
        XCTAssertEqual(desired.placements.first(where: { $0.hardware == internalHardware })?.mirror, externalTV)
    }

    @MainActor func testHeadlessMirrorReversesExternalMirroringBuiltIn() throws {
        let externalTV = Hardware(vendor: 0x4c2d, model: 0x1234, serial: 42, uuid: "external-tv")
        let builtIn = Display(id: 1, hardware: internalHardware, name: "Built-in", builtIn: true,
                              active: true, primary: true, mirrored: true, mirrorSource: 0, origin: .zero,
                              mode: nativeMode, modes: [nativeMode])
        let tv = Display(id: 20, hardware: externalTV, name: "External TV", builtIn: false,
                         active: false, primary: false, mirrored: true, mirrorSource: 1, origin: .zero,
                         mode: smallerMode, modes: [smallerMode])
        let desired = try XCTUnwrap(Layout.headlessMirror(displays: [builtIn, tv]))
        XCTAssertEqual(desired.anchor, externalTV)
        XCTAssertNil(desired.placements.first(where: { $0.hardware == externalTV })?.mirror)
        XCTAssertEqual(desired.placements.first(where: { $0.hardware == internalHardware })?.mirror, externalTV)
    }

    @MainActor func testHeadlessMirrorIsIdempotentAndSkipsSoloBuiltIn() throws {
        let builtInSolo = Display(id: 1, hardware: internalHardware, name: "Built-in", builtIn: true,
                                  active: true, primary: true, mirrored: false, mirrorSource: 0, origin: .zero,
                                  mode: nativeMode, modes: [nativeMode])
        XCTAssertNil(try Layout.headlessMirror(displays: [builtInSolo]))

        let externalTV = Hardware(vendor: 0x4c2d, model: 0x1234, serial: 42, uuid: "external-tv")
        let tvPrimary = Display(id: 20, hardware: externalTV, name: "External TV", builtIn: false,
                                active: true, primary: true, mirrored: true, mirrorSource: 0, origin: .zero,
                                mode: smallerMode, modes: [smallerMode])
        let builtInFollower = Display(id: 1, hardware: internalHardware, name: "Built-in", builtIn: true,
                                      active: false, primary: false, mirrored: true, mirrorSource: 20, origin: .zero,
                                      mode: nativeMode, modes: [nativeMode])
        XCTAssertNil(try Layout.headlessMirror(displays: [tvPrimary, builtInFollower]))
    }

    @MainActor func testApplyDirectlyCommitsPermanentlyAndPreservesPrevious() throws {
        let driver = MockDriver()
        driver.state = [
            PaglaDISPLAY.Placement(hardware: internalHardware, mode: nativeMode, origin: .zero, mirror: nil),
            PaglaDISPLAY.Placement(hardware: externalHardware, mode: smallerMode, origin: CGPoint(x: 1600, y: 0), mirror: nil)
        ]
        let displays = driver.inventory()
        let before = try Layout(displays: displays, selected: nil)
        let desired = try XCTUnwrap(Layout.headlessMirror(displays: displays))
        let tx = DisplayTransaction(driver: driver)
        try tx.applyDirectly(desired, from: before)
        XCTAssertEqual(driver.lastPermanent, true)
        XCTAssertEqual(tx.previous, before)
        XCTAssertNil(tx.preview)
        XCTAssertEqual(driver.state.first(where: { $0.hardware == internalHardware })?.mirror, externalHardware)
    }

    @MainActor func testConfirmCommitsPermanentlyAndReportsSaved() throws {
        let driver = MockDriver()
        let tx = DisplayTransaction(driver: driver)
        var message = ""
        tx.onFinish = { message = $0 }
        let (before, next) = try tx.plan(.preferred, selected: externalHardware, mode: smallerMode)
        try tx.begin(before: before, desired: next)
        XCTAssertEqual(driver.writes, 1)
        XCTAssertEqual(driver.lastPermanent, false)

        tx.confirm()
        XCTAssertEqual(driver.writes, 2)
        XCTAssertEqual(driver.lastPermanent, true)
        XCTAssertNil(tx.preview)
        XCTAssertEqual(tx.previous, before)
        XCTAssertEqual(message, "Layout saved.")
    }

    @MainActor func testConfirmReportsFailureWhenPermanentApplyThrows() throws {
        let driver = MockDriver()
        let tx = DisplayTransaction(driver: driver)
        var message = ""
        tx.onFinish = { message = $0 }
        let (before, next) = try tx.plan(.preferred, selected: externalHardware, mode: smallerMode)
        try tx.begin(before: before, desired: next)
        XCTAssertEqual(driver.writes, 1)
        XCTAssertEqual(driver.lastPermanent, false)

        driver.reject = true
        tx.confirm()
        XCTAssertEqual(driver.writes, 1)
        XCTAssertEqual(driver.lastPermanent, false)
        XCTAssertNil(tx.preview)
        XCTAssertEqual(tx.previous, before)
        XCTAssertNotEqual(message, "Layout saved.")
        XCTAssertTrue(message.contains("could not be saved permanently"))
        XCTAssertTrue(message.contains("Mocked Quartz failure"))
    }

    @MainActor func testDisplayIntentsStartPreviewConfirmationInsteadOfApplyDirectly() throws {
        XCTAssertTrue(MirrorToExternalIntent.openAppWhenRun)
        XCTAssertTrue(MakeExternalPrimaryIntent.openAppWhenRun)

        let driver = MockDriver()
        driver.state = [
            PaglaDISPLAY.Placement(hardware: internalHardware, mode: nativeMode, origin: .zero, mirror: nil),
            PaglaDISPLAY.Placement(hardware: externalHardware, mode: smallerMode, origin: CGPoint(x: 1600, y: 0), mirror: nil)
        ]
        let tx = DisplayTransaction(driver: driver)
        let controls = Controls(monitor: Monitor(read: { driver.inventory() }), transaction: tx)

        // Without active Controls, intents must refuse rather than silently applyDirectly.
        XCTAssertThrowsError(try MirrorToExternalIntent.perform(controls: nil, inventory: { driver.inventory() }))
        XCTAssertThrowsError(try MakeExternalPrimaryIntent.perform(controls: nil, inventory: { driver.inventory() }))
        XCTAssertEqual(driver.writes, 0)

        // MirrorToExternalIntent starts a temporary preview (permanent == false) instead of applyDirectly.
        let mirrorDialog = try MirrorToExternalIntent.perform(
            controls: controls,
            inventory: { driver.inventory() },
            startPreview: { _, desired, before, _ in
                try tx.begin(before: before, desired: desired)
            }
        )
        XCTAssertEqual(driver.writes, 1)
        XCTAssertEqual(driver.lastPermanent, false)
        XCTAssertNotNil(tx.preview)
        XCTAssertTrue(String(describing: mirrorDialog).contains("15-second preview"))
        tx.revert(reason: "Test cleanup")
        XCTAssertEqual(driver.writes, 2)

        // MakeExternalPrimaryIntent starts a temporary preview (permanent == false) instead of applyDirectly.
        let primaryDialog = try MakeExternalPrimaryIntent.perform(
            controls: controls,
            inventory: { driver.inventory() },
            startPreview: { _, desired, before, _ in
                try tx.begin(before: before, desired: desired)
            }
        )
        XCTAssertEqual(driver.writes, 3)
        XCTAssertEqual(driver.lastPermanent, false)
        XCTAssertNotNil(tx.preview)
        XCTAssertTrue(String(describing: primaryDialog).contains("15-second preview"))
        tx.confirm()
        XCTAssertEqual(driver.writes, 4)
        XCTAssertEqual(driver.lastPermanent, true)

        // requestIntentPreview must reject when a preview is already busy.
        controls.busy = true
        let currentDisplays = driver.inventory()
        let before = try Layout(displays: currentDisplays, selected: nil)
        XCTAssertThrowsError(try controls.requestIntentPreview(before, from: before, title: "Busy test"))
    }

    @MainActor func testPrepareLoginLayoutClearsLoginTaskAfterCompletionAndCancellation() async throws {
        let key = LoginLayout.preferenceKey
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        UserDefaults.standard.set(true, forKey: key)

        let controls = Controls(monitor: Monitor(read: { [] }))
        var runs = 0

        // 1. Failing/completing login task clears loginTask so subsequent calls are not blocked.
        controls.prepareLoginLayout(
            stableSnapshot: {
                runs += 1
                throw DisplayIssue("Transient failure")
            },
            inventory: { [] }
        )
        let firstTask = try XCTUnwrap(controls.loginTask)
        await firstTask.value
        XCTAssertNil(controls.loginTask)
        XCTAssertNil(controls.loginTaskID)
        XCTAssertEqual(runs, 1)

        // 2. Cancelled login task clears loginTask and allows restarting.
        controls.prepareLoginLayout(
            stableSnapshot: {
                runs += 1
                try await Task.sleep(for: .seconds(30))
                throw CancellationError()
            },
            inventory: { [] }
        )
        let secondTask = try XCTUnwrap(controls.loginTask)
        controls.cancelLoginTask()
        XCTAssertNil(controls.loginTask)
        XCTAssertNil(controls.loginTaskID)
        await secondTask.value

        // 3. Subsequent prepareLoginLayout starts cleanly.
        controls.prepareLoginLayout(
            stableSnapshot: {
                runs += 1
                throw CancellationError()
            },
            inventory: { [] }
        )
        let thirdTask = try XCTUnwrap(controls.loginTask)
        await thirdTask.value
        XCTAssertNil(controls.loginTask)
        XCTAssertEqual(runs, 3)
    }
}
