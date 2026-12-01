import AppKit

struct RecoveryState: Codable {
    var protectedDisplay: Hardware?
    var confirmed: [DisplayPreset] = []
    var lastVisible: SessionSnapshot?

    mutating func remember(_ layout: Layout, displays: [Display]? = nil) {
        let entry = DisplayPreset(id: UUID(), name: "Confirmed " + Date.now.formatted(date: .abbreviated, time: .shortened),
                                  placements: layout.placements)
        confirmed.removeAll { $0.devices == entry.devices }
        confirmed.insert(entry, at: 0)
        confirmed = Array(confirmed.prefix(16))
        if let displays { lastVisible = SessionSnapshot(displays) }
    }

    func saved(for layout: Layout) -> DisplayPreset? {
        let devices = Set(layout.placements.map(\.hardware))
        return confirmed.first { $0.devices == devices }
    }

    func protectedHardware(in displays: [Display]) throws -> Hardware? {
        return protectedDisplay
    }

    func confirmationDesktop(for layout: Layout, displays: [Display]) throws -> Hardware {
        guard let protected = try protectedHardware(in: displays) else {
            guard let primary = layout.placements.first(where: { $0.origin == .zero && $0.mirror == nil }) else {
                throw DisplayIssue("The preview has no primary desktop.")
            }
            return primary.hardware
        }
        return try Self.desktop(for: protected, layout: layout, displays: displays)
    }

    static func desktop(for protected: Hardware, layout: Layout, displays: [Display]) throws -> Hardware {
        guard let d = displays.first(where: { $0.hardware == protected }), !d.asleep,
              let placement = layout.placements.first(where: { $0.hardware == protected }) else {
            throw DisplayIssue("The protected display is missing or asleep. Preview cancelled.")
        }
        let source = placement.mirror ?? protected
        guard layout.placements.contains(where: { $0.hardware == source && $0.mirror == nil }) else {
            throw DisplayIssue("The protected display would have no visible desktop.")
        }
        return source
    }
}

struct LocalFile<Value: Codable> {
    let url: URL
    init(_ name: String) { url = URL.applicationSupportDirectory.appending(path: "PaglaDISPLAY/" + name) }
    init(url: URL) { self.url = url }

    func read() throws -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: 524289) ?? Data()
        guard bytes.count <= 524288 else { throw DisplayIssue("Saved display data exceeds 512 KB.") }
        return try JSONDecoder().decode(Value.self, from: bytes)
    }

    func write(_ value: Value) throws {
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= 524288 else { throw DisplayIssue("Display data exceeds 512 KB.") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url, options: .atomic)
    }
}

struct SessionSnapshot: Codable {
    struct Screen: Codable, Equatable {
        let hardware: Hardware
        let name, role: String
        let source: Hardware?
        let mode: Mode?
        let origin: CGPoint
    }
    let time: Date
    let screens: [Screen]
    init(_ displays: [Display], time: Date = .now) {
        self.time = time
        screens = displays.map { d in
            let source = displays.first { $0.id == d.mirrorSource }
            let role = d.asleep ? "asleep" : source.map { "mirroring " + $0.name } ??
                (d.primary ? "primary" : d.active ? "extended" : "inactive")
            return Screen(hardware: d.hardware, name: d.name, role: role, source: source?.hardware, mode: d.mode, origin: d.origin)
        }.sorted { $0.hardware.sortKey < $1.hardware.sortKey }
    }

    func differences(from earlier: Self) -> [String] {
        guard Set(earlier.screens.map(\.hardware)).count == earlier.screens.count,
              Set(screens.map(\.hardware)).count == screens.count else { return ["Display identities are ambiguous."] }
        var changes = earlier.screens.filter { old in !screens.contains { $0.hardware == old.hardware } }.map { $0.name + " disconnected." }
        for screen in screens {
            guard let old = earlier.screens.first(where: { $0.hardware == screen.hardware }) else {
                changes.append(screen.name + " connected as " + screen.role + "."); continue
            }
            if old.role != screen.role || old.source != screen.source {
                changes.append("\(screen.name) was \(old.role) and is now \(screen.role).")
            }
            if old.mode != screen.mode { changes.append("\(screen.name) changed from \(old.mode?.summary ?? "unknown mode") to \(screen.mode?.summary ?? "unknown mode").") }
            if old.origin != screen.origin { changes.append(screen.name + " changed desktop position.") }
        }
        return changes.isEmpty ? ["The observed display roles, modes and positions match."] : changes
    }
}
