import AppKit
import OSLog

private let displayChanged = Notification.Name("PaglaDisplayTopologyChanged")
private let displayCallback: CGDisplayReconfigurationCallBack = { _, flags, _ in
    guard !flags.contains(.beginConfigurationFlag) else { return }
    Task { @MainActor in NotificationCenter.default.post(name: displayChanged, object: nil) }
}

@MainActor
final class Monitor: NSObject, ObservableObject {
    @Published private(set) var displays: [Display] = []
    @Published private(set) var readError: String?
    @Published private(set) var changed: Date?
    @Published private(set) var history: [String] = []
    @Published var message: String?
    @Published private(set) var machine: MachineInventory?
    private var scanning = false
    private let checkpoint = LocalFile<SessionSnapshot>("last-observation.json")
    private var savedObservation: SessionSnapshot?
    private var awaitingSession = true
    private var activeSession = true
    private var journalEnabled = false
    private var reconnectPending = false
    private var settleTask: Task<Void, Never>?
    @Published private(set) var sessionComparison: [String] = []
    @Published private(set) var reconnected = false
    @Published private(set) var blindState = BlindStateBaseline(
        isBlind: false,
        builtInMarkedUnusable: false,
        hasBuiltInDisplay: false,
        builtInAwake: false,
        awakeExternalCount: 0,
        totalOnlineCount: 0,
        reason: "Pending display scan."
    )
    var onDisplaysSettled: (() -> Void)?
    var onSessionResumed: (() -> Void)?
    func scanMachine() {
        guard !scanning else { return }
        scanning = true
        Task {
            machine = await Task.detached(priority: .utility) { MachineInventory.scan() }.value
            scanning = false
        }
    }
    private let logger = Logger(subsystem: "space.paglaai.PaglaDISPLAY", category: "Session")
    private var observing = false
    private let read: @MainActor () throws -> [Display]

    init(read: @escaping @MainActor () throws -> [Display] = DisplayService.inventory) {
        self.read = read
    }

    func start(recordSession: Bool = true) {
        guard !observing else { return }
        if recordSession {
            do { savedObservation = try checkpoint.read(); journalEnabled = true }
            catch { report("Session history unavailable. \(error.localizedDescription)") }
        }
        scanMachine()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: displayChanged, object: nil)
        let result = CGDisplayRegisterReconfigurationCallback(displayCallback, nil)
        observing = result == .success
        for name in [NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.willPowerOffNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(workspaceEvent(_:)), name: name, object: nil)
        }
        if !observing { report("Live updates unavailable (Quartz \(result.rawValue)). Use Refresh.") }
        refresh()
    }

    func stop() {
        settleTask?.cancel()
        if journalEnabled && activeSession { saveLastObservation() }
        if observing { CGDisplayRemoveReconfigurationCallback(displayCallback, nil) }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        observing = false
    }

    @objc private func workspaceEvent(_ note: Notification) {
        record(note.name.rawValue)
        switch note.name {
        case NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willPowerOffNotification:
            if journalEnabled && activeSession { saveLastObservation() }
            activeSession = false
            awaitingSession = true
            settleTask?.cancel()
            return
        case NSWorkspace.sessionDidBecomeActiveNotification:
            activeSession = true
            onSessionResumed?()
        case NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification:
            reconnectPending = true
            onSessionResumed?()
        default: break
        }
        refresh()
        scheduleObservation()
    }

    @objc func refresh() {
        do {
            let current = try read()
            if displays != current || changed == nil || readError != nil {
                if changed != nil && Set(displays.map(\.hardware)) != Set(current.map(\.hardware)) {
                    reconnected = false
                    reconnectPending = true
                }
                displays = current
                changed = .now
                record("Observed \(current.count) online, \(current.activeDisplays.count) active.")
                scheduleObservation()
            }
            readError = nil
            blindState = DisplayService.blindState(displays: current)
        } catch {
            displays = []
            readError = error.localizedDescription
            blindState = BlindStateBaseline(
                isBlind: true,
                builtInMarkedUnusable: DisplayService.builtInMarkedUnusable,
                hasBuiltInDisplay: false,
                builtInAwake: false,
                awakeExternalCount: 0,
                totalOnlineCount: 0,
                reason: error.localizedDescription
            )
            record("Display inventory unavailable.")
        }
    }

    func refreshBlindState() {
        if readError == nil {
            blindState = DisplayService.blindState(displays: displays)
        } else {
            blindState = BlindStateBaseline(
                isBlind: true,
                builtInMarkedUnusable: DisplayService.builtInMarkedUnusable,
                hasBuiltInDisplay: false,
                builtInAwake: false,
                awakeExternalCount: 0,
                totalOnlineCount: 0,
                reason: readError ?? "Display inventory unavailable."
            )
        }
    }

    private func scheduleObservation() {
        settleTask?.cancel()
        guard observing, activeSession else { return }
        settleTask = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard readError == nil, !displays.isEmpty else { return }
            if reconnectPending { reconnected = true; reconnectPending = false }
            onDisplaysSettled?()
            if journalEnabled {
                let snapshot = SessionSnapshot(displays)
                if awaitingSession, let earlier = savedObservation {
                    sessionComparison = ["Last observed \(earlier.time.formatted()). Observed again \(snapshot.time.formatted()). The intervening session transition was unobserved."] + snapshot.differences(from: earlier)
                }
                awaitingSession = false
                saveLastObservation()
            }
        }
    }

    private func saveLastObservation() {
        guard readError == nil, !displays.isEmpty else { return }
        let snapshot = SessionSnapshot(displays)
        do { try checkpoint.write(snapshot); savedObservation = snapshot }
        catch { report("Session snapshot could not be saved. \(error.localizedDescription)") }
    }

    func record(_ text: String) {
        logger.info("\(text, privacy: .private)")
        history.append("\(Date.now.ISO8601Format())  \(text.prefix(280))")
        if history.count > 80 { history.removeFirst(history.count - 80) }
    }

    func report(_ text: String) {
        message = text
        // Errors can include local image paths. Keep exported history scoped to event types.
        record("Operation result shown to user.")
    }
}
