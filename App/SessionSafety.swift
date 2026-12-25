import SwiftUI
import UniformTypeIdentifiers

extension Monitor {
    var recommendation: String {
        do {
            let current = try Layout(displays: displays, selected: nil)
            if current.placements.count == 1 { return "Keep the current supported mode on the only participating display." }
            if (DisplayService.builtInMarkedUnusable || LoginLayout.headlessSafeModeEnabled),
               displays.hasAwakeExternalDisplay {
                return "Keep the external display as primary at its native 1:1 mode and mirror the unusable built-in screen onto it."
            }
            return "Keep the current primary and each monitor’s supported mode. Use an extended desktop for the connected screens."
        } catch { return readError ?? error.localizedDescription }
    }
    var topology: String {
        guard readError == nil else { return "Inventory unavailable" }
        let active = displays.activeDisplays
        if displays.contains(where: \.mirrored) { return "Mirrored displays" }
        if active.isEmpty { return "No active display" }
        return active.count == 1 ? "One active display" : "Extended desktop"
    }

    func diagnosticText() -> String {
        let details = displays.map { d in
            "\(d.name) | online | \(d.active ? "active" : "inactive") | primary=\(d.primary) | mirror=\(d.mirrored) | \(d.mode?.summary ?? "mode unavailable")"
        }
        return (["PaglaDISPLAY \(PaglaDesign.appVersion)", "Local observation · \(Date.now.ISO8601Format())",
                 "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)", topology] + details +
                sessionComparison + ["", "Lid position unknown.", "Recent events in this app session"] + history).joined(separator: "\n") + "\n"
    }

    func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "PaglaDISPLAY-diagnostics.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try diagnosticText().write(to: url, atomically: true, encoding: .utf8); report("Diagnostics exported.") }
        catch { report(error.localizedDescription) }
    }
}

struct SafetySettings: View {
    @ObservedObject var model: Monitor

    var body: some View {
        GuidanceView(model: model)
        DesignSection("Session preflight") {
            LabeledContent("Observed layout", value: model.topology)
            LabeledContent("Physical lid position", value: "Unknown")
            LabeledContent("Last observation", value: model.changed?.formatted() ?? "Pending")
        }
        DesignSection("Session diagnostics") {
            LabeledContent("Events in memory", value: "\(model.history.count) / 80")
            if let last = model.history.last { Text(last).font(.caption.monospaced()).textSelection(.enabled) }
            Button("Export local report…", action: model.exportDiagnostics)
            Text("Observation ends when this app or login session exits. The report includes topology and recent app events.")
                .font(PaglaDesign.small).foregroundStyle(PaglaDesign.muted)
        }
    }
}
