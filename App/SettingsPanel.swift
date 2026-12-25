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
    @State private var hasLaunchAgentAlert = false

    private var activePage: Page { selection ?? .overview }

    private var hasOverviewAlert: Bool {
        model.blindState.isBlind
            || hasLaunchAgentAlert
            || controls.recovery.protectedDisplayConflict(
                in: model.displays,
                builtInMarkedUnusable: controls.builtInMarkedUnusable
            ) != nil
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Status") {
                    sidebarRow(.overview, badge: hasOverviewAlert ? "!" : nil)
                    sidebarRow(.displays, badge: model.displays.isEmpty ? nil : "\(model.displays.count)")
                    sidebarRow(.workspace)
                }
                Section("Automation") {
                    sidebarRow(.presets)
                    sidebarRow(.remoteTV)
                    sidebarRow(.shortcuts)
                }
                Section("System") {
                    sidebarRow(.accounts)
                    sidebarRow(.appearance)
                    sidebarRow(.safety)
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top, spacing: 0) {
                Text("PaglaDISPLAY")
                    .font(PaglaDesign.wordmark)
                    .tracking(-0.4)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text("v\(PaglaDesign.appVersion)")
                        .font(PaglaDesign.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(model.displays.activeDisplays.count == 1 ? "1 active" : "\(model.displays.activeDisplays.count) active")
                        .font(PaglaDesign.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .navigationSplitViewColumnWidth(min: 196, ideal: 218, max: 260)
        } detail: {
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
                            .foregroundStyle(.secondary)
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
                .frame(maxWidth: 780, alignment: .leading)
                .padding(24)
            }
            .id(activePage)
            .disabled(controls.busy)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let message = model.message {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(message)
                            .font(PaglaDesign.small)
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button { model.message = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss message")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(PaglaDesign.border, lineWidth: 0.75)
                    }
                    .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .padding(.top, 4)
                }
            }
            .navigationTitle(activePage.rawValue)
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button { _ = SystemControl.openDisplaySettings() } label: {
                        Label("Displays Settings", systemImage: "gearshape")
                    }
                    .help("Open macOS Display Settings")
                }
                if activePage == .overview || activePage == .displays || activePage == .workspace || activePage == .remoteTV || activePage == .safety {
                    ToolbarItem(placement: .primaryAction) {
                        Button { model.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                            .keyboardShortcut("r", modifiers: .command)
                            .help("Refresh display inventory (⌘R)")
                            .accessibilityLabel("Refresh display inventory")
                    }
                }
            }
        }
        .font(PaglaDesign.body)
        .frame(minWidth: 780, minHeight: 520)
        .onAppear { hasLaunchAgentAlert = !SharedLaunchAgent.audit().warnings.isEmpty }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasLaunchAgentAlert = !SharedLaunchAgent.audit().warnings.isEmpty
        }
    }

    @ViewBuilder
    private func sidebarRow(_ item: Page, badge: String? = nil) -> some View {
        if let badge {
            Label(item.rawValue, systemImage: item.symbol)
                .badge(badge)
                .tag(item)
        } else {
            Label(item.rawValue, systemImage: item.symbol)
                .tag(item)
        }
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
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 14) {
                        Image(systemName: d.builtIn ? "laptopcomputer" : "display")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(d.asleep ? .tertiary : .primary)
                            .frame(width: 44)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(d.name).font(PaglaDesign.heading)
                                if d.primary {
                                    DesignStatusBadge(text: "Primary", color: PaglaDesign.accent)
                                }
                                if d.mirrored {
                                    DesignStatusBadge(
                                        text: d.mirrorSource == 0 ? "Mirror source" : "Mirror follower",
                                        color: PaglaDesign.info
                                    )
                                }
                                if d.asleep {
                                    DesignStatusBadge(text: "Asleep", color: PaglaDesign.muted)
                                }
                            }
                            Text(d.mode?.summary ?? "Mode unavailable")
                                .font(PaglaDesign.small)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if d.mirrorSource == 0 && !d.modes.isEmpty && !d.asleep {
                            Menu("Resolution…") {
                                ForEach(d.modes, id: \.self) { mode in
                                    let scale = Double(mode.pixelsWide) / Double(max(1, mode.width))
                                    Button("\(mode.summary) · \(scale.formatted(.number.precision(.fractionLength(0...2))))×") {
                                        controls.requestMode(mode, on: d)
                                    }.disabled(mode == d.mode)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    DisclosureGroup("Technical details") {
                        LabeledContent("Connection", value: d.active ? "Online · active" : "Online · inactive")
                        if let mode = d.mode {
                            LabeledContent("Logical size", value: "\(mode.width) × \(mode.height) pt")
                            LabeledContent("Physical pixels", value: "\(mode.pixelsWide) × \(mode.pixelsHigh) px")
                        }
                        LabeledContent("Vendor / model", value: String(format: "%04X / %04X", d.hardware.vendor, d.hardware.model))
                        LabeledContent("Serial", value: d.hardware.serial == 0 ? "Unavailable" : String(d.hardware.serial))
                        if d.mirrorSource != 0 {
                            Text("Change resolution on the mirror source.")
                                .foregroundStyle(.secondary)
                        }
                        if !d.builtIn { BrightnessControl(display: d).id(d.hardware) }
                    }.font(PaglaDesign.small)
                }
                .padding(.vertical, 4)
            }
            LabeledContent("Observed layout", value: model.topology)
        }
    }
}
