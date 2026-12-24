import AppKit
import Darwin

enum SafeFileIO {
    private static let allowedSystemSymlinks: Set<String> = ["/var", "/tmp", "/etc"]

    static func isTrustedOwnerUID(_ uid: uid_t) -> Bool {
        if uid == Darwin.getuid() || uid == 0 {
            return true
        }
        var pwd = passwd()
        var pwdPtr: UnsafeMutablePointer<passwd>?
        var pwdBuffer = [CChar](repeating: 0, count: 4096)
        let userName: String? = pwdBuffer.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress,
                  Darwin.getpwuid_r(uid, &pwd, base, buf.count, &pwdPtr) == 0,
                  pwdPtr != nil,
                  let pwName = pwd.pw_name else {
                return nil
            }
            return String(cString: pwName)
        }
        guard let userName else {
            return false
        }
        let baseGID = Int32(bitPattern: pwd.pw_gid)

        var adminGID: Int32 = 80
        var grp = group()
        var grpPtr: UnsafeMutablePointer<group>?
        var grpBuffer = [CChar](repeating: 0, count: 4096)
        grpBuffer.withUnsafeMutableBufferPointer { buf in
            if let base = buf.baseAddress,
               Darwin.getgrnam_r("admin", &grp, base, buf.count, &grpPtr) == 0,
               grpPtr != nil {
                adminGID = Int32(bitPattern: grp.gr_gid)
            }
        }

        var ngroups: Int32 = 32
        var groups = [Int32](repeating: 0, count: Int(ngroups))
        return userName.withCString { cName in
            if Darwin.getgrouplist(cName, baseGID, &groups, &ngroups) < 0 {
                guard ngroups > 0, ngroups <= 1024 else { return false }
                groups = [Int32](repeating: 0, count: Int(ngroups))
                guard Darwin.getgrouplist(cName, baseGID, &groups, &ngroups) >= 0 else {
                    return false
                }
            }
            return groups.prefix(Int(ngroups)).contains(adminGID)
        }
    }

    static func verifyTrustedOwnershipAndPermissions(stat st: stat, label: String) throws {
        guard isTrustedOwnerUID(st.st_uid) else {
            throw DisplayIssue("Refusing untrusted owner (uid \(st.st_uid)) on \(label).")
        }
        guard (st.st_mode & (S_IWGRP | S_IWOTH)) == 0 else {
            throw DisplayIssue("Refusing group- or world-writable permissions on \(label).")
        }
    }

    private static func verifyTrustedDirectoryStat(_ st: stat, label: String) throws {
        guard isTrustedOwnerUID(st.st_uid) else {
            throw DisplayIssue("Refusing untrusted owner (uid \(st.st_uid)) on \(label).")
        }
        let isStickyRootOwned = (st.st_mode & S_ISVTX) != 0 && st.st_uid == 0
        guard (st.st_mode & (S_IWGRP | S_IWOTH)) == 0 || isStickyRootOwned else {
            throw DisplayIssue("Refusing group- or world-writable permissions on \(label).")
        }
    }

    static func validateAncestorDirectories(of url: URL, allowMissingTrailingComponents: Bool = false) throws {
        guard url.isFileURL, url.path.hasPrefix("/") else {
            throw DisplayIssue("Invalid file path for \(url.lastPathComponent).")
        }
        guard !url.pathComponents.contains("..") else {
            throw DisplayIssue("Path cannot contain parent-directory traversal.")
        }
        let parentComponents = url.deletingLastPathComponent().pathComponents
        var current = ""
        for component in parentComponents {
            if component == "/" {
                current = "/"
            } else if component == "." || component.isEmpty {
                continue
            } else if component == ".." {
                throw DisplayIssue("Path cannot contain parent-directory traversal.")
            } else {
                current = current == "/" ? "/\(component)" : "\(current)/\(component)"
            }

            var st = stat()
            if Darwin.lstat(current, &st) != 0 {
                let err = errno
                if allowMissingTrailingComponents && err == ENOENT {
                    return
                }
                throw DisplayIssue("Parent directory is unreadable or missing at \(current).")
            }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                guard allowedSystemSymlinks.contains(current),
                      st.st_uid == 0,
                      (st.st_mode & (S_IWGRP | S_IWOTH)) == 0 else {
                    throw DisplayIssue("Refusing symbolic link ancestor directory at \(current).")
                }
                continue
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw DisplayIssue("Expected directory at \(current).")
            }
            try verifyTrustedDirectoryStat(st, label: current)
        }
    }

    static func readData(from url: URL, maxBytes: Int) throws -> Data? {
        try readDataAndStat(from: url, maxBytes: maxBytes)?.data
    }

    static func readDataAndStat(from url: URL, maxBytes: Int) throws -> (data: Data, stat: stat)? {
        try readData(from: url, maxBytes: maxBytes) { _ in }
    }

    static func readData(from url: URL, maxBytes: Int, validateStat: (stat) throws -> Void) throws -> (data: Data, stat: stat)? {
        guard url.isFileURL else { throw DisplayIssue("Invalid file URL for \(url.lastPathComponent).") }
        try validateAncestorDirectories(of: url, allowMissingTrailingComponents: true)
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let err = errno
            if err == ENOENT { return nil }
            if err == ELOOP { throw DisplayIssue("Refusing to read symbolic link at \(url.lastPathComponent).") }
            throw DisplayIssue("Could not open \(url.lastPathComponent) (\(String(cString: strerror(err)))).")
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw DisplayIssue("Could not inspect \(url.lastPathComponent).")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw DisplayIssue("Refusing to read non-regular file at \(url.lastPathComponent).")
        }
        try verifyTrustedOwnershipAndPermissions(stat: st, label: url.lastPathComponent)
        try validateStat(st)

        let data = try readBoundedBytes(from: fd, maxBytes: maxBytes, label: url.lastPathComponent)
        return (data, st)
    }

    static func readBoundedBytes(from fd: Int32, maxBytes: Int, label: String) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while data.count <= maxBytes {
            let remaining = (maxBytes + 1) - data.count
            let toRead = min(buffer.count, remaining)
            let countRead = buffer.withUnsafeMutableBytes { ptr in
                Darwin.read(fd, ptr.baseAddress, toRead)
            }
            if countRead > 0 {
                data.append(buffer, count: countRead)
            } else if countRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw DisplayIssue("Failed reading \(label) (\(String(cString: strerror(errno)))).")
            }
        }
        guard data.count <= maxBytes else {
            throw DisplayIssue("\(label) exceeds \(maxBytes) bytes.")
        }
        return data
    }

    static func ensureSafeDirectory(_ directory: URL, posixPermissions: Int16? = nil) throws {
        guard directory.isFileURL, directory.path.hasPrefix("/") else { throw DisplayIssue("Invalid directory URL.") }
        guard !directory.pathComponents.contains("..") else {
            throw DisplayIssue("Directory path cannot contain parent-directory traversal.")
        }
        try validateAncestorDirectories(of: directory, allowMissingTrailingComponents: true)

        var st = stat()
        if Darwin.lstat(directory.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw DisplayIssue("Refusing to use symbolic link directory at \(directory.lastPathComponent).")
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw DisplayIssue("Expected directory at \(directory.lastPathComponent).")
            }
            try verifyTrustedDirectoryStat(st, label: directory.lastPathComponent)
        } else {
            let err = errno
            guard err == ENOENT else {
                throw DisplayIssue("Could not inspect directory at \(directory.lastPathComponent) (\(String(cString: strerror(err)))).")
            }
            let attrs: [FileAttributeKey: Any] = [.posixPermissions: NSNumber(value: posixPermissions ?? 0o700)]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attrs)
            try validateAncestorDirectories(of: directory, allowMissingTrailingComponents: false)
            guard Darwin.lstat(directory.path, &st) == 0 else {
                throw DisplayIssue("Could not verify directory at \(directory.lastPathComponent).")
            }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw DisplayIssue("Refusing to use symbolic link directory at \(directory.lastPathComponent).")
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw DisplayIssue("Expected directory at \(directory.lastPathComponent).")
            }
            try verifyTrustedDirectoryStat(st, label: directory.lastPathComponent)
        }
    }

    static func writeData(_ data: Data, to url: URL, maxBytes: Int, posixPermissions: mode_t = 0o600) throws {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw DisplayIssue("Invalid file URL for \(url.lastPathComponent).") }
        guard !url.pathComponents.contains("..") else {
            throw DisplayIssue("Path cannot contain parent-directory traversal.")
        }
        guard data.count <= maxBytes else {
            throw DisplayIssue("\(url.lastPathComponent) exceeds \(maxBytes) bytes.")
        }
        let parent = url.deletingLastPathComponent()
        try ensureSafeDirectory(parent)

        var existingStat = stat()
        if Darwin.lstat(url.path, &existingStat) == 0 {
            if (existingStat.st_mode & S_IFMT) == S_IFLNK {
                throw DisplayIssue("Refusing to overwrite symbolic link at \(url.lastPathComponent).")
            }
            guard (existingStat.st_mode & S_IFMT) == S_IFREG else {
                throw DisplayIssue("Refusing to overwrite non-regular file at \(url.lastPathComponent).")
            }
            try verifyTrustedOwnershipAndPermissions(stat: existingStat, label: url.lastPathComponent)

            let existingFD = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard existingFD >= 0 else {
                throw DisplayIssue("Could not securely reopen \(url.lastPathComponent).")
            }
            defer { Darwin.close(existingFD) }
            var existingFDStat = stat()
            guard Darwin.fstat(existingFD, &existingFDStat) == 0,
                  (existingFDStat.st_mode & S_IFMT) == S_IFREG,
                  existingFDStat.st_dev == existingStat.st_dev,
                  existingFDStat.st_ino == existingStat.st_ino else {
                throw DisplayIssue("Refusing to overwrite a changed file at \(url.lastPathComponent).")
            }
        }

        let tempURL = parent.appending(path: ".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, posixPermissions)
        guard fd >= 0 else {
            throw DisplayIssue("Could not create temporary file for \(url.lastPathComponent) (\(String(cString: strerror(errno)))).")
        }

        var moved = false
        defer {
            if !moved { Darwin.unlink(tempURL.path) }
        }

        do {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var written = 0
                while written < data.count {
                    let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                    if n > 0 {
                        written += n
                    } else if n < 0 && errno == EINTR {
                        continue
                    } else {
                        throw DisplayIssue("Failed writing \(url.lastPathComponent) (\(String(cString: strerror(errno)))).")
                    }
                }
            }
            _ = Darwin.fchmod(fd, posixPermissions)
            Darwin.close(fd)
        } catch {
            Darwin.close(fd)
            throw error
        }

        var tempStat = stat()
        guard Darwin.lstat(tempURL.path, &tempStat) == 0,
              (tempStat.st_mode & S_IFMT) == S_IFREG else {
            throw DisplayIssue("Could not verify temporary file for \(url.lastPathComponent).")
        }
        let tempFD = Darwin.open(tempURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard tempFD >= 0 else {
            throw DisplayIssue("Could not securely reopen temporary file for \(url.lastPathComponent).")
        }
        defer { Darwin.close(tempFD) }
        var tempFDStat = stat()
        guard Darwin.fstat(tempFD, &tempFDStat) == 0,
              (tempFDStat.st_mode & S_IFMT) == S_IFREG,
              tempFDStat.st_dev == tempStat.st_dev,
              tempFDStat.st_ino == tempStat.st_ino else {
            throw DisplayIssue("Refusing to finalize a changed temporary file for \(url.lastPathComponent).")
        }

        guard Darwin.rename(tempURL.path, url.path) == 0 else {
            throw DisplayIssue("Could not finalize \(url.lastPathComponent) (\(String(cString: strerror(errno)))).")
        }
        moved = true
    }
}

struct ProtectedDisplayConflict: Equatable, Sendable {
    let protectedHardware: Hardware
    let protectedName: String
    let suggestedExternal: Display?

    var message: String {
        if let suggestedExternal {
            return "\(protectedName) is set as your protected display while the built-in screen is marked unusable. Repoint protection to \(suggestedExternal.name) so confirmation dialogs stay visible."
        }
        return "\(protectedName) is set as your protected display while the built-in screen is marked unusable. Connect an external display to repoint protection."
    }
}

struct RecoveryState: Codable {
    var protectedDisplay: Hardware?
    var confirmed: [DisplayPreset] = []
    var lastVisible: SessionSnapshot?

    func protectedDisplayConflict(
        in displays: [Display],
        builtInMarkedUnusable: Bool
    ) -> ProtectedDisplayConflict? {
        guard builtInMarkedUnusable,
              let protectedDisplay,
              let protectedMatch = displays.first(where: { $0.hardware == protectedDisplay }),
              protectedMatch.builtIn else {
            return nil
        }
        return ProtectedDisplayConflict(
            protectedHardware: protectedDisplay,
            protectedName: protectedMatch.name,
            suggestedExternal: displays.awakeExternalDisplays.first
        )
    }

    mutating func remember(_ layout: Layout, displays: [Display]? = nil) {
        let entry = DisplayPreset(id: UUID(), name: "Confirmed " + Date.now.formatted(date: .abbreviated, time: .shortened),
                                  placements: layout.placements)
        confirmed.removeAll { $0.devices == entry.devices }
        confirmed.insert(entry, at: 0)
        confirmed = Array(confirmed.prefix(16))
        if let displays { lastVisible = SessionSnapshot(displays) }
    }

    func saved(for layout: Layout) -> DisplayPreset? {
        let devices = Set(layout.placements.map(\.hardware))
        return confirmed.first { $0.devices == devices }
    }

    func protectedHardware(in displays: [Display]) throws -> Hardware? {
        return protectedDisplay
    }

    func confirmationDesktop(for layout: Layout, displays: [Display]) throws -> Hardware {
        guard let protected = try protectedHardware(in: displays) else {
            guard let primary = layout.placements.first(where: { $0.origin == .zero && $0.mirror == nil }) else {
                throw DisplayIssue("The preview has no primary desktop.")
            }
            return primary.hardware
        }
        return try Self.desktop(for: protected, layout: layout, displays: displays)
    }

    static func desktop(for protected: Hardware, layout: Layout, displays: [Display]) throws -> Hardware {
        guard let d = displays.first(where: { $0.hardware == protected }), !d.asleep,
              let placement = layout.placements.first(where: { $0.hardware == protected }) else {
            throw DisplayIssue("The protected display is missing or asleep. Preview cancelled.")
        }
        let source = placement.mirror ?? protected
        guard layout.placements.contains(where: { $0.hardware == source && $0.mirror == nil }) else {
            throw DisplayIssue("The protected display would have no visible desktop.")
        }
        return source
    }
}

struct LocalFile<Value: Codable> {
    let url: URL
    let maxBytes: Int
    init(_ name: String, maxBytes: Int = 524_288) {
        url = URL.applicationSupportDirectory.appending(path: "PaglaDISPLAY/" + name)
        self.maxBytes = maxBytes
    }
    init(url: URL, maxBytes: Int = 524_288) {
        self.url = url
        self.maxBytes = maxBytes
    }

    func read() throws -> Value? {
        guard let bytes = try SafeFileIO.readData(from: url, maxBytes: maxBytes) else { return nil }
        return try JSONDecoder().decode(Value.self, from: bytes)
    }

    func write(_ value: Value, posixPermissions: mode_t = 0o600) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = try encoder.encode(value)
        try SafeFileIO.writeData(bytes, to: url, maxBytes: maxBytes, posixPermissions: posixPermissions)
    }
}

struct SessionSnapshot: Codable {
    struct Screen: Codable, Equatable {
        let hardware: Hardware
        let name, role: String
        let source: Hardware?
        let mode: Mode?
        let origin: CGPoint
    }
    let time: Date
    let screens: [Screen]
    init(_ displays: [Display], time: Date = .now) {
        self.time = time
        screens = displays.map { d in
            let source = displays.first { $0.id == d.mirrorSource }
            let role = d.asleep ? "asleep" : source.map { "mirroring " + $0.name } ??
                (d.primary ? "primary" : d.active ? "extended" : "inactive")
            return Screen(hardware: d.hardware, name: d.name, role: role, source: source?.hardware, mode: d.mode, origin: d.origin)
        }.sorted { $0.hardware.sortKey < $1.hardware.sortKey }
    }

    func differences(from earlier: Self) -> [String] {
        guard Set(earlier.screens.map(\.hardware)).count == earlier.screens.count,
              Set(screens.map(\.hardware)).count == screens.count else { return ["Display identities are ambiguous."] }
        var changes = earlier.screens.filter { old in !screens.contains { $0.hardware == old.hardware } }.map { $0.name + " disconnected." }
        for screen in screens {
            guard let old = earlier.screens.first(where: { $0.hardware == screen.hardware }) else {
                changes.append(screen.name + " connected as " + screen.role + "."); continue
            }
            if old.role != screen.role || old.source != screen.source {
                changes.append("\(screen.name) was \(old.role) and is now \(screen.role).")
            }
            if old.mode != screen.mode { changes.append("\(screen.name) changed from \(old.mode?.summary ?? "unknown mode") to \(screen.mode?.summary ?? "unknown mode").") }
            if old.origin != screen.origin { changes.append(screen.name + " changed desktop position.") }
        }
        return changes.isEmpty ? ["The observed display roles, modes and positions match."] : changes
    }
}
