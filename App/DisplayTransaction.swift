import CoreGraphics
import Foundation

enum Action: String, Codable, CaseIterable, Identifiable {
    case preferred, mirror, restore, recover
    var id: Self { self }
    var title: String {
        switch self {
        case .preferred: "Make preferred display primary"
        case .mirror: "Mirror preferred display"
        case .restore: "Undo last layout change"
        case .recover: "Recover confirmed layout"
        }
    }
}

struct Placement: Codable, Equatable {
    let hardware: Hardware
    var mode: Mode
    var origin: CGPoint
    var mirror: Hardware?
}

struct Layout: Equatable {
    let anchor: Hardware
    let ownerMirrorPair: Bool
    var placements: [Placement]

    init(displays: [Display], selected: Hardware?, protectDell: Bool = HostPolicy.protectDell) throws {
        let participating = displays.filter { !$0.builtIn || $0.active || $0.primary || $0.mirrored || $0.mirrorSource != 0 }
        guard !participating.isEmpty else { throw DisplayIssue("No participating displays. Wake the monitor and refresh.") }
        guard Set(participating.map(\.hardware)).count == participating.count else {
            throw DisplayIssue("Display identities are ambiguous. Layout previews are unavailable.")
        }
        let protected = participating.filter(\.isDell)
        if protectDell && (protected.count != 1 || protected[0].asleep) {
            throw DisplayIssue("The protected display must be connected and awake before previewing a layout.")
        }
        let preferred: Display?
        if let selected { preferred = participating.first { $0.hardware == selected } }
        else { preferred = protectDell ? protected.first : participating.first(where: \.primary) }
        guard let preferred, !preferred.asleep else { throw DisplayIssue("Preferred display unavailable. Select a connected display.") }
        let primaries = participating.filter(\.primary)
        guard primaries.count == 1, let primary = primaries.first, primary.active,
              primary.origin == .zero, primary.mirrorSource == 0, !primary.asleep else {
            throw DisplayIssue("The primary display could not be verified.")
        }
        anchor = preferred.hardware
        ownerMirrorPair = preferred.isDell && participating.count == 2 && participating.contains(where: \.builtIn)
        let ordered = participating.filter { $0.id != preferred.id }.sorted { $0.hardware.sortKey < $1.hardware.sortKey }
        placements = try ([preferred] + ordered).map { d in
            let source = participating.first { $0.id == d.mirrorSource && $0.id != d.id }
            let followsSource = d.mirrored && source?.mirrored == true && source?.active == true
                && source?.mirrorSource == 0 && source?.asleep == false
            guard let mode = d.mode, d.modes.contains(mode),
                  !d.asleep, d.mirrorSource == 0 ? d.active : followsSource,
                  !d.mirrored || followsSource || participating.contains(where: { $0.mirrorSource == d.id }),
                  d.mirrorSource != 0 || (d.origin == .zero) == d.primary else {
                throw DisplayIssue("A complete, restorable layout is unavailable.")
            }
            return Placement(hardware: d.hardware, mode: mode, origin: d.origin,
                             mirror: source?.hardware)
        }
    }

    var loginTarget: Layout {
        var next = self
        guard ownerMirrorPair else { return self }
        next.placements[0].origin = .zero
        next.placements[0].mirror = placements[1].hardware
        if placements.count == 2 {
            next.placements[1].origin = .zero
            next.placements[1].mirror = nil
        }
        return next
    }

    func target(_ action: Action, displays: [Display], mode: Mode?, previous: Layout?) throws -> Layout {
        var next = self
        switch action {
        case .restore, .recover:
            guard let previous,
                  Set(placements.map(\.hardware)) == Set(previous.placements.map(\.hardware)) else {
                throw DisplayIssue("No known-good layout for these connected displays in this session.")
            }
            let stored = Dictionary(uniqueKeysWithValues: previous.placements.map { ($0.hardware, $0) })
            next.placements = placements.compactMap { stored[$0.hardware] }
        case .preferred, .mirror:
            guard action != .mirror || placements.count > 1 else {
                throw DisplayIssue("Mirroring requires at least two participating displays.")
            }
            let shift = placements[0].origin
            next.placements[0].mirror = nil
            next.placements[0].origin = .zero
            if let mode { next.placements[0].mode = mode }
            let arrange = placements.contains { $0.mirror != nil } || next.placements[0].mode != placements[0].mode
            var right = CGFloat(next.placements[0].mode.width)
            for i in placements.indices.dropFirst() {
                let old = placements[i]
                next.placements[i].mirror = action == .mirror ? anchor : nil
                if action == .mirror { next.placements[i].origin = .zero }
                else if arrange {
                    next.placements[i].origin = CGPoint(x: right, y: 0)
                    right += CGFloat(old.mode.width)
                } else {
                    next.placements[i].origin = CGPoint(x: old.origin.x - shift.x, y: old.origin.y - shift.y)
                }
            }
        }
        try next.validateModes(displays)
        return next
    }

    func validateModes(_ displays: [Display]) throws {
        for p in placements {
            guard displays.first(where: { $0.hardware == p.hardware })?.modes.contains(p.mode) == true else {
                let name = displays.first { $0.hardware == p.hardware }?.name ?? "Saved monitor"
                throw DisplayIssue("\(name) no longer advertises \(p.mode.summary) (\(p.mode.pixelsWide) × \(p.mode.pixelsHigh) px).")
            }
        }
    }

    func recommended(displays: [Display], protectDell: Bool = HostPolicy.protectDell) throws -> Layout {
        guard protectDell else { return try target(.preferred, displays: displays, mode: nil, previous: nil) }
        guard let dell = displays.first(where: \.isDell),
              let dellIndex = placements.firstIndex(where: { $0.hardware == dell.hardware }) else {
            throw DisplayIssue("The protected Dell is unavailable.")
        }
        if ownerMirrorPair { return loginTarget }
        let panel = displays.first { d in d.builtIn && placements.contains { $0.hardware == d.hardware } }
        let primary = panel?.hardware ?? dell.hardware
        guard let primaryPlacement = placements.first(where: { $0.hardware == primary }) else {
            throw DisplayIssue("The requested primary display is unavailable.")
        }
        var next = self
        for i in next.placements.indices {
            let old = placements[i]
            if old.hardware == primary {
                next.placements[i].origin = .zero
                next.placements[i].mirror = nil
            } else if (panel != nil && i == dellIndex) || old.mirror == primary || (panel != nil && old.mirror == dell.hardware) {
                next.placements[i].origin = .zero
                next.placements[i].mirror = primary
            } else if old.mirror == nil {
                next.placements[i].origin = CGPoint(x: old.origin.x - primaryPlacement.origin.x, y: old.origin.y - primaryPlacement.origin.y)
            }
        }
        // A previous primary can share the new source's origin when that source was a follower.
        var right = next.placements.filter { $0.mirror == nil }.map { $0.origin.x + CGFloat($0.mode.width) }.max() ?? 0
        for i in next.placements.indices where next.placements[i].hardware != primary && next.placements[i].mirror == nil && next.placements[i].origin == .zero {
            next.placements[i].origin = CGPoint(x: right, y: 0)
            right += CGFloat(next.placements[i].mode.width)
        }
        try next.validateModes(displays)
        return next
    }

    func matches(_ actual: Layout) -> Bool {
        guard anchor == actual.anchor, placements.count == actual.placements.count else { return false }
        return zip(placements, actual.placements).allSatisfy { expected, observed in
            expected.hardware == observed.hardware && expected.mirror == observed.mirror &&
            (expected.mirror != nil || (expected.mode == observed.mode && expected.origin == observed.origin))
        }
    }
}

@MainActor
protocol DisplayDriver {
    func inventory() throws -> [Display]
    func apply(_ layout: Layout, from snapshot: Layout) throws
    func restore(_ snapshot: Layout) throws
}

extension DisplayDriver {
    func restore(_ snapshot: Layout) throws {
        let current = try Layout(displays: inventory(), selected: snapshot.anchor)
        if !snapshot.matches(current) { try apply(snapshot, from: current) }
    }
}

@MainActor
struct QuartzDriver: DisplayDriver {
    func inventory() throws -> [Display] { try DisplayService.inventory() }

    func apply(_ layout: Layout, from snapshot: Layout) throws {
        let live = try inventory()
        let current = try Layout(displays: live, selected: layout.anchor)
        guard current == snapshot, current.placements.map(\.hardware) == layout.placements.map(\.hardware) else {
            throw DisplayIssue("Topology changed before the transaction. Refresh and try again.")
        }
        try submit(layout, live: live, current: current)
    }

    func restore(_ snapshot: Layout) throws {
        let live = try inventory()
        let current: Layout
        do {
            current = try Layout(displays: live, selected: snapshot.anchor)
        } catch {
            // A failed role reversal can leave a connected display without a valid mirror edge.
            // Re-stage the trusted snapshot only for the same awake hardware and supported modes.
            guard live.count == snapshot.placements.count,
                  Set(live.map(\.hardware)) == Set(snapshot.placements.map(\.hardware)),
                  live.allSatisfy({ !$0.asleep }), live.contains(where: { $0.hardware == snapshot.anchor }) else {
                throw DisplayIssue("Connected hardware no longer matches the recovery snapshot.")
            }
            try submit(snapshot, live: live, current: nil)
            return
        }
        if !snapshot.matches(current) { try apply(snapshot, from: current) }
    }

    private func submit(_ layout: Layout, live: [Display], current: Layout?) throws {
        try layout.validateModes(live)
        var config: CGDisplayConfigRef?
        try checked(CGBeginDisplayConfiguration(&config), "Begin preview")
        guard let config else { throw DisplayIssue("Quartz returned no configuration.") }
        var submitted = false
        defer { if !submitted { CGCancelDisplayConfiguration(config) } }
        // Stage source changes before attaching followers, including when reversing a mirror pair.
        // All stages share one Quartz commit, so no intermediate desktop is published.
        for desired in layout.placements.sorted(by: { $0.mirror == nil && $1.mirror != nil }) {
            let old = current?.placements.first(where: { $0.hardware == desired.hardware })
            guard let d = live.first(where: { $0.hardware == desired.hardware }) else {
                throw DisplayIssue("A display left during preview.")
            }
            if d.mirrorSource != 0 && desired.mirror == nil {
                try checked(CGConfigureDisplayMirrorOfDisplay(config, d.id, 0), "Extend desktop")
            }
            if desired.mirror == nil {
                if old?.mode != desired.mode || d.mirrorSource != 0 {
                    guard let mode = DisplayService.modes(for: d.id).first(where: { Mode($0) == desired.mode }) else {
                        throw DisplayIssue("The selected mode is unavailable.")
                    }
                    try checked(CGConfigureDisplayWithDisplayMode(config, d.id, mode, nil), "Select mode")
                }
                if old?.origin != desired.origin || d.mirrorSource != 0 {
                    guard let x = Int32(exactly: desired.origin.x), let y = Int32(exactly: desired.origin.y) else {
                        throw DisplayIssue("Unsupported display origin.")
                    }
                    try checked(CGConfigureDisplayOrigin(config, d.id, x, y), "Position display")
                }
            } else if old?.mirror != desired.mirror {
                guard let source = live.first(where: { $0.hardware == desired.mirror && !$0.asleep }),
                      d.id != source.id,
                      layout.placements.contains(where: { $0.hardware == source.hardware && $0.mirror == nil }) else {
                    throw DisplayIssue("The requested mirror source is unavailable.")
                }
                try checked(CGConfigureDisplayMirrorOfDisplay(config, d.id, source.id), "Set mirror source")
            }
        }
        submitted = true
        try checked(CGCompleteDisplayConfiguration(config, .forAppOnly), "Apply temporary layout")
    }
}

@MainActor
final class DisplayTransaction {
    struct Preview {
        let before, desired: Layout
        let deadline: ContinuousClock.Instant
    }
    private let driver: any DisplayDriver
    private let now: () -> ContinuousClock.Instant
    private(set) var previous: Layout?
    private(set) var preview: Preview?
    private var timer: Task<Void, Never>?
    var onFinish: ((String) -> Void)?
    var onConfirmed: ((Layout) throws -> Void)?

    init(driver: any DisplayDriver = QuartzDriver(), now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.driver = driver
        self.now = now
    }

    func plan(_ action: Action, selected: Hardware?, mode: Mode?) throws -> (Layout, Layout) {
        guard preview == nil else { throw DisplayIssue("Finish the current preview first.") }
        let displays = try driver.inventory()
        let before = try Layout(displays: displays, selected: selected)
        let desired = try before.target(action, displays: displays, mode: mode, previous: previous)
        guard !desired.matches(before) else { throw DisplayIssue("This layout is already active.") }
        return (before, desired)
    }

    func begin(before: Layout, desired: Layout) throws {
        guard preview == nil else { throw DisplayIssue("A preview is already running.") }
        try driver.apply(desired, from: before)
        let deadline = now().advanced(by: .seconds(15))
        preview = Preview(before: before, desired: desired, deadline: deadline)
        do { try verify(desired) } catch {
            revert(reason: "Preview verification failed. \(error.localizedDescription)")
            return
        }
        timer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.expire()
        }
    }

    func expire() {
        if let preview, now() >= preview.deadline { revert(reason: "Confirmation expired.") }
    }

    func confirm() {
        guard let preview else { return }
        guard now() < preview.deadline else { expire(); return }
        do {
            try verify(preview.desired)
            previous = preview.before
            do {
                try onConfirmed?(preview.desired)
                finish("Layout confirmed for this app session.")
            } catch {
                finish("Layout confirmed. Saving keyboard recovery failed: \(error.localizedDescription)")
            }
        } catch { revert(reason: error.localizedDescription) }
    }

    private func verify(_ layout: Layout) throws {
        let displays = try driver.inventory()
        let live = try Layout(displays: displays, selected: layout.anchor)
        guard layout.matches(live) else {
            throw DisplayIssue("The observed layout differs from the requested layout.")
        }
    }

    func revert(reason: String) {
        guard let preview else { return }
        do {
            try driver.restore(preview.before)
            try verify(preview.before)
            finish("\(reason) Previous layout verified.")
        } catch { finish("\(reason) Recovery could not be verified. \(error.localizedDescription)") }
    }

    private func finish(_ message: String) {
        timer?.cancel()
        timer = nil
        preview = nil
        onFinish?(message)
    }
}
