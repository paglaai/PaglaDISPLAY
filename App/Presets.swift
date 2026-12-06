import SwiftUI

struct DisplayPreset: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    let placements: [Placement]
    var isDefault = false
    var names: [String]?
    var devices: Set<Hardware> { Set(placements.map(\.hardware)) }

    func target(from before: Layout, displays: [Display]) throws -> Layout {
        let live = Set(before.placements.map(\.hardware))
        guard devices.count == placements.count else { throw DisplayIssue("Saved monitor identities are ambiguous.") }
        if devices != live {
            let absent = placements.enumerated().compactMap { i, placement -> String? in
                guard !live.contains(placement.hardware) else { return nil }
                if let names, names.indices.contains(i) { return names[i] }
                return String(format: "monitor %04X/%04X", placement.hardware.vendor, placement.hardware.model)
            }
            let extra = displays.filter { live.contains($0.hardware) && !devices.contains($0.hardware) }.map(\.name)
            throw DisplayIssue([absent.isEmpty ? nil : "Missing: " + absent.joined(separator: ", "),
                                extra.isEmpty ? nil : "Additional: " + extra.joined(separator: ", ")].compactMap { $0 }.joined(separator: ". "))
        }
        let sources = placements.filter { $0.mirror == nil }
        guard sources.filter({ $0.origin == .zero }).count == 1,
              placements.allSatisfy({ p in
                  Int32(exactly: p.origin.x) != nil && Int32(exactly: p.origin.y) != nil &&
                  (p.mirror == nil || sources.contains(where: { $0.hardware == p.mirror }))
              }) else { throw DisplayIssue("The preset has an invalid primary display, origin or mirror source.") }
        let saved = Dictionary(uniqueKeysWithValues: placements.map { ($0.hardware, $0) })
        var result = before
        result.placements = try before.placements.map {
            guard let placement = saved[$0.hardware] else { throw DisplayIssue("A preset display is unavailable.") }
            return placement
        }
        try result.validateModes(displays)
        return result
    }
}

struct PresetLibrary: Codable {
    static let maxPresets = 64
    static let maxFileBytes = 524_288
    var items: [DisplayPreset] = []
    func preferred(for layout: Layout) -> DisplayPreset? {
        let devices = Set(layout.placements.map(\.hardware))
        return items.first { $0.isDefault && $0.devices == devices }
    }
    mutating func add(name: String, layout: Layout, displays: [Display] = []) throws {
        guard items.count < Self.maxPresets else {
            throw DisplayIssue("Preset library is limited to \(Self.maxPresets) presets.")
        }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(clean.count), !items.contains(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) else {
            throw DisplayIssue("Choose a unique preset name of 1–64 characters.")
        }
        let names = layout.placements.map { p in displays.first { $0.hardware == p.hardware }?.name ?? "Saved monitor" }
        items.append(DisplayPreset(id: UUID(), name: clean, placements: layout.placements, names: names))
    }
    mutating func setDefault(_ preset: DisplayPreset) {
        for i in items.indices where items[i].devices == preset.devices { items[i].isDefault = items[i].id == preset.id }
    }
    static let url = URL.applicationSupportDirectory.appending(path: "PaglaDISPLAY/presets.json")
    static func read(from url: URL = url) throws -> Self {
        let library = try LocalFile<Self>(url: url, maxBytes: maxFileBytes).read() ?? Self()
        guard library.items.count <= maxPresets else {
            throw DisplayIssue("Preset library exceeds maximum of \(maxPresets) presets.")
        }
        return library
    }
    func write(to url: URL = url) throws {
        guard items.count <= Self.maxPresets else {
            throw DisplayIssue("Preset library exceeds maximum of \(Self.maxPresets) presets.")
        }
        try LocalFile<Self>(url: url, maxBytes: Self.maxFileBytes).write(self)
    }
}

struct PresetSettings: View {
    @ObservedObject var controls: Controls
    @ObservedObject var model: Monitor
    @State private var name = ""
    var body: some View {
        DesignSection("Save a working layout") {
            Text("Save the display arrangement, mirroring and modes you can see now. Each monitor setup can have its own default.")
            HStack {
                TextField("Preset name", text: $name)
                Button("Save current layout") {
                    if controls.editPresets({ library in
                        let displays = try DisplayService.inventory()
                        try library.add(name: name, layout: Layout(displays: displays, selected: nil), displays: displays)
                    }) {
                        name = ""
                    }
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || controls.busy)
            }
        }
        DesignSection("Your presets") {
            if controls.presets.items.isEmpty { Text("No saved layouts yet.").foregroundStyle(PaglaDesign.muted) }
            ForEach(controls.presets.items) { preset in
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text(preset.name).font(PaglaDesign.heading); if preset.isDefault { Text("Default").font(PaglaDesign.caption) } }
                    let issue = controls.presetIssue(preset, displays: model.displays)
                    if let issue { Text(issue).font(PaglaDesign.small) }
                    HStack {
                        Button("Preview…") { controls.requestPreset(preset) }.disabled(issue != nil)
                        Button("Set as default") { controls.editPresets { $0.setDefault(preset) } }.disabled(preset.isDefault)
                        Button("Remove") { controls.editPresets { $0.items.removeAll { $0.id == preset.id } } }
                    }
                }
            }
        }
    }
}
