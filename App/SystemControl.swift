import AppKit
import CoreFoundation

enum SystemAppearancePreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "Auto"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

struct SystemAppearanceResult: Equatable, Sendable {
    let applied: SystemAppearancePreference
    let succeeded: Bool
    let usedAppleEvents: Bool
    let permissionDenied: Bool
    let message: String
}

@MainActor
enum SystemControl {
    static func currentAppearance() -> SystemAppearancePreference {
        let autoSwitch = CFPreferencesCopyAppValue(
            "AppleInterfaceStyleSwitchesAutomatically" as CFString,
            kCFPreferencesAnyApplication
        ) as? Bool ?? false
        if autoSwitch {
            return .system
        }
        let style = CFPreferencesCopyAppValue(
            "AppleInterfaceStyle" as CFString,
            kCFPreferencesAnyApplication
        ) as? String
        return style == "Dark" ? .dark : .light
    }

    static func applyAppearance(_ preference: SystemAppearancePreference) -> SystemAppearanceResult {
        applyAppearance(
            preference,
            runScript: { source in
                guard let script = NSAppleScript(source: source) else {
                    return (0, "Could not initialize AppleScript for appearance control.")
                }
                var errorInfo: NSDictionary?
                script.executeAndReturnError(&errorInfo)
                guard let errorInfo else { return nil }
                let errorNumber = errorInfo[NSAppleScript.errorNumber] as? Int ?? 0
                let errorMessage = errorInfo[NSAppleScript.errorMessage] as? String ?? "Unknown AppleScript error."
                return (errorNumber, errorMessage)
            },
            setAutoSwitch: { enabled in
                CFPreferencesSetAppValue(
                    "AppleInterfaceStyleSwitchesAutomatically" as CFString,
                    enabled ? kCFBooleanTrue : kCFBooleanFalse,
                    kCFPreferencesAnyApplication
                )
                if enabled {
                    CFPreferencesSetAppValue(
                        "AppleInterfaceStyle" as CFString,
                        nil,
                        kCFPreferencesAnyApplication
                    )
                }
                CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
                if enabled {
                    DistributedNotificationCenter.default().postNotificationName(
                        NSNotification.Name("AppleInterfaceThemeChangedNotification"),
                        object: nil,
                        userInfo: nil,
                        deliverImmediately: true
                    )
                }
            }
        )
    }

    static func applyAppearance(
        _ preference: SystemAppearancePreference,
        runScript: (String) -> (errorNumber: Int, message: String)?,
        setAutoSwitch: (Bool) -> Void
    ) -> SystemAppearanceResult {
        switch preference {
        case .system:
            setAutoSwitch(true)
            return SystemAppearanceResult(
                applied: .system,
                succeeded: true,
                usedAppleEvents: false,
                permissionDenied: false,
                message: "System appearance set to Auto."
            )

        case .light, .dark:
            let source = preference == .dark
                ? "tell application \"System Events\" to tell appearance preferences to set dark mode to true"
                : "tell application \"System Events\" to tell appearance preferences to set dark mode to false"
            if let error = runScript(source) {
                let denied = error.errorNumber == -1743
                let message = denied
                    ? "Automation permission for System Events is required to switch \(preference.title) appearance. Allow PaglaDISPLAY under System Settings → Privacy & Security → Automation."
                    : "Could not change system appearance (\(error.errorNumber)): \(error.message)"
                return SystemAppearanceResult(
                    applied: preference,
                    succeeded: false,
                    usedAppleEvents: true,
                    permissionDenied: denied,
                    message: message
                )
            }
            setAutoSwitch(false)
            return SystemAppearanceResult(
                applied: preference,
                succeeded: true,
                usedAppleEvents: true,
                permissionDenied: false,
                message: "System appearance set to \(preference.title)."
            )
        }
    }

    @discardableResult
    static func setAppearance(_ preference: SystemAppearancePreference) throws -> SystemAppearanceResult {
        let result = applyAppearance(preference)
        guard result.succeeded else {
            throw DisplayIssue(result.message)
        }
        return result
    }

    @discardableResult
    static func openZoomSettings() -> Bool {
        openSettingsPane([
            "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Zoom",
            "x-apple.systempreferences:com.apple.preference.universalaccess?Seeing_Zoom"
        ])
    }

    @discardableResult
    static func openDisplaySettings() -> Bool {
        openSettingsPane([
            "x-apple.systempreferences:com.apple.Displays-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.displays"
        ])
    }

    @discardableResult
    static func openAppearanceSettings() -> Bool {
        openSettingsPane([
            "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.general"
        ])
    }

    @discardableResult
    static func openScreenSharingSettings() -> Bool {
        openSettingsPane([
            "x-apple.systempreferences:com.apple.Sharing-Settings.extension?Services_ScreenSharing",
            "x-apple.systempreferences:com.apple.Sharing-Settings.extension",
            "x-apple.systempreferences:com.apple.preferences.sharing"
        ])
    }

    @discardableResult
    static func openAccessibilityDisplaySettings() -> Bool {
        openSettingsPane([
            "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Seeing_Display",
            "x-apple.systempreferences:com.apple.preference.universalaccess?Seeing_Display"
        ])
    }

    @discardableResult
    static func openAccessibilityPrivacySettings() -> Bool {
        openSettingsPane([
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ])
    }

    @discardableResult
    static func openAutomationPrivacySettings() -> Bool {
        openSettingsPane([
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        ])
    }

    private static func openSettingsPane(_ candidates: [String]) -> Bool {
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return true
            }
        }
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            return NSWorkspace.shared.open(appURL)
        }
        return false
    }
}
