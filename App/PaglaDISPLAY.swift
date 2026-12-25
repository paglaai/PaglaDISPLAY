import SwiftUI
import ServiceManagement

@main
enum EntryPoint {
    @MainActor static func main() {
        if Array(CommandLine.arguments.dropFirst()) == ["--preflight"] {
            _ = NSApplication.shared
            let host = MachineInventory.scan()
            let monitor = Monitor()
            monitor.refresh()
            print("Hardware:", host.model, host.processor)
            print("Visible local accounts:", host.accounts.count, "· Identified input products:", host.inputDevices.count)
            for note in host.notes { print(note) }
            for warning in SharedLaunchAgent.audit().warnings { print("LaunchAgent:", warning) }
            for finding in LegacyHDMIDetector.scan() { print("HDMI:", finding.hint) }
            let dupFonts = FontDuplicateChecker.scan()
            if !dupFonts.isEmpty {
                let sample = dupFonts.prefix(5).map(\.filename).joined(separator: ", ")
                print("Duplicate fonts:", dupFonts.count, "stale user duplicate(s):", sample)
            }
            print(monitor.diagnosticText())
            print("Recommendation:", monitor.recommendation)
            return
        }
        if Array(CommandLine.arguments.dropFirst()) == ["--login-layout-status"] {
            if let note = LoginLayout.migrateLegacyPreferenceIfNeeded() {
                print("Migration:", note)
            }
            let audit = SharedLaunchAgent.audit()
            let status = audit.loginItemStatus
            print("Login item:", status == .enabled ? "enabled" : status == .requiresApproval ? "awaiting approval" : "unavailable (\(status.rawValue))")
            print("Global LaunchAgent:", audit.globalPlistPresent ? "present" : "absent")
            print("User LaunchAgent:", audit.userPlistPresent ? "present" : "absent")
            for warning in audit.warnings { print("Warning:", warning) }
            print("Default login layout:", UserDefaults.standard.bool(forKey: LoginLayout.preferenceKey) ? "on" : "off")
            print("Headless safe mode:", LoginLayout.headlessSafeModeEnabled ? "on" : "off")
            do {
                _ = NSApplication.shared
                let displays = try DisplayService.inventory()
                let current = try Layout(displays: displays, selected: nil)
                let saved = try PresetLibrary.read().preferred(for: current)
                let desired = try saved?.target(from: current, displays: displays) ?? current.recommended(
                    displays: displays,
                    builtInMarkedUnusable: DisplayService.builtInMarkedUnusable,
                    headlessSafeMode: LoginLayout.headlessSafeModeEnabled
                )
                print("Detected login target:", saved?.name ?? "Detected desktop")
                print("Current layout matches:", current.matches(desired))
            } catch { print("Display inventory:", error.localizedDescription) }
            return
        }
        // The installer can register the installed bundle without starting a second menu-bar
        // instance, taking hotkeys, or touching the current desktop.
        if Array(CommandLine.arguments.dropFirst()) == ["--enable-login-layout"] {
            do {
                let status = try LoginLayout.enable()
                print(status == .enabled ? "Login layout enabled for this account." : "Login layout awaits approval in Login Items.")
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
            return
        }
        PaglaDisplayApp.main()
    }
}

struct PaglaDisplayApp: App {
    init() { PaglaDesign.registerFonts() }
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate

    private var menuBarSymbol: String {
        if delegate.model.blindState.isBlind { return "eye.slash" }
        if delegate.model.displays.contains(where: \.mirrored) { return "rectangle.on.rectangle" }
        return "display.2"
    }

    var body: some Scene {
        MenuBarExtra("PaglaDISPLAY", systemImage: menuBarSymbol) {
            StatusMenu(model: delegate.model, controls: delegate.controls)
        }
        .menuBarExtraStyle(.window)
        Settings {
            SettingsPanel(model: delegate.model, controls: delegate.controls)
        }
        .windowToolbarStyle(.unified)
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    let model = Monitor()
    lazy var controls = Controls(monitor: model)
    private var loginLaunch = false
    func applicationWillFinishLaunching(_ notification: Notification) {
        loginLaunch = LoginLayout.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let realSession = NSClassFromString("XCTestCase") == nil
        model.start(recordSession: realSession)
        if realSession {
            if let migrationNote = LoginLayout.migrateLegacyPreferenceIfNeeded() {
                model.record(migrationNote)
            }
            controls.start()
            if loginLaunch || LoginLayout.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent) {
                controls.prepareLoginLayout()
            }
        }
    }
    func applicationWillTerminate(_ notification: Notification) { controls.stop(); model.stop() }
}

struct StatusMenu: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @State private var appearance = SystemControl.currentAppearance()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if model.blindState.isBlind {
                DesignWarning(text: model.blindState.reason)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PaglaDesign.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            displaysList
            Divider()
            quickControls
            Divider()
            workspaceRow
            if !controls.airPlayLibrary.targets.isEmpty || (model.reconnected && !controls.presets.items.isEmpty) {
                Divider()
                HStack(spacing: 8) {
                    if !controls.airPlayLibrary.targets.isEmpty {
                        Menu {
                            ForEach(controls.airPlayLibrary.targets) { target in
                                Button(target.name) {
                                    dismiss()
                                    Task { await controls.connectAirPlayTarget(named: target.name) }
                                }
                            }
                        } label: {
                            Label("AirPlay", systemImage: "airplayvideo")
                        }
                    }
                    if model.reconnected && !controls.presets.items.isEmpty {
                        Menu {
                            ReconnectRows(model: model, controls: controls)
                        } label: {
                            Label("Presets", systemImage: "square.stack")
                        }
                    }
                }
                .controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 4) {
                PresentationMenu(report: model.report)
            }
            .font(PaglaDesign.small)
            .controlSize(.small)
            if let error = model.readError {
                DesignWarning(text: error)
            } else if let message = model.message {
                Text(message)
                    .font(PaglaDesign.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 344)
        .font(PaglaDesign.body)
        .onAppear { appearance = SystemControl.currentAppearance() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("PaglaDISPLAY")
                .font(PaglaDesign.heading)
            Spacer()
            DesignStatusBadge(
                text: model.blindState.isBlind
                    ? "Blind"
                    : "\(model.displays.activeDisplays.count) active",
                color: model.blindState.isBlind ? PaglaDesign.warning : PaglaDesign.success
            )
            Button {
                model.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("Refresh displays (⌘R)")
            .accessibilityLabel("Refresh displays")
        }
    }

    private var displaysList: some View {
        VStack(spacing: 6) {
            ForEach(model.displays) { display in
                HStack(spacing: 10) {
                    Image(systemName: display.builtIn ? "laptopcomputer" : "display")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(display.asleep ? .tertiary : .primary)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(display.name)
                                .font(PaglaDesign.small.weight(.medium))
                                .lineLimit(1)
                            if display.primary {
                                DesignStatusBadge(text: "Primary", color: PaglaDesign.accent)
                            } else if display.mirrorSource != 0 {
                                DesignStatusBadge(text: "Mirror", color: PaglaDesign.info)
                            } else if display.asleep {
                                DesignStatusBadge(text: "Asleep", color: PaglaDesign.muted)
                            }
                        }
                        Text(display.mode?.summary ?? "Mode unavailable")
                            .font(PaglaDesign.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if model.displays.isEmpty {
                Text("No online displays detected.")
                    .font(PaglaDesign.small)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var quickControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $controls.headlessSafeMode) {
                Text("Headless safe mode")
                    .font(PaglaDesign.small)
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                actionButton(.preferred, label: "Set Primary", symbol: "star")
                actionButton(.mirror, label: "Mirror", symbol: "rectangle.on.rectangle")
                actionButton(.recover, label: "Recover", symbol: "arrow.uturn.backward.circle")
                actionButton(.restore, label: "Undo", symbol: "arrow.uturn.backward")
            }
        }
    }

    private func actionButton(_ action: Action, label: String, symbol: String) -> some View {
        let disabledReason = controls.unavailable(action)
        return Button {
            dismiss()
            controls.request(action)
        } label: {
            Label(label, systemImage: symbol)
                .font(PaglaDesign.caption.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(disabledReason != nil)
        .help(disabledReason ?? action.title)
    }

    private var workspaceRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    do {
                        let report = try WorkspaceManager.gatherOffScreenWindows(
                            promptIfNeeded: true,
                            builtInMarkedUnusable: controls.builtInMarkedUnusable
                        )
                        model.report(report.message)
                    } catch { model.report(error.localizedDescription) }
                } label: {
                    Label("Gather", systemImage: "macwindow.on.rectangle")
                        .font(PaglaDesign.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
                Button("Left") { tileWindow(.leftHalf) }
                    .controlSize(.small)
                Button("Right") { tileWindow(.rightHalf) }
                    .controlSize(.small)
                Button("Full") { tileWindow(.fullScreen) }
                    .controlSize(.small)
            }
            Picker("Appearance", selection: Binding(
                get: { appearance },
                set: { next in
                    appearance = next
                    setTheme(next)
                }
            )) {
                ForEach(SystemAppearancePreference.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
        }
    }

    private var footer: some View {
        HStack {
            Button {
                dismiss()
                NSApp.activate()
                openSettings()
            } label: {
                Label("Settings…", systemImage: "gearshape")
                    .font(PaglaDesign.small)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(",", modifiers: .command)
            Spacer()
            Button {
                NSApp.terminate(nil)
            } label: {
                Text("Quit")
                    .font(PaglaDesign.small)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("q", modifiers: .command)
        }
    }

    private func tileWindow(_ layout: WorkspaceTileLayout) {
        do {
            let report = try WorkspaceManager.tileFrontmostWindow(layout, promptIfNeeded: true, builtInMarkedUnusable: controls.builtInMarkedUnusable)
            model.report(report.message)
        } catch { model.report(error.localizedDescription) }
    }

    private func setTheme(_ preference: SystemAppearancePreference) {
        let result = SystemControl.applyAppearance(preference)
        if !result.succeeded {
            appearance = SystemControl.currentAppearance()
            model.report(result.message)
        }
    }
}
