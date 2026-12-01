import Carbon
import XCTest
@testable import PaglaDISPLAY

private let dell = Hardware(vendor: 0x10ac, model: 0xd054, serial: 1, uuid: "external")
private let internalHardware = Hardware(vendor: 0x610, model: 2, serial: 0, uuid: "internal")
private let nativeMode = Mode(id: 1, width: 1600, height: 900, pixelsWide: 1600, pixelsHigh: 900, hz: 60)
private let smallerMode = Mode(id: 2, width: 1280, height: 720, pixelsWide: 1280, pixelsHigh: 720, hz: 60)

@MainActor
private final class MockDriver: DisplayDriver {
    var writes = 0
    var reject = false
    var ignoreNextWrite = false
    var externalID: UInt32 = 10
    var externalPresent = true
    var state = [Placement(hardware: dell, mode: nativeMode, origin: .zero, mirror: nil)]
    func inventory() -> [Display] {
        state.filter { externalPresent || $0.hardware != dell }.map { p in
            Display(id: p.hardware == dell ? externalID : 1, hardware: p.hardware, name: "Fixture",
                    builtIn: p.hardware == internalHardware, active: p.mirror == nil, primary: p.origin == .zero && p.mirror == nil,
                    mirrored: state.contains(where: { $0.mirror != nil }),
                    mirrorSource: p.mirror.map { $0 == dell ? externalID : 1 } ?? 0, origin: p.origin, mode: p.mode, modes: [nativeMode, smallerMode])
        }
    }
    func apply(_ layout: Layout, from snapshot: Layout) throws {
        guard !reject else { throw DisplayIssue("Mocked Quartz failure") }
        guard try Layout(displays: inventory(), selected: dell) == snapshot else { throw DisplayIssue("Stale snapshot") }
        writes += 1
        if ignoreNextWrite { ignoreNextWrite = false; return }
        state = layout.placements
    }
}

final class ProfileTests: XCTestCase {
    @MainActor func testLoginReversesExistingMirrorAndCanRestoreIt() throws {
        let driver = MockDriver()
        driver.state.append(PaglaDISPLAY.Placement(hardware: internalHardware, mode: nativeMode, origin: .zero, mirror: dell))
        let before = try Layout(displays: driver.inventory(), selected: nil)
        let desired = before.loginTarget
        XCTAssertEqual(desired.placements[0].mirror, internalHardware)
        XCTAssertNil(desired.placements[1].mirror)
        let tx = DisplayTransaction(driver: driver)
        try tx.begin(before: before, desired: desired)
        XCTAssertNotNil(tx.preview)
        XCTAssertTrue(driver.inventory().contains { $0.isDell && !$0.active && $0.mirrorSource == 1 })
        tx.revert(reason: "Timeout")
        XCTAssertEqual(driver.state, before.placements)
        XCTAssertEqual(driver.writes, 2)
    }

    @MainActor func testLoginMovesExtendedPrimaryAndExistingManualProfilesStillWork() throws {
        let driver = MockDriver()
        driver.state.append(PaglaDISPLAY.Placement(hardware: internalHardware, mode: nativeMode, origin: CGPoint(x: 1600, y: 0), mirror: nil))
        let before = try Layout(displays: driver.inventory(), selected: nil)
        let tx = DisplayTransaction(driver: driver)
        try tx.begin(before: before, desired: before.loginTarget)
        tx.confirm()
        XCTAssertEqual(tx.previous, before)
        let mirrored = try Layout(displays: driver.inventory(), selected: nil)
        XCTAssertTrue(mirrored.matches(mirrored.loginTarget))
        for action in [Action.mirror, .preferred, .restore] {
            let (_, next) = try tx.plan(action, selected: nil, mode: nil)
            XCTAssertNil(next.placements[0].mirror)
            XCTAssertEqual(next.placements[0].origin, .zero)
        }
    }

    @MainActor func testLoginUsesDellForAbsentOrNonparticipatingPanel() throws {
        let driver = MockDriver()
        let external = driver.inventory()
        let sleeping = Display(id: 1, hardware: internalHardware, name: "Built-in", builtIn: true,
                               active: false, primary: false, mirrored: false, mirrorSource: 0, origin: .zero,
                               mode: nil, modes: [], asleep: true)
        for displays in [external, external + [sleeping]] {
            let before = try Layout(displays: displays, selected: nil)
            XCTAssertTrue(before.loginTarget.matches(before))
            XCTAssertEqual(before.loginTarget.placements.count, 1)
            XCTAssertNil(before.loginTarget.placements[0].mirror)
        }
        XCTAssertThrowsError(try Layout(displays: [sleeping], selected: nil))
    }

    @MainActor func testLoginWaitsForStablePairAfterTransientDellOnlySample() async throws {
        let driver = MockDriver()
        let solo = driver.inventory()
        driver.state.append(PaglaDISPLAY.Placement(hardware: internalHardware, mode: nativeMode, origin: .zero, mirror: dell))
        let pair = driver.inventory()
        var samples = [[], solo, pair, pair, pair]
        let stable = try await LoginLayout.stableSnapshot(read: { samples.removeFirst() }, pause: {})
        XCTAssertTrue(samples.isEmpty)
        XCTAssertEqual(stable.loginTarget.placements[0].mirror, internalHardware)
        XCTAssertEqual(driver.writes, 0)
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
        profile.selected = dell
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

    @MainActor func testMissingDellAndUnsupportedModeBlockAllWrites() throws {
        let driver = MockDriver()
        let tx = DisplayTransaction(driver: driver)
        let invalid = Mode(id: 8, width: 99, height: 99, pixelsWide: 99, pixelsHigh: 99, hz: 999)
        XCTAssertThrowsError(try tx.plan(.preferred, selected: dell, mode: invalid))
        XCTAssertThrowsError(try tx.plan(.mirror, selected: dell, mode: nil))
        driver.externalPresent = false
        XCTAssertThrowsError(try tx.plan(.preferred, selected: dell, mode: smallerMode))
        XCTAssertEqual(driver.writes, 0)
    }

    @MainActor func testTimeoutRestoresLayoutAndRejectsLateConfirmation() throws {
        let driver = MockDriver()
        var time = ContinuousClock.now
        let tx = DisplayTransaction(driver: driver, now: { time })
        let (before, next) = try tx.plan(.preferred, selected: dell, mode: smallerMode)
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
        let (before, next) = try tx.plan(.mirror, selected: dell, mode: nil)
        try tx.begin(before: before, desired: next)
        tx.confirm()
        driver.externalID = 32
        let (current, restore) = try tx.plan(.restore, selected: dell, mode: nil)
        try tx.begin(before: current, desired: restore)
        tx.confirm()
        XCTAssertEqual(driver.state, before.placements)
    }

    @MainActor func testRejectedTransactionNeverStartsPreview() throws {
        let driver = MockDriver()
        let tx = DisplayTransaction(driver: driver)
        let (before, next) = try tx.plan(.preferred, selected: dell, mode: smallerMode)
        driver.reject = true
        XCTAssertThrowsError(try tx.begin(before: before, desired: next))
        XCTAssertNil(tx.preview)
        XCTAssertEqual(driver.writes, 0)
    }

    @MainActor func testDellRemovedDuringPreviewStopsRecoveryWrites() throws {
        let driver = MockDriver()
        let tx = DisplayTransaction(driver: driver)
        var message = ""
        tx.onFinish = { message = $0 }
        let (before, next) = try tx.plan(.preferred, selected: dell, mode: smallerMode)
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
        let (before, next) = try tx.plan(.preferred, selected: dell, mode: smallerMode)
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
        let (before, next) = try tx.plan(.preferred, selected: dell, mode: smallerMode)
        try tx.begin(before: before, desired: next)
        time = time.advanced(by: .seconds(14))
        tx.expire()
        XCTAssertNotNil(tx.preview)
        time = time.advanced(by: .seconds(1))
        tx.expire()
        XCTAssertEqual(driver.state, before.placements)
        XCTAssertNil(tx.preview)
    }
}
