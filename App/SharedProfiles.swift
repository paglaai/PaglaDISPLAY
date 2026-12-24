import AppKit
import Darwin
import Foundation
import ImageIO
import ServiceManagement
import UniformTypeIdentifiers

struct SharedAccountProfile: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int = Self.currentVersion
    var username: String
    var preferredDisplay: Hardware?
    var preferredMode: Mode?
    var presetName: String?
    var zoomScaleNote: String = ""
    var headlessSafeMode: Bool = false
    var appearance: SystemAppearancePreference = .system
    var wallpaperPath: String?
    var screensaverNote: String = ""
    var idleMinutes: Int?
    var updatedAt: Date = .now
    var updatedBy: String = NSUserName()

    func validate() throws {
        guard version == Self.currentVersion else {
            throw DisplayIssue("Unsupported shared profile version \(version).")
        }
        _ = try SharedProfileStore.validateUsername(username)

        if let preferredMode {
            guard preferredDisplay != nil,
                  preferredMode.width > 0,
                  preferredMode.height > 0,
                  preferredMode.pixelsWide > 0,
                  preferredMode.pixelsHigh > 0,
                  preferredMode.hz.isFinite,
                  preferredMode.hz >= 0 else {
                throw DisplayIssue("Invalid preferred display mode in shared profile.")
            }
        }

        if let presetName {
            let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...64).contains(trimmed.count),
                  trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw DisplayIssue("Invalid preset name in shared profile.")
            }
        }

        guard zoomScaleNote.count <= 128,
              zoomScaleNote.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DisplayIssue("Zoom/scale note must be 128 characters or fewer.")
        }

        guard screensaverNote.count <= 256,
              screensaverNote.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DisplayIssue("Screen saver note must be 256 characters or fewer.")
        }

        if let idleMinutes {
            guard (1...1440).contains(idleMinutes) else {
                throw DisplayIssue("Screen saver idle minutes must be between 1 and 1440.")
            }
        }

        if let wallpaperPath {
            try SharedProfileStore.validateWallpaperPathSyntax(wallpaperPath)
        }

        guard (1...64).contains(updatedBy.count),
              updatedBy.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DisplayIssue("Invalid updatedBy field in shared profile.")
        }
    }
}

struct SharedProfileApplyReport: Equatable, Sendable {
    let username: String
    let found: Bool
    let appliedItems: [String]
    let warnings: [String]
}

struct SharedProfileStore: Sendable {
    static let defaultRootDirectory = URL(fileURLWithPath: "/Users/Shared/PaglaDISPLAY", isDirectory: true)
    static let maxProfileBytes = 131_072 // 128 KB
    static let maxWallpaperBytes = 67_108_864 // 64 MB
    static let maxAccountsListed = 128

    let rootDirectory: URL
    var accountsDirectory: URL { rootDirectory.appending(path: "accounts", directoryHint: .isDirectory) }

    init(rootDirectory: URL = SharedProfileStore.defaultRootDirectory) {
        self.rootDirectory = rootDirectory
    }

    static func validateUsername(_ username: String) throws -> String {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == username,
              (1...64).contains(trimmed.count),
              !trimmed.hasPrefix("."),
              !trimmed.contains("..") else {
            throw DisplayIssue("Invalid local account name.")
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw DisplayIssue("Account name contains unsupported characters.")
        }
        return trimmed
    }

    static func validateWallpaperPathSyntax(_ path: String) throws {
        guard path.hasPrefix("/"),
              path.utf8.count <= 4096,
              !path.contains("\0"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DisplayIssue("Invalid wallpaper file path.")
        }
        let url = URL(fileURLWithPath: path)
        guard !url.pathComponents.contains("..") else {
            throw DisplayIssue("Wallpaper path cannot contain parent-directory traversal.")
        }
        let ext = url.pathExtension
        guard !ext.isEmpty,
              let utType = UTType(filenameExtension: ext),
              utType.conforms(to: .image) else {
            throw DisplayIssue("Wallpaper path must point to a supported image file.")
        }
    }

    static func validateAncestorDirectories(of url: URL, allowMissingTrailingComponents: Bool = false) throws {
        try SafeFileIO.validateAncestorDirectories(of: url, allowMissingTrailingComponents: allowMissingTrailingComponents)
    }

    private final class FDStreamContext {
        let fd: Int32
        let size: off_t
        var offset: off_t = 0
        init(fd: Int32, size: off_t) {
            self.fd = fd
            self.size = size
        }
    }

    private static func isValidImageHeader(fd: Int32, byteSize: off_t) -> Bool {
        guard byteSize > 0 else { return false }
        let context = FDStreamContext(fd: fd, size: byteSize)
        let infoPointer = Unmanaged.passRetained(context).toOpaque()
        var callbacks = CGDataProviderSequentialCallbacks(
            version: 0,
            getBytes: { info, buffer, count in
                guard let info else { return 0 }
                let ctx = Unmanaged<FDStreamContext>.fromOpaque(info).takeUnretainedValue()
                let remaining = Int(max(0, ctx.size - ctx.offset))
                let toRead = min(count, remaining)
                guard toRead > 0 else { return 0 }
                var total = 0
                while total < toRead {
                    let n = Darwin.pread(ctx.fd, buffer.advanced(by: total), toRead - total, ctx.offset + off_t(total))
                    if n > 0 {
                        total += n
                    } else if n == 0 {
                        break
                    } else if errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
                ctx.offset += off_t(total)
                return total
            },
            skipForward: { info, count in
                guard let info else { return 0 }
                let ctx = Unmanaged<FDStreamContext>.fromOpaque(info).takeUnretainedValue()
                let remaining = ctx.size - ctx.offset
                let skipped = min(max(0, count), remaining)
                ctx.offset += skipped
                return skipped
            },
            rewind: { info in
                guard let info else { return }
                Unmanaged<FDStreamContext>.fromOpaque(info).takeUnretainedValue().offset = 0
            },
            releaseInfo: { info in
                guard let info else { return }
                Unmanaged<FDStreamContext>.fromOpaque(info).release()
            }
        )
        guard let provider = CGDataProvider(sequentialInfo: infoPointer, callbacks: &callbacks) else {
            Unmanaged<FDStreamContext>.fromOpaque(infoPointer).release()
            return false
        }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithDataProvider(provider, options) else {
            return false
        }
        return CGImageSourceGetCount(source) > 0
    }

    static func validateWallpaperImage(at path: String) throws -> URL {
        try validateWallpaperPathSyntax(path)
        let url = URL(fileURLWithPath: path)
        try validateAncestorDirectories(of: url)
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            let err = errno
            if err == ELOOP {
                throw DisplayIssue("Refusing symbolic link wallpaper image.")
            }
            throw DisplayIssue("Wallpaper image is unreadable or missing.")
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw DisplayIssue("Wallpaper path must be a regular image file.")
        }
        try Self.verifyTrustedOwnershipAndPermissions(stat: st, label: url.lastPathComponent)
        guard st.st_size >= 0, st.st_size <= Int64(maxWallpaperBytes) else {
            throw DisplayIssue("\(url.lastPathComponent) exceeds \(maxWallpaperBytes) bytes.")
        }
        guard isValidImageHeader(fd: fd, byteSize: st.st_size) else {
            throw DisplayIssue("The selected wallpaper image is unsupported or corrupted.")
        }
        return url
    }

    func fileURL(for username: String) throws -> URL {
        let valid = try Self.validateUsername(username)
        let url = accountsDirectory.appending(path: "\(valid).json")
        guard url.deletingLastPathComponent().standardizedFileURL == accountsDirectory.standardizedFileURL else {
            throw DisplayIssue("Resolved account profile path escaped the shared accounts directory.")
        }
        return url
    }

    func load(username: String = NSUserName()) throws -> SharedAccountProfile? {
        try verifySafeSharedDirectoriesIfPresent()
        let url = try fileURL(for: username)
        guard let (bytes, _) = try SafeFileIO.readData(from: url, maxBytes: Self.maxProfileBytes, validateStat: { st in
            try Self.verifyTrustedOwnershipAndPermissions(stat: st, label: url.lastPathComponent)
        }) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let profile = try decoder.decode(SharedAccountProfile.self, from: bytes)
        try profile.validate()
        let normalizedRequested = try Self.validateUsername(username)
        guard profile.username == normalizedRequested else {
            throw DisplayIssue("Shared profile username mismatch.")
        }
        return profile
    }

    func save(_ profile: SharedAccountProfile, verifyWallpaperOnDisk: Bool = false) throws {
        try profile.validate()
        if verifyWallpaperOnDisk, let wallpaperPath = profile.wallpaperPath {
            _ = try Self.validateWallpaperImage(at: wallpaperPath)
        }
        try verifySafeSharedDirectoriesIfPresent()
        try SafeFileIO.ensureSafeDirectory(rootDirectory, posixPermissions: 0o755)
        try SafeFileIO.ensureSafeDirectory(accountsDirectory, posixPermissions: 0o755)
        try verifySafeSharedDirectoriesIfPresent()

        let url = try fileURL(for: profile.username)
        var existingStat = stat()
        if Darwin.lstat(url.path, &existingStat) == 0 {
            guard (existingStat.st_mode & S_IFMT) == S_IFREG else {
                throw DisplayIssue("Refusing non-regular file at \(url.lastPathComponent).")
            }
            try Self.verifyTrustedOwnershipAndPermissions(stat: existingStat, label: url.lastPathComponent)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode(profile)
        try SafeFileIO.writeData(bytes, to: url, maxBytes: Self.maxProfileBytes, posixPermissions: 0o644)
    }

    @discardableResult
    func delete(username: String) throws -> URL? {
        try verifySafeSharedDirectoriesIfPresent()
        let url = try fileURL(for: username)
        try Self.validateAncestorDirectories(of: url, allowMissingTrailingComponents: true)

        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let err = errno
            if err == ENOENT { return nil }
            if err == ELOOP {
                throw DisplayIssue("Refusing to remove symbolic link at \(url.lastPathComponent).")
            }
            throw DisplayIssue("Could not open \(url.lastPathComponent) for deletion.")
        }
        defer { Darwin.close(fd) }

        var fdStat = stat()
        guard Darwin.fstat(fd, &fdStat) == 0 else {
            throw DisplayIssue("Could not inspect \(url.lastPathComponent) for deletion.")
        }
        guard (fdStat.st_mode & S_IFMT) == S_IFREG else {
            throw DisplayIssue("Refusing to remove non-regular file at \(url.lastPathComponent).")
        }
        try Self.verifyTrustedOwnershipAndPermissions(stat: fdStat, label: url.lastPathComponent)

        var pathStat = stat()
        guard Darwin.lstat(url.path, &pathStat) == 0 else {
            if errno == ENOENT { return nil }
            throw DisplayIssue("Could not verify \(url.lastPathComponent) before deletion.")
        }
        guard pathStat.st_dev == fdStat.st_dev, pathStat.st_ino == fdStat.st_ino else {
            throw DisplayIssue("Refusing to delete a changed profile file.")
        }

        var trashedURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashedURL)
        return trashedURL as URL?
    }

    func listUsernames() throws -> [String] {
        try verifySafeSharedDirectoriesIfPresent()
        var dirStat = stat()
        guard Darwin.lstat(accountsDirectory.path, &dirStat) == 0 else { return [] }
        let entries = try FileManager.default.contentsOfDirectory(
            at: accountsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        var usernames: [String] = []
        for entry in entries.prefix(Self.maxAccountsListed) {
            guard entry.pathExtension == "json" else { continue }
            var st = stat()
            guard Darwin.lstat(entry.path, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFREG,
                  (try? Self.verifyTrustedOwnershipAndPermissions(stat: st, label: entry.lastPathComponent)) != nil else {
                continue
            }
            let name = entry.deletingPathExtension().lastPathComponent
            if let valid = try? Self.validateUsername(name) {
                usernames.append(valid)
            }
        }
        return usernames.sorted()
    }

    func listProfiles() throws -> [SharedAccountProfile] {
        try listUsernames().compactMap { try load(username: $0) }
    }

    private func verifySafeSharedDirectoriesIfPresent() throws {
        for dir in [rootDirectory, accountsDirectory] {
            var st = stat()
            if Darwin.lstat(dir.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw DisplayIssue("Refusing symbolic link directory at \(dir.path).")
                }
                guard (st.st_mode & S_IFMT) == S_IFDIR else {
                    throw DisplayIssue("Expected directory at \(dir.path).")
                }
                try Self.verifyTrustedOwnershipAndPermissions(stat: st, label: dir.lastPathComponent)
            }
        }
    }

    static func verifyTrustedOwnershipAndPermissions(stat st: stat, label: String) throws {
        try SafeFileIO.verifyTrustedOwnershipAndPermissions(stat: st, label: label)
    }

    static func isTrustedOwnerUID(_ uid: uid_t) -> Bool {
        SafeFileIO.isTrustedOwnerUID(uid)
    }
}

enum SharedLaunchAgent {
    static let label = "space.paglaai.PaglaDISPLAY"
    static let defaultExecutablePath = "/Applications/PaglaDISPLAY.app/Contents/MacOS/PaglaDISPLAY"
    static let globalPlistURL = URL(fileURLWithPath: "/Library/LaunchAgents/space.paglaai.PaglaDISPLAY.plist")

    static var userPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/LaunchAgents/\(label).plist")
    }

    private static let disallowedShells: Set<String> = [
        "/bin/sh", "/bin/bash", "/bin/zsh", "/bin/dash", "/bin/ksh",
        "/usr/bin/env", "/usr/bin/osascript", "/usr/bin/python3"
    ]

    static func validateExecutablePath(_ path: String) throws -> String {
        guard path.hasPrefix("/"),
              path.utf8.count <= 4096,
              !path.contains("\0"),
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              !URL(fileURLWithPath: path).pathComponents.contains(".."),
              !disallowedShells.contains(path) else {
            throw DisplayIssue("Invalid LaunchAgent executable path.")
        }
        return path
    }

    static func plistDictionary(
        executablePath: String = defaultExecutablePath,
        arguments: [String] = []
    ) throws -> [String: Any] {
        let exec = try validateExecutablePath(executablePath)
        for arg in arguments {
            guard (1...128).contains(arg.count),
                  !arg.contains("\0"),
                  arg.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw DisplayIssue("Invalid LaunchAgent argument.")
            }
        }
        return [
            "Label": label,
            "ProgramArguments": [exec] + arguments,
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "KeepAlive": false
        ]
    }

    static func plistXMLData(
        executablePath: String = defaultExecutablePath,
        arguments: [String] = []
    ) throws -> Data {
        let dict = try plistDictionary(executablePath: executablePath, arguments: arguments)
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    static func isInstalled(at url: URL = globalPlistURL) -> Bool {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    struct Audit: Equatable, Sendable {
        let globalPlistPresent: Bool
        let userPlistPresent: Bool
        let loginItemStatus: SMAppService.Status
        let globalPlistURL: URL
        let userPlistURL: URL

        var hasDuplicatePlists: Bool { globalPlistPresent && userPlistPresent }
        var requiresBTMApproval: Bool { loginItemStatus == .requiresApproval }

        var warnings: [String] {
            var items: [String] = []
            if hasDuplicatePlists {
                items.append("Duplicate LaunchAgents detected: both \(globalPlistURL.path) and \(userPlistURL.path) exist. Move the duplicate user plist to Trash so launchd only manages one agent.")
            }
            if requiresBTMApproval {
                items.append("Background Task Management requires approval (policy error 0xa1 blocks launchd from spawning PaglaDISPLAY at login). Approve PaglaDISPLAY in System Settings → General → Login Items & Extensions.")
            }
            return items
        }
    }

    static func audit(
        globalPlistURL: URL = globalPlistURL,
        userPlistURL: URL = userPlistURL,
        loginItemStatus: SMAppService.Status = SMAppService.mainApp.status
    ) -> Audit {
        Audit(
            globalPlistPresent: isInstalled(at: globalPlistURL),
            userPlistPresent: isInstalled(at: userPlistURL),
            loginItemStatus: loginItemStatus,
            globalPlistURL: globalPlistURL,
            userPlistURL: userPlistURL
        )
    }

    @discardableResult
    static func trashDuplicateUserPlist(
        userPlistURL: URL = userPlistURL,
        globalPlistURL: URL = globalPlistURL
    ) throws -> URL? {
        guard isInstalled(at: globalPlistURL) else {
            throw DisplayIssue("Global LaunchAgent is not installed; refusing to remove user LaunchAgent.")
        }
        try SafeFileIO.validateAncestorDirectories(of: userPlistURL, allowMissingTrailingComponents: true)
        let fd = Darwin.open(userPlistURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw DisplayIssue("Refusing to remove symbolic link LaunchAgent.") }
            throw DisplayIssue("Could not open user LaunchAgent (\(String(cString: strerror(errno)))).")
        }
        defer { Darwin.close(fd) }
        var fdStat = stat()
        guard Darwin.fstat(fd, &fdStat) == 0, (fdStat.st_mode & S_IFMT) == S_IFREG else {
            throw DisplayIssue("Refusing to remove non-regular LaunchAgent file.")
        }
        try SafeFileIO.verifyTrustedOwnershipAndPermissions(stat: fdStat, label: userPlistURL.lastPathComponent)
        var pathStat = stat()
        guard Darwin.lstat(userPlistURL.path, &pathStat) == 0,
              pathStat.st_dev == fdStat.st_dev,
              pathStat.st_ino == fdStat.st_ino else {
            throw DisplayIssue("Refusing to remove a changed LaunchAgent file.")
        }
        var trashedURL: NSURL?
        try FileManager.default.trashItem(at: userPlistURL, resultingItemURL: &trashedURL)
        return trashedURL as URL?
    }

    @discardableResult
    static func installUserAgent(
        executablePath: String = defaultExecutablePath,
        arguments: [String] = [],
        to url: URL = userPlistURL
    ) throws -> URL {
        let data = try plistXMLData(executablePath: executablePath, arguments: arguments)
        try SafeFileIO.writeData(data, to: url, maxBytes: 16_384, posixPermissions: 0o644)
        return url
    }

    static func globalInstallInstructions(stagedPlistPath: String) -> String {
        let escapedPlistPath = stagedPlistPath.replacingOccurrences(of: "'", with: "'\\''")
        return "To install for all local user accounts, an administrator can copy the generated plist into /Library/LaunchAgents/\(label).plist with root:wheel ownership and 0644 permissions:\n" +
        "sudo install -o root -g wheel -m 0644 '\(escapedPlistPath)' '/Library/LaunchAgents/\(label).plist'"
    }
}

@MainActor
enum SharedProfileApplier {
    static func applyForCurrentUser(
        store: SharedProfileStore = SharedProfileStore(),
        username: String = NSUserName()
    ) -> SharedProfileApplyReport {
        var applied: [String] = []
        var warnings: [String] = []

        let profile: SharedAccountProfile?
        do {
            profile = try store.load(username: username)
        } catch {
            return SharedProfileApplyReport(
                username: username,
                found: false,
                appliedItems: [],
                warnings: [error.localizedDescription]
            )
        }

        guard let profile else {
            return SharedProfileApplyReport(
                username: username,
                found: false,
                appliedItems: [],
                warnings: []
            )
        }

        LoginLayout.headlessSafeModeEnabled = profile.headlessSafeMode
        applied.append("Headless safe mode: \(profile.headlessSafeMode ? "on" : "off")")

        let appearanceResult = SystemControl.applyAppearance(profile.appearance)
        if appearanceResult.succeeded {
            applied.append("Appearance: \(profile.appearance.title)")
        } else {
            warnings.append(appearanceResult.message)
        }

        if let wallpaperPath = profile.wallpaperPath {
            do {
                let imageURL = try SharedProfileStore.validateWallpaperImage(at: wallpaperPath)
                let screens = NSScreen.screens
                if screens.isEmpty {
                    warnings.append("Wallpaper deferred: no active desktop screen.")
                } else {
                    for screen in screens {
                        let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
                        try NSWorkspace.shared.setDesktopImageURL(imageURL, for: screen, options: options)
                    }
                    applied.append("Wallpaper: \(imageURL.lastPathComponent)")
                }
            } catch {
                warnings.append("Wallpaper: \(error.localizedDescription)")
            }
        }

        return SharedProfileApplyReport(
            username: username,
            found: true,
            appliedItems: applied,
            warnings: warnings
        )
    }
}
