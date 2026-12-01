import SwiftUI

struct DisplayStatusWidget: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    var body: some View {
        DesignSection("Display status") {
            LabeledContent("Primary", value: model.displays.first(where: \.primary)?.name ?? "Unavailable")
            let protected = try? controls.recovery.protectedHardware(in: model.displays)
            if let display = model.displays.first(where: { $0.hardware == protected }) {
                let source = model.displays.first { $0.id == display.mirrorSource }
                LabeledContent("Protected output", value: display.name + " · " + (display.asleep ? "asleep" : source.map { "mirrors " + $0.name } ?? (display.active ? "active desktop" : "inactive")))
            } else if controls.recovery.protectedDisplay != nil {
                DesignWarning(text: "Protected display unavailable")
            }
            Picker("Protect a working display", selection: Binding(get: { controls.recovery.protectedDisplay }, set: controls.protect)) {
                    Text("Use primary for confirmation").tag(Hardware?.none)
                    ForEach(model.displays.filter { !$0.asleep && ($0.active || $0.mirrored) }) { display in
                        Text(display.name).tag(Optional(display.hardware))
                    }
                    if let saved = controls.recovery.protectedDisplay, !model.displays.contains(where: { $0.hardware == saved }) {
                        Text("Saved display · offline").tag(Optional(saved))
                    }
                }
            let current = try? Layout(displays: model.displays, selected: nil)
            let saved = current.flatMap { controls.recovery.saved(for: $0) }
            LabeledContent("Recovery layout", value: saved?.name ?? "None saved for this setup")
            Button("I can see this layout · save for recovery", action: controls.rememberCurrent).disabled(current == nil || controls.busy)
            if let saved {
                Button("Preview recovery") { controls.request(.recover) }.disabled(controls.unavailable(.recover) != nil)
                if let issue = controls.presetIssue(saved, displays: model.displays) { Text(issue).font(PaglaDesign.small) }
            }
        }
        if model.reconnected && !controls.presets.items.isEmpty {
            DesignSection("Presets after reconnect") { ReconnectRows(model: model, controls: controls) }
        }
    }
}

struct ReconnectRows: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    var body: some View {
        let online = Set(model.displays.filter { !$0.builtIn || $0.active || $0.mirrored }.map(\.hardware))
        let matches = controls.presets.items.filter { $0.devices == online }
        let suggestions = matches.isEmpty ? controls.presets.items.filter { !$0.devices.isDisjoint(with: online) } : matches
        if suggestions.isEmpty { Text("No saved preset matches these displays.") }
        ForEach(suggestions.sorted { $0.isDefault && !$1.isDefault }) { preset in
            let issue = controls.presetIssue(preset, displays: model.displays)
            if let issue { Text("\(preset.name) · \(issue)") }
            else { Button("Preview " + preset.name + (preset.isDefault ? " (default)…" : "…")) { controls.requestPreset(preset) } }
        }
    }
}
