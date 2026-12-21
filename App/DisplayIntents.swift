import AppIntents
import AppKit
import Foundation

enum AppearanceOption: String, AppEnum {
    case light
    case dark
    case auto

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "System Appearance")
    static let caseDisplayRepresentations: [AppearanceOption: DisplayRepresentation] = [
        .light: "Light",
        .dark: "Dark",
        .auto: "Auto"
    ]

    var preference: SystemAppearancePreference {
        switch self {
        case .light: .light
        case .dark: .dark
        case .auto: .system
        }
    }
}

enum WorkspaceSplitOption: String, AppEnum {
    case left
    case right
    case full
    case center

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Window Layout")
    static let caseDisplayRepresentations: [WorkspaceSplitOption: DisplayRepresentation] = [
        .left: "Left Half",
        .right: "Right Half",
        .full: "Full Screen",
        .center: "Center"
    ]

    var tileLayout: WorkspaceTileLayout {
        switch self {
        case .left: .leftHalf
        case .right: .rightHalf
        case .full: .fullScreen
        case .center: .center
        }
    }
}

struct MirrorToExternalIntent: AppIntent {
    static let title: LocalizedStringResource = "Mirror to External Display"
    static let description = IntentDescription("Previews making your connected monitor or TV the primary screen and mirroring your built-in display onto it.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let dialog = try Self.perform(controls: (NSApp.delegate as? Delegate)?.controls)
        return .result(dialog: dialog)
    }

    @MainActor
    static func perform(
        controls: Controls?,
        inventory: @MainActor () throws -> [Display] = DisplayService.inventory,
        startPreview: @MainActor (Controls, Layout, Layout, String) throws -> Void = { controls, desired, before, title in
            try controls.requestIntentPreview(desired, from: before, title: title)
        }
    ) throws -> IntentDialog {
        let live = try inventory()
        guard let desired = try Layout.headlessMirror(displays: live) else {
            return IntentDialog(live.hasAwakeExternalDisplay
                ? "Your external display is already primary and mirrored."
                : "No connected external monitor or TV was found.")
        }
        guard let controls else {
            throw DisplayIssue("PaglaDISPLAY must be active to preview display changes.")
        }
        let before = try Layout(displays: live, selected: nil)
        let targetName = live.first(where: { $0.hardware == desired.anchor })?.name ?? "external display"
        try startPreview(controls, desired, before, "Mirror to \(targetName)")
        return IntentDialog("Started 15-second preview to mirror onto \(targetName). Confirm on screen to keep this layout.")
    }
}

struct MakeExternalPrimaryIntent: AppIntent {
    static let title: LocalizedStringResource = "Make External Display Primary"
    static let description = IntentDescription("Previews switching your main desktop and menu bar to the connected external display.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let dialog = try Self.perform(controls: (NSApp.delegate as? Delegate)?.controls)
        return .result(dialog: dialog)
    }

    @MainActor
    static func perform(
        controls: Controls?,
        inventory: @MainActor () throws -> [Display] = DisplayService.inventory,
        startPreview: @MainActor (Controls, Layout, Layout, String) throws -> Void = { controls, desired, before, title in
            try controls.requestIntentPreview(desired, from: before, title: title)
        }
    ) throws -> IntentDialog {
        let live = try inventory()
        guard let external = live.awakeExternalDisplays.first else {
            return IntentDialog("No external display is currently connected.")
        }
        let before = try Layout(displays: live, selected: external.hardware)
        let desired = try before.target(.preferred, displays: live, mode: nil, previous: nil)
        guard !desired.matches(before) else {
            return IntentDialog("\(external.name) is already your primary display.")
        }
        guard let controls else {
            throw DisplayIssue("PaglaDISPLAY must be active to preview display changes.")
        }
        try startPreview(controls, desired, before, "Make \(external.name) primary")
        return IntentDialog("Started 15-second preview with \(external.name) as primary. Confirm on screen to keep this layout.")
    }
}

struct ConnectAirPlayTargetIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect AirPlay or Wireless Display"
    static let description = IntentDescription("Connects to a saved AirPlay or wireless display via Screen Mirroring.")
    static let openAppWhenRun = false

    @Parameter(title: "Target Name")
    var targetName: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let clean = try AirPlayTargetLibrary.validateName(targetName)
        let result = try await AirPlayVNCService.connectAirPlayTarget(named: clean, promptForAccessibility: false)
        if result.connected {
            let store = AirPlayTargetStore()
            if var library = try? store.load(), library.lookup(named: clean) != nil {
                library.markConnected(named: clean)
                try? store.save(library)
            }
        }
        return .result(dialog: IntentDialog("\(result.message)"))
    }
}

struct StartVNCFallbackIntent: AppIntent {
    static let title: LocalizedStringResource = "Check or Start VNC Fallback"
    static let description = IntentDescription("Probes local and Tailscale VNC Screen Sharing readiness and opens Screen Sharing settings if disabled.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let status = await AirPlayVNCService.probeVNCReadiness()
        if !status.screenSharingListening {
            _ = AirPlayVNCService.openScreenSharingSettings()
        }
        return .result(dialog: IntentDialog("\(status.summary)"))
    }
}

struct SetSystemAppearanceIntent: AppIntent {
    static let title: LocalizedStringResource = "Set System Appearance"
    static let description = IntentDescription("Switches macOS system appearance between Light, Dark, and Auto.")
    static let openAppWhenRun = false

    @Parameter(title: "Appearance", default: .auto)
    var appearance: AppearanceOption

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = try SystemControl.setAppearance(appearance.preference)
        return .result(dialog: IntentDialog("\(result.message)"))
    }
}

struct GatherWindowsIntent: AppIntent {
    static let title: LocalizedStringResource = "Gather Off-Screen Windows"
    static let description = IntentDescription("Moves stray or off-screen application windows back onto the visible primary screen.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let report = try WorkspaceManager.gatherOffScreenWindows(promptIfNeeded: false)
        return .result(dialog: IntentDialog("\(report.message)"))
    }
}

struct SplitWorkspaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Split Workspace Window"
    static let description = IntentDescription("Tiles the frontmost window to the left half, right half, full screen, or center of the visible display.")
    static let openAppWhenRun = false

    @Parameter(title: "Layout", default: .left)
    var layout: WorkspaceSplitOption

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let report = try WorkspaceManager.tileFrontmostWindow(layout.tileLayout, promptIfNeeded: false)
        return .result(dialog: IntentDialog("\(report.message)"))
    }
}

struct ApplyAccountProfileIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply Shared Account Profile"
    static let description = IntentDescription("Imports the saved PaglaDISPLAY profile for the selected local account, then applies appearance, headless safe mode, and wallpaper to the currently running desktop session.")
    static let openAppWhenRun = false

    @Parameter(title: "Account Username")
    var username: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let cleaned = username?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetUser = (cleaned?.isEmpty == false ? cleaned : nil) ?? NSUserName()
        let report = SharedProfileApplier.applyForCurrentUser(username: targetUser)
        guard report.found else {
            if let warning = report.warnings.first {
                return .result(dialog: IntentDialog("Could not apply shared profile for \(report.username): \(warning)"))
            }
            return .result(dialog: IntentDialog("No shared PaglaDISPLAY profile is saved for \(report.username)."))
        }
        var parts = report.appliedItems
        if !report.warnings.isEmpty {
            parts.append("Warnings: " + report.warnings.joined(separator: " "))
        }
        let summary = parts.isEmpty ? "No changes required." : parts.joined(separator: " · ")
        return .result(dialog: IntentDialog("Applied profile for \(report.username): \(summary)"))
    }
}

struct PaglaDisplayShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: MirrorToExternalIntent(),
            phrases: [
                "Mirror display in \(.applicationName)",
                "Mirror to TV in \(.applicationName)",
                "Switch to external mirror in \(.applicationName)"
            ],
            shortTitle: "Mirror to External",
            systemImageName: "rectangle.on.rectangle"
        )
        AppShortcut(
            intent: MakeExternalPrimaryIntent(),
            phrases: [
                "Switch secondary display to primary in \(.applicationName)",
                "Make external display primary in \(.applicationName)"
            ],
            shortTitle: "External Primary",
            systemImageName: "display"
        )
        AppShortcut(
            intent: ConnectAirPlayTargetIntent(),
            phrases: [
                "Connect wireless display in \(.applicationName)"
            ],
            shortTitle: "Connect AirPlay",
            systemImageName: "airplayvideo"
        )
        AppShortcut(
            intent: StartVNCFallbackIntent(),
            phrases: [
                "Start VNC fallback in \(.applicationName)",
                "Check VNC status in \(.applicationName)"
            ],
            shortTitle: "VNC Fallback",
            systemImageName: "iphone.and.arrow.forward"
        )
        AppShortcut(
            intent: SetSystemAppearanceIntent(),
            phrases: [
                "Set appearance to \(\.$appearance) in \(.applicationName)",
                "Switch system appearance to \(\.$appearance) in \(.applicationName)"
            ],
            shortTitle: "System Appearance",
            systemImageName: "circle.lefthalf.filled"
        )
        AppShortcut(
            intent: GatherWindowsIntent(),
            phrases: [
                "Gather windows in \(.applicationName)",
                "Rescue off-screen windows in \(.applicationName)"
            ],
            shortTitle: "Gather Windows",
            systemImageName: "macwindow.on.rectangle"
        )
        AppShortcut(
            intent: SplitWorkspaceIntent(),
            phrases: [
                "Split workspace \(\.$layout) in \(.applicationName)",
                "Tile window \(\.$layout) in \(.applicationName)"
            ],
            shortTitle: "Split Workspace",
            systemImageName: "rectangle.split.2x1"
        )
        AppShortcut(
            intent: ApplyAccountProfileIntent(),
            phrases: [
                "Apply account profile in \(.applicationName)",
                "Sync shared account profile in \(.applicationName)"
            ],
            shortTitle: "Sync Account Profile",
            systemImageName: "person.crop.circle.badge.checkmark"
        )
    }
}
