import AppKit
import Darwin
import Foundation
import XCTest
@testable import PaglaDISPLAY

final class SharedProfilesAndBlindStateTests: XCTestCase {
    private let nativeMode = Mode(id: 1, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 60)
    private let builtInHardware = Hardware(vendor: 0x0610, model: 0x0002, serial: 0, uuid: "builtin")
    private let externalHardware = Hardware(vendor: 0x1e6d, model: 0x5b11, serial: 42, uuid: "external-display")

    private func makeDisplay(
        id: CGDirectDisplayID,
        builtIn: Bool,
        active: Bool = true,
        primary: Bool = false,
        mirrored: Bool = false,
        origin: CGPoint = .zero,
        asleep: Bool = false
    ) -> Display {
        Display(
            id: id,
            hardware: builtIn ? builtInHardware : externalHardware,
            name: builtIn ? "Built-in" : "External",
            builtIn: builtIn,
            active: active,
            primary: primary,
            mirrored: mirrored,
            mirrorSource: 0,
            origin: origin,
            mode: nativeMode,
            modes: [nativeMode],
            asleep: asleep
        )
    }

    // MARK: - SharedAccountProfile & SharedProfileStore

    func testSharedProfileRoundTripAndPerUserResolution() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pagla-shared-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SharedProfileStore(rootDirectory: root)

        let alice = SharedAccountProfile(
            username: "alice",
            preferredDisplay: externalHardware,
            preferredMode: nativeMode,
            presetName: "Desk",
            zoomScaleNote: "150% Zoom",
            headlessSafeMode: true,
            appearance: .dark,
            wallpaperPath: "/Library/Desktop Pictures/Solid.png",
            screensaverNote: "Drift",
            idleMinutes: 15,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedBy: "admin"
        )
        let bob = SharedAccountProfile(
            username: "bob.dev-2",
            preferredDisplay: nil,
            preferredMode: nil,
            presetName: nil,
            zoomScaleNote: "Default",
            headlessSafeMode: false,
            appearance: .light,
            wallpaperPath: nil,
            screensaverNote: "",
            idleMinutes: nil,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            updatedBy: "bob.dev-2"
        )

        try store.save(alice)
        try store.save(bob)

        XCTAssertEqual(try store.listUsernames(), ["alice", "bob.dev-2"])
        XCTAssertEqual(try store.load(username: "alice"), alice)
        XCTAssertEqual(try store.load(username: "bob.dev-2"), bob)
        XCTAssertNil(try store.load(username: "charlie"))

        let trashedAlice = try store.delete(username: "alice")
        let trashDir = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".Trash", directoryHint: .isDirectory)
            .standardizedFileURL
        defer {
            if let trashedAlice, trashedAlice.standardizedFileURL.deletingLastPathComponent() == trashDir {
                try? FileManager.default.removeItem(at: trashedAlice)
            }
        }
        XCTAssertNil(try store.load(username: "alice"))
        XCTAssertEqual(try store.listUsernames(), ["bob.dev-2"])
    }

    @MainActor
    func testHeadlessSafeModeDefaultsToFalseWhenUnset() {
        let key = LoginLayout.headlessSafeModeKey
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertFalse(LoginLayout.headlessSafeModeEnabled)

        LoginLayout.headlessSafeModeEnabled = true
        XCTAssertTrue(LoginLayout.headlessSafeModeEnabled)

        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertFalse(LoginLayout.headlessSafeModeEnabled)
        XCTAssertFalse(SharedAccountProfile(username: "alice").headlessSafeMode)
    }

    func testSharedProfileRejectsInvalidUsernamesPathsAndSchema() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pagla-shared-inv-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SharedProfileStore(rootDirectory: root)

        for badUser in ["", " ", ".hidden", "..", "../etc", "alice/bob", "alice\\bob", "alice\0", " alice"] {
            XCTAssertThrowsError(try SharedProfileStore.validateUsername(badUser), "Expected rejection for \(badUser)")
            XCTAssertThrowsError(try store.fileURL(for: badUser))
        }

        // Preferred mode requires preferred display.
        var badModeProfile = SharedAccountProfile(username: "alice")
        badModeProfile.preferredMode = nativeMode
        XCTAssertThrowsError(try badModeProfile.validate())

        // Idle minutes bounds 1...1440.
        var badIdle = SharedAccountProfile(username: "alice")
        badIdle.idleMinutes = 0
        XCTAssertThrowsError(try badIdle.validate())
        badIdle.idleMinutes = 1441
        XCTAssertThrowsError(try badIdle.validate())

        // Wallpaper path traversal, non-absolute, and non-image extension rejection.
        for badWallpaper in ["relative/wall.png", "/tmp/../etc/wall.png", "/tmp/script.sh", "/tmp/wall\0.png"] {
            XCTAssertThrowsError(try SharedProfileStore.validateWallpaperPathSyntax(badWallpaper))
        }
        XCTAssertNoThrow(try SharedProfileStore.validateWallpaperPathSyntax("/Library/Desktop Pictures/Test.png"))
    }

    func testSharedProfileRejectsSymlinksAndEnforcesSizeCap() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pagla-shared-sec-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SharedProfileStore(rootDirectory: root)
        try FileManager.default.createDirectory(at: store.accountsDirectory, withIntermediateDirectories: true)

        // 1. File symlink inside accounts/ must be rejected on load, save, and delete.
        let secretTarget = root.appending(path: "outside.json")
        try Data("{}".utf8).write(to: secretTarget)
        let symlinkURL = try store.fileURL(for: "symuser")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: secretTarget)

        XCTAssertThrowsError(try store.load(username: "symuser"))
        XCTAssertThrowsError(try store.save(SharedAccountProfile(username: "symuser")))
        XCTAssertThrowsError(try store.delete(username: "symuser"))

        // 2. Oversized profile file (> 128 KB) must be rejected.
        let bigURL = try store.fileURL(for: "biguser")
        let oversized = Data(repeating: 0x20, count: SharedProfileStore.maxProfileBytes + 1)
        try oversized.write(to: bigURL)
        XCTAssertThrowsError(try store.load(username: "biguser"))

        // 3. Username mismatch between filename and JSON payload must be rejected.
        let spoofed = SharedAccountProfile(username: "alice", updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let bobURL = try store.fileURL(for: "bob")
        try encoder.encode(spoofed).write(to: bobURL)
        XCTAssertThrowsError(try store.load(username: "bob"))

        // 4. Symlinked accounts directory must be rejected.
        let symRoot = FileManager.default.temporaryDirectory.appending(path: "pagla-symroot-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: symRoot) }
        try FileManager.default.createSymbolicLink(at: symRoot, withDestinationURL: root)
        let symStore = SharedProfileStore(rootDirectory: symRoot)
        XCTAssertThrowsError(try symStore.load(username: "alice"))
        XCTAssertThrowsError(try symStore.listUsernames())
    }

    func testSharedProfileRejectsGroupOrWorldWritableFilesAndDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pagla-shared-perm-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SharedProfileStore(rootDirectory: root)
        let profile = SharedAccountProfile(username: "alice", updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        try store.save(profile)

        let fileURL = try store.fileURL(for: "alice")
        // Group-writable (0o664) and world-writable (0o666) profile files must be rejected.
        for badMode in [NSNumber(value: 0o664), NSNumber(value: 0o666)] {
            try FileManager.default.setAttributes([.posixPermissions: badMode], ofItemAtPath: fileURL.path)
            XCTAssertThrowsError(try store.load(username: "alice"))
            XCTAssertThrowsError(try store.save(profile))
            XCTAssertThrowsError(try store.delete(username: "alice"))
            XCTAssertEqual(try store.listUsernames(), [])
        }
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: fileURL.path)

        // Group/world-writable accounts directory must be rejected.
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o775)], ofItemAtPath: store.accountsDirectory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: store.accountsDirectory.path) }
        XCTAssertThrowsError(try store.load(username: "alice"))
        XCTAssertThrowsError(try store.save(profile))
        XCTAssertThrowsError(try store.delete(username: "alice"))
        XCTAssertThrowsError(try store.listUsernames())
    }

    func testValidateWallpaperImageRejectsWorldWritableCorruptAndSymlink() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pagla-wall-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Valid 1x1 PNG (0o644) succeeds.
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let validURL = dir.appending(path: "valid.png")
        try pngData.write(to: validURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: validURL.path)
        XCTAssertEqual(try SharedProfileStore.validateWallpaperImage(at: validURL.path), validURL)

        // Group- and world-writable images (0o664 and 0o666) must be rejected.
        for badMode in [NSNumber(value: 0o664), NSNumber(value: 0o666)] {
            try FileManager.default.setAttributes([.posixPermissions: badMode], ofItemAtPath: validURL.path)
            XCTAssertThrowsError(try SharedProfileStore.validateWallpaperImage(at: validURL.path))
        }
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: validURL.path)

        // Symlinked image must be rejected.
        let symImage = dir.appending(path: "link.png")
        try FileManager.default.createSymbolicLink(at: symImage, withDestinationURL: validURL)
        XCTAssertThrowsError(try SharedProfileStore.validateWallpaperImage(at: symImage.path))

        // Corrupt image bytes with .png extension must be rejected via fd-backed CGImageSourceCreateWithData.
        let corruptURL = dir.appending(path: "corrupt.png")
        try Data("not-a-valid-png".utf8).write(to: corruptURL)
        XCTAssertThrowsError(try SharedProfileStore.validateWallpaperImage(at: corruptURL.path))
    }

    func testSharedLaunchAgentValidationAndPlistGeneration() throws {
        XCTAssertThrowsError(try SharedLaunchAgent.validateExecutablePath("/bin/sh"))
        XCTAssertThrowsError(try SharedLaunchAgent.validateExecutablePath("/usr/bin/osascript"))
        XCTAssertThrowsError(try SharedLaunchAgent.validateExecutablePath("Applications/PaglaDISPLAY.app"))
        XCTAssertThrowsError(try SharedLaunchAgent.validateExecutablePath("/Applications/../bin/sh"))

        let data = try SharedLaunchAgent.plistXMLData(arguments: ["--apply-shared"])
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, SharedLaunchAgent.label)
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["ProgramArguments"] as? [String], [SharedLaunchAgent.defaultExecutablePath, "--apply-shared"])
    }

    func testSaveRejectsUntrustedPreExistingRootBeforeCreatingAccountsSubdir() throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: "pagla-pre-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true, attributes: [.posixPermissions: NSNumber(value: 0o777)])
        let store = SharedProfileStore(rootDirectory: temp)
        let profile = SharedAccountProfile(username: "alice")
        XCTAssertThrowsError(try store.save(profile))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.accountsDirectory.path))
    }

    func testLoadRejectsGroupWritableBeforeDecodingInvalidOrOversizedPayload() throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: "pagla-load-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = SharedProfileStore(rootDirectory: temp)
        try store.save(SharedAccountProfile(username: "alice"))
        let url = try store.fileURL(for: "alice")
        try Data("not-json".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o666)], ofItemAtPath: url.path)
        XCTAssertThrowsError(try store.load(username: "alice")) { error in
            XCTAssertTrue(error.localizedDescription.contains("writable"))
        }

        let oversized = Data(repeating: 0x20, count: SharedProfileStore.maxProfileBytes + 1)
        try oversized.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o666)], ofItemAtPath: url.path)
        XCTAssertThrowsError(try store.load(username: "alice")) { error in
            XCTAssertTrue(error.localizedDescription.contains("writable"))
        }
    }

    func testValidateWallpaperImageRejectsUserSymlinkedParentDirectory() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "pagla-parent-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let realDir = base.appending(path: "real", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let imgURL = realDir.appending(path: "wall.png")
        try pngData.write(to: imgURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: imgURL.path)
        XCTAssertEqual(try SharedProfileStore.validateWallpaperImage(at: imgURL.path), imgURL)
        let linkDir = base.appending(path: "linked-parent")
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)
        let viaLinkedParent = linkDir.appending(path: "wall.png")
        XCTAssertThrowsError(try SharedProfileStore.validateWallpaperImage(at: viaLinkedParent.path))

        let tmpWallpaper = URL(fileURLWithPath: "/tmp/pagla-syslink-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpWallpaper) }
        try pngData.write(to: tmpWallpaper)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: tmpWallpaper.path)
        XCTAssertEqual(try SharedProfileStore.validateWallpaperImage(at: tmpWallpaper.path), tmpWallpaper)
    }

    func testDeleteUsesTrashItemAndRemovesProfileFromStore() throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: "pagla-del-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = SharedProfileStore(rootDirectory: temp)
        try store.save(SharedAccountProfile(username: "alice"))
        let trashedURL = try store.delete(username: "alice")
        let trashDir = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".Trash", directoryHint: .isDirectory)
            .standardizedFileURL
        defer {
            if let trashedURL, trashedURL.standardizedFileURL.deletingLastPathComponent() == trashDir {
                try? FileManager.default.removeItem(at: trashedURL)
            }
        }
        XCTAssertNil(try store.load(username: "alice"))
        let actualTrashedURL = try XCTUnwrap(trashedURL)
        XCTAssertEqual(actualTrashedURL.standardizedFileURL.deletingLastPathComponent(), trashDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: actualTrashedURL.path))
    }

    func testGlobalInstallInstructionsEscapesSingleQuotes() {
        let cmd = SharedLaunchAgent.globalInstallInstructions(stagedPlistPath: "/tmp/it's $(bad)/a.plist")
        XCTAssertTrue(cmd.contains("/tmp/it'\\''s $(bad)/a.plist"))
    }

    func testIsTrustedOwnerUIDHandlesNobodyHighGIDAndCurrentUser() {
        XCTAssertTrue(SharedProfileStore.isTrustedOwnerUID(Darwin.getuid()))
        XCTAssertTrue(SharedProfileStore.isTrustedOwnerUID(0))

        let nobodyUID: uid_t
        if let pwdPtr = Darwin.getpwnam("nobody") {
            nobodyUID = pwdPtr.pointee.pw_uid
        } else {
            nobodyUID = uid_t(bitPattern: -2)
        }
        XCTAssertFalse(SharedProfileStore.isTrustedOwnerUID(nobodyUID))
    }

    func testValidateWallpaperImageRejectsFIFOWithoutBlocking() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pagla-fifo-wall-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let fifoURL = dir.appending(path: "pipe.png")
        XCTAssertEqual(Darwin.mkfifo(fifoURL.path, 0o644), 0)

        let semaphore = DispatchSemaphore(value: 0)
        final class ResultBox: @unchecked Sendable {
            var thrownError: Error?
            var returnedURL: URL?
        }
        let box = ResultBox()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                box.returnedURL = try SharedProfileStore.validateWallpaperImage(at: fifoURL.path)
            } catch {
                box.thrownError = error
            }
            semaphore.signal()
        }

        if semaphore.wait(timeout: .now() + 1.0) == .timedOut {
            let unblocker = Darwin.open(fifoURL.path, O_WRONLY | O_NONBLOCK)
            if unblocker >= 0 { Darwin.close(unblocker) }
            _ = semaphore.wait(timeout: .now() + 1.0)
            XCTFail("validateWallpaperImage blocked while opening a FIFO")
            return
        }

        XCTAssertNil(box.returnedURL)
        XCTAssertNotNil(box.thrownError)
    }

    // MARK: - Blind-State Detection

    @MainActor
    func testBlindStateDetectionAcrossBuiltInAndExternalTopologies() throws {
        let builtInAwake = makeDisplay(id: 1, builtIn: true, active: true, primary: true, asleep: false)
        let builtInAsleep = makeDisplay(id: 1, builtIn: true, active: false, primary: false, asleep: true)
        let extAwake = makeDisplay(id: 2, builtIn: false, active: true, primary: false, origin: CGPoint(x: 1920, y: 0), asleep: false)
        let extMirroredAwake = makeDisplay(id: 2, builtIn: false, active: false, primary: false, mirrored: true, asleep: false)
        let extAsleep = makeDisplay(id: 2, builtIn: false, active: false, primary: false, asleep: true)

        // Empty inventory -> blind
        let emptyBaseline = [Display]().blindStateBaseline(builtInMarkedUnusable: false)
        XCTAssertTrue(emptyBaseline.isBlind)
        XCTAssertEqual(emptyBaseline.awakeExternalCount, 0)

        // Awake built-in, no external, NOT marked unusable -> not blind
        let normalBuiltIn = [builtInAwake].blindStateBaseline(builtInMarkedUnusable: false)
        XCTAssertFalse(normalBuiltIn.isBlind)
        XCTAssertTrue(normalBuiltIn.builtInAwake)

        // Awake built-in, no external, MARKED unusable -> blind
        let markedUnusable = [builtInAwake].blindStateBaseline(builtInMarkedUnusable: true)
        XCTAssertTrue(markedUnusable.isBlind)
        XCTAssertTrue(markedUnusable.builtInMarkedUnusable)

        // Built-in asleep, no external -> blind
        XCTAssertTrue([builtInAsleep].isBlindState(builtInMarkedUnusable: false))

        // Built-in marked unusable + asleep external only -> still blind
        XCTAssertTrue([builtInAwake, extAsleep].isBlindState(builtInMarkedUnusable: true))

        // Built-in marked unusable + awake external (extended or mirrored) -> NOT blind
        let rescuedExtended = Layout.blindState(displays: [builtInAwake, extAwake], builtInMarkedUnusable: true)
        XCTAssertFalse(rescuedExtended.isBlind)
        XCTAssertEqual(rescuedExtended.awakeExternalCount, 1)

        let rescuedMirrored = DisplayService.blindState(displays: [builtInAwake, extMirroredAwake], builtInMarkedUnusable: true)
        XCTAssertFalse(rescuedMirrored.isBlind)
        XCTAssertEqual(rescuedMirrored.awakeExternalCount, 1)

        // Layout.hasExternalPlacement
        let builtInOnlyLayout = try Layout(displays: [builtInAwake], selected: nil)
        XCTAssertFalse(builtInOnlyLayout.hasExternalPlacement(in: [builtInAwake]))
        let dualLayout = try Layout(displays: [builtInAwake, extAwake], selected: nil)
        XCTAssertTrue(dualLayout.hasExternalPlacement(in: [builtInAwake, extAwake]))
    }

    @MainActor
    func testBlindStateRejectsInactiveNonMirroredExternalDisplay() throws {
        let builtInAwake = makeDisplay(id: 1, builtIn: true, active: true, primary: true, asleep: false)
        let builtInAsleep = makeDisplay(id: 1, builtIn: true, active: false, primary: false, asleep: true)
        let extInactive = makeDisplay(id: 2, builtIn: false, active: false, primary: false, mirrored: false, asleep: false)

        XCTAssertTrue([extInactive].awakeExternalDisplays.isEmpty)
        XCTAssertFalse([extInactive].hasAwakeExternalDisplay)

        let unusableBaseline = [builtInAwake, extInactive].blindStateBaseline(builtInMarkedUnusable: true)
        XCTAssertTrue(unusableBaseline.isBlind)
        XCTAssertEqual(unusableBaseline.awakeExternalCount, 0)

        let sleepingBuiltInBaseline = [builtInAsleep, extInactive].blindStateBaseline(builtInMarkedUnusable: false)
        XCTAssertTrue(sleepingBuiltInBaseline.isBlind)
        XCTAssertEqual(sleepingBuiltInBaseline.awakeExternalCount, 0)
    }
}
