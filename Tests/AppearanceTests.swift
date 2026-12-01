import XCTest
@testable import PaglaDISPLAY

final class AppearanceTests: XCTestCase {
    func testMissingImageCannotBeApplied() {
        XCTAssertThrowsError(try AppearanceService.checkImage(nil))
        XCTAssertThrowsError(try AppearanceService.checkImage("/no-such-pagladisplay-test-image"))
    }

    func testScreensaverPolicyRemainsManualAndRejectsInvalidTiming() {
        var profile = Profile()
        profile.screensaver = "Landscape"
        profile.idleMinutes = 0
        XCTAssertThrowsError(try profile.validate())
        profile.idleMinutes = 10
        XCTAssertNoThrow(try profile.validate())
        XCTAssertTrue(AppearanceService.screensaverGuidance.contains("manually"))
    }
}
