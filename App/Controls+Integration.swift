import SwiftUI
import UniformTypeIdentifiers

extension Controls {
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

    // MARK: - Shared Multi-Account Sync, AirPlay & VNC

    func applySharedAccountProfile(automatic: Bool = false) {
        let report = SharedProfileApplier.applyForCurrentUser(store: sharedProfileStore)
        sharedAccountReport = report
        guard report.found else {
            if !report.warnings.isEmpty {
                monitor.report("Account sync (\(report.username)): \(report.warnings.joined(separator: " "))")
            } else if !automatic {
                monitor.report("No shared profile saved for \(report.username).")
            }
            return
        }
        if headlessSafeMode != LoginLayout.headlessSafeModeEnabled {
            headlessSafeMode = LoginLayout.headlessSafeModeEnabled
        }
        if !report.appliedItems.isEmpty {
            monitor.record("Account sync (\(report.username)): \(report.appliedItems.joined(separator: ", ")).")
        }
        if !report.warnings.isEmpty {
            monitor.report("Account sync (\(report.username)): \(report.warnings.joined(separator: " "))")
        } else if !automatic {
            monitor.report("Applied shared profile for \(report.username).")
        }
    }

    @discardableResult
    func saveSharedAccountProfile(_ accountProfile: SharedAccountProfile, verifyWallpaperOnDisk: Bool = true) -> Bool {
        do {
            try sharedProfileStore.save(accountProfile, verifyWallpaperOnDisk: verifyWallpaperOnDisk)
            monitor.record("Saved shared profile for \(accountProfile.username).")
            monitor.report("Saved shared profile for \(accountProfile.username).")
            return true
        } catch {
            monitor.report(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func deleteSharedAccountProfile(username: String) -> Bool {
        do {
            try sharedProfileStore.delete(username: username)
            monitor.record("Removed shared profile for \(username).")
            monitor.report("Removed shared profile for \(username).")
            return true
        } catch {
            monitor.report(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func addAirPlayTarget(name: String, kind: AirPlayTarget.Kind = .airPlay, notes: String = "") -> Bool {
        do {
            var next = airPlayLibrary
            try next.add(name: name, kind: kind, notes: notes)
            try airPlayStore.save(next)
            airPlayLibrary = next
            monitor.report("Saved wireless target \"\(name.trimmingCharacters(in: .whitespacesAndNewlines))\".")
            return true
        } catch {
            monitor.report(error.localizedDescription)
            return false
        }
    }

    func removeAirPlayTarget(id: UUID) {
        var next = airPlayLibrary
        guard next.remove(id: id) else { return }
        do {
            try airPlayStore.save(next)
            airPlayLibrary = next
        } catch {
            monitor.report(error.localizedDescription)
        }
    }

    func connectAirPlayTarget(named name: String) async {
        do {
            let result = try await AirPlayVNCService.connectAirPlayTarget(named: name, promptForAccessibility: true)
            if result.connected {
                var next = airPlayLibrary
                next.markConnected(named: result.targetName)
                try? airPlayStore.save(next)
                airPlayLibrary = next
            }
            monitor.record("AirPlay target \(result.targetName): connected=\(result.connected)")
            monitor.report(result.message)
        } catch {
            monitor.report(error.localizedDescription)
        }
    }

    func refreshVNCStatus() async {
        vncStatus = await AirPlayVNCService.probeVNCReadiness()
    }
}
