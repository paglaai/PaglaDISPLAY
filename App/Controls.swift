import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class Controls: NSObject, ObservableObject {
    let monitor: Monitor
    let transaction = DisplayTransaction()
    private let store = ProfileStore()
    private let shortcuts = ShortcutService()
    @Published private(set) var profile = Profile()
    @Published private(set) var presets = PresetLibrary()
    private var presetReadError: String?
    private let recoveryFile = LocalFile<RecoveryState>("recovery.json")
    @Published private(set) var recovery = RecoveryState()
    private var recoveryReadError: String?
    @Published private(set) var conflicts: [Action: String] = [:]
    @Published private(set) var busy = false
    @Published var recording: Action?
    private var panel: NSPanel?
    private var loginTask: Task<Void, Never>?

    init(monitor: Monitor) { self.monitor = monitor }

    func start() {
        do { recovery = try recoveryFile.read() ?? RecoveryState() }
        catch { recoveryReadError = error.localizedDescription; monitor.report("Display protection could not be loaded. \(error.localizedDescription)") }
        transaction.onConfirmed = { [weak self] layout in
            let live = try DisplayService.inventory()
            let observed = try Layout(displays: live, selected: layout.anchor)
            guard layout.matches(observed) else { throw DisplayIssue("Displays changed before the confirmation could be saved.") }
            try self?.saveRecovery { $0.remember(observed, displays: live) }
        }
        do { presets = try PresetLibrary.read() }
        catch { presetReadError = error.localizedDescription; monitor.report("Could not load presets. \(error.localizedDescription)") }
        transaction.onFinish = { [weak self] text in
            guard let self else { return }
            panel?.close()
            panel = nil
            busy = false
            monitor.refresh()
            monitor.record(text)
            monitor.report(text)
        }
        do {
            profile = try store.load()
            conflicts = shortcuts.register(profile.shortcuts)
        } catch {
            for action in Action.allCases { conflicts[action] = "Inactive · saved profile could not be loaded" }
            monitor.report("Profile could not be loaded. \(error.localizedDescription)")
        }
        NotificationCenter.default.addObserver(self, selector: #selector(hotkey(_:)), name: .paglaShortcut, object: nil)
    }

    func stop() {
        loginTask?.cancel()
        if transaction.preview != nil { transaction.revert(reason: "App closing.") }
        shortcuts.stop()
        NotificationCenter.default.removeObserver(self)
    }

    func prepareLoginLayout() {
        guard UserDefaults.standard.bool(forKey: LoginLayout.preferenceKey), loginTask == nil else { return }
        loginTask = Task {
            do {
                let before = try await LoginLayout.stableSnapshot(read: {
                    guard LoginLayout.foregroundSession else {
                        throw DisplayIssue("Waiting for the foreground login session.")
                    }
                    return try DisplayService.inventory()
                })
                guard !busy, LoginLayout.foregroundSession,
                      UserDefaults.standard.bool(forKey: LoginLayout.preferenceKey) else { return }
                if let presetReadError { throw DisplayIssue("Login default unavailable. \(presetReadError)") }
                let preset = presets.preferred(for: before)
                let live = try DisplayService.inventory()
                let desired = try preset?.target(from: before, displays: live) ?? before.recommended(displays: live)
                let name = preset?.name ?? "Detected desktop"
                if desired.matches(before) {
                    monitor.record("Login layout already active: \(name).")
                    return
                }
                NSApp.activate(ignoringOtherApps: true)
                try beginPreview(before, desired, title: name)
            } catch is CancellationError {
                return
            } catch { monitor.report(error.localizedDescription) }
        }
    }

    @objc private func hotkey(_ notification: Notification) {
        guard let raw = notification.object as? String, let action = Action(rawValue: raw), recording == nil else { return }
        if action == .recover {
            if transaction.preview != nil { transaction.revert(reason: "Recovery shortcut pressed."); return }
            guard !busy, LoginLayout.foregroundSession else { return }
            do {
                let (before, desired) = try recoveryPlan(DisplayService.inventory())
                guard !desired.matches(before) else { monitor.report("The confirmed layout is already active."); return }
                loginTask?.cancel()
                NSApp.activate(ignoringOtherApps: true)
                try beginPreview(before, desired, title: action.title)
            } catch { monitor.report(error.localizedDescription) }
            return
        }
        request(action)
    }

    private func saveRecovery(_ edit: (inout RecoveryState) throws -> Void) throws {
        if let recoveryReadError { throw DisplayIssue("Display protection unavailable. \(recoveryReadError)") }
        var next = recovery
        try edit(&next)
        try recoveryFile.write(next)
        recovery = next
    }

    func protect(_ hardware: Hardware?) {
        do {
            guard !busy else { throw DisplayIssue("Finish the current preview before changing protection.") }
            if let hardware {
                let displays = try DisplayService.inventory()
                let layout = try Layout(displays: displays, selected: nil)
                _ = try RecoveryState.desktop(for: hardware, layout: layout, displays: displays)
            }
            try saveRecovery { $0.protectedDisplay = hardware }
        } catch { monitor.report(error.localizedDescription) }
    }

    func rememberCurrent() {
        do {
            guard !busy else { throw DisplayIssue("Finish the preview before saving recovery.") }
            let displays = try DisplayService.inventory()
            let layout = try Layout(displays: displays, selected: nil)
            _ = try recovery.confirmationDesktop(for: layout, displays: displays)
            try saveRecovery { $0.remember(layout, displays: displays) }
            monitor.report("Visible layout saved for keyboard recovery.")
        } catch { monitor.report(error.localizedDescription) }
    }

    private func recoveryPlan(_ displays: [Display]) throws -> (Layout, Layout) {
        let before = try Layout(displays: displays, selected: nil)
        guard let saved = recovery.saved(for: before) else {
            throw DisplayIssue("No confirmed recovery layout for this monitor setup. Save a visible layout in Overview.")
        }
        return (before, try saved.target(from: before, displays: displays))
    }

    func update(_ edit: (inout Profile) throws -> Void) {
        do {
            var next = profile
            try edit(&next)
            try store.save(next)
            let changedBindings = profile.shortcuts != next.shortcuts
            profile = next
            if changedBindings { conflicts = shortcuts.register(next.shortcuts) }
        } catch { monitor.report(error.localizedDescription) }
    }

    func unavailable(_ action: Action) -> String? {
        guard !busy else { return "Finish the current preview first." }
        do {
            if let recoveryReadError { return recoveryReadError }
            if action == .recover {
                let (before, next) = try recoveryPlan(monitor.displays)
                _ = try recovery.confirmationDesktop(for: next, displays: monitor.displays)
                return next.matches(before) ? "Already active" : nil
            }
            let before = try Layout(displays: monitor.displays, selected: profile.selected)
            let next = try before.target(action, displays: monitor.displays, mode: profile.mode, previous: transaction.previous)
            _ = try recovery.confirmationDesktop(for: next, displays: monitor.displays)
            return next.matches(before) ? "Already active" : nil
        } catch { return error.localizedDescription }
    }

    func request(_ action: Action) {
        if action == .recover {
            review(action.title) { try recoveryPlan(DisplayService.inventory()) }
            return
        }
        review(action.title) { try transaction.plan(action, selected: profile.selected, mode: profile.mode) }
    }

    @discardableResult func editPresets(_ edit: (inout PresetLibrary) throws -> Void) -> Bool {
        do {
            if let presetReadError { throw DisplayIssue("Could not read the existing preset library. \(presetReadError)") }
            var next = presets
            try edit(&next)
            try next.write()
            presets = next
            return true
        } catch { monitor.report(error.localizedDescription); return false }
    }

    func presetIssue(_ preset: DisplayPreset, displays: [Display]) -> String? {
        do {
            let before = try Layout(displays: displays, selected: nil)
            let target = try preset.target(from: before, displays: displays)
            _ = try recovery.confirmationDesktop(for: target, displays: displays)
            return target.matches(before) ? "Already active" : nil
        } catch { return error.localizedDescription }
    }

    func requestPreset(_ preset: DisplayPreset) {
        review(preset.name) {
            let displays = try DisplayService.inventory()
            let before = try Layout(displays: displays, selected: nil)
            return (before, try preset.target(from: before, displays: displays))
        }
    }

    func requestRecommendation() {
        review("recommended layout") {
            let displays = try DisplayService.inventory()
            let before = try Layout(displays: displays, selected: nil)
            return (before, try before.recommended(displays: displays))
        }
    }

    func requestMode(_ mode: Mode, on display: Display) {
        review("\(display.name) · \(mode.summary)") {
            let live = try DisplayService.inventory()
            let before = try Layout(displays: live, selected: nil)
            var desired = before
            guard let i = desired.placements.firstIndex(where: { $0.hardware == display.hardware }),
                  desired.placements[i].mirror == nil else { throw DisplayIssue("Select the mirror source to change its mode.") }
            desired.placements[i].mode = mode
            try desired.validateModes(live)
            return (before, desired)
        }
    }

    private func review(_ title: String, plan: () throws -> (Layout, Layout)) {
        guard !busy else { panel?.makeKeyAndOrderFront(nil); return }
        loginTask?.cancel()
        busy = true
        defer { if transaction.preview == nil { busy = false } }
        do {
            let (before, desired) = try plan()
            guard !desired.matches(before) else { monitor.report("This layout is already active."); return }
            let alert = NSAlert()
            alert.messageText = "Preview \(title)?"
            alert.informativeText = "\(desired.placements.count) participating display(s)\n\nKeep the change within 15 seconds or PaglaDISPLAY will try to restore the previous layout. Recovery cannot be guaranteed if macOS hangs."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Preview")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            try beginPreview(before, desired, title: title)
        } catch { monitor.report(error.localizedDescription) }
    }

    private func beginPreview(_ before: Layout, _ desired: Layout, title: String) throws {
        if let recoveryReadError { throw DisplayIssue("Protection settings unavailable. \(recoveryReadError)") }
        let live = try DisplayService.inventory()
        _ = try recovery.confirmationDesktop(for: before, displays: live)
        let desktop = try recovery.confirmationDesktop(for: desired, displays: live)
        try transaction.begin(before: before, desired: desired)
        if let preview = transaction.preview {
            busy = true
            monitor.record("Started 15-second preview: \(title).")
            do {
                let observed = try DisplayService.inventory()
                guard let id = observed.first(where: { $0.hardware == desktop })?.id,
                      let screen = NSScreen.screens.first(where: { $0.displayID == id }) else {
                    throw DisplayIssue("Could not place confirmation on the protected desktop.")
                }
                presentConfirmation(deadline: preview.deadline, screen: screen)
            } catch { transaction.revert(reason: error.localizedDescription) }
        }
    }

    private func presentConfirmation(deadline: ContinuousClock.Instant, screen: NSScreen) {
        let confirmation = Confirmation(deadline: deadline, keep: { [weak self] in self?.transaction.confirm() },
                                        revert: { [weak self] in self?.transaction.revert(reason: "Reverted by user.") })
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 385, height: 165), styleMask: [.titled],
                        backing: .buffered, defer: false)
        p.title = "PaglaDISPLAY"
        p.contentView = NSHostingView(rootView: confirmation)
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.setFrameOrigin(CGPoint(x: screen.visibleFrame.midX - p.frame.width/2, y: screen.visibleFrame.midY - p.frame.height/2))
        panel = p
        p.makeKeyAndOrderFront(nil)
    }

    func editShortcut(_ action: Action) {
        shortcuts.stop()
        recording = action
    }

    func finishRecording() {
        recording = nil
        conflicts = shortcuts.register(profile.shortcuts)
    }

    func importProfile() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.json]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do {
            let imported = try ProfileStore.read(url)
            if let mode = imported.mode {
                guard try DisplayService.inventory().contains(where: { $0.hardware == imported.selected && $0.modes.contains(mode) }) else {
                    throw DisplayIssue("The selected display and requested mode must be available to import this profile.")
                }
            }
            try store.save(imported)
            profile = imported
            conflicts = shortcuts.register(imported.shortcuts)
            monitor.report("Imported preferences for this account. Display and wallpaper actions are ready for manual review.")
        } catch { monitor.report(error.localizedDescription) }
    }

    func exportProfile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "PaglaDISPLAY-profile.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try ProfileStore(file: url).save(profile); monitor.report("Profile exported.") }
        catch { monitor.report(error.localizedDescription) }
    }
}

private struct Confirmation: View {
    let deadline: ContinuousClock.Instant
    let keep, revert: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Is your desktop visible?").font(PaglaDesign.wordmark)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let remaining = max(0, ContinuousClock.now.duration(to: deadline).components.seconds + 1)
                Text("Reverting in \(remaining) seconds").monospacedDigit()
            }
            HStack { Button("Revert now", action: revert); Button("Keep layout", action: keep).buttonStyle(.borderedProminent).tint(PaglaDesign.ink).foregroundStyle(PaglaDesign.paper) }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .font(PaglaDesign.body).foregroundStyle(PaglaDesign.ink).background(PaglaDesign.paper)
    }
}
