import Foundation

// The undo list (0.4.6). An uninstall normally asks the helper to put everything back. When the
// helper program is already gone, the uninstaller is a bash 3.2 script that cannot parse the root
// record robustly, and 0.4.6 changes things an older salvage path does not know: the tunnel
// guard's pf anchor and its enable token, Wi-Fi power, the SMB names, the browsers' policies, a
// browser's remembered country. So the helper writes, right after every successful record save, a
// derived file next to the record (root, 0600) that the script can read with `read` and `case`:
// one line per item it could still put back, fields separated by one TAB, every free-text value in
// base64. The record stays the truth; this file is a rendering of it and is never read back by the
// helper.
//
// Every plain field (an anchor, a token, an interface, a domain, a key) is checked against a
// narrow pattern before it is written: a line the shell could misread or turn into an option is
// left out, never written "as well as possible". The shell acts only on lines it knows, with fixed
// commands and a three-way check of its own (put a value back only while it still holds ours).

/// The SMB server's keys that follow the computer name (§2.4).
public enum UndoSMBKey: String, CaseIterable, Sendable {
    case netBIOSName = "NetBIOSName"
    case serverDescription = "ServerDescription"
}

/// One line of the undo list.
public enum UndoLine: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Flush the anchor; release the pf enable token when one is kept (`pfctl -X`).
    case pfAnchor(anchor: String, token: String?)
    /// Wi-Fi power of one interface: what it was, and what we set (always off).
    case wifiPower(interface: String, original: Bool, ours: Bool)
    /// An SMB server key: its original (`nil`: absent) and every value that counts as ours.
    case smb(key: UndoSMBKey, original: String?, ours: [String])
    /// A string value in a user's defaults domain (a browser policy): the user's id, the domain,
    /// the key, its original (`nil`: absent) and every value that counts as ours.
    case defaultsUser(uid: Int, domain: String, key: String, original: String?, ours: [String])
    /// A user's defaults key the shell cannot compare or write (round 8): a browser policy whose
    /// value or original is no string (Firefox's `EnterprisePoliciesEnabled`, its `Preferences`).
    /// Reported by the shell ("put back by hand"), never written: the record's copy keeps it.
    /// Domain and key in base64, as every free-text field, after the same identifier check as
    /// `defaultsUser`'s.
    case defaultsUserManual(uid: Int, domain: String, key: String)
    /// A key removed from Chrome's Local State, with its original as JSON text. Reported by the
    /// shell, never written by it: the record keeps the copy for the user.
    case chromeCountry(key: String, original: String)

    /// The line's first field.
    public var kind: String {
        switch self {
        case .pfAnchor: return "pf-anchor"
        case .wifiPower: return "wifi-power"
        case .smb: return "smb"
        case .defaultsUser: return "defaults-user"
        case .defaultsUserManual: return "defaults-user-manual"
        case .chromeCountry: return "chrome-country"
        }
    }

    public var description: String { "undo line (\(kind))" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum UndoListError: Error, Equatable, Sendable {
    /// Not an undo list of a version this code reads.
    case header
}

public enum UndoList {
    /// The first line. A later format gets another number: a script that does not know it acts on
    /// nothing in the file.
    public static let header = "zonecloak-undo 1"
    /// What stands for "none" (no token, an absent original). Never a valid base64 value or name.
    public static let none = "-"

    /// The file, from the record's originals. `generic`: the generic computer name the names fix
    /// uses on this Mac (`FixPlan.genericName`), which tells which SMB values are ours; `owner`:
    /// the account whose preferences the browser policies were written to.
    public static func render(originals: HelperOriginals, generic: String? = nil, owner: Int? = nil) -> String {
        render(lines(originals: originals, generic: generic, owner: owner))
    }

    /// The lines the originals give, in the order the script puts things back: the network first,
    /// then the names, then the browsers.
    public static func lines(originals: HelperOriginals, generic: String? = nil, owner: Int? = nil) -> [UndoLine] {
        var out: [UndoLine] = []
        if let entry = originals.tunnelGuard {
            if entry.holdsRules { out.append(.pfAnchor(anchor: TunnelGuard.anchor, token: entry.token)) }
        } else if originals.unknownItems["tunnelGuard"] != nil {
            // A later helper's guard: its form is not ours to read, but our anchor is ours to
            // flush, and flushing an empty anchor does nothing.
            out.append(.pfAnchor(anchor: TunnelGuard.anchor, token: nil))
        }
        for (interface, entry) in originals.wifiPower.sorted(by: { $0.key < $1.key }) {
            guard let on = entry.value else { continue }
            out.append(.wifiPower(interface: interface, original: on, ours: false))
        }
        // The SMB names: only with the generic name, which says what counts as ours. Numbered
        // forms ("MACBOOK-PRO-2") are left out: the shell compares exactly and leaves them, as a
        // value it cannot tell from the user's.
        if let generic = generic {
            let ours = FixPlan.smbOurs(generic: generic).sorted()
            if let entry = originals.smbNetBIOSName { out.append(.smb(key: .netBIOSName, original: entry.value, ours: ours)) }
            if let entry = originals.smbServerDescription { out.append(.smb(key: .serverDescription, original: entry.value, ours: ours)) }
        }
        // The browsers' policies the shell can compare and write back: string values, as the
        // owner's own part of the uninstaller (root never writes a person's preferences). Any
        // other (a value or an original that is no string) is named for the shell to report
        // (round 8): the person learns which key is left to put back by hand.
        if let owner = owner {
            for entry in originals.browserPolicies {
                let manual = UndoLine.defaultsUserManual(uid: owner, domain: entry.domain, key: entry.key)
                guard case .string(let value) = entry.ours else {
                    out.append(manual)
                    continue
                }
                var ours = [value]
                for earlier in entry.earlierOurs {
                    guard case .string(let text) = earlier else { continue }
                    if !ours.contains(text) { ours.append(text) }
                }
                let original: String?
                switch entry.original {
                case nil: original = nil
                case .string(let text)?: original = text
                default:
                    out.append(manual)
                    continue
                }
                out.append(.defaultsUser(uid: owner, domain: entry.domain, key: entry.key, original: original, ours: ours))
            }
        }
        if let entry = originals.browserCountry {
            for (key, value) in entry.values.sorted(by: { $0.key < $1.key }) {
                out.append(.chromeCountry(key: key, original: String(decoding: value.json.serialized(), as: UTF8.self)))
            }
        }
        return out
    }

    /// The file for these lines: the header, then each line that passes its checks, each ending in
    /// a newline.
    public static func render(_ lines: [UndoLine]) -> String {
        var text = header + "\n"
        for line in lines {
            guard let fields = fields(line) else { continue }
            text += fields.joined(separator: "\t") + "\n"
        }
        return text
    }

    /// What a parse found: the lines it knows, and how many it does not (unknown kinds, and known
    /// kinds with a field that does not pass), which the script reports and never acts on.
    public struct Parsed: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        public var lines: [UndoLine]
        public var unknown: Int

        public init(lines: [UndoLine], unknown: Int) {
            self.lines = lines
            self.unknown = unknown
        }

        public var description: String { "undo list (\(lines.count) lines, \(unknown) unknown)" }
        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// Reads a list back. For tests only (the round trip): the helper never reads the file, and
    /// the script has its own reader. Empty lines are skipped.
    public static func parse(_ text: String) throws -> Parsed {
        var rows = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = rows.first, first == header else { throw UndoListError.header }
        rows.removeFirst()
        var parsed = Parsed(lines: [], unknown: 0)
        for row in rows where !row.isEmpty {
            let fields = row.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if let line = line(fields), self.fields(line) == fields {
                parsed.lines.append(line)
            } else {
                parsed.unknown += 1
            }
        }
        return parsed
    }

    // MARK: - Fields

    private static func fields(_ line: UndoLine) -> [String]? {
        // An empty value would be an empty field, which the script cannot tell from a missing one.
        switch line {
        case .smb(_, let original, let ours), .defaultsUser(_, _, _, let original, let ours):
            guard original != "", !ours.contains("") else { return nil }
        case .chromeCountry(_, let original):
            guard !original.isEmpty else { return nil }
        case .pfAnchor, .wifiPower, .defaultsUserManual:
            break
        }
        switch line {
        case .pfAnchor(let anchor, let token):
            guard isAnchor(anchor) else { return nil }
            if let token = token, !isToken(token) { return nil }
            return [line.kind, anchor, token ?? none]
        case .wifiPower(let interface, let original, let ours):
            guard isInterface(interface) else { return nil }
            return [line.kind, interface, onOff(original), onOff(ours)]
        case .smb(let key, let original, let ours):
            guard !ours.isEmpty else { return nil }
            return [line.kind, key.rawValue, original.map(encode) ?? none, ours.map(encode).joined(separator: ",")]
        case .defaultsUser(let uid, let domain, let key, let original, let ours):
            guard uid > 0, isIdentifier(domain), isIdentifier(key), !ours.isEmpty else { return nil }
            return [line.kind, String(uid), domain, key, original.map(encode) ?? none, ours.map(encode).joined(separator: ",")]
        case .defaultsUserManual(let uid, let domain, let key):
            guard uid > 0, isIdentifier(domain), isIdentifier(key) else { return nil }
            return [line.kind, String(uid), encode(domain), encode(key)]
        case .chromeCountry(let key, let original):
            guard isIdentifier(key) else { return nil }
            return [line.kind, key, encode(original)]
        }
    }

    private static func line(_ fields: [String]) -> UndoLine? {
        guard let kind = fields.first else { return nil }
        switch (kind, fields.count) {
        case ("pf-anchor", 3):
            return .pfAnchor(anchor: fields[1], token: fields[2] == none ? nil : fields[2])
        case ("wifi-power", 4):
            guard let original = onOff(fields[2]), let ours = onOff(fields[3]) else { return nil }
            return .wifiPower(interface: fields[1], original: original, ours: ours)
        case ("smb", 4):
            guard let key = UndoSMBKey(rawValue: fields[1]), let original = optional(fields[2]), let ours = list(fields[3]) else { return nil }
            return .smb(key: key, original: original, ours: ours)
        case ("defaults-user", 6):
            guard let uid = Int(fields[1]), let original = optional(fields[4]), let ours = list(fields[5]) else { return nil }
            return .defaultsUser(uid: uid, domain: fields[2], key: fields[3], original: original, ours: ours)
        case ("defaults-user-manual", 4):
            guard let uid = Int(fields[1]), let domain = decode(fields[2]), let key = decode(fields[3]) else { return nil }
            return .defaultsUserManual(uid: uid, domain: domain, key: key)
        case ("chrome-country", 3):
            guard let original = decode(fields[2]) else { return nil }
            return .chromeCountry(key: fields[1], original: original)
        default:
            return nil
        }
    }

    private static func encode(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    private static func decode(_ field: String) -> String? {
        guard !field.isEmpty, let data = Data(base64Encoded: field) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// `-` for none, else a base64 value; `nil` (outer) when it is neither.
    private static func optional(_ field: String) -> String?? {
        if field == none { return .some(nil) }
        return decode(field).map { .some($0) }
    }

    private static func list(_ field: String) -> [String]? {
        var out: [String] = []
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            guard let value = decode(String(part)) else { return nil }
            out.append(value)
        }
        return out.isEmpty ? nil : out
    }

    private static func onOff(_ on: Bool) -> String { on ? "on" : "off" }

    private static func onOff(_ field: String) -> Bool? {
        switch field {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }

    private static func matches(_ text: String, first: (Character) -> Bool, rest: (Character) -> Bool) -> Bool {
        guard let head = text.first, text.count <= 128, first(head) else { return false }
        return text.dropFirst().allSatisfy(rest)
    }

    private static func isASCIIAlnum(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }

    /// A pf anchor path: letters, digits, `.`, `_`, `-`, `/`; never an option.
    private static func isAnchor(_ text: String) -> Bool {
        matches(text, first: isASCIIAlnum, rest: { isASCIIAlnum($0) || "._-/".contains($0) })
    }

    /// pf's enable token: a decimal number.
    private static func isToken(_ text: String) -> Bool {
        matches(text, first: { $0.isASCII && $0.isNumber }, rest: { $0.isASCII && $0.isNumber })
    }

    /// A BSD interface name: letters then digits ("en0").
    private static func isInterface(_ text: String) -> Bool {
        guard matches(text, first: { $0.isASCII && $0.isLetter }, rest: isASCIIAlnum), text.count <= 15 else { return false }
        return text.last.map { $0.isNumber } == true
    }

    /// A defaults domain or key, or a Local State key: letters, digits, `.`, `_`, `-`; never an
    /// option.
    private static func isIdentifier(_ text: String) -> Bool {
        matches(text, first: isASCIIAlnum, rest: { isASCIIAlnum($0) || "._-".contains($0) })
    }
}
