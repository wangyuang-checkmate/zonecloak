import Foundation

// The browsers' own files in the user's home (0.4.6, spec §2.5): the hidden `browser-prefs`
// subcommand of the app's binary, and the Chrome country reset it carries out.
//
// The root helper never writes into the user's home itself. It runs the app's binary as the user
// (`/usr/bin/sudo -u <owner> <app>/Contents/MacOS/zonecloak browser-prefs <action>`), which opens
// the file without following links, does the edit below and prints a small JSON answer: which
// keys it found or wrote and their two-letter codes, nothing else. This file is the protocol
// (request on standard input, answer on standard output, both read strictly and bounded) and the
// edits of Chrome's Local State, so that both sides and the tests agree on them. A browser's
// preference domains (the WebRTC policies) need no subcommand: `defaults` run as the user writes
// them (`BrowserPolicy`).
//
// The 0.4.6 spike (Q5) found the country Chrome remembers in three keys of Local State
// (`~/Library/Application Support/Google/Chrome/Local State`): "variations_country" (two letters),
// "variations_permanent_consistency_country" ([version, two letters]) and, on macOS 15 and 27,
// "variations_safe_seed_session_consistency_country" (two letters). Removed while Chrome is
// closed, they come back at its next start as the country of that time. Firefox's
// "browser.search.region" was never written on the runners: it is read, never written.
//
// Nothing here says a code: descriptions and mirrors show counts and key names only.

/// What one of the three keys holds, in the two shapes the spike found.
public enum ChromeCountryValue: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Two ASCII letters, as Chrome wrote them (lower case on the runners).
    case code(String)
    /// The version of Chrome that wrote it, and two ASCII letters.
    case consistency(version: String, code: String)

    /// The value from its JSON, or `nil` for any other shape.
    init?(json: StrictJSON) {
        switch json {
        case .string(let text):
            guard ChromeCountryValue.isCode(text) else { return nil }
            self = .code(text)
        case .array(let items):
            guard items.count == 2, let version = items[0].string, let code = items[1].string,
                  ChromeCountryValue.isVersion(version), ChromeCountryValue.isCode(code) else { return nil }
            self = .consistency(version: version, code: code)
        default:
            return nil
        }
    }

    /// The value as JSON, as Chrome writes it.
    var json: StrictJSON {
        switch self {
        case .code(let code): return .string(code)
        case .consistency(let version, let code): return .array([.string(version), .string(code)])
        }
    }

    /// The two letters, in upper case, for comparing with a country code.
    public var country: String {
        switch self {
        case .code(let code), .consistency(_, let code): return code.uppercased()
        }
    }

    static func isCode(_ text: String) -> Bool {
        text.unicodeScalars.count == 2 && text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
    }

    /// A version as Chrome writes it: digits and dots, at most 32 of them.
    static func isVersion(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        return (1...32).contains(scalars.count) && scalars.allSatisfy { ("0"..."9").contains($0) || $0 == "." }
    }

    public var description: String {
        switch self {
        case .code: return "country code"
        case .consistency: return "versioned country code"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the subcommand is asked to do. The raw value is its word on the command line.
public enum BrowserPrefsAction: String, CaseIterable, Sendable {
    /// Read the three keys of Chrome's Local State.
    case readChromeCountry = "chrome-country-read"
    /// Remove them (Chrome closed); the answer names what was removed, with its values.
    case removeChromeCountry = "chrome-country-remove"
    /// Put back the values of the request, each only while its key is absent.
    case restoreChromeCountry = "chrome-country-restore"

    /// The app binary's arguments for it.
    public var arguments: [String] { [BrowserPrefs.subcommand, rawValue] }

    /// The action of exactly these arguments, `nil` for anything else.
    public init?(arguments: [String]) {
        guard arguments.count == 2, arguments[0] == BrowserPrefs.subcommand, let action = BrowserPrefsAction(rawValue: arguments[1]) else {
            return nil
        }
        self = action
    }
}

/// The request on the subcommand's standard input.
public struct BrowserPrefsRequest: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var action: BrowserPrefsAction
    /// The values to put back (`restoreChromeCountry`); empty for the others.
    public var values: [String: ChromeCountryValue]

    public init(action: BrowserPrefsAction, values: [String: ChromeCountryValue] = [:]) {
        self.action = action
        self.values = values
    }

    public func encoded() -> [UInt8] {
        StrictJSON.object([
            .init(key: "action", value: .string(action.rawValue)),
            .init(key: "values", value: BrowserPrefs.object(values)),
        ]).serialized()
    }

    /// Exactly the two members, a known action, and values of the three keys only; `nil` for
    /// anything else, or more than `BrowserPrefs.maxRequestBytes`.
    public init?(decoding bytes: [UInt8]) {
        guard bytes.count <= BrowserPrefs.maxRequestBytes, let json = StrictJSON.parse(bytes, maxDepth: 4, maxValues: 64),
              let members = json.members, Set(members.map(\.key)) == ["action", "values"], members.count == 2,
              let word = json["action"]?.string, let action = BrowserPrefsAction(rawValue: word),
              let values = json["values"].flatMap(BrowserPrefs.values(of:)) else { return nil }
        self.init(action: action, values: values)
    }

    public var description: String { "browser-prefs request \(action.rawValue) (\(values.count) value(s))" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The answer on the subcommand's standard output.
public struct BrowserPrefsResponse: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public enum Outcome: String, CaseIterable, Sendable {
        /// Done as asked (for a read: read).
        case done
        /// There is no Local State: Chrome was never run by this user. Nothing to do.
        case noFile
        /// The file could not be read, was too large, was not JSON, or one of the keys had a shape
        /// not known here: nothing was written.
        case unreadable
        /// Chrome runs (the subcommand checks too): nothing was written.
        case chromeRunning
        /// The edit could not be written back: the file is as it was.
        case notWritten
    }

    public var outcome: Outcome
    /// For a read, the keys found; for a removal, the keys removed; with their values.
    public var values: [String: ChromeCountryValue]
    /// For a restore, the keys put back (each was absent).
    public var restored: [String]

    public init(outcome: Outcome, values: [String: ChromeCountryValue] = [:], restored: [String] = []) {
        self.outcome = outcome
        self.values = values
        self.restored = restored
    }

    public func encoded() -> [UInt8] {
        StrictJSON.object([
            .init(key: "outcome", value: .string(outcome.rawValue)),
            .init(key: "values", value: BrowserPrefs.object(values)),
            .init(key: "restored", value: .array(restored.sorted().map(StrictJSON.string))),
        ]).serialized()
    }

    /// Exactly the three members, a known outcome, the three keys only; `nil` for anything else,
    /// or more than `BrowserPrefs.maxResponseBytes`.
    public init?(decoding bytes: [UInt8]) {
        guard bytes.count <= BrowserPrefs.maxResponseBytes, let json = StrictJSON.parse(bytes, maxDepth: 4, maxValues: 64),
              let members = json.members, members.count == 3, Set(members.map(\.key)) == ["outcome", "values", "restored"],
              let word = json["outcome"]?.string, let outcome = Outcome(rawValue: word),
              let values = json["values"].flatMap(BrowserPrefs.values(of:)), let list = json["restored"]?.array else { return nil }
        var restored: [String] = []
        for item in list {
            guard let key = item.string, BrowserPrefs.chromeCountryKeys.contains(key), !restored.contains(key) else { return nil }
            restored.append(key)
        }
        self.init(outcome: outcome, values: values, restored: restored)
    }

    public var description: String {
        "browser-prefs answer \(outcome.rawValue) (\(values.count) value(s), \(restored.count) put back)"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum BrowserPrefs {
    /// The hidden subcommand of the app's binary.
    public static let subcommand = "browser-prefs"
    /// Chrome's Local State, from the user's home.
    public static let localStatePath = "Library/Application Support/Google/Chrome/Local State"
    /// The keys that remember the country, in the order Chrome writes them.
    public static let chromeCountryKeys = ["variations_country", "variations_permanent_consistency_country",
                                           "variations_safe_seed_session_consistency_country"]
    /// Caps: the request and the answer are a few keys; a Local State larger than this is not read.
    public static let maxRequestBytes = 4096
    public static let maxResponseBytes = 4096
    public static let maxLocalStateBytes = 16 * 1024 * 1024
    /// The program whose process means Chrome runs (in /Applications or ~/Applications).
    static let chromeProgramSuffix = "/Google Chrome.app/Contents/MacOS/Google Chrome"

    /// Whether Chrome runs, from the paths of the processes of the user's (the helper's process
    /// table: `proc_pidpath`; `nil` for one whose path could not be read). One that cannot be
    /// read might be Chrome: that counts as running, and the reset is refused.
    public static func chromeRunning(processPaths: [String?]) -> Bool {
        processPaths.contains { path in path.map { $0.hasSuffix(chromeProgramSuffix) } ?? true }
    }

    // MARK: Local State

    /// Local State as JSON, within the caps; `nil` when it is not one JSON object.
    static func parseLocalState(_ bytes: [UInt8]) -> [StrictJSON.Member]? {
        guard bytes.count <= maxLocalStateBytes else { return nil }
        return StrictJSON.parse(bytes, maxDepth: 128, maxValues: 2_000_000)?.members
    }

    /// The three keys as they are in `localState`: `nil` when it cannot be read, or one of them
    /// has a shape not known here.
    public static func chromeCountry(localState: [UInt8]) -> [String: ChromeCountryValue]? {
        guard let members = parseLocalState(localState) else { return nil }
        var out: [String: ChromeCountryValue] = [:]
        for member in members where chromeCountryKeys.contains(member.key) {
            guard let value = ChromeCountryValue(json: member.value) else { return nil }
            out[member.key] = value
        }
        return out
    }

    /// Local State without the three keys, everything else as it was (order, numbers as written),
    /// and what was removed; `nil` when it cannot be read or a key has a shape not known here.
    public static func removingChromeCountry(localState: [UInt8]) -> (edited: [UInt8], removed: [String: ChromeCountryValue])? {
        guard let members = parseLocalState(localState), let removed = chromeCountry(localState: localState) else { return nil }
        let kept = members.filter { !chromeCountryKeys.contains($0.key) }
        return (StrictJSON.object(kept).serialized(), removed)
    }

    /// Local State with each of `values` put back while its key is absent (three-way: one Chrome
    /// wrote since is Chrome's), and the keys put back; `nil` when it cannot be read, or `values`
    /// names a key that is not one of the three.
    public static func restoringChromeCountry(_ values: [String: ChromeCountryValue],
                                              localState: [UInt8]) -> (edited: [UInt8], restored: [String])? {
        guard values.keys.allSatisfy(chromeCountryKeys.contains), var members = parseLocalState(localState) else { return nil }
        let present = Set(members.map(\.key))
        var restored: [String] = []
        for key in chromeCountryKeys where !present.contains(key) {
            guard let value = values[key] else { continue }
            members.append(.init(key: key, value: value.json))
            restored.append(key)
        }
        return (StrictJSON.object(members).serialized(), restored)
    }

    // MARK: The protocol's pieces

    static func object(_ values: [String: ChromeCountryValue]) -> StrictJSON {
        .object(chromeCountryKeys.compactMap { key in values[key].map { StrictJSON.Member(key: key, value: $0.json) } })
    }

    /// The values of an object of the three keys; `nil` for another key or shape.
    static func values(of json: StrictJSON) -> [String: ChromeCountryValue]? {
        guard let members = json.members else { return nil }
        var out: [String: ChromeCountryValue] = [:]
        for member in members {
            guard chromeCountryKeys.contains(member.key), let value = ChromeCountryValue(json: member.value) else { return nil }
            out[member.key] = value
        }
        return out
    }

    // MARK: What the Leak Test compares (spec §2.5 c)

    /// The country Chrome remembers, as two capital letters: `variations_country` first, then the
    /// consistency countries. `nil` when none is there. Read by the agent as the user and compared
    /// with the VPN location's country only.
    public static func rememberedCountry(_ values: [String: ChromeCountryValue]) -> String? {
        for key in chromeCountryKeys {
            if let value = values[key] { return value.country }
        }
        return nil
    }

    /// A Firefox profile's prefs.js larger than this is not read.
    public static let maxPrefsBytes = 16 * 1024 * 1024

    /// Firefox's search region from a profile's prefs.js (`user_pref("browser.search.region",
    /// "US");`), as two capital letters; `nil` when the preference is not there (the spike never
    /// saw Firefox write it) or is not two letters. Only read, never written.
    public static func firefoxSearchRegion(prefsJS: [UInt8]) -> String? {
        guard prefsJS.count <= maxPrefsBytes else { return nil }
        let text = String(decoding: prefsJS, as: UTF8.self)
        let pattern = #"(?m)^\s*user_pref\(\s*"browser\.search\.region"\s*,\s*"([A-Za-z]{2})"\s*\)\s*;"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return text[range].uppercased()
    }
}

/// The Chrome country reset (0.4.6, spec §2.5 b): a one-shot action of the helper's, not a fix.
/// Its originals go into the root record (`HelperOriginals.browserCountry`) before the removal;
/// restore-all and uninstall put each key back only while it is still absent. No stop takes it
/// back (round 8, `StopTakeBack`): nothing would do the reset again, and at a downgrade the app
/// that would put the keys back is already 0.4.5's. After a downgrade the reset stays, and its
/// entry stays on record (0.4.5 keeps it) for a later 0.4.6 restore-all or uninstall.
public enum ChromeCountryReset {
    public enum Refusal: String, Equatable, Sendable {
        /// Chrome runs, or whether it runs could not be told: it writes Local State when it quits.
        case chromeRunning
    }

    public enum Decision: Equatable, Sendable {
        case refuse(Refusal)
        /// Read the keys, record them (`entryBeforeRemove`) and save the record, then remove them.
        case readRecordRemove
    }

    /// Whether the reset may go ahead: only with Chrome seen closed (the agent checked before
    /// asking; the helper checks again, `BrowserPrefs.chromeRunning`).
    public static func decide(chromeRunning: Bool?) -> Decision {
        chromeRunning == false ? .readRecordRemove : .refuse(.chromeRunning)
    }

    /// The record entry to save before the removal: the values found at the first reset that
    /// found any, and the time of it. A later reset records nothing: every one of the three keys
    /// went at the first, and one Chrome wrote since is the country of its time (the VPN
    /// location's), never an original, also in a key that was not there before (review of 0.4.6:
    /// recorded, the restore would create it). `nil` when there is nothing to record: nothing
    /// found and nothing on record.
    public static func entryBeforeRemove(existing: BrowserCountryEntry?, found: [String: ChromeCountryValue],
                                         at now: Timestamp) -> BrowserCountryEntry? {
        guard let entry = existing else {
            return found.isEmpty ? nil : BrowserCountryEntry(values: found, at: now)
        }
        return entry
    }

    public enum Restore: Equatable, Sendable {
        /// Ask the subcommand to put these back (it checks again that each is absent); the entry
        /// goes once it answered `done`.
        case putBack([String: ChromeCountryValue])
        /// Every key is there again (Chrome's now): nothing to write, the entry goes.
        case nothingLeft
        /// Local State could not be read: the entry stays, to be tried again.
        case unreadable
        /// A key to put back while Chrome runs (or that cannot be told): the entry stays, to be
        /// tried again.
        case chromeRunning
    }

    /// Three-way: a key recorded goes back only while it is absent now; one present is Chrome's
    /// (it writes them again at its next start) and is left. Local State is read whether Chrome
    /// runs or not (round 8): with every recorded key present there is nothing to write, and the
    /// entry goes while Chrome runs too (a running Chrome lags its file only towards absent keys,
    /// which still wait). Only a key to put back needs Chrome seen closed.
    public static func restore(entry: BrowserCountryEntry, current: [String: ChromeCountryValue]?,
                               chromeRunning: Bool? = false) -> Restore {
        guard let current = current else { return .unreadable }
        let back = entry.values.filter { current[$0.key] == nil }
        if back.isEmpty { return .nothingLeft }
        return chromeRunning == false ? .putBack(back) : .chromeRunning
    }
}

/// The record of a Chrome country reset (`HelperOriginals.browserCountry`): the values of the
/// three keys before the first removal, kept as the JSON text of those keys only. Read strictly:
/// a key that is not one of the three, or a value of another shape, makes the entry unreadable,
/// and it is then kept as read and never acted on.
public struct BrowserCountryEntry: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public var values: [String: ChromeCountryValue]
    public var at: Timestamp
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(values: [String: ChromeCountryValue], at: Timestamp) {
        self.values = values
        self.at = at
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case json, at
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    private struct Unreadable: Error {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let text = try container.decode(String.self, forKey: .json)
        guard text.utf8.count <= BrowserPrefs.maxRequestBytes, let json = StrictJSON.parse(Array(text.utf8), maxDepth: 4, maxValues: 64),
              let values = BrowserPrefs.values(of: json) else { throw Unreadable() }
        self.values = values
        at = try container.decode(Timestamp.self, forKey: .at)
        unknownFields = UnknownKeys.read(from: decoder, known: BrowserCountryEntry.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(String(decoding: BrowserPrefs.object(values).serialized(), as: UTF8.self), forKey: .json)
        try container.encode(at, forKey: .at)
        try UnknownKeys.write(unknownFields, to: encoder, known: BrowserCountryEntry.knownKeys)
    }

    public var description: String { "Chrome country reset (\(values.count) key(s) recorded)" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension StrictJSON {
    /// The value as JSON text: members in their order, numbers as they were written, strings
    /// escaped where JSON needs it (quote, backslash, control characters) and otherwise as UTF-8.
    func serialized() -> [UInt8] {
        var out: [UInt8] = []
        write(into: &out)
        return out
    }

    private func write(into out: inout [UInt8]) {
        switch self {
        case .object(let members):
            out.append(UInt8(ascii: "{"))
            for (index, member) in members.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                StrictJSON.write(string: member.key, into: &out)
                out.append(UInt8(ascii: ":"))
                member.value.write(into: &out)
            }
            out.append(UInt8(ascii: "}"))
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                item.write(into: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .string(let text): StrictJSON.write(string: text, into: &out)
        case .number(let text): out += Array(text.utf8)
        case .bool(let value): out += Array((value ? "true" : "false").utf8)
        case .null: out += Array("null".utf8)
        }
    }

    private static func write(string: String, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for byte in string.utf8 {
            switch byte {
            case UInt8(ascii: "\""): out += Array("\\\"".utf8)
            case UInt8(ascii: "\\"): out += Array("\\\\".utf8)
            case 0x0A: out += Array("\\n".utf8)
            case 0x0D: out += Array("\\r".utf8)
            case 0x09: out += Array("\\t".utf8)
            case 0..<0x20: out += Array(String(format: "\\u%04x", Int(byte)).utf8)
            default: out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
    }
}
