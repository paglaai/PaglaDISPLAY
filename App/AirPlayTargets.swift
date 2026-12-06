import Foundation

struct AirPlayTarget: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case airPlay
        case smartThings
        case displayLink

        var id: Self { self }

        var title: String {
            switch self {
            case .airPlay: "AirPlay"
            case .smartThings: "SmartThings / TV"
            case .displayLink: "Other Wireless"
            }
        }
    }

    let id: UUID
    var name: String
    var kind: Kind
    var notes: String
    var lastConnectedAt: Date?

    init(
        id: UUID = UUID(),
        name: String,
        kind: Kind = .airPlay,
        notes: String = "",
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.notes = notes
        self.lastConnectedAt = lastConnectedAt
    }
}

struct AirPlayTargetLibrary: Codable, Equatable, Sendable {
    static let maxTargets = 32
    var targets: [AirPlayTarget] = []

    static func validateName(_ raw: String) throws -> String {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(clean.count),
              !clean.contains("\0"),
              clean.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DisplayIssue("Target name must be 1–64 valid characters.")
        }
        return clean
    }

    @discardableResult
    mutating func add(
        name: String,
        kind: AirPlayTarget.Kind = .airPlay,
        notes: String = ""
    ) throws -> AirPlayTarget {
        guard targets.count < Self.maxTargets else {
            throw DisplayIssue("Maximum of \(Self.maxTargets) saved wireless targets reached.")
        }
        let clean = try Self.validateName(name)
        guard !targets.contains(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) else {
            throw DisplayIssue("A wireless target named \"\(clean)\" already exists.")
        }
        let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanNotes.count <= 256,
              cleanNotes.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DisplayIssue("Target notes must be 256 characters or fewer.")
        }
        let target = AirPlayTarget(name: clean, kind: kind, notes: cleanNotes)
        targets.append(target)
        return target
    }

    @discardableResult
    mutating func remove(id: UUID) -> Bool {
        let before = targets.count
        targets.removeAll { $0.id == id }
        return targets.count != before
    }

    @discardableResult
    mutating func remove(named name: String) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let before = targets.count
        targets.removeAll { $0.name.caseInsensitiveCompare(clean) == .orderedSame }
        return targets.count != before
    }

    func lookup(named name: String) -> AirPlayTarget? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return targets.first { $0.name.caseInsensitiveCompare(clean) == .orderedSame }
    }

    mutating func markConnected(named name: String, at date: Date = .now) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = targets.firstIndex(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) {
            targets[index].lastConnectedAt = date
        }
    }
}

struct AirPlayTargetStore: Sendable {
    static let maxBytes = 131_072 // 128 KB
    let url: URL

    init(url: URL = URL.applicationSupportDirectory.appending(path: "PaglaDISPLAY/airplay-targets.json")) {
        self.url = url
    }

    func load() throws -> AirPlayTargetLibrary {
        let library = try LocalFile<AirPlayTargetLibrary>(url: url, maxBytes: Self.maxBytes).read() ?? AirPlayTargetLibrary()
        try Self.validateLibrary(library)
        return library
    }

    func save(_ library: AirPlayTargetLibrary) throws {
        try Self.validateLibrary(library)
        try LocalFile<AirPlayTargetLibrary>(url: url, maxBytes: Self.maxBytes).write(library)
    }

    private static func validateLibrary(_ library: AirPlayTargetLibrary) throws {
        guard library.targets.count <= AirPlayTargetLibrary.maxTargets else {
            throw DisplayIssue("Saved AirPlay targets exceed limit of \(AirPlayTargetLibrary.maxTargets).")
        }
        for target in library.targets {
            _ = try AirPlayTargetLibrary.validateName(target.name)
            guard target.notes.count <= 256,
                  !target.notes.contains("\0"),
                  target.notes.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw DisplayIssue("Invalid notes in saved AirPlay target.")
            }
        }
    }
}

struct AirPlayConnectResult: Equatable, Sendable {
    let targetName: String
    let connected: Bool
    let usedFallback: Bool
    let message: String
}
