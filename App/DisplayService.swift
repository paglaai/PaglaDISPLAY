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
}

struct BlindStateBaseline: Equatable, Sendable {
    let isBlind: Bool
    let builtInMarkedUnusable: Bool
    let hasBuiltInDisplay: Bool
    let builtInAwake: Bool
    let awakeExternalCount: Int
    let totalOnlineCount: Int
    let reason: String
}

extension Array where Element == Display {
    var activeDisplays: [Display] { filter(\.active) }
    var awakeExternalDisplays: [Display] { filter { !$0.builtIn && !$0.asleep && ($0.active || $0.mirrored) } }
    var hasAwakeExternalDisplay: Bool { !awakeExternalDisplays.isEmpty }
    var externalOnly: Bool {
        !activeDisplays.isEmpty && activeDisplays.allSatisfy { !$0.builtIn }
    }

    func blindStateBaseline(builtInMarkedUnusable: Bool = false) -> BlindStateBaseline {
        let builtIn = first(where: \.builtIn)
        let builtInAwake = builtIn.map { !$0.asleep && ($0.active || $0.mirrored) } ?? false
        let awakeExternalCount = awakeExternalDisplays.count
        let isBlind: Bool
        let reason: String
        if awakeExternalCount > 0 {
            isBlind = false
            reason = "\(awakeExternalCount) awake external display(s) connected."
        } else if builtInMarkedUnusable {
            isBlind = true
            reason = "Built-in display is marked unusable and no awake external display is connected."
        } else if !builtInAwake {
            isBlind = true
            reason = isEmpty
                ? "No online displays detected."
                : "Built-in display is asleep or inactive and no awake external display is connected."
        } else {
            isBlind = false
            reason = "Built-in display is awake."
        }
        return BlindStateBaseline(
            isBlind: isBlind,
            builtInMarkedUnusable: builtInMarkedUnusable,
            hasBuiltInDisplay: builtIn != nil,
            builtInAwake: builtInAwake,
            awakeExternalCount: awakeExternalCount,
            totalOnlineCount: count,
            reason: reason
        )
    }

    func isBlindState(builtInMarkedUnusable: Bool = false) -> Bool {
        blindStateBaseline(builtInMarkedUnusable: builtInMarkedUnusable).isBlind
    }
}

@MainActor
enum DisplayService {
    static let builtInUnusableKey = "builtInDisplayMarkedUnusable"

    static var builtInMarkedUnusable: Bool {
        get { UserDefaults.standard.bool(forKey: builtInUnusableKey) }
        set { UserDefaults.standard.set(newValue, forKey: builtInUnusableKey) }
    }

    static func blindState(
        displays: [Display],
        builtInMarkedUnusable: Bool = DisplayService.builtInMarkedUnusable
    ) -> BlindStateBaseline {
        displays.blindStateBaseline(builtInMarkedUnusable: builtInMarkedUnusable)
    }

    static func currentBlindState(
        builtInMarkedUnusable: Bool = DisplayService.builtInMarkedUnusable
    ) -> BlindStateBaseline {
        do {
            return try inventory().blindStateBaseline(builtInMarkedUnusable: builtInMarkedUnusable)
        } catch {
            return BlindStateBaseline(
                isBlind: true,
                builtInMarkedUnusable: builtInMarkedUnusable,
                hasBuiltInDisplay: false,
                builtInAwake: false,
                awakeExternalCount: 0,
                totalOnlineCount: 0,
                reason: error.localizedDescription
            )
        }
    }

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

struct LegacyHDMIFinding: Equatable, Sendable, Identifiable {
    let pipeName: String
    let hasHDMILegacyEDID: Bool
    let ceaShortIDs: [Int]
    let isOverscanned: Bool?
    let pixelEncodings: [String]
    var id: String { "\(pipeName)-\(ceaShortIDs.map(String.init).joined(separator: ","))" }

    var hint: String {
        let encodingSummary = pixelEncodings.isEmpty ? "unknown encoding" : pixelEncodings.joined(separator: ", ")
        let ceaNote = ceaShortIDs.isEmpty ? "" : " (CEA-861 VIC \(ceaShortIDs.map(String.init).joined(separator: ", ")))"
        let overscanNote = isOverscanned == true ? " Overscan is reported on." : ""
        return "Legacy HDMI EDID detected on \(pipeName)\(ceaNote) — modes include \(encodingSummary).\(overscanNote) macOS may output YCbCr (YPbPr); if forcing RGB on the monitor causes inverted/pink/green colors, set the monitor OSD back to YPbPr and verify 16:9 framing."
    }
}

enum LegacyHDMIDetector {
    private static let maxOutputBytes = 4 * 1024 * 1024

    static func scan() -> [LegacyHDMIFinding] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        process.arguments = ["-a", "-r", "-c", "IOMobileFramebuffer"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return []
        }
        let handle = pipe.fileHandleForReading
        var data = Data()
        var exceeded = false
        while data.count <= maxOutputBytes {
            let chunk = (try? handle.read(upToCount: min(65_536, maxOutputBytes - data.count + 1))) ?? nil
            guard let chunk, !chunk.isEmpty else { break }
            data.append(chunk)
            if data.count > maxOutputBytes {
                exceeded = true
                process.terminate()
                break
            }
        }
        try? handle.close()
        process.waitUntilExit()
        guard !exceeded, process.terminationStatus == 0, !data.isEmpty else {
            return []
        }
        return parse(ioregPlistData: data)
    }

    static func parse(ioregPlistData data: Data) -> [LegacyHDMIFinding] {
        guard let nodes = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else {
            return []
        }
        var findings: [LegacyHDMIFinding] = []
        for (index, node) in nodes.enumerated() {
            var hasLegacy = false
            var ceaIDs: Set<Int> = []
            var overscanned: Bool?
            var encodingCodes: Set<Int> = []

            func walk(_ value: Any) {
                if let dict = value as? [String: Any] {
                    if let legacy = dict["HasHDMILegacyEDID"] as? Bool, legacy {
                        hasLegacy = true
                    }
                    if let cea = dict["CEAShortID"] as? Int {
                        ceaIDs.insert(cea)
                    } else if let ceaNumber = dict["CEAShortID"] as? NSNumber {
                        ceaIDs.insert(ceaNumber.intValue)
                    }
                    if overscanned == nil, let over = dict["IsOverscanned"] as? Bool {
                        overscanned = over
                    }
                    if let elements = dict["ColorElements"] as? [[String: Any]] {
                        for element in elements {
                            if let enc = element["PixelEncoding"] as? Int {
                                encodingCodes.insert(enc)
                            } else if let encNum = element["PixelEncoding"] as? NSNumber {
                                encodingCodes.insert(encNum.intValue)
                            }
                        }
                    }
                    for nested in dict.values {
                        walk(nested)
                    }
                } else if let array = value as? [Any] {
                    for item in array {
                        walk(item)
                    }
                }
            }

            walk(node)
            guard hasLegacy || !ceaIDs.isEmpty else { continue }
            var encodings: [String] = []
            if encodingCodes.contains(0) { encodings.append("RGB") }
            if encodingCodes.contains(where: { $0 != 0 }) { encodings.append("YCbCr") }
            let pipeName = (node["IORegistryEntryName"] as? String) ?? "Display Pipe \(index)"
            findings.append(LegacyHDMIFinding(
                pipeName: pipeName,
                hasHDMILegacyEDID: hasLegacy,
                ceaShortIDs: ceaIDs.sorted(),
                isOverscanned: overscanned,
                pixelEncodings: encodings
            ))
        }
        return findings
    }
}
