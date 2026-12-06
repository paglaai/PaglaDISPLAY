import AppKit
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

    func testProfileRejectsControlCharsAndAppearanceCheckImageRejectsSymlinks() throws {
        var badScreensaver = Profile()
        badScreensaver.screensaver = "Bad\nSaver"
        XCTAssertThrowsError(try badScreensaver.validate())

        var badWallpaper = Profile()
        badWallpaper.wallpaperPath = "/tmp/wall\r.png"
        XCTAssertThrowsError(try badWallpaper.validate())

        let dir = FileManager.default.temporaryDirectory.appending(path: "pagla-app-img-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let realURL = dir.appending(path: "wall.png")
        try pngData.write(to: realURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: realURL.path)
        XCTAssertEqual(try AppearanceService.checkImage(realURL.path), realURL)

        let symURL = dir.appending(path: "sym.png")
        try FileManager.default.createSymbolicLink(at: symURL, withDestinationURL: realURL)
        XCTAssertThrowsError(try AppearanceService.checkImage(symURL.path))
    }
}
