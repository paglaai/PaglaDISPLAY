import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum AppearanceService {
    static let screensaverGuidance = "Choose the screen saver in System Settings. Set its start time under Lock Screen. These preferences are applied manually in each account."

    static func checkImage(_ path: String?) throws -> URL {
        guard let path, !path.isEmpty else { throw DisplayIssue("Choose a local wallpaper image first.") }
        return try SharedProfileStore.validateWallpaperImage(at: path)
    }

    @MainActor static func apply(profile: Profile) throws -> [String] {
        let image = try checkImage(profile.wallpaperPath)
        let displays = try DisplayService.inventory().activeDisplays.filter {
            profile.wallpaperTarget == nil || profile.wallpaperTarget == $0.hardware
        }
        guard !displays.isEmpty else { throw DisplayIssue("No active display matches the wallpaper target.") }
        return displays.map { d in
            guard let screen = NSScreen.screens.first(where: { $0.displayID == d.id }) else {
                return "\(d.name) · no independent desktop available"
            }
            do {
                let workspace = NSWorkspace.shared
                try workspace.setDesktopImageURL(image, for: screen, options: workspace.desktopImageOptions(for: screen) ?? [:])
                let actual = workspace.desktopImageURL(for: screen)?.resolvingSymlinksInPath().standardizedFileURL
                let verified = actual == image.resolvingSymlinksInPath().standardizedFileURL
                return "\(d.name) · \(verified ? "verified" : "requested, verification pending")"
            } catch { return "\(d.name) · \(error.localizedDescription)" }
        }
    }

    @MainActor static func settings(monitor: Monitor) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") else {
            monitor.report("System Settings could not be located.")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            if let error { Task { @MainActor in monitor.report(error.localizedDescription) } }
        }
    }
}

struct AppearanceSettings: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    @State private var results: [String] = []
    @State private var saver = ""
    @State private var idle = ""
    var body: some View {
        DesignSection("Desktop wallpaper") {
            LabeledContent {
                Button("Choose image…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.image]
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    controls.update { _ = try AppearanceService.checkImage(url.path); $0.wallpaperPath = url.path }
                }
            } label: {
                Text(controls.profile.wallpaperPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "No image selected")
            }
            Picker("Apply to", selection: Binding(get: { controls.profile.wallpaperTarget }, set: { target in
                controls.update { $0.wallpaperTarget = target }
            })) {
                Text("All active displays").tag(Hardware?.none)
                ForEach(model.displays.activeDisplays) { Text($0.name).tag(Optional($0.hardware)) }
                if let target = controls.profile.wallpaperTarget, !model.displays.activeDisplays.contains(where: { $0.hardware == target }) {
                    Text("Saved display · unavailable").tag(Optional(target))
                }
            }
            Button("Apply wallpaper in this account") {
                do { results = try AppearanceService.apply(profile: controls.profile) }
                catch { results = [error.localizedDescription] }
                model.record("Wallpaper application reviewed for the current account.")
            }.disabled(controls.profile.wallpaperPath == nil)
            ForEach(results.indices, id: \.self) { Text(results[$0]).font(PaglaDesign.small) }
        }
        .onChange(of: controls.profile) { _, _ in results = [] }
        DesignSection("Screen saver · manual setup") {
            LabeledContent("Desired screen saver") {
                TextField("Desired screen saver", text: $saver, prompt: Text("Name")).labelsHidden().frame(maxWidth: 240)
            }
            LabeledContent("Start after (minutes)") {
                TextField("Start after (minutes)", text: $idle, prompt: Text("Unspecified")).labelsHidden().frame(maxWidth: 240)
            }
            Button("Save preference to profile") {
                controls.update {
                    let minutes = idle.isEmpty ? nil : Int(idle)
                    guard idle.isEmpty || minutes != nil else { throw DisplayIssue("Enter minutes from 1 to 1440.") }
                    $0.screensaver = saver
                    $0.idleMinutes = minutes
                }
            }
            Text(AppearanceService.screensaverGuidance).font(PaglaDesign.small).foregroundStyle(PaglaDesign.muted)
            Button("Open System Settings…") { AppearanceService.settings(monitor: model) }
        }
        .onAppear(perform: loadDesired)
        .onChange(of: controls.profile) { _, _ in loadDesired() }
        DesignSection("Account profile") {
            Text("The selected account profile is imported into this desktop session; appearance and wallpaper apply here, not to a different logged-in account.")
            HStack { Button("Import JSON…", action: controls.importProfile); Button("Export JSON…", action: controls.exportProfile) }
        }
        LoginItemSettings(model: model)
    }
    private func loadDesired() {
        saver = controls.profile.screensaver
        idle = controls.profile.idleMinutes.map(String.init) ?? ""
    }
}

private struct LoginItemSettings: View {
    @ObservedObject var model: Monitor
    @State private var status = SMAppService.mainApp.status
    @State private var changing = false
    @AppStorage(LoginLayout.preferenceKey) private var useLoginLayout = false
    var body: some View {
        DesignSection("Start at login") {
            LabeledContent("This account", value: label)
            if status == .requiresApproval {
                Button("Review Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            }
            Button(status == .enabled || status == .requiresApproval ? "Remove login item" : "Add PaglaDISPLAY to Login Items…") {
                changing = true
                Task { @MainActor in
                    defer { status = SMAppService.mainApp.status; changing = false }
                    do {
                        if status == .enabled || status == .requiresApproval { try await SMAppService.mainApp.unregister() }
                        else { try SMAppService.mainApp.register() }
                    } catch { model.report(error.localizedDescription) }
                }
            }.disabled(changing)
            Toggle("Use the default layout for these displays at login", isOn: $useLoginLayout)
                .disabled(status != .enabled && status != .requiresApproval)
            Text("A matching saved default takes priority over the hardware recommendation. Confirm a changed layout on the visible desktop within 15 seconds. Manual launches only inspect display status.").font(PaglaDesign.small).foregroundStyle(PaglaDesign.muted)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in status = SMAppService.mainApp.status }
    }
    var label: String {
        switch status {
        case .enabled: "Enabled"
        case .requiresApproval: "Awaiting approval in System Settings"
        case .notRegistered: "Off"
        case .notFound: "Service unavailable"
        @unknown default: "Unknown"
        }
    }
}

struct WorkspaceSettings: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    @State private var appearance = SystemControl.currentAppearance()
    @State private var appearanceResult: SystemAppearanceResult?
    @State private var workspaceNote: String?
    @State private var accessibilityTrusted = WorkspaceManager.isAccessibilityTrusted(prompt: false)

    var body: some View {
        DesignSection("Window rescue & split tiling") {
            LabeledContent("Accessibility control") {
                HStack(spacing: 8) {
                    DesignStatusBadge(
                        text: accessibilityTrusted ? "Granted" : "Permission required",
                        color: accessibilityTrusted ? PaglaDesign.success : PaglaDesign.warning
                    )
                    Button("Accessibility Privacy…") {
                        _ = SystemControl.openAccessibilityPrivacySettings()
                    }
                }
            }
            HStack(spacing: 10) {
                Button("Gather off-screen windows") {
                    runWorkspaceAction {
                        try WorkspaceManager.gatherOffScreenWindows(
                            promptIfNeeded: true,
                            builtInMarkedUnusable: controls.builtInMarkedUnusable
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(PaglaDesign.accent)
            }
            Text("Moves stray windows back onto the visible screen, or tiles the frontmost active app window.")
                .font(PaglaDesign.small)
                .foregroundStyle(PaglaDesign.muted)
            HStack(spacing: 8) {
                Button("Left Half") {
                    tile(.leftHalf)
                }
                Button("Right Half") {
                    tile(.rightHalf)
                }
                Button("Full Screen") {
                    tile(.fullScreen)
                }
                Button("Center") {
                    tile(.center)
                }
                Button("Side-by-Side") {
                    runWorkspaceAction {
                        try WorkspaceManager.tileSideBySide(
                            promptIfNeeded: true,
                            builtInMarkedUnusable: controls.builtInMarkedUnusable
                        )
                    }
                }
            }
            if let workspaceNote {
                Text(workspaceNote)
                    .font(PaglaDesign.small)
                    .foregroundStyle(PaglaDesign.muted)
                    .textSelection(.enabled)
            }
        }

        DesignSection("System appearance") {
            Picker("System theme", selection: Binding(
                get: { appearance },
                set: { next in
                    appearance = next
                    let result = SystemControl.applyAppearance(next)
                    appearanceResult = result
                    model.record("System appearance changed to \(next.title): succeeded=\(result.succeeded).")
                    if !result.succeeded {
                        appearance = SystemControl.currentAppearance()
                        model.report(result.message)
                    }
                }
            )) {
                ForEach(SystemAppearancePreference.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            if let result = appearanceResult {
                if result.succeeded {
                    Text(result.message).font(PaglaDesign.small).foregroundStyle(PaglaDesign.muted)
                } else {
                    DesignWarning(text: result.message)
                    if result.permissionDenied {
                        Button("Open Automation Privacy…") {
                            _ = SystemControl.openAutomationPrivacySettings()
                        }
                    }
                }
            }
            Button("Open macOS Appearance Settings…") {
                _ = SystemControl.openAppearanceSettings()
            }
        }

        DesignSection("Zoom & display scaling") {
            let candidates = model.displays.filter { !$0.asleep && ($0.active || $0.mirrored) && $0.mirrorSource == 0 }
            if candidates.isEmpty {
                Text("No active primary or mirror-source display available for mode scaling.")
                    .font(PaglaDesign.small)
                    .foregroundStyle(PaglaDesign.muted)
            } else {
                ForEach(candidates) { d in
                    LabeledContent {
                        Menu(d.mode?.summary ?? "Choose mode…") {
                            ForEach(d.modes, id: \.self) { mode in
                                let scale = Double(mode.pixelsWide) / Double(max(1, mode.width))
                                Button("\(mode.summary) · \(scale.formatted(.number.precision(.fractionLength(0...2))))×") {
                                    controls.requestMode(mode, on: d)
                                }
                                .disabled(mode == d.mode)
                            }
                        }
                        .disabled(d.modes.isEmpty || controls.busy)
                    } label: {
                        Text(d.name)
                        if d.primary { Text("Primary scaling target").font(PaglaDesign.caption).foregroundStyle(PaglaDesign.muted) }
                    }
                }
            }
            HStack {
                Button("Open macOS Zoom Settings…") {
                    _ = SystemControl.openZoomSettings()
                }
                Button("Open macOS Displays Settings…") {
                    _ = SystemControl.openDisplaySettings()
                }
            }
        }
        .onAppear {
            appearance = SystemControl.currentAppearance()
            accessibilityTrusted = WorkspaceManager.isAccessibilityTrusted(prompt: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appearance = SystemControl.currentAppearance()
            accessibilityTrusted = WorkspaceManager.isAccessibilityTrusted(prompt: false)
        }
    }

    private func tile(_ layout: WorkspaceTileLayout) {
        runWorkspaceAction {
            try WorkspaceManager.tileFrontmostWindow(
                layout,
                promptIfNeeded: true,
                builtInMarkedUnusable: controls.builtInMarkedUnusable
            )
        }
    }

    private func runWorkspaceAction(_ work: () throws -> WorkspaceOperationReport) {
        accessibilityTrusted = WorkspaceManager.isAccessibilityTrusted(prompt: false)
        do {
            let report = try work()
            workspaceNote = report.message
            model.record(report.message)
        } catch {
            workspaceNote = error.localizedDescription
            model.report(error.localizedDescription)
        }
    }
}
