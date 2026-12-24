import AppKit
import Carbon
import ServiceManagement

@MainActor
enum LoginLayout {
    // Per-account consent is local to this Mac and is never imported with a display profile.
    static let preferenceKey = "useSavedLayoutAtLogin"
    static let legacyPreferenceKey = "useSanctumLoginLayout"
    static let headlessSafeModeKey = "headlessSafeModeAutoMirror"

    @discardableResult
    static func migrateLegacyPreferenceIfNeeded(defaults: UserDefaults = .standard) -> String? {
        guard defaults.object(forKey: preferenceKey) == nil,
              let legacyBool = defaults.object(forKey: legacyPreferenceKey) as? Bool else {
            return nil
        }
        defaults.set(legacyBool, forKey: preferenceKey)
        return "Migrated login layout preference (\(legacyPreferenceKey) → \(preferenceKey): \(legacyBool ? "on" : "off"))."
    }

    static var headlessSafeModeEnabled: Bool {
        get { (UserDefaults.standard.object(forKey: headlessSafeModeKey) as? Bool) ?? false }
        set { UserDefaults.standard.set(newValue, forKey: headlessSafeModeKey) }
    }

    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    static var foregroundSession: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?[kCGSessionOnConsoleKey as String] as? Bool == true
            && session?[kCGSessionLoginDoneKey as String] as? Bool == true
    }

    static func enable() throws -> SMAppService.Status {
        let service = SMAppService.mainApp
        if service.status != .enabled && service.status != .requiresApproval { try service.register() }
        let status = service.status
        guard status == .enabled || status == .requiresApproval else {
            throw DisplayIssue("macOS did not register PaglaDISPLAY for this account (status \(status.rawValue)).")
        }
        UserDefaults.standard.set(true, forKey: preferenceKey)
        return status
    }

    static func stableSnapshot(
        read: @MainActor () throws -> [Display] = DisplayService.inventory,
        pause: @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }
    ) async throws -> Layout {
        var previous: Layout?
        var consecutive = 0
        var reason = "The displays are still changing."
        // Brief bounded sampling also handles displays arriving before callback registration.
        for _ in 0..<30 {
            try await pause()
            try Task.checkCancellation()
            do {
                let current = try Layout(displays: read(), selected: nil)
                consecutive = previous == current ? consecutive + 1 : 1
                previous = current
                if consecutive == 3 { return current }
                reason = "The displays are still changing."
            } catch {
                previous = nil
                consecutive = 0
                reason = error.localizedDescription
            }
        }
        throw DisplayIssue("Login layout skipped. \(reason)")
    }
}
