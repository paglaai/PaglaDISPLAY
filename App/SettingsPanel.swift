import SwiftUI

private enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", presets = "Presets", displays = "Displays", shortcuts = "Shortcuts", appearance = "Appearance", safety = "Session Safety"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .presets: "square.stack"
        case .displays: "display.2"
        case .shortcuts: "keyboard"
        case .appearance: "photo.on.rectangle"
        case .safety: "checklist"
        }
    }
}

struct SettingsPanel: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    @State private var page: Page = .overview
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("PaglaDISPLAY")
                    .font(PaglaDesign.wordmark).tracking(-0.44)
                    .padding(.horizontal, 12).padding(.vertical, 24)
                ForEach(Page.allCases) { item in
                    Button {
                        page = item
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.symbol).frame(width: 24).accessibilityHidden(true)
                            Text(item.rawValue)
                        }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(page == item ? PaglaDesign.ink.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .leading) {
                        if page == item { Capsule().fill(PaglaDesign.accent).frame(width: 2, height: 16) }
                    }
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                }
                Spacer()
                Text("v\(PaglaDesign.appVersion)")
                    .font(PaglaDesign.caption).foregroundStyle(PaglaDesign.muted).padding(12)
            }
            .padding(.horizontal, 8).frame(width: 184).background(PaglaDesign.surface)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(page.rawValue).font(PaglaDesign.title).tracking(-0.72).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if page == .displays || page == .safety || page == .overview {
                        Button { model.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                            .help("Refresh display inventory").accessibilityLabel("Refresh display inventory")
                    }
                }.padding(.horizontal, 24).padding(.vertical, 16)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        switch page {
                    case .overview: PreflightView(model: model, controls: controls, openDisplays: { page = .displays }, openAppearance: { page = .appearance })
                    case .presets: PresetSettings(controls: controls, model: model)
                    case .displays:
                        DisplayInventory(model: model, controls: controls)
                        DisplayProfiles(model: model, controls: controls)
                        Button("Open System Settings…") { AppearanceService.settings(monitor: model) }
                        Text("Preview changes on the working desktop. Save a confirmed layout in Presets.")
                            .font(PaglaDesign.small).foregroundStyle(PaglaDesign.muted)
                    case .shortcuts: ShortcutSettings(controls: controls)
                    case .appearance: AppearanceSettings(model: model, controls: controls)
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
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
                }.id(page).disabled(controls.busy)
                if let message = model.message {
                    Divider()
                    HStack(alignment: .firstTextBaseline) {
                        Text(message).font(PaglaDesign.small).textSelection(.enabled)
                        Spacer()
                        Button { model.message = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).accessibilityLabel("Dismiss message")
                    }.padding(12)
                }
            }
        }
        .font(PaglaDesign.body)
        .foregroundStyle(PaglaDesign.ink)
        .background(PaglaDesign.paper)
        .frame(minWidth: 736, idealWidth: 832, maxWidth: 928, minHeight: 432, idealHeight: 592, maxHeight: 736)
    }
}

private struct DisplayInventory: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    var body: some View {
        DesignSection("Connected displays") {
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
                            HStack(spacing: 8) {
                                Circle().fill(PaglaDesign.accent).frame(width: 8, height: 8)
                                Text("Primary").font(PaglaDesign.small)
                            }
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
