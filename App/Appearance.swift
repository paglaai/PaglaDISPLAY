import AppKit
import ImageIO
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum AppearanceService {
    static let screensaverGuidance = "Choose the screen saver in System Settings. Set its start time under Lock Screen. These preferences are applied manually in each account."

    static func checkImage(_ path: String?) throws -> URL {
        guard let path, !path.isEmpty else { throw DisplayIssue("Choose a local wallpaper image first.") }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.isReadableFile(atPath: path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw DisplayIssue("The selected image is missing, unreadable or unsupported. Choose it again in this account.")
        }
        return url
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
        .onChange(of: controls.profile) { results = [] }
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
        .onChange(of: controls.profile) { loadDesired() }
        DesignSection("Account profile") {
            Text("Each account imports its own copy. A wallpaper image must be readable from that account.")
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
