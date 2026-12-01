import AppKit
import CoreGraphics

struct DisplayIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func checked(_ result: CGError, _ operation: String) throws {
    guard result == .success else {
        throw DisplayIssue("\(operation) failed (Quartz \(result.rawValue)).")
    }
}

struct Mode: Codable, Hashable, Identifiable {
    let id: Int32
    let width, height, pixelsWide, pixelsHigh: Int
    let hz: Double

    var summary: String {
        "\(width) × \(height) · " + (hz > 0 ? "\(hz.formatted()) Hz" : "Refresh unspecified")
    }
}

extension Mode {
    init(_ mode: CGDisplayMode) {
        id = mode.ioDisplayModeID
        width = mode.width
        height = mode.height
        pixelsWide = mode.pixelWidth
        pixelsHigh = mode.pixelHeight
        hz = mode.refreshRate
    }

}

struct Hardware: Codable, Hashable {
    let vendor, model, serial: UInt32
    let uuid: String?
    var sortKey: String { "\(vendor)/\(model)/\(serial)/\(uuid ?? "")" }
}

struct Display: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let hardware: Hardware
    let name: String
    let builtIn, active, primary, mirrored: Bool
    let mirrorSource: CGDirectDisplayID
    let origin: CGPoint
    let mode: Mode?
    let modes: [Mode]
    var asleep = false
    var isDell: Bool { !builtIn && hardware.vendor == 0x10ac && hardware.model == 0xd054 }
}

extension Array where Element == Display {
    var activeDisplays: [Display] { filter(\.active) }
    var externalOnly: Bool {
        !activeDisplays.isEmpty && activeDisplays.allSatisfy { !$0.builtIn }
    }
}

@MainActor
enum DisplayService {
    static func modes(for id: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []).filter { $0.isUsableForDesktopGUI() }
    }
    static func inventory() throws -> [Display] {
        var count: UInt32 = 0
        try checked(CGGetOnlineDisplayList(0, nil, &count), "Count online displays")
        guard count > 0 else { return [] }
        // A spare slot detects a topology that grew between the two calls.
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count) + 1)
        let capacity = UInt32(ids.count)
        try checked(CGGetOnlineDisplayList(capacity, &ids, &count), "Read online displays")
        guard count < capacity else { throw DisplayIssue("Displays changed during discovery. Refresh to retry.") }
        let screens = NSScreen.screens
        return ids.prefix(Int(count)).map { id in
            let screen = screens.first { $0.displayID == id }
            let builtIn = CGDisplayIsBuiltin(id) != 0
            let hardware = Hardware(vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id),
                                    serial: CGDisplaySerialNumber(id),
                                    uuid: CGDisplayCreateUUIDFromDisplayID(id).map {
                                        CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
                                    })
            let modes = modes(for: id).map(Mode.init)
            return Display(id: id, hardware: hardware,
                           name: screen?.localizedName ?? (builtIn ? "Built-in display" : "External display \(id)"),
                           builtIn: builtIn, active: CGDisplayIsActive(id) != 0, primary: CGDisplayIsMain(id) != 0,
                           mirrored: CGDisplayIsInMirrorSet(id) != 0, mirrorSource: CGDisplayMirrorsDisplay(id),
                           origin: CGDisplayBounds(id).origin, mode: CGDisplayCopyDisplayMode(id).map(Mode.init),
                           modes: modes, asleep: CGDisplayIsAsleep(id) != 0)
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

enum HostPolicy {
    static let protectDell = false
}
