import CoreGraphics
import Darwin
import Foundation
import XCTest
@testable import PaglaDISPLAY

final class WorkspaceAndRemoteTests: XCTestCase {
    // MARK: - Window Split-Tiling & Stray-Window Clamp Math

    func testAXVisibleFrameConversionAccountsForMenuBarAndDock() {
        // Primary screen 1920x1080 in AppKit bottom-left coordinates:
        // Menu bar 25pt at top (maxY = 1055), Dock 50pt at bottom (minY = 50, height = 1005).
        let screenFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let visibleFrame = CGRect(x: 0, y: 50, width: 1920, height: 1005)
        let ax = WorkspaceManager.axVisibleFrame(
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            primaryScreenHeight: 1080
        )
        XCTAssertEqual(ax, CGRect(x: 0, y: 25, width: 1920, height: 1005))
    }

    func testTiledFrameGeometryForAllLayoutsAndPadding() {
        let bounds = CGRect(x: 100, y: 25, width: 1600, height: 900)

        let left = WorkspaceManager.tiledFrame(layout: .leftHalf, in: bounds, padding: 0)
        XCTAssertEqual(left, CGRect(x: 100, y: 25, width: 800, height: 900))

        let right = WorkspaceManager.tiledFrame(layout: .rightHalf, in: bounds, padding: 0)
        XCTAssertEqual(right, CGRect(x: 900, y: 25, width: 800, height: 900))

        let full = WorkspaceManager.tiledFrame(layout: .fullScreen, in: bounds, padding: 10)
        XCTAssertEqual(full, CGRect(x: 110, y: 35, width: 1580, height: 880))

        let paddedLeft = WorkspaceManager.tiledFrame(layout: .leftHalf, in: bounds, padding: 10)
        let paddedRight = WorkspaceManager.tiledFrame(layout: .rightHalf, in: bounds, padding: 10)
        XCTAssertEqual(paddedLeft.minX, 110)
        XCTAssertEqual(paddedRight.maxX, 1690)
        XCTAssertEqual(paddedRight.minX - paddedLeft.maxX, 10)

        let centered = WorkspaceManager.tiledFrame(layout: .center, in: bounds, padding: 0)
        XCTAssertTrue(bounds.contains(centered))
        XCTAssertGreaterThan(centered.minX, bounds.minX)
        XCTAssertLessThan(centered.maxX, bounds.maxX)

        XCTAssertEqual(WorkspaceManager.tiledFrame(layout: .leftHalf, in: .zero), .zero)
    }

    func testStrayWindowVisibilityAndRescueClampMath() {
        let primary = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let secondary = CGRect(x: 1440, y: 0, width: 1920, height: 1080)

        // Fully visible window on primary -> no rescue needed.
        let normal = CGRect(x: 120, y: 100, width: 800, height: 600)
        XCTAssertTrue(WorkspaceManager.isWindowVisible(normal, on: [primary]))
        XCTAssertNil(WorkspaceManager.rescueFrame(normal, onto: primary, usableBounds: [primary]))

        // Window on secondary display -> visible when both bounds supplied, rescued when only primary is usable.
        let onSecondary = CGRect(x: 1600, y: 100, width: 700, height: 500)
        XCTAssertNil(WorkspaceManager.rescueFrame(onSecondary, onto: primary, usableBounds: [primary, secondary]))
        let clampedFromSecondary = WorkspaceManager.rescueFrame(onSecondary, onto: primary, usableBounds: [primary])
        XCTAssertEqual(clampedFromSecondary, CGRect(x: 1440 - 700, y: 100, width: 700, height: 500))

        // Off-screen negative coordinates (e.g. left/above) clamp cleanly to top-left of primary.
        let offTopLeft = CGRect(x: -900, y: -300, width: 600, height: 400)
        XCTAssertFalse(WorkspaceManager.isWindowVisible(offTopLeft, on: [primary]))
        XCTAssertEqual(
            WorkspaceManager.rescueFrame(offTopLeft, onto: primary),
            CGRect(x: 0, y: 25, width: 600, height: 400)
        )

        // Title bar completely above menu bar (body overlaps, title bar hidden) -> must be rescued!
        let hiddenTitleBar = CGRect(x: 200, y: -15, width: 500, height: 400)
        XCTAssertFalse(WorkspaceManager.isWindowVisible(hiddenTitleBar, on: [primary]))
        XCTAssertEqual(
            WorkspaceManager.rescueFrame(hiddenTitleBar, onto: primary),
            CGRect(x: 200, y: 25, width: 500, height: 400)
        )

        // Oversized window shrinks to fit primary bounds.
        let oversized = CGRect(x: 2500, y: 2000, width: 2000, height: 1200)
        XCTAssertEqual(WorkspaceManager.rescueFrame(oversized, onto: primary), primary)

        // Invalid/zero window or screen bounds -> nil.
        XCTAssertNil(WorkspaceManager.rescueFrame(.zero, onto: primary))
        XCTAssertNil(WorkspaceManager.rescueFrame(normal, onto: .zero))
    }

    // MARK: - Named AirPlay Target Library & Store

    func testAirPlayTargetLibraryAddLookupRemoveAndRejections() throws {
        var library = AirPlayTargetLibrary()

        let added = try library.add(name: "  Living Room TV  ", kind: .smartThings, notes: "  4K Display  ")
        XCTAssertEqual(added.name, "Living Room TV")
        XCTAssertEqual(added.kind, .smartThings)
        XCTAssertEqual(added.notes, "4K Display")

        // Case-insensitive & whitespace-trimmed lookup.
        XCTAssertEqual(library.lookup(named: "living room tv")?.id, added.id)
        XCTAssertEqual(library.lookup(named: " LIVING ROOM TV ")?.id, added.id)
        XCTAssertNil(library.lookup(named: "   "))

        // Duplicate (case-insensitive) rejection.
        XCTAssertThrowsError(try library.add(name: "living room tv"))

        // Invalid names rejected.
        for bad in ["", "   ", "bad\0name", "bad\nname", String(repeating: "a", count: 65)] {
            XCTAssertThrowsError(try library.add(name: bad))
        }

        // markConnected updates timestamp.
        let stamp = Date(timeIntervalSince1970: 1_700_000_500)
        library.markConnected(named: "living room tv", at: stamp)
        XCTAssertEqual(library.lookup(named: "Living Room TV")?.lastConnectedAt, stamp)

        // Remove by name and by id.
        XCTAssertTrue(library.remove(named: "living room tv"))
        XCTAssertFalse(library.remove(named: "Living Room TV"))

        let second = try library.add(name: "Studio Display AirPlay")
        XCTAssertTrue(library.remove(id: second.id))
        XCTAssertTrue(library.targets.isEmpty)

        // Max target cap enforcement (32).
        for i in 1...AirPlayTargetLibrary.maxTargets {
            try library.add(name: "TV-\(i)")
        }
        XCTAssertThrowsError(try library.add(name: "TV-33"))
    }

    func testAirPlayTargetStoreRoundTripAndSymlinkProtection() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pagla-airplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "airplay-targets.json")
        let store = AirPlayTargetStore(url: fileURL)

        var library = AirPlayTargetLibrary()
        try library.add(name: "Living Room TV", kind: .smartThings, notes: "4K Display")
        try store.save(library)

        let loaded = try store.load()
        XCTAssertEqual(loaded, library)

        // Symlink protection on AirPlayTargetStore.
        let symlinkURL = dir.appending(path: "sym-targets.json")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: fileURL)
        let symStore = AirPlayTargetStore(url: symlinkURL)
        XCTAssertThrowsError(try symStore.load())
        XCTAssertThrowsError(try symStore.save(library))

        // Save rejects control characters or oversized notes even if constructed directly.
        var badNotesLib = AirPlayTargetLibrary()
        badNotesLib.targets.append(AirPlayTarget(name: "Living Room TV", kind: .airPlay, notes: "line1\nline2"))
        XCTAssertThrowsError(try store.save(badNotesLib))

        var longNotesLib = AirPlayTargetLibrary()
        longNotesLib.targets.append(AirPlayTarget(name: "Living Room TV", kind: .airPlay, notes: String(repeating: "x", count: 257)))
        XCTAssertThrowsError(try store.save(longNotesLib))
    }

    func testAirPlayTargetLibraryRejectsControlCharsAndDuplicates() throws {
        var library = AirPlayTargetLibrary()
        try library.add(name: "Living Room TV", kind: .smartThings, notes: "4K Display")

        // Case-insensitive and whitespace-normalized duplicates must be rejected without mutating state.
        for duplicate in ["Living Room TV", "living room tv", "  LIVING ROOM TV  ", "\tLiving Room TV\n"] {
            XCTAssertThrowsError(try library.add(name: duplicate))
        }
        XCTAssertEqual(library.targets.count, 1)

        // Embedded control characters in target names must be rejected.
        for badName in ["TV\t1", "TV\r1", "TV\n1", "TV\01", "TV\u{001B}1", "TV\u{007F}1", "\t\n"] {
            XCTAssertThrowsError(try AirPlayTargetLibrary.validateName(badName))
            XCTAssertThrowsError(try library.add(name: badName))
        }

        // Control characters and oversized notes must be rejected on add.
        for badNotes in ["note\t1", "note\r1", "note\n1", "note\01", "note\u{001B}1", "note\u{007F}1", String(repeating: "n", count: 257)] {
            XCTAssertThrowsError(try library.add(name: "Office Monitor", notes: badNotes))
        }
        XCTAssertEqual(library.targets.count, 1)

        // AirPlayTargetStore.save also rejects invalid names and >maxTargets lists if constructed directly.
        let dir = FileManager.default.temporaryDirectory.appending(path: "pagla-airplay-err-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AirPlayTargetStore(url: dir.appending(path: "targets.json"))

        var badNameLib = AirPlayTargetLibrary()
        badNameLib.targets.append(AirPlayTarget(name: "Bad\u{001B}TV"))
        XCTAssertThrowsError(try store.save(badNameLib))

        var oversizedLib = AirPlayTargetLibrary()
        for i in 1...(AirPlayTargetLibrary.maxTargets + 1) {
            oversizedLib.targets.append(AirPlayTarget(name: "Display-\(i)"))
        }
        XCTAssertThrowsError(try store.save(oversizedLib))
    }

    // MARK: - VNC URL Formatting & Port / Interface Validation

    func testVNCURLFormattingAndHostPortValidation() throws {
        XCTAssertEqual(try AirPlayVNCService.validatePort(1), 1)
        XCTAssertEqual(try AirPlayVNCService.validatePort(5900), 5900)
        XCTAssertEqual(try AirPlayVNCService.validatePort(65535), 65535)
        XCTAssertThrowsError(try AirPlayVNCService.validatePort(0))
        XCTAssertThrowsError(try AirPlayVNCService.validatePort(-5))
        XCTAssertThrowsError(try AirPlayVNCService.validatePort(65536))

        XCTAssertTrue(AirPlayVNCService.isValidIPv4("100.64.10.20"))
        XCTAssertFalse(AirPlayVNCService.isValidIPv4("999.0.0.1"))
        XCTAssertFalse(AirPlayVNCService.isValidIPv4("mac-mini.local"))

        XCTAssertEqual(try AirPlayVNCService.vncURL(host: "100.64.10.20").absoluteString, "vnc://100.64.10.20")
        XCTAssertEqual(
            try AirPlayVNCService.vncURL(host: "100.64.10.20", port: 5900, includeStandardPort: true).absoluteString,
            "vnc://100.64.10.20:5900"
        )
        XCTAssertEqual(
            try AirPlayVNCService.vncURL(host: "mac-mini.local", port: 5901).absoluteString,
            "vnc://mac-mini.local:5901"
        )

        // Reject malformed/injection hosts.
        for badHost in ["", "user@10.0.0.1", "10.0.0.1/path", "10.0.0.1:5900", "host?x=1", "host#frag", "-bad.local", "bad host"] {
            XCTAssertThrowsError(try AirPlayVNCService.vncURL(host: badHost), "Expected rejection for \(badHost)")
        }
    }

    func testVNCIPv4InterfaceClassification() {
        XCTAssertEqual(AirPlayVNCService.classifyIPv4("100.64.0.1", interfaceName: "utun4"), .tailscale)
        XCTAssertEqual(AirPlayVNCService.classifyIPv4("100.127.255.254", interfaceName: "utun5"), .tailscale)
        XCTAssertEqual(AirPlayVNCService.classifyIPv4("192.168.1.42", interfaceName: "en0"), .localNetwork)
        XCTAssertEqual(AirPlayVNCService.classifyIPv4("10.0.0.15", interfaceName: "en1"), .localNetwork)
        XCTAssertEqual(AirPlayVNCService.classifyIPv4("127.0.0.1", interfaceName: "lo0"), .loopback)

        // Excluded unroutable / link-local / multicast ranges.
        XCTAssertNil(AirPlayVNCService.classifyIPv4("0.0.0.0", interfaceName: "en0"))
        XCTAssertNil(AirPlayVNCService.classifyIPv4("169.254.10.20", interfaceName: "en0"))
        XCTAssertNil(AirPlayVNCService.classifyIPv4("224.0.0.251", interfaceName: "en0"))
        XCTAssertNil(AirPlayVNCService.classifyIPv4("not-an-ip", interfaceName: "en0"))
    }

    func testIsPortListeningDetectsLoopbackListenerAndClosedPort() throws {
        let listener = try openEphemeralLoopbackListener()
        var isClosed = false
        defer {
            if !isClosed {
                Darwin.close(listener.fd)
            }
        }

        XCTAssertTrue(AirPlayVNCService.isPortListening(host: "127.0.0.1", port: listener.port))

        Darwin.close(listener.fd)
        isClosed = true

        XCTAssertFalse(AirPlayVNCService.isPortListening(host: "127.0.0.1", port: listener.port))
        XCTAssertFalse(AirPlayVNCService.isPortListening(host: "127.0.0.1", port: 0))
        XCTAssertFalse(AirPlayVNCService.isPortListening(host: "not-an-ip", port: listener.port))
    }

    func testVNCReadinessProbeAndEndpointErrorPaths() async throws {
        XCTAssertThrowsError(try AirPlayVNCService.activeIPv4Endpoints(port: 0))
        XCTAssertThrowsError(try AirPlayVNCService.activeIPv4Endpoints(port: 65536))
        XCTAssertThrowsError(try AirPlayVNCService.vncURL(host: "127.0.0.1", port: 0))
        XCTAssertThrowsError(try AirPlayVNCService.vncURL(host: "127.0.0.1", port: 65536))

        let listener = try openEphemeralLoopbackListener()
        var isClosed = false
        defer {
            if !isClosed {
                Darwin.close(listener.fd)
            }
        }

        let listeningStatus = await AirPlayVNCService.probeVNCReadiness(port: listener.port)
        XCTAssertTrue(listeningStatus.screenSharingListening)
        XCTAssertEqual(listeningStatus.port, listener.port)
        XCTAssertTrue(listeningStatus.summary.contains("listening on port \(listener.port)"))

        Darwin.close(listener.fd)
        isClosed = true

        let closedStatus = await AirPlayVNCService.probeVNCReadiness(port: listener.port)
        XCTAssertFalse(closedStatus.screenSharingListening)
        XCTAssertEqual(closedStatus.port, listener.port)
        XCTAssertTrue(closedStatus.summary.contains("is not listening on port \(listener.port)"))
    }

    private func openEphemeralLoopbackListener() throws -> (fd: Int32, port: Int) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        guard inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr) == 1 else {
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        guard Darwin.listen(fd, 1) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &addrLen)
            }
        }
        guard nameResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        let port = Int(UInt16(bigEndian: boundAddr.sin_port))
        XCTAssertGreaterThan(port, 0)
        return (fd, port)
    }
}
