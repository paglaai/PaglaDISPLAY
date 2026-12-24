import SwiftUI

private enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case displays = "Displays"
    case workspace = "Workspace"
    case presets = "Presets"
    case remoteTV = "Remote & TV"
    case accounts = "Accounts"
    case shortcuts = "Shortcuts"
    case appearance = "Appearance"
    case safety = "Session Safety"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .displays: "display.2"
        case .workspace: "macwindow.on.rectangle"
        case .presets: "square.stack"
        case .remoteTV: "airplayvideo"
        case .accounts: "person.2"
        case .shortcuts: "keyboard"
        case .appearance: "photo.on.rectangle"
        case .safety: "checklist"
        }
    }
}

struct SettingsPanel: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    @State private var selection: Page? = .overview

    private var activePage: Page { selection ?? .overview }

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                Text("PaglaDISPLAY")
                    .font(PaglaDesign.wordmark)
                    .tracking(-0.4)
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 8)
                List(Page.allCases, selection: $selection) { item in
                    Label(item.rawValue, systemImage: item.symbol)
                        .tag(item)
                }
                .listStyle(.sidebar)
                Divider()
                Text("v\(PaglaDesign.appVersion)")
                    .font(PaglaDesign.caption)
                    .foregroundStyle(PaglaDesign.muted)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }
            .background(PaglaDesign.surface)
            .navigationSplitViewColumnWidth(min: 184, ideal: 208, max: 248)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        BlindStateBanner(model: model, controls: controls) {
                            selection = .remoteTV
                        }
                        switch activePage {
                        case .overview:
                            PreflightView(
                                model: model,
                                controls: controls,
                                openDisplays: { selection = .displays },
                                openAppearance: { selection = .appearance }
                            )
                        case .displays:
                            DisplayInventory(model: model, controls: controls)
                            DisplayProfiles(model: model, controls: controls)
                            HStack {
                                Button("Open System Settings…") { _ = SystemControl.openDisplaySettings() }
                                Button("Workspace & Tiling…") { selection = .workspace }
                            }
                            Text("Preview changes on the working desktop. Save a confirmed layout in Presets.")
                                .font(PaglaDesign.small)
                                .foregroundStyle(PaglaDesign.muted)
                        case .workspace:
                            WorkspaceSettings(model: model, controls: controls)
                        case .presets:
                            PresetSettings(controls: controls, model: model)
                        case .remoteTV:
                            RemoteTVSettings(model: model, controls: controls)
                        case .accounts:
                            AccountsSettings(model: model, controls: controls)
                        case .shortcuts:
                            ShortcutSettings(controls: controls)
                        case .appearance:
                            AppearanceSettings(model: model, controls: controls)
                        case .safety:
                            if let confirmed = controls.recovery.lastVisible {
                                DesignSection("Since the last visible layout") {
                                    Text("Confirmed \(confirmed.time.formatted())")
                                    if let error = model.readError { DesignWarning(text: error) }
                                    else {
                                        let changes = SessionSnapshot(model.displays).differences(from: confirmed)
                                        ForEach(Array(changes.enumerated()), id: \.offset) { Text($0.element) }
                                    }
                                }
                            }
                            SafetySettings(model: model)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                }
                .id(activePage)
                .disabled(controls.busy)

                if let message = model.message {
                    Divider()
                    HStack(alignment: .firstTextBaseline) {
                        Text(message).font(PaglaDesign.small).textSelection(.enabled)
                        Spacer()
                        Button { model.message = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss message")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(PaglaDesign.surface)
                }
            }
            .background(PaglaDesign.paper)
            .navigationTitle(activePage.rawValue)
            .toolbar {
                if activePage == .overview || activePage == .displays || activePage == .workspace || activePage == .remoteTV || activePage == .safety {
                    ToolbarItem(placement: .automatic) {
                        Button { model.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                            .help("Refresh display inventory")
                            .accessibilityLabel("Refresh display inventory")
                    }
                }
            }
        }
        .font(PaglaDesign.body)
        .foregroundStyle(PaglaDesign.ink)
        .frame(minWidth: 760, minHeight: 480)
    }
}

private struct DisplayInventory: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    var body: some View {
        DesignSection("Connected displays") {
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
            if model.displays.isEmpty { Text(model.readError ?? "No online displays detected.") }
            ForEach(model.displays) { d in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 16) {
                        Image(systemName: d.builtIn ? "laptopcomputer" : "display")
                            .font(.system(size: 32, weight: .light)).frame(width: 48)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(d.name).font(PaglaDesign.heading)
                            Text(d.mode?.summary ?? "Mode unavailable").font(PaglaDesign.small).monospacedDigit().foregroundStyle(PaglaDesign.muted)
                        }
                        Spacer()
                        if d.primary {
                            DesignStatusBadge(text: "Primary", color: PaglaDesign.accent)
                        }
                    }
                    DisclosureGroup("Display details") {
                        LabeledContent("Connection", value: d.active ? "Online · active" : "Online · inactive")
                        LabeledContent("Mirror", value: d.mirrored ? (d.mirrorSource == 0 ? "Source" : "Follower") : "Off")
                        if let mode = d.mode {
                            LabeledContent("Logical size", value: "\(mode.width) × \(mode.height)")
                            LabeledContent("Physical pixels", value: "\(mode.pixelsWide) × \(mode.pixelsHigh)")
                        }
                        LabeledContent("Vendor / model", value: String(format: "%04X / %04X", d.hardware.vendor, d.hardware.model))
                        LabeledContent("Serial", value: d.hardware.serial == 0 ? "Unavailable" : String(d.hardware.serial))
                        if d.mirrorSource == 0 {
                            Menu("Preview resolution, scale and refresh…") {
                                ForEach(d.modes, id: \.self) { mode in
                                    let scale = Double(mode.pixelsWide) / Double(max(1, mode.width))
                                    Button("\(mode.summary) · \(scale.formatted(.number.precision(.fractionLength(0...2))))×") {
                                        controls.requestMode(mode, on: d)
                                    }.disabled(mode == d.mode)
                                }
                            }.disabled(d.modes.isEmpty || d.asleep)
                        } else { Text("Change resolution on the mirror source.") }
                        if !d.builtIn { BrightnessControl(display: d).id(d.hardware) }
                    }.font(PaglaDesign.small)
                }.padding(.vertical, 4)
            }
            LabeledContent("Observed layout", value: model.topology)
        }
    }
}
