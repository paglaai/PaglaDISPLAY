import AppIntents
import IOKit.pwr_mgt
import SwiftUI

@MainActor
final class PresentationSession: ObservableObject {
    static let shared = PresentationSession()
    @Published private(set) var interval: ClosedRange<Date>?
    private var assertion: IOPMAssertionID?
    private var timer: Task<Void, Never>?
    private let acquire: (TimeInterval) throws -> IOPMAssertionID
    private let release: (IOPMAssertionID) -> IOReturn

    init(acquire: @escaping (TimeInterval) throws -> IOPMAssertionID = { duration in
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithDescription(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
            "PaglaDISPLAY presentation" as CFString, nil, nil, nil, duration,
            kIOPMAssertionTimeoutActionRelease as CFString, &id)
        guard result == kIOReturnSuccess else { throw DisplayIssue("Could not start presentation (IOKit \(result)).") }
        return id
    }, release: @escaping (IOPMAssertionID) -> IOReturn = IOPMAssertionRelease) {
        self.acquire = acquire
        self.release = release
    }

    func start(minutes: Int) throws {
        guard (1...240).contains(minutes) else { throw DisplayIssue("Choose 1 to 240 minutes.") }
        try stop()
        let seconds = minutes * 60
        assertion = try acquire(Double(seconds))
        let start = Date.now
        interval = start...start.addingTimeInterval(Double(seconds))
        timer = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            // IOKit releases the assertion at its own timeout, including when the UI is suspended.
            interval = nil
            assertion = nil
        }
    }

    func stop() throws {
        if let assertion {
            let result = release(assertion)
            guard result == kIOReturnSuccess || result == kIOReturnNotFound else {
                throw DisplayIssue("Could not end presentation (IOKit \(result)).")
            }
        }
        timer?.cancel()
        timer = nil
        assertion = nil
        interval = nil
    }
}

struct StartPresentation: AppIntent {
    static let title: LocalizedStringResource = "Keep displays awake"
    static let openAppWhenRun = false
    @Parameter(title: "Minutes", default: 30) var minutes: Int
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        try PresentationSession.shared.start(minutes: minutes)
        return .result(dialog: IntentDialog("Keeping displays awake for \(minutes) minutes."))
    }
}

struct EndPresentation: AppIntent {
    static let title: LocalizedStringResource = "End display presentation"
    static let openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        try PresentationSession.shared.stop()
        return .result(dialog: IntentDialog("Ended display presentation."))
    }
}

struct PresentationMenu: View {
    @ObservedObject private var session = PresentationSession.shared
    let report: (String) -> Void
    var body: some View {
        if let interval = session.interval {
            Text("Presentation ends \(interval.upperBound.formatted(date: .omitted, time: .shortened))")
            Text(timerInterval: interval, countsDown: true)
            Button("End presentation") { do { try session.stop() } catch { report(error.localizedDescription) } }
        } else {
            Menu("Keep displays awake") {
                ForEach([15,30,60,120], id: \.self) { minutes in
                    Button("\(minutes) minutes") {
                        do { try session.start(minutes: minutes) } catch { report(error.localizedDescription) }
                    }
                }
            }
        }
    }
}
