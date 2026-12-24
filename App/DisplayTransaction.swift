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
    var placements: [Placement]

    init(displays: [Display], selected: Hardware?, protected: Hardware? = nil) throws {
        let participating = displays.filter { !$0.builtIn || $0.active || $0.primary || $0.mirrored || $0.mirrorSource != 0 }
        guard !participating.isEmpty else { throw DisplayIssue("No participating displays. Wake the monitor and refresh.") }
        guard Set(participating.map(\.hardware)).count == participating.count else {
            throw DisplayIssue("Display identities are ambiguous. Layout previews are unavailable.")
        }
        let protectedDisplay: Display?
        if let protected {
            guard let match = participating.first(where: { $0.hardware == protected && !$0.asleep }) else {
                throw DisplayIssue("The protected display must be connected and awake before previewing a layout.")
            }
            protectedDisplay = match
        } else {
            protectedDisplay = nil
        }
        let preferred: Display?
        if let selected { preferred = participating.first { $0.hardware == selected } }
        else { preferred = protectedDisplay ?? participating.first(where: \.primary) }
        guard let preferred, !preferred.asleep else { throw DisplayIssue("Preferred display unavailable. Select a connected display.") }
        let primaries = participating.filter(\.primary)
        guard primaries.count == 1, let primary = primaries.first, primary.active,
              primary.origin == .zero, primary.mirrorSource == 0, !primary.asleep else {
            throw DisplayIssue("The primary display could not be verified.")
        }
        anchor = preferred.hardware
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

    func recommended(
        displays: [Display],
        protected: Hardware? = nil,
        builtInMarkedUnusable: Bool = false,
        headlessSafeMode: Bool = false
    ) throws -> Layout {
        let preferExternal = builtInMarkedUnusable || headlessSafeMode
        if preferExternal {
            let awakeExternals = displays.filter { d in
                !d.builtIn && !d.asleep && placements.contains { $0.hardware == d.hardware }
            }
            if !awakeExternals.isEmpty {
                let protectedExternal = protected.flatMap { hw in awakeExternals.first { $0.hardware == hw } }
                let target = protectedExternal ?? awakeExternals.first(where: \.primary) ?? awakeExternals[0]
                guard let targetPlacement = placements.first(where: { $0.hardware == target.hardware }) else {
                    throw DisplayIssue("The requested primary display is unavailable.")
                }
                var next = self
                for i in next.placements.indices {
                    let old = placements[i]
                    let isBuiltIn = displays.first(where: { $0.hardware == old.hardware })?.builtIn == true
                    if old.hardware == target.hardware {
                        next.placements[i].origin = .zero
                        next.placements[i].mirror = nil
                    } else if isBuiltIn || old.mirror != nil {
                        next.placements[i].origin = .zero
                        next.placements[i].mirror = target.hardware
                    } else {
                        next.placements[i].origin = CGPoint(
                            x: old.origin.x - targetPlacement.origin.x,
                            y: old.origin.y - targetPlacement.origin.y
                        )
                    }
                }
                var right = next.placements
                    .filter { $0.mirror == nil }
                    .map { $0.origin.x + CGFloat($0.mode.width) }
                    .max() ?? 0
                for i in next.placements.indices where next.placements[i].hardware != target.hardware && next.placements[i].mirror == nil && next.placements[i].origin == .zero {
                    next.placements[i].origin = CGPoint(x: right, y: 0)
                    right += CGFloat(next.placements[i].mode.width)
                }
                try next.validateModes(displays)
                return next
            }
        }
        guard let protected else { return try target(.preferred, displays: displays, mode: nil, previous: nil) }
        guard let protectedDisplay = displays.first(where: { $0.hardware == protected && !$0.asleep }),
              let protectedIndex = placements.firstIndex(where: { $0.hardware == protectedDisplay.hardware }) else {
            throw DisplayIssue("The protected display is unavailable.")
        }
        let panel = displays.first { d in d.builtIn && !d.asleep && placements.contains { $0.hardware == d.hardware } }
        let primary = panel?.hardware ?? protectedDisplay.hardware
        guard let primaryPlacement = placements.first(where: { $0.hardware == primary }) else {
            throw DisplayIssue("The requested primary display is unavailable.")
        }
        var next = self
        for i in next.placements.indices {
            let old = placements[i]
            if old.hardware == primary {
                next.placements[i].origin = .zero
                next.placements[i].mirror = nil
            } else if (panel != nil && i == protectedIndex) || old.mirror == primary || (panel != nil && old.mirror == protectedDisplay.hardware) {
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

    static func preferredExternalMode(for display: Display, pinnedMode: Mode? = nil) -> Mode? {
        if let pinnedMode, display.modes.contains(pinnedMode) {
            return pinnedMode
        }
        guard !display.modes.isEmpty else {
            return display.mode
        }
        return display.modes.max { lhs, rhs in
            // Prefer true 1:1 native modes over scaled/virtual HiDPI framebuffers (e.g. virtual 3840×2160 on a 1080p panel).
            let lhsNative = lhs.width == lhs.pixelsWide && lhs.height == lhs.pixelsHigh
            let rhsNative = rhs.width == rhs.pixelsWide && rhs.height == rhs.pixelsHigh
            if lhsNative != rhsNative { return !lhsNative && rhsNative }
            let lhsPixels = lhs.pixelsWide * lhs.pixelsHigh
            let rhsPixels = rhs.pixelsWide * rhs.pixelsHigh
            if lhsPixels != rhsPixels { return lhsPixels < rhsPixels }
            let lhsHz = lhs.hz.isFinite ? lhs.hz : 0
            let rhsHz = rhs.hz.isFinite ? rhs.hz : 0
            if abs(lhsHz - rhsHz) > 0.05 { return lhsHz < rhsHz }
            let lhsArea = lhs.width * lhs.height
            let rhsArea = rhs.width * rhs.height
            if lhsArea != rhsArea { return lhsArea < rhsArea }
            return lhs.id > rhs.id
        }
    }

    static func headlessMirror(
        displays: [Display],
        preferredDisplay: Hardware? = nil,
        preferredMode: Mode? = nil
    ) throws -> Layout? {
        let current = try Layout(displays: displays, selected: nil)
        let externals = displays.filter { !$0.builtIn && !$0.asleep && ($0.active || $0.mirrored) }
        guard let builtIn = displays.first(where: { $0.builtIn && !$0.asleep }),
              let target = externals.first(where: \.primary) ?? externals.first,
              current.placements.contains(where: { $0.hardware == builtIn.hardware }),
              current.placements.contains(where: { $0.hardware == target.hardware }) else {
            return nil
        }

        var next = try Layout(displays: displays, selected: target.hardware)
        let pinned = (preferredDisplay == nil || preferredDisplay == target.hardware) ? preferredMode : nil
        if let targetIndex = next.placements.firstIndex(where: { $0.hardware == target.hardware }),
           let chosenMode = preferredExternalMode(for: target, pinnedMode: pinned) {
            next.placements[targetIndex].mode = chosenMode
        }
        var right = CGFloat(next.placements[0].mode.width)
        for i in next.placements.indices {
            let hardware = next.placements[i].hardware
            if hardware == target.hardware {
                next.placements[i].origin = .zero
                next.placements[i].mirror = nil
            } else if hardware == builtIn.hardware {
                next.placements[i].origin = .zero
                next.placements[i].mirror = target.hardware
            } else if next.placements[i].mirror != nil {
                next.placements[i].origin = .zero
                next.placements[i].mirror = target.hardware
            } else {
                next.placements[i].origin = CGPoint(x: right, y: 0)
                right += CGFloat(next.placements[i].mode.width)
            }
        }
        try next.validateModes(displays)
        return next.matches(current) ? nil : next
    }

    static func blindState(displays: [Display], builtInMarkedUnusable: Bool = false) -> BlindStateBaseline {
        displays.blindStateBaseline(builtInMarkedUnusable: builtInMarkedUnusable)
    }

    static func isBlindState(displays: [Display], builtInMarkedUnusable: Bool = false) -> Bool {
        displays.isBlindState(builtInMarkedUnusable: builtInMarkedUnusable)
    }

    func hasExternalPlacement(in displays: [Display]) -> Bool {
        let externalHardware = Set(displays.awakeExternalDisplays.map(\.hardware))
        return placements.contains { externalHardware.contains($0.hardware) }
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
    func apply(_ layout: Layout, from snapshot: Layout, permanent: Bool) throws
    func apply(_ layout: Layout, from snapshot: Layout) throws
    func restore(_ snapshot: Layout) throws
}

extension DisplayDriver {
    func apply(_ layout: Layout, from snapshot: Layout, permanent: Bool) throws {
        try apply(layout, from: snapshot)
    }
    func restore(_ snapshot: Layout) throws {
        let current = try Layout(displays: inventory(), selected: snapshot.anchor)
        if !snapshot.matches(current) { try apply(snapshot, from: current) }
    }
}

@MainActor
struct QuartzDriver: DisplayDriver {
    func inventory() throws -> [Display] { try DisplayService.inventory() }

    func apply(_ layout: Layout, from snapshot: Layout) throws {
        try apply(layout, from: snapshot, permanent: false)
    }

    func apply(_ layout: Layout, from snapshot: Layout, permanent: Bool) throws {
        let live = try inventory()
        let current = try Layout(displays: live, selected: snapshot.anchor)
        guard current == snapshot, Set(current.placements.map(\.hardware)) == Set(layout.placements.map(\.hardware)) else {
            throw DisplayIssue("Topology changed before the transaction. Refresh and try again.")
        }
        try submit(layout, live: live, current: current, permanent: permanent)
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
            try submit(snapshot, live: live, current: nil, permanent: false)
            return
        }
        if !snapshot.matches(current) { try apply(snapshot, from: current) }
    }

    private func submit(_ layout: Layout, live: [Display], current: Layout?, permanent: Bool) throws {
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
            if (d.mirrorSource != 0 || permanent) && desired.mirror == nil {
                try checked(CGConfigureDisplayMirrorOfDisplay(config, d.id, 0), "Extend desktop")
            }
            if desired.mirror == nil {
                if old?.mode != desired.mode || d.mirrorSource != 0 || permanent {
                    guard let mode = DisplayService.modes(for: d.id).first(where: { Mode($0) == desired.mode }) else {
                        throw DisplayIssue("The selected mode is unavailable.")
                    }
                    try checked(CGConfigureDisplayWithDisplayMode(config, d.id, mode, nil), "Select mode")
                }
                if old?.origin != desired.origin || d.mirrorSource != 0 || permanent {
                    guard let x = Int32(exactly: desired.origin.x), let y = Int32(exactly: desired.origin.y) else {
                        throw DisplayIssue("Unsupported display origin.")
                    }
                    try checked(CGConfigureDisplayOrigin(config, d.id, x, y), "Position display")
                }
            } else if old?.mirror != desired.mirror || permanent {
                guard let source = live.first(where: { $0.hardware == desired.mirror && !$0.asleep }),
                      d.id != source.id,
                      layout.placements.contains(where: { $0.hardware == source.hardware && $0.mirror == nil }) else {
                    throw DisplayIssue("The requested mirror source is unavailable.")
                }
                try checked(CGConfigureDisplayMirrorOfDisplay(config, d.id, source.id), "Set mirror source")
            }
        }
        submitted = true
        let option: CGConfigureOption = permanent ? .permanently : .forAppOnly
        try checked(CGCompleteDisplayConfiguration(config, option), permanent ? "Save layout" : "Apply temporary layout")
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

    func applyDirectly(_ desired: Layout, from before: Layout) throws {
        guard preview == nil else { throw DisplayIssue("Finish the current preview first.") }
        try driver.apply(desired, from: before, permanent: true)
        do {
            try verify(desired)
            previous = before
            try? onConfirmed?(desired)
        } catch {
            try? driver.restore(before)
            throw error
        }
    }

    func confirm() {
        guard let preview else { return }
        guard now() < preview.deadline else { expire(); return }
        do {
            try verify(preview.desired)
        } catch {
            revert(reason: error.localizedDescription)
            return
        }
        previous = preview.before
        do {
            try driver.apply(preview.desired, from: preview.desired, permanent: true)
        } catch {
            finish("Layout applied for this session, but could not be saved permanently: \(error.localizedDescription)")
            return
        }
        do {
            try onConfirmed?(preview.desired)
            finish("Layout saved.")
        } catch {
            finish("Layout saved. Keyboard recovery could not be stored: \(error.localizedDescription)")
        }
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
