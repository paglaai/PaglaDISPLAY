import SwiftUI

struct DisplayProfiles: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    var body: some View {
        DesignSection("Display profile") {
            let candidates = model.displays.filter { !$0.asleep && ($0.active || $0.mirrored) }
            Picker("Preferred display", selection: Binding(get: { controls.profile.selected }, set: { selected in
                controls.update { $0.selected = selected; $0.mode = nil }
            })) {
                Text("Automatic · primary").tag(Hardware?.none)
                ForEach(candidates) { d in Text("\(d.name) · \(d.id)").tag(Optional(d.hardware)) }
                if let saved = controls.profile.selected, !candidates.contains(where: { $0.hardware == saved }) {
                    Text("Saved display · offline").tag(Optional(saved))
                }
            }
            let matched = candidates.filter { d in
                controls.profile.selected.map { $0 == d.hardware } ?? d.primary
            }
            if matched.count == 1, let d = matched.first {
                Picker("Resolution & refresh", selection: Binding(get: { controls.profile.mode }, set: { mode in
                    controls.update { $0.mode = mode; $0.selected = d.hardware }
                })) {
                    Text("Keep current mode").tag(Mode?.none)
                    ForEach(d.modes, id: \.self) { mode in
                        Text("\(mode.summary) · \(mode.pixelsWide) × \(mode.pixelsHigh) px").tag(Optional(mode))
                    }
                    if let saved = controls.profile.mode, !d.modes.contains(saved) {
                        Text("Saved mode unavailable").tag(Optional(saved))
                    }
                }
            }
            ForEach(Action.allCases) { action in
                LabeledContent {
                    Button("Preview…") { controls.request(action) }.disabled(controls.unavailable(action) != nil)
                } label: {
                    Text(action.title)
                    if let reason = controls.unavailable(action) { Text(reason) }
                }
            }
        }
    }
}

struct ShortcutSettings: View {
    @ObservedObject var controls: Controls
    @State private var captureError: String?
    var body: some View {
        DesignSection("Global shortcuts") {
            ForEach(Action.allCases) { action in
                LabeledContent {
                    Button(controls.profile.shortcuts[action.rawValue]?.label ?? "Record…") {
                        captureError = nil
                        controls.editShortcut(action)
                    }
                    Button("Clear") { controls.update { $0.shortcuts[action.rawValue] = nil } }
                        .disabled(controls.profile.shortcuts[action.rawValue] == nil)
                } label: {
                    Text(action.title)
                    if let error = controls.conflicts[action] { DesignWarning(text: error) }
                }
            }
            Button("Reset to defaults") { controls.update { $0.shortcuts = KeyBinding.defaults } }
            Text("Shortcuts open a preview in the logged-in session. They are unavailable at the login screen and FileVault unlock.")
                .font(PaglaDesign.small).foregroundStyle(PaglaDesign.muted)
        }
        .sheet(item: $controls.recording, onDismiss: controls.finishRecording) { action in
            VStack(alignment: .leading, spacing: 12) {
                Text(action.title).font(PaglaDesign.wordmark)
                Text("Press a letter or number with Control, Option, or Command. Escape cancels. Key labels use US keyboard positions.")
                if let error = captureError { DesignWarning(text: error) }
                KeyRecorder { binding in
                    guard let binding else { controls.recording = nil; return }
                    guard binding.valid else { captureError = "Choose a modified letter or number."; return }
                    guard !controls.profile.shortcuts.contains(where: { $0.key != action.rawValue && $0.value == binding }) else {
                        captureError = "Another profile already uses this shortcut."; return
                    }
                    controls.update { $0.shortcuts[action.rawValue] = binding }
                    controls.recording = nil
                }.frame(width: 1, height: 1)
                Button("Cancel") { controls.recording = nil }
            }.padding(24).frame(width: 384).font(PaglaDesign.body)
                .foregroundStyle(PaglaDesign.ink).background(PaglaDesign.paper)
        }
    }
}
