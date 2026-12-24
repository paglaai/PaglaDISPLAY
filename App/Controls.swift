import SwiftUI

@MainActor
final class Controls: NSObject, ObservableObject {
    let monitor: Monitor
    let transaction: DisplayTransaction
    let store = ProfileStore()
    let airPlayStore = AirPlayTargetStore()
    let sharedProfileStore = SharedProfileStore()
    let shortcuts = ShortcutService()
    @Published var profile = Profile()
    @Published private(set) var presets = PresetLibrary()
    @Published var airPlayLibrary = AirPlayTargetLibrary()
    @Published var sharedAccountReport: SharedProfileApplyReport?
    @Published var vncStatus: VNCReadinessStatus?
    private(set) var presetReadError: String?
    let recoveryFile = LocalFile<RecoveryState>("recovery.json")
    @Published var recovery = RecoveryState()
    private(set) var recoveryReadError: String?
    @Published var conflicts: [Action: String] = [:]
    @Published var busy = false
    @Published var recording: Action?
    @Published var builtInMarkedUnusable: Bool = DisplayService.builtInMarkedUnusable {
        didSet {
            DisplayService.builtInMarkedUnusable = builtInMarkedUnusable
            monitor.refreshBlindState()
            if headlessSafeMode { headlessSafeState.reset() }
        }
    }
    @Published var headlessSafeMode: Bool = LoginLayout.headlessSafeModeEnabled {
        didSet {
            guard NSClassFromString("XCTestCase") == nil else { return }
            LoginLayout.headlessSafeModeEnabled = headlessSafeMode
            if headlessSafeMode {
                headlessSafeState.reset()
                enforceHeadlessSafeMode()
            }
        }
    }
    var panel: NSPanel?
    var loginTask: Task<Void, Never>?
    var loginTaskID: UUID?
    var headlessSafeState = HeadlessSafeState()

    init(monitor: Monitor, transaction: DisplayTransaction = DisplayTransaction()) {
        self.monitor = monitor
        self.transaction = transaction
    }

    func cancelLoginTask() {
        loginTask?.cancel()
        loginTask = nil
        loginTaskID = nil
    }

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
        do { airPlayLibrary = try airPlayStore.load() }
        catch { monitor.report("Could not load wireless targets. \(error.localizedDescription)") }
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
        monitor.onSessionResumed = { [weak self] in
            guard let self else { return }
            headlessSafeState.reset()
            applySharedAccountProfile(automatic: true)
        }
        monitor.onDisplaysSettled = { [weak self] in
            self?.enforceHeadlessSafeMode()
        }
        applySharedAccountProfile(automatic: true)
        enforceHeadlessSafeMode()
    }

    func stop() {
        cancelLoginTask()
        if transaction.preview != nil { transaction.revert(reason: "App closing.") }
        shortcuts.stop()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func hotkey(_ notification: Notification) {
        guard let raw = notification.object as? String, let action = Action(rawValue: raw), recording == nil else { return }
        if action == .recover {
            if transaction.preview != nil { transaction.revert(reason: "Recovery shortcut pressed."); return }
            guard !busy, LoginLayout.foregroundSession else { return }
            do {
                let (before, desired) = try recoveryPlan(DisplayService.inventory())
                guard !desired.matches(before) else { monitor.report("The confirmed layout is already active."); return }
                cancelLoginTask()
                NSApp.activate()
                try beginPreview(before, desired, title: action.title)
            } catch { monitor.report(error.localizedDescription) }
            return
        }
        request(action)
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

    func editShortcut(_ action: Action) {
        shortcuts.stop()
        recording = action
    }

    func finishRecording() {
        recording = nil
        conflicts = shortcuts.register(profile.shortcuts)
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
}

struct Confirmation: View {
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
