import Darwin
import Foundation
import XCTest
@testable import PaglaDISPLAY

final class PersistenceHardeningTests: XCTestCase {
    private let mode = Mode(id: 1, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 60)

    private func sampleLayout() throws -> Layout {
        let display = Display(
            id: 1,
            hardware: Hardware(vendor: 99, model: 17, serial: 1, uuid: nil),
            name: "Screen 1",
            builtIn: false,
            active: true,
            primary: true,
            mirrored: false,
            mirrorSource: 0,
            origin: .zero,
            mode: mode,
            modes: [mode]
        )
        return try Layout(displays: [display], selected: nil)
    }

    func testPresetLibraryRejectsSymlinksOnReadAndWrite() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pagla-presets-sym-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let layout = try sampleLayout()
        var library = PresetLibrary()
        try library.add(name: "Desk", layout: layout)

        let realURL = dir.appending(path: "presets.json")
        try library.write(to: realURL)

        // File symlink rejected on read and write.
        let fileSymlink = dir.appending(path: "presets-link.json")
        try FileManager.default.createSymbolicLink(at: fileSymlink, withDestinationURL: realURL)
        XCTAssertThrowsError(try PresetLibrary.read(from: fileSymlink))
        XCTAssertThrowsError(try library.write(to: fileSymlink))

        // Symlinked parent directory rejected on write.
        let symDir = FileManager.default.temporaryDirectory.appending(path: "pagla-presets-dirsym-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: symDir) }
        try FileManager.default.createSymbolicLink(at: symDir, withDestinationURL: dir)
        XCTAssertThrowsError(try library.write(to: symDir.appending(path: "nested.json")))
    }

    func testPresetLibraryEnforcesMaxBytesAndMaxPresetCount() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pagla-presets-cap-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. Byte cap (> 524_288 bytes) rejected on read.
        let oversizedURL = dir.appending(path: "oversized.json")
        try Data(repeating: 0x20, count: PresetLibrary.maxFileBytes + 1).write(to: oversizedURL)
        XCTAssertThrowsError(try PresetLibrary.read(from: oversizedURL))

        // 2. Preset count cap (> 64) rejected on add, read, and write.
        let layout = try sampleLayout()
        var library = PresetLibrary()
        for i in 1...PresetLibrary.maxPresets {
            try library.add(name: "Preset-\(i)", layout: layout)
        }
        XCTAssertThrowsError(try library.add(name: "Preset-65", layout: layout))

        var tooMany = library
        tooMany.items.append(DisplayPreset(id: UUID(), name: "Extra", placements: layout.placements))
        let tooManyURL = dir.appending(path: "toomany.json")
        XCTAssertThrowsError(try tooMany.write(to: tooManyURL))

        try JSONEncoder().encode(tooMany).write(to: tooManyURL)
        XCTAssertThrowsError(try PresetLibrary.read(from: tooManyURL))
    }

    func testProfileStoreAndSafeFileIORejectSymlinksAndOversizedFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pagla-profile-sec-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let targetURL = dir.appending(path: "real-profile.json")
        let store = ProfileStore(file: targetURL)
        try store.save(Profile())

        let symURL = dir.appending(path: "link-profile.json")
        try FileManager.default.createSymbolicLink(at: symURL, withDestinationURL: targetURL)
        XCTAssertThrowsError(try ProfileStore(file: symURL).load())
        XCTAssertThrowsError(try ProfileStore(file: symURL).save(Profile()))

        let bigURL = dir.appending(path: "big-profile.json")
        try Data(repeating: 0x20, count: ProfileStore.maxBytes + 1).write(to: bigURL)
        XCTAssertThrowsError(try ProfileStore(file: bigURL).load())

        // SafeFileIO readData returns nil for missing file and rejects non-regular files (directory).
        XCTAssertNil(try SafeFileIO.readData(from: dir.appending(path: "missing.json"), maxBytes: 1024))
        XCTAssertThrowsError(try SafeFileIO.readData(from: dir, maxBytes: 1024))
    }

    func testProfileValidateRejectsNonImageWallpaperExtension() throws {
        var profile = Profile()
        profile.wallpaperPath = "/tmp/not-an-image.sh"
        XCTAssertThrowsError(try profile.validate())
    }

    func testSafeFileIOReadDataRejectsFIFOWithoutBlocking() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pagla-fifo-io-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let fifoURL = dir.appending(path: "pipe.json")
        XCTAssertEqual(Darwin.mkfifo(fifoURL.path, 0o600), 0)

        let semaphore = DispatchSemaphore(value: 0)
        final class ResultBox: @unchecked Sendable {
            var thrownError: Error?
            var didReturn = false
        }
        let box = ResultBox()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try SafeFileIO.readData(from: fifoURL, maxBytes: 1024) { _ in }
                box.didReturn = true
            } catch {
                box.thrownError = error
            }
            semaphore.signal()
        }

        if semaphore.wait(timeout: .now() + 1.0) == .timedOut {
            let unblocker = Darwin.open(fifoURL.path, O_WRONLY | O_NONBLOCK)
            if unblocker >= 0 { Darwin.close(unblocker) }
            _ = semaphore.wait(timeout: .now() + 1.0)
            XCTFail("SafeFileIO.readData blocked while opening a FIFO")
            return
        }

        XCTAssertFalse(box.didReturn)
        XCTAssertNotNil(box.thrownError)
    }

    func testSafeFileIOAndLocalFileRejectIntermediateSymlinksAndWritableDirectories() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "pagla-ancestor-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let realDir = base.appending(path: "real", directoryHint: .isDirectory)
        let nestedDir = realDir.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let realFileURL = nestedDir.appending(path: "recovery.json")
        let realFile = LocalFile<RecoveryState>(url: realFileURL)
        try realFile.write(RecoveryState())
        XCTAssertNotNil(try realFile.read())

        // Missing file under a safe non-existent subdirectory returns nil cleanly.
        let missingUnderNewDir = LocalFile<RecoveryState>(url: base.appending(path: "uncreated/recovery.json"))
        XCTAssertNil(try missingUnderNewDir.read())

        // Intermediate symlink ancestor rejected on both read (existing or missing) and write.
        let symAncestor = base.appending(path: "sym-ancestor", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: symAncestor, withDestinationURL: realDir)
        let viaSymExisting = LocalFile<RecoveryState>(url: symAncestor.appending(path: "nested/recovery.json"))
        let viaSymMissing = LocalFile<RecoveryState>(url: symAncestor.appending(path: "nested/missing.json"))
        XCTAssertThrowsError(try viaSymExisting.read())
        XCTAssertThrowsError(try viaSymMissing.read())
        XCTAssertThrowsError(try viaSymExisting.write(RecoveryState()))

        // Group-writable (0o775) parent directory rejected on read and write.
        let writableDir = base.appending(path: "writable-dir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: writableDir, withIntermediateDirectories: true)
        let fileInWritableDir = LocalFile<RecoveryState>(url: writableDir.appending(path: "recovery.json"))
        try fileInWritableDir.write(RecoveryState())
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o775)], ofItemAtPath: writableDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: writableDir.path) }
        XCTAssertThrowsError(try fileInWritableDir.read())
        XCTAssertThrowsError(try fileInWritableDir.write(RecoveryState()))

        // Group-writable (0o664) file in a safe directory rejected on read and write.
        let groupWritableFile = LocalFile<RecoveryState>(url: nestedDir.appending(path: "group-writable.json"))
        try groupWritableFile.write(RecoveryState())
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o664)], ofItemAtPath: groupWritableFile.url.path)
        XCTAssertThrowsError(try groupWritableFile.read())
        XCTAssertThrowsError(try groupWritableFile.write(RecoveryState()))
    }
}
