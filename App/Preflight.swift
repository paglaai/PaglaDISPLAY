import AppKit
import CoreText
import Darwin
import IOKit
import OpenDirectory
import ServiceManagement
import SwiftUI

struct MachineInventory: Sendable {
    let model, processor, account: String
    let accounts, inputDevices: [String]
    let notes: [String]
    let scanned: Date

    static func scan() -> Self {
        var notes: [String] = []
        var accounts: [String] = []
        do {
            let node = try ODNode(session: ODSession.default(), type: UInt32(kODNodeTypeLocalNodes))
            let attributes: [String] = [kODAttributeTypeRecordName, kODAttributeTypeUniqueID, "dsAttrTypeNative:IsHidden"]
            let query = try ODQuery(node: node, forRecordTypes: kODRecordTypeUsers, attribute: nil,
                                    matchType: UInt32(kODMatchAny), queryValues: nil,
                                    returnAttributes: attributes, maximumResults: 0)
            for case let record as ODRecord in try query.resultsAllowingPartial(false) {
                let attrs = try record.recordDetails(forAttributes: attributes)
                let id = (attrs[kODAttributeTypeUniqueID] as? [String])?.first.flatMap(Int.init) ?? -1
                if id >= 500, !record.recordName.hasPrefix("_"),
                   (attrs["dsAttrTypeNative:IsHidden"] as? [String])?.first != "1" { accounts.append(record.recordName) }
            }
        } catch { notes.append("Local account directory unavailable. The current account is shown.") }

        var devices: Set<String> = []
        var iterator: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator) == KERN_SUCCESS {
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                if property("PrimaryUsagePage") as? Int == 1,
                   let usage = property("PrimaryUsage") as? Int, [1, 2, 6, 7].contains(usage) {
                    devices.insert(property("Product") as? String ?? (usage >= 6 ? "Keyboard" : "Pointing device"))
                }
            }
        } else { notes.append("Input-device registry unavailable.") }
        return Self(model: sysctlText("hw.model") ?? "Unavailable", processor: sysctlText("machdep.cpu.brand_string") ?? "Unavailable",
                    account: NSUserName(), accounts: accounts.sorted(), inputDevices: devices.sorted(), notes: notes, scanned: .now)
    }

    private static func sysctlText(_ key: String) -> String? {
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, (1...1024).contains(size) else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(key, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}

private struct ActivitySample {
    let ticks: [UInt32]?
    let wiredBytes: UInt64?

    static func read() -> Self {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var cpu = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / MemoryLayout<integer_t>.size)
        let cpuResult = withUnsafeMutablePointer(to: &cpu) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        var vm = vm_statistics64()
        count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let memoryResult = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        let (user, system, idle, nice) = cpu.cpu_ticks
        return Self(ticks: cpuResult == KERN_SUCCESS ? [user, system, idle, nice] : nil,
                    wiredBytes: memoryResult == KERN_SUCCESS ? UInt64(vm.wire_count) * UInt64(getpagesize()) : nil)
    }
    func utilization(since previous: Self?) -> String? {
        guard let ticks, let old = previous?.ticks else { return nil }
        let delta = zip(ticks, old).map { UInt64($0 &- $1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return nil }
        return (1 - Double(delta[2]) / Double(total)).formatted(.percent.precision(.fractionLength(0)))
    }
}

struct DuplicateFontEntry: Equatable, Sendable, Identifiable {
    let filename: String
    let userURL: URL
    let systemURL: URL
    let userSize: Int64
    let systemSize: Int64
    let userVersion: String?
    let systemVersion: String?
    var id: String { filename }
}

enum FontDuplicateChecker {
    private static let maxScannedEntries = 500

    static var defaultUserFontsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Fonts", directoryHint: .isDirectory)
    }

    static var defaultSystemFontsDirectory: URL {
        URL(fileURLWithPath: "/Library/Fonts", isDirectory: true)
    }

    static func scan(
        userFontsDir: URL = defaultUserFontsDirectory,
        systemFontsDir: URL = defaultSystemFontsDirectory
    ) -> [DuplicateFontEntry] {
        let fm = FileManager.default
        guard let userEntries = try? fm.contentsOfDirectory(
            at: userFontsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [DuplicateFontEntry] = []
        for userURL in userEntries.prefix(maxScannedEntries) {
            let filename = userURL.lastPathComponent
            let systemURL = systemFontsDir.appending(path: filename)
            var userStat = stat()
            var systemStat = stat()
            guard Darwin.lstat(userURL.path, &userStat) == 0,
                  (userStat.st_mode & S_IFMT) == S_IFREG,
                  Darwin.lstat(systemURL.path, &systemStat) == 0,
                  (systemStat.st_mode & S_IFMT) == S_IFREG else {
                continue
            }
            let userSize = Int64(userStat.st_size)
            let systemSize = Int64(systemStat.st_size)
            let userVersion = fontVersion(at: userURL)
            let systemVersion = fontVersion(at: systemURL)
            let sizeDiffers = userSize != systemSize
            let versionDiffers = userVersion != nil && systemVersion != nil && userVersion != systemVersion
            if sizeDiffers || versionDiffers {
                results.append(DuplicateFontEntry(
                    filename: filename,
                    userURL: userURL,
                    systemURL: systemURL,
                    userSize: userSize,
                    systemSize: systemSize,
                    userVersion: userVersion,
                    systemVersion: systemVersion
                ))
            }
        }
        return results.sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
    }

    static func trashUserDuplicates(
        _ entries: [DuplicateFontEntry],
        clearUserCache: Bool = true
    ) -> (trashed: Int, errors: [String]) {
        var trashed = 0
        var errors: [String] = []
        for entry in entries {
            var st = stat()
            guard Darwin.lstat(entry.userURL.path, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFREG,
                  st.st_uid == Darwin.getuid() else {
                errors.append("Skipped \(entry.filename) (not a regular user-owned file).")
                continue
            }
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: entry.userURL, resultingItemURL: &resulting)
                trashed += 1
            } catch {
                errors.append("\(entry.filename): \(error.localizedDescription)")
            }
        }
        if clearUserCache && trashed > 0 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/atsutil")
            process.arguments = ["databases", "-removeUser"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus != 0 {
                    errors.append("atsutil exited with status \(process.terminationStatus).")
                }
            } catch {
                errors.append("Could not run atsutil: \(error.localizedDescription)")
            }
        }
        return (trashed, errors)
    }

    private static func fontVersion(at url: URL) -> String? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first else {
            return nil
        }
        let font = CTFontCreateWithFontDescriptor(first, 0, nil)
        return CTFontCopyName(font, kCTFontVersionNameKey) as String?
    }
}

@MainActor
struct DisplayAccessibilityState: Equatable, Sendable {
    let primaryBackingScale: CGFloat
    let reduceTransparency: Bool
    let increaseContrast: Bool
    let reduceMotion: Bool
    let disableCursorMagnification: Bool?
    let tableViewDefaultSizeMode: Int?
    let reduceDesktopTinting: Bool?

    var isNonRetina: Bool { primaryBackingScale == 1.0 }

    static func readCurrent() -> Self {
        let scale = NSScreen.main?.backingScaleFactor ?? NSScreen.screens.first?.backingScaleFactor ?? 0
        let ws = NSWorkspace.shared
        let cursorDisable = CFPreferencesCopyAppValue(
            "CGDisableCursorLocationMagnification" as CFString,
            "com.apple.universalaccess" as CFString
        ) as? Bool
        let tableMode = CFPreferencesCopyAppValue(
            "NSTableViewDefaultSizeMode" as CFString,
            kCFPreferencesAnyApplication
        ) as? Int
        let reduceTint = CFPreferencesCopyAppValue(
            "AppleReduceDesktopTinting" as CFString,
            kCFPreferencesAnyApplication
        ) as? Bool
        return Self(
            primaryBackingScale: scale,
            reduceTransparency: ws.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: ws.accessibilityDisplayShouldIncreaseContrast,
            reduceMotion: ws.accessibilityDisplayShouldReduceMotion,
            disableCursorMagnification: cursorDisable,
            tableViewDefaultSizeMode: tableMode,
            reduceDesktopTinting: reduceTint
        )
    }
}

struct PreflightView: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    let openDisplays, openAppearance: () -> Void
    @State private var utilization = "Sampling…"
    @State private var wired = "Sampling…"
    @State private var launchAgentAudit = SharedLaunchAgent.audit()
    @State private var hdmiFindings: [LegacyHDMIFinding] = []
    @State private var duplicateFonts: [DuplicateFontEntry] = []
    @State private var didScanDiagnostics = false
    @State private var confirmTrashFonts = false
    @State private var confirmTrashUserPlist = false
    @State private var accessibilityState = DisplayAccessibilityState.readCurrent()
    @Environment(\.controlActiveState) private var activeState
    var body: some View {
        DisplayStatusWidget(model: model, controls: controls)
        if !launchAgentAudit.warnings.isEmpty {
            DesignSection("LaunchAgent & login policy") {
                ForEach(launchAgentAudit.warnings, id: \.self) { warning in
                    DesignWarning(text: warning)
                }
                HStack(spacing: 10) {
                    if launchAgentAudit.hasDuplicatePlists {
                        Button("Move duplicate user plist to Trash…") {
                            confirmTrashUserPlist = true
                        }
                    }
                    if launchAgentAudit.requiresBTMApproval {
                        Button("Open Login Items & Extensions…") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    }
                }
            }
            .confirmationDialog(
                "Move duplicate user LaunchAgent to Trash?",
                isPresented: $confirmTrashUserPlist,
                titleVisibility: .visible
            ) {
                Button("Move to Trash", role: .destructive) {
                    do {
                        _ = try SharedLaunchAgent.trashDuplicateUserPlist()
                        launchAgentAudit = SharedLaunchAgent.audit()
                        model.report("Moved duplicate user LaunchAgent to Trash.")
                    } catch {
                        model.report(error.localizedDescription)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes ~/Library/LaunchAgents/\(SharedLaunchAgent.label).plist because the global LaunchAgent is already installed.")
            }
        }
        DesignSection("Recommended for this setup") {
            Text(model.recommendation)
            let layout = try? Layout(displays: model.displays, selected: nil)
            if let layout, let saved = controls.presets.preferred(for: layout) {
                LabeledContent("Your default", value: saved.name)
                Button("Preview default…") { controls.requestPreset(saved) }.disabled(controls.presetIssue(saved, displays: model.displays) != nil)
            } else if let layout {
                Button("Preview recommendation…", action: controls.requestRecommendation)
                    .disabled((try? layout.recommended(
                        displays: model.displays,
                        builtInMarkedUnusable: controls.builtInMarkedUnusable,
                        headlessSafeMode: controls.headlessSafeMode
                    ).matches(layout)) == true)
            }
        }
        if !hdmiFindings.isEmpty || !duplicateFonts.isEmpty || accessibilityState.isNonRetina {
            DesignSection("Display & upgrade diagnostics") {
                ForEach(hdmiFindings) { finding in
                    DesignWarning(text: finding.hint)
                }
                if !duplicateFonts.isEmpty {
                    let samples = duplicateFonts.prefix(5).map(\.filename).joined(separator: ", ")
                    let extra = duplicateFonts.count > 5 ? " (+\(duplicateFonts.count - 5) more)" : ""
                    VStack(alignment: .leading, spacing: 8) {
                        DesignWarning(text: "\(duplicateFonts.count) stale duplicate font(s) differ between ~/Library/Fonts and /Library/Fonts: \(samples)\(extra).")
                        Button("Move stale user fonts to Trash…") {
                            confirmTrashFonts = true
                        }
                    }
                }
                if accessibilityState.isNonRetina {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Non-Retina (1×) primary display accessibility readout")
                            .font(PaglaDesign.heading)
                        LabeledContent("Reduce transparency", value: accessibilityState.reduceTransparency ? "On" : "Off")
                        LabeledContent("Increase contrast", value: accessibilityState.increaseContrast ? "On" : "Off")
                        LabeledContent("Reduce motion", value: accessibilityState.reduceMotion ? "On" : "Off")
                        LabeledContent("Disable cursor shake zoom", value: accessibilityState.disableCursorMagnification.map { $0 ? "On" : "Off" } ?? "System default")
                        LabeledContent("Sidebar/table icon size mode", value: accessibilityState.tableViewDefaultSizeMode.map(String.init) ?? "System default")
                        LabeledContent("Reduce desktop tinting", value: accessibilityState.reduceDesktopTinting.map { $0 ? "On" : "Off" } ?? "System default")
                        Button("Accessibility → Display…") {
                            _ = SystemControl.openAccessibilityDisplaySettings()
                        }
                    }
                }
            }
            .confirmationDialog(
                "Move \(duplicateFonts.count) stale user font(s) to Trash?",
                isPresented: $confirmTrashFonts,
                titleVisibility: .visible
            ) {
                Button("Move to Trash & Clear Font Cache", role: .destructive) {
                    let outcome = FontDuplicateChecker.trashUserDuplicates(duplicateFonts, clearUserCache: true)
                    duplicateFonts = FontDuplicateChecker.scan()
                    if outcome.errors.isEmpty {
                        model.report("Moved \(outcome.trashed) stale user font(s) to Trash and cleared the user font cache.")
                    } else {
                        model.report("Moved \(outcome.trashed) font(s). Notes: \(outcome.errors.joined(separator: " "))")
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Moves differing duplicate files from ~/Library/Fonts to macOS Trash and runs atsutil databases -removeUser. /Library/Fonts is untouched.")
            }
        }
        DesignSection("Quick settings") {
            LabeledContent("Desktop", value: model.topology)
            LabeledContent("Wallpaper preference", value: controls.profile.wallpaperPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "System managed")
            HStack {
                Button("Display settings", action: openDisplays)
                Button("Appearance and login", action: openAppearance)
            }
        }
        DesignSection("Mac and devices") {
            if let machine = model.machine {
                LabeledContent("Mac model", value: machine.model)
                LabeledContent("Processor", value: machine.processor)
                LabeledContent("macOS", value: ProcessInfo.processInfo.operatingSystemVersionString)
                LabeledContent("Current account", value: machine.account)
                DisclosureGroup("Local user accounts (\(machine.accounts.count))") {
                    Text(machine.accounts.isEmpty ? "No visible local user records returned." : machine.accounts.joined(separator: ", "))
                }
                LabeledContent("Keyboards and pointers", value: machine.inputDevices.isEmpty ? "None identified" : machine.inputDevices.joined(separator: ", "))
                LabeledContent("Displays", value: model.displays.map(\.name).joined(separator: ", "))
                ForEach(machine.notes, id: \.self) { DesignWarning(text: $0) }
                LabeledContent("Last scan", value: machine.scanned.formatted())
            } else { ProgressView("Reading local hardware…") }
            Button("Rescan hardware and accounts", action: model.scanMachine)
        }
        DesignSection("System activity") {
            LabeledContent("System CPU in use", value: utilization)
            LabeledContent("Wired memory", value: wired)
            LabeledContent("Installed memory", value: Int64(ProcessInfo.processInfo.physicalMemory).formatted(.byteCount(style: .memory)))
            LabeledContent("Low Power Mode", value: ProcessInfo.processInfo.isLowPowerModeEnabled ? "On" : "Off")
            HStack {
                Button("Activity Monitor…") {
                    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor"),
                          NSWorkspace.shared.open(url) else { model.report("Activity Monitor could not be opened."); return }
                }
                Button("System Settings…") { AppearanceService.settings(monitor: model) }
            }
        }.task(id: activeState) {
            guard activeState != .inactive else { return }
            launchAgentAudit = SharedLaunchAgent.audit()
            accessibilityState = DisplayAccessibilityState.readCurrent()
            if !didScanDiagnostics {
                let scans = await Task.detached(priority: .utility) {
                    (LegacyHDMIDetector.scan(), FontDuplicateChecker.scan())
                }.value
                guard !Task.isCancelled else { return }
                hdmiFindings = scans.0
                duplicateFonts = scans.1
                didScanDiagnostics = true
            }
            var last: ActivitySample?
            while !Task.isCancelled {
                let sample = ActivitySample.read()
                utilization = sample.utilization(since: last) ?? (sample.ticks == nil ? "Unavailable" : "Sampling…")
                wired = sample.wiredBytes.map { Int64($0).formatted(.byteCount(style: .memory)) } ?? "Unavailable"
                last = sample
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}
