import IOKit
import XCTest
@testable import PaglaDISPLAY

final class RecoveryTests: XCTestCase {
    let native = Mode(id: 3, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 60)
    func screen(_ id: UInt32, primary: Bool, mirror: UInt32 = 0, mirrored: Bool = false) -> Display {
        Display(id: id, hardware: Hardware(vendor: 12, model: id, serial: id, uuid: nil), name: "Screen \(id)",
                builtIn: false, active: mirror == 0, primary: primary, mirrored: mirrored, mirrorSource: mirror,
                origin: primary || mirror != 0 ? .zero : CGPoint(x: 1920, y: 0), mode: native, modes: [native])
    }

    func testProtectedFollowerUsesSourceDesktopAndRejectsMissingOrAsleepMonitor() throws {
        let a = screen(1, primary: true, mirrored: true), b = screen(2, primary: false, mirror: 1, mirrored: true)
        let layout = try Layout(displays: [a,b], selected: nil, protectDell: false)
        XCTAssertEqual(try RecoveryState.desktop(for: b.hardware, layout: layout, displays: [a,b]), a.hardware)
        XCTAssertThrowsError(try RecoveryState.desktop(for: b.hardware, layout: layout, displays: [a]))
        var asleep = b
        asleep.asleep = true
        XCTAssertThrowsError(try RecoveryState.desktop(for: b.hardware, layout: layout, displays: [a,asleep]))
    }

    func testConfirmedRecoveryPersistsPerSetupAndSurvivesDifferentAnchor() throws {
        let a = screen(1, primary: true), b = screen(2, primary: false)
        let solo = try Layout(displays: [a], selected: nil, protectDell: false)
        let pair = try Layout(displays: [a,b], selected: nil, protectDell: false)
        var state = RecoveryState(protectedDisplay: b.hardware)
        state.remember(solo)
        state.remember(pair)
        let restored = try JSONDecoder().decode(RecoveryState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored.protectedDisplay, b.hardware)
        XCTAssertEqual(restored.confirmed.count, 2)
        let reordered = try Layout(displays: [b,a], selected: b.hardware, protectDell: false)
        let preset = try XCTUnwrap(restored.saved(for: reordered))
        XCTAssertTrue(try preset.target(from: reordered, displays: [a,b]).matches(reordered))
        XCTAssertThrowsError(try preset.target(from: solo, displays: [a]))
    }

    func testProtectedMonitorRecommendationWithAnotherScreen() throws {
        let extra = screen(3, primary: true)
        let dell = Display(id: 11, hardware: Hardware(vendor: 0x10ac, model: 0xd054, serial: 1, uuid: nil),
                           name: "Dell", builtIn: false, active: true, primary: false, mirrored: false,
                           mirrorSource: 0, origin: CGPoint(x: 1920, y: 0), mode: native, modes: [native])
        let panel = Display(id: 12, hardware: Hardware(vendor: 1, model: 2, serial: 0, uuid: nil),
                            name: "Built-in display", builtIn: true, active: true, primary: false, mirrored: false,
                            mirrorSource: 0, origin: CGPoint(x: 3840, y: 0), mode: native, modes: [native])
        for displays in [[extra,dell], [panel,extra,dell]] {
            let layout = try Layout(displays: displays, selected: nil, protectDell: true)
            let next = try layout.recommended(displays: displays, protectDell: true)
            let root = displays.count == 2 ? dell.hardware : panel.hardware
            XCTAssertEqual(next.placements.filter { $0.mirror == nil && $0.origin == .zero }.map(\.hardware), [root])
            XCTAssertEqual(try RecoveryState.desktop(for: dell.hardware, layout: next, displays: displays), root)
        }
    }

    func testSessionCheckpointReportsRolesAndDisconnect() throws {
        let old = SessionSnapshot([screen(1, primary: true), screen(2, primary: false)])
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = LocalFile<SessionSnapshot>(url: url)
        try file.write(old)
        let changes = SessionSnapshot([screen(2, primary: true)]).differences(from: try XCTUnwrap(file.read()))
        XCTAssertTrue(changes.contains("Screen 1 disconnected."))
        XCTAssertTrue(changes.contains("Screen 2 was extended and is now primary."))
    }

    func testMissingPresetIdentifiesMonitorBySavedName() throws {
        let a = screen(1, primary: true), b = screen(2, primary: false)
        let pair = try Layout(displays: [a,b], selected: nil, protectDell: false)
        let solo = try Layout(displays: [a], selected: nil, protectDell: false)
        var presets = PresetLibrary()
        try presets.add(name: "Office", layout: pair, displays: [a,b])
        XCTAssertThrowsError(try presets.items[0].target(from: solo, displays: [a])) {
            XCTAssertTrue($0.localizedDescription.contains("Missing: Screen 2"))
        }
    }

    func testBrightnessRequiresValidChecksumRangeAndFeature() throws {
        func bytes(code: UInt8 = 16, current: UInt8 = 40) -> [UInt8] {
            let data: [UInt8] = [0x6e,0x88,2,0,code,0,0,100,0,current]
            return data + [data.reduce(UInt8(0x50), ^)]
        }
        XCTAssertEqual(try BrightnessReading(reply: bytes()).percent, 40)
        XCTAssertThrowsError(try BrightnessReading(reply: Array(bytes().dropLast())))
        XCTAssertThrowsError(try BrightnessReading(reply: bytes(code: 17)))
        XCTAssertThrowsError(try BrightnessReading(reply: bytes(current: 127)))
        var corrupt = bytes()
        corrupt[10] ^= 1
        XCTAssertThrowsError(try BrightnessReading(reply: corrupt))
    }

    @MainActor func testPresentationDurationAndReplacementUseOnlyMockAssertions() throws {
        var durations: [Double] = [], released: [UInt32] = []
        let session = PresentationSession(acquire: { durations.append($0); return UInt32(durations.count) },
                                          release: { released.append($0); return kIOReturnSuccess })
        XCTAssertThrowsError(try session.start(minutes: 0))
        try session.start(minutes: 30)
        try session.start(minutes: 15)
        try session.stop()
        XCTAssertEqual(durations, [1800,900])
        XCTAssertEqual(released, [1,2])
        XCTAssertNil(session.interval)
    }

    func testLegacyBindingsMigrateWithoutTakingOccupiedShortcut() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var profile = Profile()
        profile.version = 1
        let key = profile.shortcuts.removeValue(forKey: Action.recover.rawValue)
        try JSONEncoder().encode(profile).write(to: url)
        XCTAssertEqual(try ProfileStore.read(url).shortcuts[Action.recover.rawValue], key)
        profile.shortcuts[Action.mirror.rawValue] = key
        try JSONEncoder().encode(profile).write(to: url)
        XCTAssertNil(try ProfileStore.read(url).shortcuts[Action.recover.rawValue])
    }
}
