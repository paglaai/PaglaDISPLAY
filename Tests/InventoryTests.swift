import XCTest
@testable import PaglaDISPLAY

final class InventoryTests: XCTestCase {
    @MainActor func testEmptyInventoryDoesNotSuggestExternalOnly() {
        let monitor = Monitor(read: { [] })
        monitor.refresh()
        XCTAssertFalse(monitor.displays.externalOnly)
        XCTAssertNotNil(monitor.changed)
    }

    @MainActor func testFailedReadIsVisible() {
        let monitor = Monitor(read: { throw DisplayIssue("Inventory unavailable") })
        monitor.refresh()
        XCTAssertEqual(monitor.readError, "Inventory unavailable")
        XCTAssertTrue(monitor.displays.isEmpty)
    }

    @MainActor func testDiagnosticExportIsBoundedAndExcludesErrorPaths() {
        let monitor = Monitor(read: { [] })
        for i in 0..<100 { monitor.record("Test event \(i)") }
        monitor.report("Could not read /Users/private/wallpaper.jpg")
        XCTAssertEqual(monitor.history.count, 80)
        XCTAssertFalse(monitor.diagnosticText().contains("/Users/private"))
        XCTAssertTrue(monitor.diagnosticText().contains("Lid position unknown"))
    }
}
