import SwiftUI

struct HeadlessSafeSignature: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let hardware: Hardware
        let mirror: Hardware?
        let mode: Mode
        let origin: CGPoint
    }

    let anchor: Hardware
    let entries: [Entry]

    init(_ layout: Layout) {
        self.anchor = layout.anchor
        self.entries = layout.placements
            .map { Entry(hardware: $0.hardware, mirror: $0.mirror, mode: $0.mode, origin: $0.origin) }
            .sorted { $0.hardware.sortKey < $1.hardware.sortKey }
    }
}

struct HeadlessSafeState: Sendable {
    static let maxFailuresPerSignature = 3

    private(set) var lastSafeSignature: HeadlessSafeSignature?
    private(set) var lastAttemptedSignature: HeadlessSafeSignature?
    private(set) var consecutiveFailures = 0
    private(set) var nextRetryAfter: ContinuousClock.Instant?

    mutating func reset() {
        lastSafeSignature = nil
        lastAttemptedSignature = nil
        consecutiveFailures = 0
        nextRetryAfter = nil
    }

    func shouldEvaluate(observed: HeadlessSafeSignature, now: ContinuousClock.Instant) -> Bool {
        if observed == lastSafeSignature { return false }
        if observed == lastAttemptedSignature {
            if consecutiveFailures >= Self.maxFailuresPerSignature { return false }
            if let nextRetryAfter, now < nextRetryAfter { return false }
        }
        return true
    }

    mutating func recordSafe(_ signature: HeadlessSafeSignature) {
        lastSafeSignature = signature
        lastAttemptedSignature = nil
        consecutiveFailures = 0
        nextRetryAfter = nil
    }

    mutating func recordFailure(for observed: HeadlessSafeSignature, now: ContinuousClock.Instant) {
        if lastAttemptedSignature == observed {
            consecutiveFailures += 1
        } else {
            lastAttemptedSignature = observed
            consecutiveFailures = 1
        }
        let backoffSeconds = min(60, 2 << min(consecutiveFailures, 5))
        nextRetryAfter = now.advanced(by: .seconds(backoffSeconds))
    }
}

extension Controls {
    func enforceHeadlessSafeMode() {
        // Never mutate the host's live Quartz display configuration while running unit tests.
        guard NSClassFromString("XCTestCase") == nil else { return }
        enforceHeadlessSafeMode(
            inventory: DisplayService.inventory,
            apply: { desired, before in try self.transaction.applyDirectly(desired, from: before) },
            foregroundCheck: { LoginLayout.foregroundSession },
            now: { .now }
        )
    }

    func enforceHeadlessSafeMode(
        inventory: () throws -> [Display],
        apply: (Layout, Layout) throws -> Void,
        foregroundCheck: () -> Bool,
        now: () -> ContinuousClock.Instant
    ) {
        guard headlessSafeMode, !busy, transaction.preview == nil, foregroundCheck() else { return }
        let timestamp = now()
        var observedSignature: HeadlessSafeSignature?
        do {
            let live = try inventory()
            let before = try Layout(displays: live, selected: nil)
            let observed = HeadlessSafeSignature(before)
            observedSignature = observed
            guard headlessSafeState.shouldEvaluate(observed: observed, now: timestamp) else { return }
            guard let desired = try Layout.headlessMirror(
                displays: live,
                preferredDisplay: profile.selected,
                preferredMode: profile.mode
            ) else {
                headlessSafeState.recordSafe(observed)
                return
            }
            try apply(desired, before)
            let updatedLive = (try? inventory()) ?? live
            let updatedLayout = (try? Layout(displays: updatedLive, selected: nil)) ?? desired
            headlessSafeState.recordSafe(HeadlessSafeSignature(updatedLayout))
            let targetName = updatedLive.first(where: { $0.hardware == desired.anchor })?.name ?? "external display"
            monitor.refresh()
            monitor.record("Headless safe mode mirrored built-in screen to \(targetName).")
            monitor.report("Headless safe mode: mirrored to \(targetName).")
        } catch {
            if let observedSignature {
                headlessSafeState.recordFailure(for: observedSignature, now: timestamp)
                if headlessSafeState.consecutiveFailures >= HeadlessSafeState.maxFailuresPerSignature {
                    monitor.record("Headless safe mode paused after \(HeadlessSafeState.maxFailuresPerSignature) failed attempts for this topology.")
                    return
                }
            }
            monitor.record("Headless safe mode skipped: \(error.localizedDescription)")
        }
    }

    func prepareLoginLayout() {
        prepareLoginLayout(
            stableSnapshot: {
                try await LoginLayout.stableSnapshot(read: {
                    guard LoginLayout.foregroundSession else {
                        throw DisplayIssue("Waiting for the foreground login session.")
                    }
                    return try DisplayService.inventory()
                })
            },
            inventory: DisplayService.inventory
        )
    }

    func prepareLoginLayout(
        stableSnapshot: @escaping @MainActor () async throws -> Layout,
        inventory: @escaping @MainActor () throws -> [Display]
    ) {
        guard UserDefaults.standard.bool(forKey: LoginLayout.preferenceKey), loginTask == nil else { return }
        let taskID = UUID()
        loginTaskID = taskID
        loginTask = Task { [weak self] in
            defer {
                if let self, self.loginTaskID == taskID {
                    self.loginTask = nil
                    self.loginTaskID = nil
                }
            }
            do {
                let before = try await stableSnapshot()
                guard let self,
                      !Task.isCancelled,
                      !self.busy,
                      LoginLayout.foregroundSession,
                      UserDefaults.standard.bool(forKey: LoginLayout.preferenceKey) else { return }
                if let presetReadError = self.presetReadError { throw DisplayIssue("Login default unavailable. \(presetReadError)") }
                let sharedProfile = try? self.sharedProfileStore.load(username: NSUserName())
                let sharedPreset = sharedProfile?.presetName.flatMap { name in
                    self.presets.items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                }
                let preset = self.presets.preferred(for: before) ?? sharedPreset
                let live = try inventory()
                guard !DisplayService.blindState(displays: live, builtInMarkedUnusable: self.builtInMarkedUnusable).isBlind else {
                    self.monitor.record("Login layout preview skipped in blind display state.")
                    return
                }
                let desired: Layout
                if let preset {
                    desired = try preset.target(from: before, displays: live)
                } else if let sharedProfile,
                          let preferredDisplay = sharedProfile.preferredDisplay,
                          let targetDisplay = live.first(where: { $0.hardware == preferredDisplay && !$0.asleep && ($0.active || $0.mirrored) }) {
                    let anchored = try Layout(displays: live, selected: targetDisplay.hardware)
                    desired = try anchored.target(.preferred, displays: live, mode: sharedProfile.preferredMode, previous: nil)
                } else if self.headlessSafeMode,
                          let safe = try Layout.headlessMirror(
                              displays: live,
                              preferredDisplay: sharedProfile?.preferredDisplay ?? self.profile.selected,
                              preferredMode: sharedProfile?.preferredMode ?? self.profile.mode
                          ) {
                    desired = safe
                } else {
                    desired = try before.recommended(
                        displays: live,
                        builtInMarkedUnusable: self.builtInMarkedUnusable,
                        headlessSafeMode: self.headlessSafeMode
                    )
                }
                let name = preset?.name ?? (self.headlessSafeMode ? "Headless safe mode" : "Detected desktop")
                if desired.matches(before) {
                    self.monitor.record("Login layout already active: \(name).")
                    return
                }
                NSApp.activate()
                try self.beginPreview(before, desired, title: name)
            } catch is CancellationError {
                return
            } catch {
                self?.monitor.report(error.localizedDescription)
            }
        }
    }

    func saveRecovery(_ edit: (inout RecoveryState) throws -> Void) throws {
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

    func recoveryPlan(_ displays: [Display]) throws -> (Layout, Layout) {
        let before = try Layout(displays: displays, selected: nil)
        guard let saved = recovery.saved(for: before) else {
            throw DisplayIssue("No confirmed recovery layout for this monitor setup. Save a visible layout in Overview.")
        }
        return (before, try saved.target(from: before, displays: displays))
    }

    private func preferredTarget(for action: Action, displays: [Display]) -> Hardware? {
        if let selected = profile.selected { return selected }
        if headlessSafeMode, action == .preferred || action == .mirror {
            return displays.first(where: { !$0.builtIn && !$0.asleep && ($0.active || $0.mirrored) })?.hardware
        }
        return nil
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
            let selected = preferredTarget(for: action, displays: monitor.displays)
            let before = try Layout(displays: monitor.displays, selected: selected)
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
        review(action.title) {
            let displays = try DisplayService.inventory()
            let selected = preferredTarget(for: action, displays: displays)
            let before = try Layout(displays: displays, selected: selected)
            let desired = try before.target(action, displays: displays, mode: profile.mode, previous: transaction.previous)
            guard !desired.matches(before) else { throw DisplayIssue("This layout is already active.") }
            return (before, desired)
        }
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
            return (before, try before.recommended(
                displays: displays,
                builtInMarkedUnusable: builtInMarkedUnusable,
                headlessSafeMode: headlessSafeMode
            ))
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

    func requestIntentPreview(_ desired: Layout, from before: Layout, title: String) throws {
        guard !busy else {
            panel?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            throw DisplayIssue("Finish the current preview first.")
        }
        cancelLoginTask()
        busy = true
        defer { if transaction.preview == nil { busy = false } }
        NSApp.activate()
        try beginPreview(before, desired, title: title)
        guard transaction.preview != nil else {
            throw DisplayIssue(monitor.message ?? "Could not start layout preview.")
        }
    }

    private func review(_ title: String, plan: () throws -> (Layout, Layout)) {
        guard !busy else { panel?.makeKeyAndOrderFront(nil); return }
        cancelLoginTask()
        busy = true
        defer { if transaction.preview == nil { busy = false } }
        do {
            let (before, desired) = try plan()
            guard !desired.matches(before) else { monitor.report("This layout is already active."); return }
            NSApp.activate()
            try beginPreview(before, desired, title: title)
        } catch { monitor.report(error.localizedDescription) }
    }

    func beginPreview(_ before: Layout, _ desired: Layout, title: String) throws {
        if let recoveryReadError { throw DisplayIssue("Protection settings unavailable. \(recoveryReadError)") }
        let live = try DisplayService.inventory()
        guard !DisplayService.blindState(displays: live, builtInMarkedUnusable: builtInMarkedUnusable).isBlind else {
            throw DisplayIssue("No usable display is visible to confirm layout changes. Connect an external monitor, AirPlay target, or VNC session first.")
        }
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
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 164),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.title = "PaglaDISPLAY"
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.hasShadow = true
        p.backgroundColor = .clear
        p.isOpaque = false
        for buttonType in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            p.standardWindowButton(buttonType)?.isHidden = true
        }
        p.contentView = NSHostingView(rootView: confirmation)
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.setFrameOrigin(CGPoint(x: screen.visibleFrame.midX - p.frame.width/2, y: screen.visibleFrame.midY - p.frame.height/2))
        panel = p
        p.makeKeyAndOrderFront(nil)
    }
}
