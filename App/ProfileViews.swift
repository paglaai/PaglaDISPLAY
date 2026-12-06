import SwiftUI

struct DisplayProfiles: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    var body: some View {
        DesignSection("Display profile") {
            let candidates = model.displays.filter { !$0.asleep && ($0.active || $0.mirrored) }
            Picker("Preferred display", selection: Binding(get: { controls.profile.selected }, set: { selected in
                controls.update { $0.selected = selected; $0.mode = nil }
            })) {
                Text("Automatic · primary").tag(Hardware?.none)
                ForEach(candidates) { d in Text("\(d.name) · \(d.id)").tag(Optional(d.hardware)) }
                if let saved = controls.profile.selected, !candidates.contains(where: { $0.hardware == saved }) {
                    Text("Saved display · offline").tag(Optional(saved))
                }
            }
            let matched = candidates.filter { d in
                controls.profile.selected.map { $0 == d.hardware } ?? d.primary
            }
            if matched.count == 1, let d = matched.first {
                Picker("Resolution & refresh", selection: Binding(get: { controls.profile.mode }, set: { mode in
                    controls.update { $0.mode = mode; $0.selected = d.hardware }
                })) {
                    Text("Keep current mode").tag(Mode?.none)
                    ForEach(d.modes, id: \.self) { mode in
                        Text("\(mode.summary) · \(mode.pixelsWide) × \(mode.pixelsHigh) px").tag(Optional(mode))
                    }
                    if let saved = controls.profile.mode, !d.modes.contains(saved) {
                        Text("Saved mode unavailable").tag(Optional(saved))
                    }
                }
            }
            ForEach(Action.allCases) { action in
                LabeledContent {
                    Button("Preview…") { controls.request(action) }.disabled(controls.unavailable(action) != nil)
                } label: {
                    Text(action.title)
                    if let reason = controls.unavailable(action) { Text(reason) }
                }
            }
        }
    }
}

struct ShortcutSettings: View {
    @ObservedObject var controls: Controls
    @State private var captureError: String?
    var body: some View {
        DesignSection("Global shortcuts") {
            ForEach(Action.allCases) { action in
                LabeledContent {
                    Button(controls.profile.shortcuts[action.rawValue]?.label ?? "Record…") {
                        captureError = nil
                        controls.editShortcut(action)
                    }
                    Button("Clear") { controls.update { $0.shortcuts[action.rawValue] = nil } }
                        .disabled(controls.profile.shortcuts[action.rawValue] == nil)
                } label: {
                    Text(action.title)
                    if let error = controls.conflicts[action] { DesignWarning(text: error) }
                }
            }
            Button("Reset to defaults") { controls.update { $0.shortcuts = KeyBinding.defaults } }
            Text("Shortcuts open a preview in the logged-in session. They are unavailable at the login screen and FileVault unlock.")
                .font(PaglaDesign.small).foregroundStyle(PaglaDesign.muted)
        }
        .sheet(item: $controls.recording, onDismiss: controls.finishRecording) { action in
            VStack(alignment: .leading, spacing: 12) {
                Text(action.title).font(PaglaDesign.wordmark)
                Text("Press a letter or number with Control, Option, or Command. Escape cancels. Key labels use US keyboard positions.")
                if let error = captureError { DesignWarning(text: error) }
                KeyRecorder { binding in
                    guard let binding else { controls.recording = nil; return }
                    guard binding.valid else { captureError = "Choose a modified letter or number."; return }
                    guard !controls.profile.shortcuts.contains(where: { $0.key != action.rawValue && $0.value == binding }) else {
                        captureError = "Another profile already uses this shortcut."; return
                    }
                    controls.update { $0.shortcuts[action.rawValue] = binding }
                    controls.recording = nil
                }.frame(width: 1, height: 1)
                Button("Cancel") { controls.recording = nil }
            }.padding(24).frame(width: 384).font(PaglaDesign.body)
                .foregroundStyle(PaglaDesign.ink).background(PaglaDesign.paper)
        }
    }
}

struct AccountsSettings: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    private let sharedStore = SharedProfileStore()

    @State private var selectedUsername: String = NSUserName()
    @State private var savedUsernames: [String] = []
    @State private var customUsername = ""
    @State private var preferredDisplay: Hardware?
    @State private var preferredMode: Mode?
    @State private var presetName: String = ""
    @State private var zoomScaleNote: String = ""
    @State private var headlessSafeMode: Bool = false
    @State private var appearance: SystemAppearancePreference = .system
    @State private var wallpaperPath: String?
    @State private var screensaverNote: String = ""
    @State private var idleMinutesText: String = ""
    @State private var hasSavedProfile = false
    @State private var statusMessage: String?
    @State private var userAgentInstalled = SharedLaunchAgent.isInstalled(at: SharedLaunchAgent.userPlistURL)
    @State private var globalAgentInstalled = SharedLaunchAgent.isInstalled(at: SharedLaunchAgent.globalPlistURL)

    private var availableUsernames: [String] {
        var set = Set<String>([NSUserName()])
        if let machineAccounts = model.machine?.accounts {
            set.formUnion(machineAccounts)
        }
        set.formUnion(savedUsernames)
        return set.sorted()
    }

    var body: some View {
        DesignSection("Session sync status") {
            LabeledContent("Signed-in account", value: NSUserName())
            Text("PaglaDISPLAY automatically syncs the active account’s shared profile on login and fast user switch (`sessionDidBecomeActiveNotification`).")
                .font(PaglaDesign.small)
                .foregroundStyle(PaglaDesign.muted)
            if let report = controls.sharedAccountReport {
                LabeledContent("Last sync") {
                    DesignStatusBadge(
                        text: report.found ? "Synced (\(report.username))" : "No shared file",
                        color: report.found && report.warnings.isEmpty ? PaglaDesign.success : PaglaDesign.info
                    )
                }
                if !report.appliedItems.isEmpty {
                    Text("Applied: " + report.appliedItems.joined(separator: " · "))
                        .font(PaglaDesign.small)
                }
                ForEach(report.warnings, id: \.self) { warning in
                    DesignWarning(text: warning)
                }
            }
            Button("Apply Current Account Profile Now") {
                controls.applySharedAccountProfile(automatic: false)
            }
        }

        DesignSection("Multi-account profile editor") {
            Picker("Local account", selection: $selectedUsername) {
                ForEach(availableUsernames, id: \.self) { user in
                    Text(user == NSUserName() ? "\(user) (Current)" : user).tag(user)
                }
            }
            HStack {
                TextField("Or add account username", text: $customUsername, prompt: Text("Short local username"))
                Button("Select") {
                    do {
                        let valid = try SharedProfileStore.validateUsername(customUsername)
                        if !savedUsernames.contains(valid) { savedUsernames.append(valid) }
                        selectedUsername = valid
                        customUsername = ""
                    } catch {
                        statusMessage = error.localizedDescription
                    }
                }
                .disabled(customUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            let candidates = model.displays.filter { !$0.asleep && ($0.active || $0.mirrored) }
            Picker("Target display", selection: $preferredDisplay) {
                Text("Automatic · primary").tag(Hardware?.none)
                ForEach(candidates) { d in
                    Text("\(d.name) · \(d.id)").tag(Optional(d.hardware))
                }
                if let saved = preferredDisplay, !candidates.contains(where: { $0.hardware == saved }) {
                    Text("Saved display · offline").tag(Optional(saved))
                }
            }
            .onChange(of: preferredDisplay) { _, newDisplay in
                if newDisplay == nil { preferredMode = nil }
            }

            let matchedDisplay = candidates.first { $0.hardware == preferredDisplay }
            if let d = matchedDisplay {
                Picker("Target resolution & refresh", selection: $preferredMode) {
                    Text("Keep current mode").tag(Mode?.none)
                    ForEach(d.modes, id: \.self) { mode in
                        Text("\(mode.summary) · \(mode.pixelsWide) × \(mode.pixelsHigh) px").tag(Optional(mode))
                    }
                    if let saved = preferredMode, !d.modes.contains(saved) {
                        Text("Saved mode unavailable").tag(Optional(saved))
                    }
                }
            } else if let mode = preferredMode {
                LabeledContent("Saved resolution", value: mode.summary)
            }

            Picker("Layout preset", selection: $presetName) {
                Text("None (use target display or safe mode)").tag("")
                ForEach(controls.presets.items) { preset in
                    Text(preset.name).tag(preset.name)
                }
                if !presetName.isEmpty && !controls.presets.items.contains(where: { $0.name == presetName }) {
                    Text("\(presetName) (saved)").tag(presetName)
                }
            }

            LabeledContent("Zoom / scaling note") {
                TextField("Zoom / scaling note", text: $zoomScaleNote, prompt: Text("e.g. 1680×1050 HiDPI")).labelsHidden().frame(maxWidth: 260)
            }
            Toggle("Headless safe mode (auto-mirror external)", isOn: $headlessSafeMode)
            Picker("System theme", selection: $appearance) {
                ForEach(SystemAppearancePreference.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)

            LabeledContent {
                HStack {
                    Button("Choose image…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.image]
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        do {
                            _ = try SharedProfileStore.validateWallpaperImage(at: url.path)
                            wallpaperPath = url.path
                            statusMessage = nil
                        } catch {
                            statusMessage = error.localizedDescription
                        }
                    }
                    if wallpaperPath != nil {
                        Button("Clear") { wallpaperPath = nil }
                    }
                }
            } label: {
                Text(wallpaperPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "No wallpaper selected")
            }

            LabeledContent("Screen saver note") {
                TextField("Screen saver note", text: $screensaverNote, prompt: Text("Name or policy")).labelsHidden().frame(maxWidth: 260)
            }
            LabeledContent("Idle minutes") {
                TextField("Idle minutes", text: $idleMinutesText, prompt: Text("1–1440")).labelsHidden().frame(maxWidth: 140)
            }

            HStack {
                Button("Save Account Profile") {
                    saveEditedProfile()
                }
                .buttonStyle(.borderedProminent)
                .tint(PaglaDesign.accent)
                if hasSavedProfile {
                    Button("Remove Saved Profile", role: .destructive) {
                        if controls.deleteSharedAccountProfile(username: selectedUsername) {
                            refreshSavedUsernames()
                            loadProfile(for: selectedUsername)
                        }
                    }
                }
            }
            if let statusMessage {
                DesignWarning(text: statusMessage)
            }
            Text("Shared profiles are stored as validated JSON under /Users/Shared/PaglaDISPLAY/accounts/<username>.json so all local accounts on this Mac can read their assigned configuration.")
                .font(PaglaDesign.caption)
                .foregroundStyle(PaglaDesign.muted)
        }

        DesignSection("Shared login LaunchAgent") {
            LabeledContent("Current user agent") {
                DesignStatusBadge(
                    text: userAgentInstalled ? "Installed" : "Not installed",
                    color: userAgentInstalled ? PaglaDesign.success : PaglaDesign.muted
                )
            }
            LabeledContent("Global (/Library/LaunchAgents)") {
                DesignStatusBadge(
                    text: globalAgentInstalled ? "Installed" : "Not installed",
                    color: globalAgentInstalled ? PaglaDesign.success : PaglaDesign.muted
                )
            }
            Button("Install Login Agent for \(NSUserName())") {
                do {
                    let execPath = Bundle.main.executablePath ?? SharedLaunchAgent.defaultExecutablePath
                    try SharedLaunchAgent.installUserAgent(executablePath: execPath)
                    refreshAgentStatus()
                    model.report("Installed user LaunchAgent at \(SharedLaunchAgent.userPlistURL.path).")
                } catch {
                    model.report(error.localizedDescription)
                }
            }
            DisclosureGroup("Administrator global LaunchAgent setup") {
                let instructions = SharedLaunchAgent.globalInstallInstructions(stagedPlistPath: SharedLaunchAgent.userPlistURL.path)
                VStack(alignment: .leading, spacing: 8) {
                    Text(instructions)
                        .font(PaglaDesign.caption.monospaced())
                        .textSelection(.enabled)
                    Button("Copy admin command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(instructions, forType: .string)
                        model.report("Copied LaunchAgent admin instructions.")
                    }
                }
                .padding(.top, 4)
            }
            .font(PaglaDesign.small)
        }
        .onAppear {
            refreshSavedUsernames()
            loadProfile(for: selectedUsername)
            refreshAgentStatus()
        }
        .onChange(of: selectedUsername) { _, next in
            loadProfile(for: next)
        }
    }

    private func refreshSavedUsernames() {
        savedUsernames = (try? sharedStore.listUsernames()) ?? []
    }

    private func refreshAgentStatus() {
        userAgentInstalled = SharedLaunchAgent.isInstalled(at: SharedLaunchAgent.userPlistURL)
        globalAgentInstalled = SharedLaunchAgent.isInstalled(at: SharedLaunchAgent.globalPlistURL)
    }

    private func loadProfile(for username: String) {
        statusMessage = nil
        do {
            if let existing = try sharedStore.load(username: username) {
                hasSavedProfile = true
                preferredDisplay = existing.preferredDisplay
                preferredMode = existing.preferredMode
                presetName = existing.presetName ?? ""
                zoomScaleNote = existing.zoomScaleNote
                headlessSafeMode = existing.headlessSafeMode
                appearance = existing.appearance
                wallpaperPath = existing.wallpaperPath
                screensaverNote = existing.screensaverNote
                idleMinutesText = existing.idleMinutes.map(String.init) ?? ""
            } else {
                hasSavedProfile = false
                preferredDisplay = nil
                preferredMode = nil
                presetName = ""
                zoomScaleNote = ""
                headlessSafeMode = false
                appearance = .system
                wallpaperPath = nil
                screensaverNote = ""
                idleMinutesText = ""
            }
        } catch {
            hasSavedProfile = false
            statusMessage = error.localizedDescription
        }
    }

    private func saveEditedProfile() {
        statusMessage = nil
        let trimmedIdle = idleMinutesText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedIdle: Int?
        if trimmedIdle.isEmpty {
            parsedIdle = nil
        } else if let value = Int(trimmedIdle), (1...1440).contains(value) {
            parsedIdle = value
        } else {
            statusMessage = "Idle minutes must be a number from 1 to 1440."
            return
        }

        let trimmedPreset = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = SharedAccountProfile(
            username: selectedUsername,
            preferredDisplay: preferredDisplay,
            preferredMode: preferredDisplay != nil ? preferredMode : nil,
            presetName: trimmedPreset.isEmpty ? nil : trimmedPreset,
            zoomScaleNote: zoomScaleNote.trimmingCharacters(in: .whitespacesAndNewlines),
            headlessSafeMode: headlessSafeMode,
            appearance: appearance,
            wallpaperPath: wallpaperPath,
            screensaverNote: screensaverNote.trimmingCharacters(in: .whitespacesAndNewlines),
            idleMinutes: parsedIdle
        )
        if controls.saveSharedAccountProfile(draft, verifyWallpaperOnDisk: wallpaperPath != nil) {
            hasSavedProfile = true
            refreshSavedUsernames()
            if selectedUsername == NSUserName() {
                controls.applySharedAccountProfile(automatic: false)
            }
        }
    }
}
