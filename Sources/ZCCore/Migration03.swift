import Foundation

// Moving a 0.2.x configuration to 0.3.0, and scrubbing what 0.2.x left in the user's directory.
//
// 0.2.x gave the apps it started a zone of their own, by rule: the zone it followed (chosen by
// hand), a zone fixed for that app, or the real zone. 0.3.0 has one zone for the whole Mac, the
// zone of the VPN exit, which the helper sets; what is left to say per app is whether the helper
// freezes it while that zone is not verified. So a rule that wanted a disguise ("follow" or a
// fixed zone) makes its app a protected app, and a rule that kept the real zone is dropped: once
// the system zone is the exit's, no app can keep the real zone, and freezing it would not keep it
// there. The carrier (session variable, system zone set by hand), keep-warm, the enforce mode and
// the timings were how 0.2.x got a zone into apps; none of that exists in 0.3.0.
//
// What changes for the user is said in notes, for the UI to put into words. A note names an app by
// its bundle id at most, never a zone: a note that ends up in a log must say nothing about where
// the user is.

// ProtectedApp is defined in FreezeScope.swift.

/// What 0.3.0 keeps of a 0.2.x configuration: the apps to protect. The agent hands them to the
/// helper, which keeps the list in its own record.
///
/// There is no on/off switch here on purpose. Protection starts on whatever 0.2.x said: in 0.3.0
/// switching it off takes an administrator, and a file any program of the user can write is no
/// administrator's decision. A 0.2.x that was off is said in a note instead.
public struct Settings03: Equatable, Codable, Sendable, CustomStringConvertible {
    public static let currentSchema = 1

    public var schemaVersion: Int
    /// Sorted by bundle id, so that one configuration always gives one list.
    public var protectedApps: [ProtectedApp]

    public init(protectedApps: [ProtectedApp] = []) {
        schemaVersion = Settings03.currentSchema
        self.protectedApps = protectedApps
    }

    public var description: String { "settings: \(protectedApps.count) protected app(s)" }
}

/// What the migration has to tell the user. The UI words them; nothing here carries a zone.
public enum MigrationNote: Equatable, Codable, Sendable, CustomStringConvertible {
    /// Why an app that had a rule is not on the protected list.
    public enum UnprotectedReason: String, Codable, Sendable, CaseIterable {
        /// The app could not be found on this Mac.
        case notInstalled
        /// It is installed outside /Applications, ~/Applications and Apple's own app folders, or
        /// it is one of the apps that are never frozen (Finder, the Dock, System Settings:
        /// `HelperPolicy.neverProtected`). The helper protects nothing else: anywhere else any
        /// program of the user could put a copy that stands in for it, and freezing those would
        /// stop the session or the way to the switches only the user can turn.
        case outsideApplications
        /// It is a VPN client: freezing it would cut the very tunnel the protection is about.
        case vpnClient
        /// The helper takes this many apps at most (`Migration03.maxProtectedApps`).
        case listFull
    }

    /// The 0.2.x scope that reached apps without a rule (the session variable, or a system zone
    /// set by hand) is gone: 0.3.0 changes the system zone itself.
    case scopeDropped(Carrier)
    /// 0.2.x was switched off. 0.3.0 protects the listed apps from the start; switching it off
    /// takes an administrator.
    case wasSwitchedOff
    /// 0.2.x gave its apps a zone chosen by hand. 0.3.0 gives the whole Mac the zone of the VPN
    /// exit; a zone set by hand takes an administrator and stops the following.
    case chosenZoneReplaced
    /// This app had a zone of its own, other than the one the others followed. 0.3.0 has one zone
    /// for the whole Mac: the app is protected and sees the exit's zone like every other app.
    case ownZoneDropped(BundleID)
    /// This app was kept in the real zone. 0.3.0 cannot keep any app there: it is not protected.
    case realZoneDropped(BundleID)
    /// This app had a rule but is not protected, for this reason.
    case notProtected(BundleID, UnprotectedReason)
    /// Rules for something that is no bundle id (a hand-edited file), or for ZoneCloak itself.
    /// Only counted: their text could be anything, a zone included.
    case unusableRulesDropped(count: Int)

    /// The app the note is about, for the notes that are about one.
    public var bundleID: BundleID? {
        switch self {
        case .ownZoneDropped(let bundleID), .realZoneDropped(let bundleID), .notProtected(let bundleID, _): return bundleID
        case .scopeDropped, .wasSwitchedOff, .chosenZoneReplaced, .unusableRulesDropped: return nil
        }
    }

    public var description: String {
        switch self {
        case .scopeDropped(let carrier): return "scope dropped: \(carrier.rawValue)"
        case .wasSwitchedOff: return "0.2 was switched off"
        case .chosenZoneReplaced: return "the chosen zone gives way to the exit's"
        case .ownZoneDropped(let bundleID): return "own zone dropped: \(bundleID)"
        case .realZoneDropped(let bundleID): return "real zone dropped: \(bundleID)"
        case .notProtected(let bundleID, let reason): return "not protected: \(bundleID) (\(reason.rawValue))"
        case .unusableRulesDropped(let count): return "unusable rules dropped: \(count)"
        }
    }
}

public struct MigrationResult: Equatable, Sendable, CustomStringConvertible {
    public var settings: Settings03
    /// The notes about the configuration as a whole first, then those about single apps in the
    /// order of their bundle ids.
    public var notes: [MigrationNote]

    public init(settings: Settings03, notes: [MigrationNote]) {
        self.settings = settings
        self.notes = notes
    }

    public var description: String { "migration: \(settings.protectedApps.count) protected, \(notes.count) note(s)" }
}

public enum Migration03 {
    /// As many apps as the helper takes in one list (the helper channel's limit). A longer list
    /// would be refused as a whole; cut here, the rest is said in notes.
    public static let maxProtectedApps = 32
    /// A longer path is no application path (PATH_MAX is 1024); the helper refuses it.
    public static let maxPathBytes = HelperChannel.maxPathBytes

    /// The 0.3.0 settings for a 0.2.x configuration, and what to tell the user about them.
    ///
    /// - Parameters:
    ///   - followedZone: the zone 0.2.x gave apps with a "follow" rule (`Planner.activeZone` with
    ///     the 0.2.x state), or `nil` when that is not known. A fixed zone is compared with it, as
    ///     zones are compared everywhere: by zone, not by name.
    ///   - userHome: the home folder of the user, for ~/Applications.
    ///   - resolvePath: where an app is installed, `nil` when it is not.
    ///
    /// Only apps the helper would take end up on the list: a bundle id of the right form, not
    /// ZoneCloak, not a VPN client, not one of the apps never frozen, a path inside an
    /// Applications folder or one of Apple's, no app twice, at most
    /// `maxProtectedApps`. These are the helper's own checks of a protected list, made here too so
    /// that one app it would refuse does not cost the whole list.
    public static func migrate(_ config: Config, followedZone: ZoneID?, userHome: String,
                               resolvePath: (BundleID) -> String?) -> MigrationResult {
        var notes: [MigrationNote] = []
        if config.carrier != .none { notes.append(.scopeDropped(config.carrier)) }
        if !config.enabled { notes.append(.wasSwitchedOff) }
        // In scope C the followed zone was the system zone, set by hand: the note on the scope says it.
        if config.zoneChosen && config.carrier != .system { notes.append(.chosenZoneReplaced) }

        var apps: [ProtectedApp] = []
        var appNotes: [MigrationNote] = []
        var bundleIDs: Set<String> = []
        var paths: Set<String> = []
        // Sorted: the result must not depend on the order a dictionary happens to have.
        let keys = config.rules.keys.sorted()
        let usable = keys.filter { CLIProtocol.isBundleIdentifier($0) && !$0.lowercased().hasPrefix(Service.ownBundlePrefix) }
        let unusable = keys.count - usable.count
        // The system compares bundle ids without regard to case: two spellings are one app, listed
        // under the first. 0.2.x applied the rule whose key matched the app's bundle id exactly,
        // and which spelling that was cannot be told from here: so the app is protected when any
        // of its rules wanted a disguise, and a fixed zone under any of them is reported.
        let spellings = Dictionary(grouping: usable, by: { $0.lowercased() })
        for bundleID in usable {
            guard bundleIDs.insert(bundleID.lowercased()).inserted else { continue }
            let modes = (spellings[bundleID.lowercased()] ?? [bundleID]).compactMap { config.rules[$0]?.mode }
            guard modes.contains(where: { $0 != .real }) else {
                appNotes.append(.realZoneDropped(bundleID))
                continue
            }
            let fixedZones = modes.compactMap { mode -> ZoneID? in
                if case .fixed(let zone) = mode { return zone }
                return nil
            }
            if isVPNClient(bundleID) {
                appNotes.append(.notProtected(bundleID, .vpnClient))
                continue
            }
            // The helper refuses a list that holds one of these, whole: said here, for the one app.
            guard HelperPolicy.isProtectable(bundleID) else {
                appNotes.append(.notProtected(bundleID, .outsideApplications))
                continue
            }
            guard let path = resolvePath(bundleID) else {
                appNotes.append(.notProtected(bundleID, .notInstalled))
                continue
            }
            guard isApplicationPath(path, userHome: userHome) else {
                appNotes.append(.notProtected(bundleID, .outsideApplications))
                continue
            }
            // Two rules that name one bundle are one app.
            guard paths.insert(path).inserted else { continue }
            guard apps.count < maxProtectedApps else {
                appNotes.append(.notProtected(bundleID, .listFull))
                continue
            }
            apps.append(ProtectedApp(bundleID: bundleID, bundlePath: path))
            // A zone that cannot be compared is reported: the app may well see another zone now.
            if fixedZones.contains(where: { zone in !(followedZone.map { Planner.same(zone, $0) } ?? false) }) {
                appNotes.append(.ownZoneDropped(bundleID))
            }
        }
        if unusable > 0 { notes.append(.unusableRulesDropped(count: unusable)) }
        return MigrationResult(settings: Settings03(protectedApps: apps), notes: notes + appNotes)
    }

    /// Whether a path is one the helper protects: exactly the helper's own rule
    /// (`HelperPolicy.isApplicationPath`), so that the list the installer hands over is never
    /// refused for a path: a plain absolute path to an app bundle inside /Applications,
    /// ~/Applications, or one of Apple's own app folders (/System/Applications, the cryptex Safari
    /// runs from), compared by whole components. Whether a copy in an Apple folder is root's is
    /// the helper's to check on the file. Elsewhere any program of the user could put a copy that
    /// stands in for the app.
    public static func isApplicationPath(_ path: String, userHome: String) -> Bool {
        HelperPolicy.isApplicationPath(path, userHome: userHome)
    }

    /// VPN clients by their bundle ids, without regard to case.
    static func isVPNClient(_ bundleID: BundleID) -> Bool {
        let wanted = bundleID.lowercased()
        return ClientCatalog.all.contains { client in client.bundleIDs.contains { $0.lowercased() == wanted } }
    }

    /// `TraceScrubber(catalog:).scrub(text)`, for a single text. Building the scrubber reads the
    /// whole catalog: make one and keep it for many.
    public static func scrub(_ text: String, catalog: ZoneCatalog) -> String {
        TraceScrubber(catalog: catalog).scrub(text)
    }
}

// MARK: - Scrubbing

/// Takes out of text what 0.3.0 keeps out of the user's directory altogether: zone names, place
/// names and addresses, whole or truncated.
///
/// Meant for the files 0.2.x wrote. Its log has the zone and the truncated exit address of each
/// exit sync; its state the system zone at every change and the zone of every launch; its
/// configuration the zone chosen, fixed zones, and in scope C the real zone itself.
///
/// What it recognises is what 0.2.x could have written:
/// - zone identifiers of a region of the catalog or a legacy one ("US/Pacific", "Etc/GMT-8"),
///   with "/" also as JSON writes it ("\/", which is how every 0.2.x file has it) or as in a URL
///   ("%2F"), and UTC offsets the way the window showed them ("UTC+9", "GMT+08:00");
/// - the place names of the zones of the catalog and of their other names, and of the place table
///   the zone search uses: in English as whole words, in any spelling of the separators ("New
///   York", "New_York", "New-York"), in Chinese wherever they stand;
/// - IPv4 and IPv6 addresses in full, and in the truncated forms of `IPAddress.redacted`
///   ("203.0.x.x", "2001:db8:x:x:x:x:x:x") or with "*".
///
/// Zones become "a zone", places "a place", addresses "an address". The text keeps its shape (a
/// JSON file stays JSON of the same form, with these words as its values), and scrubbing again
/// changes nothing more. Zone names are matched in the case the zone database writes them, so a
/// path such as /etc/localtime stays as it is.
public struct TraceScrubber: Sendable {
    public static let zoneWord = "a zone"
    public static let placeWord = "a place"
    public static let addressWord = "an address"

    /// The regions of zone identifiers: those of real places, and the legacy ones a system may
    /// still list.
    static let regions: Set<String> = ZoneCatalog.regions.union(["Etc", "US", "Canada", "Brazil", "Chile", "Mexico", "SystemV"])

    /// Place names written in Latin letters, as words, by their first word; longest first, so
    /// that "Knox IN" goes as a whole and not only the "Knox" it begins with.
    private let latinPlaces: [String: [[String]]]
    /// The first letters of those names: a word that starts otherwise is not looked up.
    private let placeInitials: Set<UInt32>
    /// Place names in other scripts (Chinese), which have no spaces to tell words by: by their
    /// first character, longest first, so that where two names start at one place the longer one
    /// goes as a whole.
    private let otherPlaces: [UInt32: [[Unicode.Scalar]]]

    public init(catalog: ZoneCatalog) {
        var latin: Set<[String]> = []
        var other: Set<String> = []
        func addZone(_ name: String) {
            guard ZoneCatalog.isWellFormed(name) else { return }
            // Every component after the region names a place: the city, and the country or state
            // some zones have in between ("Argentina", "North_Dakota").
            for part in name.split(separator: "/").dropFirst() {
                let words = TraceScrubber.words(String(part))
                if !words.isEmpty { latin.insert(words) }
            }
        }
        for zone in catalog.all { addZone(zone) }
        // Every other name of a zone, today's preferred one included: a zone could have been
        // written under any of them (an address lookup says Asia/Kolkata, this Mac Asia/Calcutta).
        for (name, first) in ZoneLinks.canonical {
            addZone(name)
            addZone(first)
        }
        for (place, zone) in ZoneCatalog.places {
            addZone(zone)
            if place.unicodeScalars.allSatisfy({ $0.isASCII }) {
                let words = TraceScrubber.words(place)
                if !words.isEmpty { latin.insert(words) }
            } else {
                other.insert(place)
            }
        }
        var byFirst: [String: [[String]]] = [:]
        for name in latin { byFirst[name[0], default: []].append(name) }
        latinPlaces = byFirst.mapValues { names in
            names.sorted { $0.count != $1.count ? $0.count > $1.count : $0.lexicographicallyPrecedes($1) }
        }
        placeInitials = Set(byFirst.keys.compactMap { $0.unicodeScalars.first?.value })
        var byFirstScalar: [UInt32: [[Unicode.Scalar]]] = [:]
        for name in other {
            let scalars = Array(name.unicodeScalars)
            if let first = scalars.first { byFirstScalar[first.value, default: []].append(scalars) }
        }
        otherPlaces = byFirstScalar.mapValues { names in
            names.sorted { $0.count != $1.count ? $0.count > $1.count : $0.lexicographicallyPrecedes($1) { $0.value < $1.value } }
        }
    }

    public func scrub(_ text: String) -> String {
        var scalars = Array(text.unicodeScalars)
        scalars = TraceScrubber.replacingZones(scalars)
        scalars = TraceScrubber.replacingOffsets(scalars)
        scalars = TraceScrubber.replacingAddresses(scalars)
        scalars = replacingLatinPlaces(scalars)
        scalars = replacingOtherPlaces(scalars)
        return String(String.UnicodeScalarView(scalars))
    }

    /// The words of a name: "Port-au-Prince" is "Port", "au", "Prince".
    static func words(_ name: String) -> [String] {
        name.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == " " }).map(String.init)
    }

    // MARK: Zones and offsets

    private static func replacingZones(_ s: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(s.count)
        var i = 0
        while i < s.count {
            if isASCIILetter(s[i]), i == 0 || !isZoneScalar(s[i - 1]) || followsEncodedSlash(s, i), let end = zoneEnd(s, from: i) {
                out.append(contentsOf: zoneWord.unicodeScalars)
                i = end
            } else {
                out.append(s[i])
                i += 1
            }
        }
        return out
    }

    /// Where a zone identifier that starts at `start` ends: a region, then at least one
    /// component after a separator.
    private static func zoneEnd(_ s: [Unicode.Scalar], from start: Int) -> Int? {
        var j = start
        while j < s.count, isASCIILetter(s[j]) { j += 1 }
        // Most words are followed by no separator: those are not looked up at all.
        guard (2...10).contains(j - start), separatorLength(s, at: j) > 0, regions.contains(text(s[start..<j])) else { return nil }
        var end = j
        var components = 0
        while true {
            let separator = separatorLength(s, at: end)
            let first = end + separator
            guard separator > 0, first < s.count, isASCIILetter(s[first]) || isASCIIDigit(s[first]) else { break }
            var k = first
            while k < s.count, isZoneScalar(s[k]) || s[k] == "+" || s[k] == "-" { k += 1 }
            end = k
            components += 1
        }
        return components > 0 ? end : nil
    }

    /// Whether "%2F", a "/" as a URL writes it, stands right before `i`: like a "/", it ends what
    /// was written before ("zoneinfo%2FAsia%2FTokyo"), although its "F" is a letter.
    private static func followsEncodedSlash(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        i >= 3 && s[i - 3] == "%" && s[i - 2] == "2" && (s[i - 1] == "F" || s[i - 1] == "f")
    }

    /// Where the "2F" of a "%2F" that starts at `i` (right after its "%") ends; `nil` when there
    /// is none.
    private static func encodedSlashEnd(_ s: [Unicode.Scalar], _ i: Int) -> Int? {
        guard i >= 1, i + 1 < s.count, s[i - 1] == "%", s[i] == "2", s[i + 1] == "F" || s[i + 1] == "f" else { return nil }
        return i + 2
    }

    /// "/", or "/" as JSON escapes it ("\/") or a URL encodes it ("%2F"); 0 for anything else.
    private static func separatorLength(_ s: [Unicode.Scalar], at i: Int) -> Int {
        guard i < s.count else { return 0 }
        if s[i] == "/" { return 1 }
        if s[i] == "\\", i + 1 < s.count, s[i + 1] == "/" { return 2 }
        if s[i] == "%", i + 2 < s.count, s[i + 1] == "2", s[i + 2] == "F" || s[i + 2] == "f" { return 3 }
        return 0
    }

    private static func replacingOffsets(_ s: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(s.count)
        var i = 0
        while i < s.count {
            if let end = offsetEnd(s, from: i) {
                out.append(contentsOf: zoneWord.unicodeScalars)
                i = end
            } else {
                out.append(s[i])
                i += 1
            }
        }
        return out
    }

    /// "UTC" or "GMT", a sign, and hours with or without minutes ("+9", "+5:30", "+0800"),
    /// wherever it stands: an offset narrows the real zone down wherever it is written.
    private static func offsetEnd(_ s: [Unicode.Scalar], from i: Int) -> Int? {
        guard i + 4 < s.count, s[i + 3] == "+" || s[i + 3] == "-" || s[i + 3] == "\u{2212}" else { return nil }
        let name = text(s[i..<(i + 3)]).uppercased()
        guard name == "UTC" || name == "GMT" else { return nil }
        var j = i + 4
        while j < s.count, isASCIIDigit(s[j]) { j += 1 }
        let digits = j - (i + 4)
        guard digits >= 1, digits <= 4 else { return nil }
        if digits <= 2, j + 2 < s.count, s[j] == ":", isASCIIDigit(s[j + 1]), isASCIIDigit(s[j + 2]) { j += 3 }
        return j
    }

    // MARK: Addresses

    private static func replacingAddresses(_ s: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(s.count)
        var i = 0
        while i < s.count {
            guard isAddressScalar(s[i]) else {
                out.append(s[i])
                i += 1
                continue
            }
            // The "2F" of a "%2F" is a "/", not the start of an address ("http%3A%2F%2F203.0.113.7").
            if let next = encodedSlashEnd(s, i) {
                out.append(contentsOf: s[i..<next])
                i = next
                continue
            }
            var j = i
            while j < s.count, isAddressScalar(s[j]) { j += 1 }
            let before: Unicode.Scalar? = i == 0 ? nil : followsEncodedSlash(s, i) ? "/" : s[i - 1]
            let after = j < s.count ? s[j] : nil
            out.append(contentsOf: addressReplacement(s[i..<j], before: before, after: after) ?? Array(s[i..<j]))
            i = j
        }
        return out
    }

    /// What a run of the characters addresses are made of becomes: "an address" with what
    /// followed it (a port, the end of a sentence), or `nil` when it is no address.
    private static func addressReplacement(_ run: ArraySlice<Unicode.Scalar>, before: Unicode.Scalar?,
                                           after: Unicode.Scalar?) -> [Unicode.Scalar]? {
        // Glued to a word at its end ("2.0.0.1rc", "std::vector"), the run is part of something else.
        if let after = after, isWordScalar(after) { return nil }
        // Glued to one at its start ("v1.2.3.4") as well, unless a colon sets an address off.
        if !(before.map(isWordScalar) ?? false), let whole = address(run) { return whole }
        // An address after a label or a time, written without a space ("exit:203.0.113.7",
        // "ip6:2001:db8::1", "12:00:203.0.113.7"). Looked for only as far back as the longest
        // address reaches, so that a long run costs no more than a short one.
        let earliest = max(run.startIndex + 1, run.endIndex - maxAddressRun)
        for start in earliest..<run.endIndex where run[start - 1] == ":" && run[start] != ":" && run[start] != "." {
            if let rest = address(run[start...]) { return Array(run[..<start]) + rest }
        }
        return nil
    }

    /// The longest run an address can make: 45 characters (six groups and a dotted quad), a port
    /// (":65535") and two marks after it.
    private static let maxAddressRun = 53

    /// "an address" and what followed it, when the run is an address, whole or truncated, perhaps
    /// with a port, perhaps followed by the end of a sentence; `nil` otherwise.
    private static func address(_ run: ArraySlice<Unicode.Scalar>) -> [Unicode.Scalar]? {
        // A sentence may end right after an address, a list go on after a colon. An address ends
        // in two such marks at most ("2001:db8::"), so no more are tried: a long row of dots or
        // colons is looked at once, not once for every one of them.
        var core = run.endIndex
        while core > run.startIndex, run[core - 1] == "." || run[core - 1] == ":" { core -= 1 }
        for end in stride(from: min(core + 2, run.endIndex), through: max(core, run.startIndex + 1), by: -1) {
            let body = run[run.startIndex..<end]
            let tail = Array(run[end...])
            if isAddressTrace(text(body)) { return Array(addressWord.unicodeScalars) + tail }
            // An IPv4 address with a port: "203.0.113.7:443".
            if let colon = body.lastIndex(of: ":"), colon > body.startIndex {
                let port = body[body.index(after: colon)...]
                if (1...5).contains(port.count), port.allSatisfy(isASCIIDigit), isDottedQuad(text(body[..<colon])) {
                    return Array(addressWord.unicodeScalars) + Array(body[colon...]) + tail
                }
            }
        }
        return nil
    }

    static func isAddressTrace(_ text: String) -> Bool {
        IPAddress(text) != nil || isDottedQuad(text) || isMaskedIPv6(text)
    }

    /// Four parts separated by dots, each a number up to 255 or masked ("x", "*"), at least one a
    /// number: an IPv4 address, whole or truncated. Leading zeros are taken too: this looks for
    /// traces, not for addresses to connect to.
    static func isDottedQuad(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var numbers = 0
        for part in parts {
            guard !part.isEmpty, part.count <= 3 else { return false }
            if part.allSatisfy({ $0 == "x" || $0 == "X" || $0 == "*" }) { continue }
            guard part.unicodeScalars.allSatisfy(isASCIIDigit), let value = Int(part), value <= 255 else { return false }
            numbers += 1
        }
        return numbers > 0
    }

    /// Eight groups of up to four hexadecimal digits or "x", some of each: an IPv6 address the way
    /// `IPAddress.redacted` writes it.
    static func isMaskedIPv6(_ text: String) -> Bool {
        let groups = text.split(separator: ":", omittingEmptySubsequences: false)
        guard groups.count == 8 else { return false }
        var masked = 0
        var digits = 0
        for group in groups {
            guard !group.isEmpty, group.count <= 4 else { return false }
            if group.allSatisfy({ $0 == "x" || $0 == "X" }) {
                masked += 1
            } else if group.unicodeScalars.allSatisfy(isHexDigit) {
                digits += 1
            } else {
                return false
            }
        }
        return masked > 0 && digits > 0
    }

    // MARK: Places

    private func replacingLatinPlaces(_ s: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(s.count)
        var i = 0
        // Words are taken whole, so a name is only ever found as a word of its own ("Tokyoite"
        // and "VisitTokyo" stay as they are).
        while i < s.count {
            guard TraceScrubber.isWordScalar(s[i]) else {
                out.append(s[i])
                i += 1
                continue
            }
            // After a "%2F" the word starts after its "2F" ("zoneinfo%2FTokyo").
            if let next = TraceScrubber.encodedSlashEnd(s, i) {
                out.append(contentsOf: s[i..<next])
                i = next
                continue
            }
            let end = TraceScrubber.wordEnd(s, from: i)
            if placeInitials.contains(s[i].value), let names = latinPlaces[TraceScrubber.text(s[i..<end])],
               let matched = TraceScrubber.nameEnd(s, after: end, names) {
                out.append(contentsOf: TraceScrubber.placeWord.unicodeScalars)
                i = matched
            } else {
                out.append(contentsOf: s[i..<end])
                i = end
            }
        }
        return out
    }

    /// The Chinese names, wherever they stand: in Chinese a name is not set apart by spaces.
    private func replacingOtherPlaces(_ s: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(s.count)
        var i = 0
        while i < s.count {
            if let names = otherPlaces[s[i].value],
               let name = names.first(where: { i + $0.count <= s.count && s[i..<(i + $0.count)].elementsEqual($0) }) {
                out.append(contentsOf: TraceScrubber.placeWord.unicodeScalars)
                i += name.count
            } else {
                out.append(s[i])
                i += 1
            }
        }
        return out
    }

    /// Where the first of `names` that the text spells out ends, its first word ending at `end`.
    /// The words of a name may be separated by one space, "_" or "-".
    private static func nameEnd(_ s: [Unicode.Scalar], after end: Int, _ names: [[String]]) -> Int? {
        for name in names {
            var position = end
            var matched = true
            for word in name.dropFirst() {
                guard position + 1 < s.count, s[position] == " " || s[position] == "_" || s[position] == "-",
                      isWordScalar(s[position + 1]) else {
                    matched = false
                    break
                }
                let next = wordEnd(s, from: position + 1)
                guard text(s[(position + 1)..<next]) == word else {
                    matched = false
                    break
                }
                position = next
            }
            if matched { return position }
        }
        return nil
    }

    private static func wordEnd(_ s: [Unicode.Scalar], from start: Int) -> Int {
        var j = start
        while j < s.count, isWordScalar(s[j]) { j += 1 }
        return j
    }

    // MARK: Characters

    private static func text<C: Collection>(_ scalars: C) -> String where C.Element == Unicode.Scalar {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    private static func isASCIILetter(_ s: Unicode.Scalar) -> Bool {
        (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122)
    }

    private static func isASCIIDigit(_ s: Unicode.Scalar) -> Bool {
        s.value >= 48 && s.value <= 57
    }

    private static func isHexDigit(_ s: Unicode.Scalar) -> Bool {
        isASCIIDigit(s) || (s.value >= 65 && s.value <= 70) || (s.value >= 97 && s.value <= 102)
    }

    /// What a zone identifier's words are made of.
    private static func isZoneScalar(_ s: Unicode.Scalar) -> Bool {
        isASCIILetter(s) || isASCIIDigit(s) || s == "_"
    }

    /// What the words of place names are made of: letters and digits, Latin ones with accents too.
    /// "_" is not (it separates the words of a zone's city, "New_York"), and neither is Chinese,
    /// so that "Tokyo" is found in "Tokyo时间".
    private static func isWordScalar(_ s: Unicode.Scalar) -> Bool {
        isASCIILetter(s) || isASCIIDigit(s) || (s.value >= 0xC0 && s.value <= 0x24F && s.value != 0xD7 && s.value != 0xF7)
    }

    /// What addresses are made of, whole or truncated.
    private static func isAddressScalar(_ s: Unicode.Scalar) -> Bool {
        isHexDigit(s) || s == ":" || s == "." || s == "x" || s == "X" || s == "*"
    }
}
