import Foundation

// The appearance setting (0.4.4): the window and the menus follow the system's appearance, or
// stay light or dark whatever the system does. Chosen on the Settings page, kept by the agent in
// agent.json (`AgentState.display`), carried out by the macOS layer (`NSApp.appearance`: nil,
// `.aqua` or `.darkAqua`). It changes nothing outside ZoneCloak and needs no administrator.

/// How ZoneCloak looks.
public enum AppearanceChoice: String, CaseIterable, Equatable, Sendable {
    /// As the system's Appearance setting says (the default).
    case system
    case light
    case dark
}

/// The settings of how ZoneCloak looks, as kept in agent.json. A file without them (0.4.3 and
/// before) reads as following the system.
public struct DisplaySettings: Equatable, Codable, Sendable {
    /// The appearance in force here. Setting it is the user's choice: an appearance a later
    /// version wrote is not written back after that.
    public var appearance: AppearanceChoice = .system {
        didSet { unknownAppearance = nil }
    }
    /// An appearance a later version wrote that this one does not know: shown and carried out as
    /// `.system`, and written back exactly as read until the user chooses one here.
    var unknownAppearance: String?
    /// Settings a later version wrote that this one does not know, exactly as read: written back
    /// unchanged, never interpreted.
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(appearance: AppearanceChoice = .system) {
        self.appearance = appearance
    }

    /// Nothing chosen and nothing a later version wrote: not written at all, so that agent.json
    /// stays as 0.4.3 wrote it until there is something to keep.
    var isDefault: Bool { self == DisplaySettings() }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case appearance
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    // A value that cannot be read is the default: the file is the user's to write.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let word = (try? container.decodeIfPresent(String.self, forKey: .appearance)) ?? nil {
            if let known = AppearanceChoice(rawValue: word) {
                appearance = known
            } else {
                unknownAppearance = word
            }
        }
        unknownFields = UnknownKeys.read(from: decoder, known: DisplaySettings.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(unknownAppearance ?? appearance.rawValue, forKey: .appearance)
        try UnknownKeys.write(unknownFields, to: encoder, known: DisplaySettings.knownKeys)
    }
}
