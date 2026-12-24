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
    var body: some Scene {
        MenuBarExtra("PaglaDISPLAY", systemImage: "display.2") {
            StatusMenu(model: delegate.model, controls: delegate.controls)
        }
        Settings { SettingsPanel(model: delegate.model, controls: delegate.controls) }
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
    var body: some View {
        Text("\(model.displays.activeDisplays.count) active · \(model.displays.count) online")
        if model.blindState.isBlind {
            Text("Blind baseline: \(model.blindState.reason)")
        }
        ForEach(model.displays) { display in
            Text("\(display.name)\(display.primary ? " · Primary" : "")")
            Text("\(display.mode?.summary ?? "Mode unavailable") · Mirror \(display.mirrored ? "on" : "off")")
        }
        if let date = model.changed { Text("Last observed \(date.formatted(date: .omitted, time: .standard))") }
        if let error = model.readError { Text(error) }
        if let message = model.message { Text(message) }
        Divider()
        Toggle("Headless safe mode (auto-mirror)", isOn: $controls.headlessSafeMode)
        PresentationMenu(report: model.report)
        Menu("Workspace & Appearance") {
            Button("Gather off-screen windows") {
                do {
                    let report = try WorkspaceManager.gatherOffScreenWindows(promptIfNeeded: true, builtInMarkedUnusable: controls.builtInMarkedUnusable)
                    model.report(report.message)
                } catch { model.report(error.localizedDescription) }
            }
            Button("Tile front window Left") { tileWindow(.leftHalf) }
            Button("Tile front window Right") { tileWindow(.rightHalf) }
            Button("Tile front window Full") { tileWindow(.fullScreen) }
            Divider()
            Button("Appearance: Light") { setTheme(.light) }
            Button("Appearance: Dark") { setTheme(.dark) }
            Button("Appearance: Auto") { setTheme(.system) }
        }
        if !controls.airPlayLibrary.targets.isEmpty {
            Menu("Connect Wireless / AirPlay") {
                ForEach(controls.airPlayLibrary.targets) { target in
                    Button(target.name) {
                        Task { await controls.connectAirPlayTarget(named: target.name) }
                    }
                }
            }
        }
        if model.reconnected && !controls.presets.items.isEmpty {
            Menu("Presets after reconnect") { ReconnectRows(model: model, controls: controls) }
        }
        ForEach(Action.allCases) { action in
            Button(action.title) { controls.request(action) }.disabled(controls.unavailable(action) != nil)
        }
        Divider()
        Button("Settings…") { NSApp.activate(); openSettings() }
        Button("Refresh", action: model.refresh)
        Divider()
        Button("Quit PaglaDISPLAY") { NSApp.terminate(nil) }
    }

    private func tileWindow(_ layout: WorkspaceTileLayout) {
        do {
            let report = try WorkspaceManager.tileFrontmostWindow(layout, promptIfNeeded: true, builtInMarkedUnusable: controls.builtInMarkedUnusable)
            model.report(report.message)
        } catch { model.report(error.localizedDescription) }
    }

    private func setTheme(_ preference: SystemAppearancePreference) {
        let result = SystemControl.applyAppearance(preference)
        if !result.succeeded { model.report(result.message) }
    }
}
