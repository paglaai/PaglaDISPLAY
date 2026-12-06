import AppKit
import Carbon.HIToolbox

struct KeyBinding: Codable, Hashable {
    let key: UInt32
    let modifiers: UInt32

    static let allowed = UInt32(cmdKey | controlKey | optionKey | shiftKey)
    static let defaults = [
        Action.preferred.rawValue: KeyBinding(key: UInt32(kVK_ANSI_1), modifiers: UInt32(cmdKey | controlKey | optionKey)),
        Action.mirror.rawValue: KeyBinding(key: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey | controlKey | optionKey)),
        Action.restore.rawValue: KeyBinding(key: UInt32(kVK_ANSI_3), modifiers: UInt32(cmdKey | controlKey | optionKey)),
        Action.recover.rawValue: KeyBinding(key: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | controlKey | optionKey))
    ]
    // Physical ANSI positions keep stored bindings independent of the current input source.
    static let keys: [UInt32: String] = [
        0:"A", 1:"S", 2:"D", 3:"F", 4:"H", 5:"G", 6:"Z", 7:"X", 8:"C", 9:"V", 11:"B",
        12:"Q", 13:"W", 14:"E", 15:"R", 16:"Y", 17:"T", 18:"1", 19:"2", 20:"3", 21:"4",
        22:"6", 23:"5", 25:"9", 26:"7", 28:"8", 29:"0", 31:"O", 32:"U", 34:"I", 35:"P",
        37:"L", 38:"J", 40:"K", 45:"N", 46:"M"
    ]
    var label: String {
        [(controlKey,"⌃"), (optionKey,"⌥"), (shiftKey,"⇧"), (cmdKey,"⌘")].compactMap {
            modifiers & UInt32($0.0) != 0 ? $0.1 : nil
        }.joined() + (Self.keys[key] ?? "?")
    }
    var valid: Bool {
        Self.keys[key] != nil && modifiers & ~Self.allowed == 0 &&
        modifiers & UInt32(controlKey | optionKey | cmdKey) != 0
    }
}

struct Profile: Codable, Equatable {
    var version = 2
    var selected: Hardware?
    var mode: Mode?
    var shortcuts = KeyBinding.defaults
    var wallpaperPath: String?
    var wallpaperTarget: Hardware?
    var screensaver = ""
    var idleMinutes: Int?

    func validate() throws {
        guard version == 2 else { throw DisplayIssue("This profile version is unsupported.") }
        guard shortcuts.keys.allSatisfy({ Action(rawValue: $0) != nil }),
              shortcuts.values.allSatisfy(\.valid), Set(shortcuts.values).count == shortcuts.count else {
            throw DisplayIssue("Use a unique modified letter or number for each shortcut.")
        }
        if let mode {
            guard selected != nil, mode.width > 0, mode.height > 0, mode.pixelsWide > 0,
                  mode.pixelsHigh > 0, mode.hz.isFinite, mode.hz >= 0 else { throw DisplayIssue("Invalid display mode.") }
        }
        guard screensaver.count <= 256,
              screensaver.rangeOfCharacter(from: .controlCharacters) == nil,
              idleMinutes.map({ (1...1440).contains($0) }) ?? true else {
            throw DisplayIssue("Invalid appearance preferences.")
        }
        if let wallpaperPath {
            try SharedProfileStore.validateWallpaperPathSyntax(wallpaperPath)
        }
    }
}

struct ProfileStore {
    static let maxBytes = 65_536
    let file: URL
    init(file: URL = URL.applicationSupportDirectory.appending(path: "PaglaDISPLAY/profile.json")) { self.file = file }
    func load() throws -> Profile {
        guard let profile = try Self.readIfPresent(file) else { return Profile() }
        return profile
    }
    static func read(_ url: URL) throws -> Profile {
        guard let profile = try readIfPresent(url) else {
            throw DisplayIssue("Profile file not found.")
        }
        return profile
    }
    private static func readIfPresent(_ url: URL) throws -> Profile? {
        guard let bytes = try SafeFileIO.readData(from: url, maxBytes: maxBytes) else { return nil }
        var profile = try JSONDecoder().decode(Profile.self, from: bytes)
        if profile.version == 1 {
            if let key = KeyBinding.defaults[Action.recover.rawValue], !profile.shortcuts.values.contains(key) {
                profile.shortcuts[Action.recover.rawValue] = key
            }
            profile.version = 2
        }
        try profile.validate()
        return profile
    }
    func save(_ profile: Profile) throws {
        try profile.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = try encoder.encode(profile)
        try SafeFileIO.writeData(bytes, to: file, maxBytes: Self.maxBytes)
    }
}
