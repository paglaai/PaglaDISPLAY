import AppKit
import SwiftUI

struct BlindStateBanner: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    let openRemote: () -> Void

    var body: some View {
        let baseline = model.blindState
        if baseline.isBlind {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "eye.slash")
                        .foregroundStyle(PaglaDesign.warning)
                        .accessibilityHidden(true)
                    Text("Blind-state baseline active")
                        .font(PaglaDesign.heading)
                    Spacer()
                    DesignStatusBadge(text: "No usable screen", color: PaglaDesign.warning)
                }
                Text(baseline.reason)
                    .font(PaglaDesign.small)
                    .foregroundStyle(PaglaDesign.muted)
                HStack(spacing: 10) {
                    Button("Open Remote & TV", action: openRemote)
                    Button("Probe VNC") {
                        Task { await controls.refreshVNCStatus() }
                    }
                    if let firstTarget = controls.airPlayLibrary.targets.first {
                        Button("Connect \(firstTarget.name)") {
                            Task { await controls.connectAirPlayTarget(named: firstTarget.name) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(PaglaDesign.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(PaglaDesign.warning.opacity(0.65), lineWidth: 1)
            }
        }
    }
}

struct DisplayStatusWidget: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    var body: some View {
        DesignSection("Display status") {
            let baseline = model.blindState
            LabeledContent("Visibility baseline") {
                DesignStatusBadge(
                    text: baseline.isBlind ? "Blind baseline" : "\(max(1, baseline.awakeExternalCount + (baseline.builtInAwake ? 1 : 0))) usable",
                    color: baseline.isBlind ? PaglaDesign.warning : PaglaDesign.success
                )
            }
            Text(baseline.reason)
                .font(PaglaDesign.small)
                .foregroundStyle(PaglaDesign.muted)
            Toggle("Headless safe mode (auto-mirror external)", isOn: $controls.headlessSafeMode)
            Text("When an external monitor or TV connects, automatically make it primary and mirror the built-in display onto it.")
                .font(PaglaDesign.small).foregroundStyle(PaglaDesign.muted)
            Toggle("Built-in screen is unusable (broken or closed)", isOn: $controls.builtInMarkedUnusable)
            LabeledContent("Primary", value: model.displays.first(where: \.primary)?.name ?? "Unavailable")
            let protected = try? controls.recovery.protectedHardware(in: model.displays)
            if let display = model.displays.first(where: { $0.hardware == protected }) {
                let source = model.displays.first { $0.id == display.mirrorSource }
                LabeledContent("Protected output", value: display.name + " · " + (display.asleep ? "asleep" : source.map { "mirrors " + $0.name } ?? (display.active ? "active desktop" : "inactive")))
            } else if controls.recovery.protectedDisplay != nil {
                DesignWarning(text: "Protected display unavailable")
            }
            if let conflict = controls.recovery.protectedDisplayConflict(
                in: model.displays,
                builtInMarkedUnusable: controls.builtInMarkedUnusable
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    DesignWarning(text: conflict.message)
                    if let target = conflict.suggestedExternal {
                        Button("Protect \(target.name)") {
                            controls.protect(target.hardware)
                        }
                    }
                }
            }
            Picker("Protect a working display", selection: Binding(get: { controls.recovery.protectedDisplay }, set: { controls.protect($0) })) {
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

struct RemoteTVSettings: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    @State private var targetName = ""
    @State private var targetKind: AirPlayTarget.Kind = .airPlay
    @State private var targetNotes = ""
    @State private var accessibilityTrusted = WorkspaceManager.isAccessibilityTrusted(prompt: false)

    var body: some View {
        DesignSection("Named AirPlay & wireless targets") {
            LabeledContent("Control Center automation") {
                HStack(spacing: 8) {
                    DesignStatusBadge(
                        text: accessibilityTrusted ? "Accessibility granted" : "Fallback mode",
                        color: accessibilityTrusted ? PaglaDesign.success : PaglaDesign.warning
                    )
                    if !accessibilityTrusted {
                        Button("Accessibility Privacy…") {
                            _ = SystemControl.openAccessibilityPrivacySettings()
                        }
                    }
                }
            }
            Text("Save named AirPlay or SmartThings displays (for example \"Living Room TV\") to trigger Screen Mirroring in one click or via Siri Shortcuts.")
                .font(PaglaDesign.small)
                .foregroundStyle(PaglaDesign.muted)
            HStack(spacing: 8) {
                TextField("Target name", text: $targetName, prompt: Text("e.g. Living Room TV"))
                Picker("Kind", selection: $targetKind) {
                    ForEach(AirPlayTarget.Kind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
                Button("Add target") {
                    if controls.addAirPlayTarget(name: targetName, kind: targetKind, notes: targetNotes) {
                        targetName = ""
                        targetNotes = ""
                    }
                }
                .disabled(targetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            TextField("Notes (optional)", text: $targetNotes, prompt: Text("Room, TV model, or input note"))
            if controls.airPlayLibrary.targets.isEmpty {
                Text("No saved wireless targets yet.")
                    .font(PaglaDesign.small)
                    .foregroundStyle(PaglaDesign.muted)
            } else {
                ForEach(controls.airPlayLibrary.targets) { target in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Text(target.name).font(PaglaDesign.heading)
                                    DesignStatusBadge(text: target.kind.title, color: PaglaDesign.info)
                                }
                                if !target.notes.isEmpty {
                                    Text(target.notes).font(PaglaDesign.small).foregroundStyle(PaglaDesign.muted)
                                }
                                if let last = target.lastConnectedAt {
                                    Text("Last requested \(last.formatted(date: .abbreviated, time: .shortened))")
                                        .font(PaglaDesign.caption)
                                        .foregroundStyle(PaglaDesign.muted)
                                }
                            }
                            Spacer()
                            Button("Connect") {
                                Task { await controls.connectAirPlayTarget(named: target.name) }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(PaglaDesign.accent)
                            Button(role: .destructive) {
                                controls.removeAirPlayTarget(id: target.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .accessibilityLabel("Remove \(target.name)")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }

        DesignSection("VNC fallback (Mobile & remote)") {
            let status = controls.vncStatus
            LabeledContent("Screen Sharing (port 5900)") {
                DesignStatusBadge(
                    text: status?.screenSharingListening == true ? "Listening" : (status == nil ? "Checking…" : "Off"),
                    color: status?.screenSharingListening == true ? PaglaDesign.success : PaglaDesign.warning
                )
            }
            if let status {
                Text(status.summary)
                    .font(PaglaDesign.small)
                    .foregroundStyle(PaglaDesign.muted)
                if status.endpoints.isEmpty {
                    Text("No active LAN or Tailscale IPv4 addresses detected.")
                        .font(PaglaDesign.small)
                        .foregroundStyle(PaglaDesign.muted)
                } else {
                    ForEach(status.endpoints) { endpoint in
                        LabeledContent {
                            Button("Copy vnc://") {
                                copyText(endpoint.url.absoluteString, report: "Copied \(endpoint.url.absoluteString) for mobile VNC.")
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Text(endpoint.url.absoluteString)
                                    .font(PaglaDesign.small.monospaced())
                                    .textSelection(.enabled)
                                DesignStatusBadge(
                                    text: "\(endpoint.kind.title) · \(endpoint.interfaceName)",
                                    color: endpoint.kind == .tailscale ? PaglaDesign.accent : PaglaDesign.info
                                )
                            }
                        }
                    }
                }
            }
            Text("Connect from any mobile or desktop VNC viewer using the Tailscale or Local Network vnc:// address above.")
                .font(PaglaDesign.caption)
                .foregroundStyle(PaglaDesign.muted)
            HStack {
                Button("Check VNC Status") {
                    Task { await controls.refreshVNCStatus() }
                }
                Button("Open Screen Sharing Settings…") {
                    _ = AirPlayVNCService.openScreenSharingSettings()
                }
            }
            DisclosureGroup("Administrator Screen Sharing toggle command") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(AirPlayVNCService.adminEnableScreenSharingCommand)
                        .font(PaglaDesign.caption.monospaced())
                        .textSelection(.enabled)
                    Button("Copy admin command") {
                        copyText(AirPlayVNCService.adminEnableScreenSharingCommand, report: "Copied Screen Sharing launchctl command.")
                    }
                }
                .padding(.top, 4)
            }
            .font(PaglaDesign.small)
        }
        .task {
            accessibilityTrusted = WorkspaceManager.isAccessibilityTrusted(prompt: false)
            await controls.refreshVNCStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityTrusted = WorkspaceManager.isAccessibilityTrusted(prompt: false)
            Task { await controls.refreshVNCStatus() }
        }
    }

    private func copyText(_ text: String, report: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        model.report(report)
    }
}
