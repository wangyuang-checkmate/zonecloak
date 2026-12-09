import Foundation

/// The pages of the main window. The raw values are what `zonecloak show <page>` takes and what
/// the controls' identifiers start with.
public enum WindowPage: String, CaseIterable, Codable, Sendable {
    case overview
    case apps
    case zone
    case check
    case settings
}

/// The languages a window can be asked to show itself in for a test, as the protocol spells them.
public enum WindowLanguageName {
    public static let all: [String: Language] = ["zh": .zhHans, "en": .en]
}

/// What the window is asked to show. `sample`, `language` and `dark` are for the tests: a made-up
/// state in place of the real one, in one language and appearance.
public struct WindowRequest: Equatable, Sendable {
    public var page: WindowPage?
    public var sample: String?
    public var language: Language?
    public var dark: Bool
    /// Close the window instead of showing it.
    public var close: Bool
    /// The answer describes what is on the screen (a test asked); otherwise it is empty.
    public var wantsFacts: Bool
    /// The About window (0.4.2) instead of the main one: `page` and `sample` do not apply to it.
    public var about: Bool

    public init(page: WindowPage? = nil, sample: String? = nil, language: Language? = nil,
                dark: Bool = false, close: Bool = false, wantsFacts: Bool = false, about: Bool = false) {
        self.page = page
        self.sample = sample
        self.language = language
        self.dark = dark
        self.close = close
        self.wantsFacts = wantsFacts
        self.about = about
    }
}
