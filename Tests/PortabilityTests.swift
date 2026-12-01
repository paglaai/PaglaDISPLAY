import XCTest
@testable import PaglaDISPLAY

final class PortabilityTests: XCTestCase {
    private let mode = Mode(id: 7, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 60)

    private func display(_ id: UInt32, builtIn: Bool = false, primary: Bool = false, x: Int = 0) -> Display {
        Display(id: id, hardware: Hardware(vendor: 99, model: 17, serial: id, uuid: nil), name: "Screen \(id)",
                builtIn: builtIn, active: true, primary: primary, mirrored: false, mirrorSource: 0,
                origin: CGPoint(x: x, y: 0), mode: mode, modes: [mode])
    }

    func testLaptopAndHeadlessDesktopAndProtectedHost() throws {
        for builtIn in [false, true] {
            let solo = [display(1, builtIn: builtIn, primary: true)]
            let current = try Layout(displays: solo, selected: nil, protectDell: false)
            XCTAssertTrue(try current.target(.preferred, displays: solo, mode: nil, previous: nil).matches(current))
            XCTAssertThrowsError(try Layout(displays: solo, selected: nil, protectDell: true))
            XCTAssertThrowsError(try current.target(.mirror, displays: solo, mode: nil, previous: nil))
        }
        XCTAssertThrowsError(try Layout(displays: [], selected: nil, protectDell: false))
    }

    func testMixedMonitorsDoNotDependOnEnumerationOrder() throws {
        let a = display(1, primary: true), b = display(2, x: 1920), c = display(3, x: 3840)
        let current = try Layout(displays: [a,b,c], selected: b.hardware, protectDell: false)
        XCTAssertEqual(current, try Layout(displays: [c,a,b], selected: b.hardware, protectDell: false))
        let mirror = try current.target(.mirror, displays: [a,b,c], mode: nil, previous: nil)
        XCTAssertEqual(mirror.placements.filter { $0.mirror == b.hardware }.count, 2)
        XCTAssertEqual(mirror.placements[0].origin, .zero)
        let extend = try current.target(.preferred, displays: [a,b,c], mode: nil, previous: nil)
        XCTAssertEqual(Set(extend.placements.map { $0.origin.x }), [-1920, 0, 1920])
        XCTAssertThrowsError(try Layout(displays: [a,b,b], selected: nil, protectDell: false))
    }

    func testNamedDefaultsPersistPerHardwareSetAndRejectStaleModes() throws {
        let a = display(1, primary: true), b = display(2, x: 1920)
        let pair = try Layout(displays: [a,b], selected: nil, protectDell: false)
        let single = try Layout(displays: [a], selected: nil, protectDell: false)
        var library = PresetLibrary()
        try library.add(name: "Desk", layout: pair)
        try library.add(name: "Presentation", layout: pair.target(.mirror, displays: [a,b], mode: nil, previous: nil))
        try library.add(name: "Solo", layout: single)
        XCTAssertThrowsError(try library.add(name: " desk ", layout: pair))
        for p in library.items { library.setDefault(p) }
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try library.write(to: url)
        let stored = try PresetLibrary.read(from: url)
        let preset = try XCTUnwrap(stored.preferred(for: pair))
        XCTAssertEqual(preset.name, "Presentation")
        XCTAssertEqual(stored.preferred(for: single)?.name, "Solo")
        XCTAssertEqual(try preset.target(from: pair, displays: [a,b]).placements[1].mirror, a.hardware)
        XCTAssertThrowsError(try preset.target(from: single, displays: [a]))
        var invalid = preset.placements
        invalid[0].mode = Mode(id: 999, width: 12, height: 12, pixelsWide: 12, pixelsHigh: 12, hz: 120)
        XCTAssertThrowsError(try DisplayPreset(id: UUID(), name: "Stale", placements: invalid).target(from: pair, displays: [a,b]))
    }

    @MainActor func testGuidanceSeparatesConnectionAndRoleChanges() {
        let a = display(1, primary: true), b = display(2, x: 1920)
        let result = GuidanceView.compare([a,b], [display(2, primary: true)])
        XCTAssertTrue(result.contains("1 disconnected"))
        XCTAssertTrue(result.contains("Changed: Screen 2"))
        XCTAssertFalse(result.contains("Screen 1"))
    }
}
