import SwiftUI

private enum Symptom: String, CaseIterable {
    case missing = "Missing or black display", mode = "Mode or preset unavailable", session = "Session transition stalled"
    var steps: [String] {
        switch self {
        case .missing:
            ["Keep the working screen connected. Check the other monitor’s power and input selection.",
             "Wake the desktop with external input, then rescan. A mirror follower can be online without its own drawable desktop."]
        case .mode:
            ["Compare the attached displays with the preset’s saved setup. Docks, changed ports or replacement monitors can change their identities.",
             "In Displays, select a mode currently advertised by macOS. Preview it and verify the picture before saving another preset."]
        case .session:
            ["While the desktop is responsive, capture the current display roles and export the local report.",
             "After the next normal sign-in, compare timestamps and mirror roles. The app cannot observe a hang after its process exits."]
        }
    }
}

struct GuidanceView: View {
    @ObservedObject var model: Monitor
    @State private var symptom = Symptom.missing
    @State private var baseline: [Display]?
    @State private var result: String?
    var body: some View {
        DesignSection("Troubleshooting") {
            if !model.sessionComparison.isEmpty {
                DisclosureGroup("Changes since the previous session") {
                    ForEach(Array(model.sessionComparison.enumerated()), id: \.offset) { Text($0.element) }
                }
            }
            Picker("Symptom", selection: $symptom) {
                ForEach(Symptom.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if let error = model.readError { DesignWarning(text: error) }
            else if model.displays.contains(where: \.asleep) { Text("Observed: a connected display reports that it is asleep.") }
            else { LabeledContent("Observed now", value: model.topology) }
            ForEach(Array(symptom.steps.enumerated()), id: \.offset) { step in
                Text("\(step.offset + 1). \(step.element)")
            }
            HStack {
                Button("Capture baseline") {
                    model.refresh()
                    guard model.readError == nil else { baseline = nil; result = model.readError; return }
                    baseline = model.displays
                    result = "Baseline captured at \(Date.now.formatted(date: .omitted, time: .standard))."
                    model.record("User-reported symptom: \(symptom.rawValue). Baseline captured.")
                }
                Button("Rescan and compare") {
                    guard let baseline else { return }
                    model.refresh()
                    if let error = model.readError { result = error; return }
                    let changes = Self.compare(baseline, model.displays)
                    result = changes
                    model.record("Observed comparison: \(changes)")
                }.disabled(baseline == nil)
            }
            if let result { Text(result).font(PaglaDesign.small).textSelection(.enabled) }
        }
    }

    static func compare(_ before: [Display], _ after: [Display]) -> String {
        let a = Set(before.map(\.hardware)), b = Set(after.map(\.hardware))
        guard a.count == before.count, b.count == after.count else { return "Display identities are ambiguous; comparison unavailable." }
        let changed = after.filter { d in
            guard let old = before.first(where: { $0.hardware == d.hardware }) else { return false }
            let oldSource = before.first { $0.id == old.mirrorSource }?.hardware
            let newSource = after.first { $0.id == d.mirrorSource }?.hardware
            return old.mode != d.mode || old.primary != d.primary || old.active != d.active || oldSource != newSource ||
                old.origin != d.origin || old.mirrored != d.mirrored || old.asleep != d.asleep
        }.map(\.name)
        let summary = "\(b.subtracting(a).count) connected, \(a.subtracting(b).count) disconnected."
        return summary + (changed.isEmpty ? " No role, mode or state changes on shared displays." : " Changed: " + changed.joined(separator: ", "))
    }
}
