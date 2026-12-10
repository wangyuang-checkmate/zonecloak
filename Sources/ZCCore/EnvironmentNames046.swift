import Foundation

// The Leak Test's lines of 0.4.6 (workstream B, spec §3): what any app of the user's reads
// without asking, judged. The DNS a router advertises (spike Q4), the captive probe (Q1: not
// carried out, advice only), names that look like a place or a person (Q10), printers (Q11),
// root certificates someone added (Q12), Bonjour (Q13), the country a browser remembers (Q5).
// Each says the conclusion, never a value; a fact not read leaves its line out.

extension EnvironmentCheck {
    /// 0.4.6 (workstream B): after the 0.4.5 lines, before Find My.
    public static let names046IDs = ["raDNS", "captive", "names", "printers", "userRoots", "bonjour", "browserCountry"]

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func names046Lines(_ facts: EnvironmentFacts, exit: String?, language: Language, line: LineMaker) -> [EnvironmentLine] {
        var lines: [EnvironmentLine] = []

        // The DNS server and search domain a router advertises (RDNSS/DNSSL), readable by any app
        // while IPv6 is on there; the IPv6 fix turns it off (`FixPlan.ipv6Decision`'s `raPresent`).
        // One seen is on a service whose IPv6 is on, readable now, the fix applied or not (a service
        // that came since the fix was applied, review of 0.4.6).
        if facts.ipv6RouterAdvertised == true {
            lines.append(line("raDNS", .attention, .envRADNSReadable, .envAdviceRADNS))
        } else if facts.ipv6RouterAdvertised == false, facts.ipv6OffApplied == true {
            lines.append(line("raDNS", .good, .envRADNSOff, nil))
        }

        // The captive probe: sent around the VPN when Wi‑Fi joins a network. Not changed (the
        // spike could not show that turning it off works), so advice while Wi‑Fi is on.
        if facts.wifiOn == true {
            lines.append(line("captive", .info, .envCaptiveProbe, .envAdviceCaptive))
        }

        if let telling = facts.namesPlaceOrPerson {
            lines.append(telling > 0 ? line("names", .attention, .envNamesTelling, .envAdviceNames)
                                     : line("names", .good, .envNamesNeutral, nil))
        }

        // Printers: their names and locations are anyone's to read; a line only with one at least.
        if let printers = facts.printers, printers > 0 {
            lines.append((facts.printersPlaceOrPerson ?? 0) > 0 ? line("printers", .attention, .envPrintersTelling, .envAdvicePrinters)
                                                                : line("printers", .info, .envPrintersReadable, .envAdvicePrinters))
        }

        if let roots = facts.userAddedRoots, roots > 0 {
            lines.append(line("userRoots", .attention, .envUserRoots, .envAdviceUserRoots))
        }

        if facts.bonjourBrowsable == true {
            lines.append(line("bonjour", .info, .envBonjour, .envAdviceBonjour))
        }

        // The country the browsers remember: one line for both, the worst of them.
        let remembered = [facts.chromeCountry, facts.firefoxSearchRegion].compactMap { $0.flatMap(FixPlan.countryCode) }
        if !remembered.isEmpty {
            if let exit = FixPlan.countryCode(exit) {
                lines.append(remembered.allSatisfy { $0 == exit } ? line("browserCountry", .good, .envBrowserCountrySame, nil)
                                                                  : line("browserCountry", .attention, .envBrowserCountryOther,
                                                                         .envAdviceBrowserCountry))
            } else {
                lines.append(line("browserCountry", .info, .envBrowserCountryNoExit, .envAdviceBrowserCountry))
            }
        }
        return lines
    }

    static func names046TitleKey(_ text: StringKey) -> StringKey? {
        switch text {
        case .envRADNSReadable: return .ltRADNSReadable
        case .envRADNSOff: return .ltRADNSOff
        case .envCaptiveProbe: return .ltCaptiveProbe
        case .envNamesTelling: return .ltNamesTelling
        case .envNamesNeutral: return .ltNamesNeutral
        case .envPrintersTelling: return .ltPrintersTelling
        case .envPrintersReadable: return .ltPrintersReadable
        case .envUserRoots: return .ltUserRoots
        case .envBonjour: return .ltBonjour
        case .envBrowserCountrySame: return .ltBrowserCountrySame
        case .envBrowserCountryOther: return .ltBrowserCountryOther
        case .envBrowserCountryNoExit: return .ltBrowserCountryNoExit
        default: return nil
        }
    }
}

/// Whether a name looks like it names a place or a person (spec §3 `names` and `printers`): the
/// network locations, the VPN configurations, the automatic proxy configuration's host, the
/// printers. Pure: the macOS layer gives it the names and the account's names, and keeps only
/// how many were not neutral.
public enum NameLooks {
    public enum Look: String, Equatable, Sendable {
        case place
        case person
        case neutral
    }

    /// Cities some zones are named after that are ordinary words too ("Center" of
    /// America/North_Dakota/Center, "Canary" of Atlantic/Canary, …): not taken as places.
    static let generic: Set<String> = ["center", "canary", "christmas", "easter", "wake", "midway", "virgin", "resolute", "troll", "oral",
                                       "cayenne", "jersey", "guernsey", "stanley", "regina", "casey", "davis", "palmer",
                                       "darwin", "dawson", "currie", "nome", "chatham", "thule", "cocos", "johnston"]

    /// The place names to look for, folded: ZoneCatalog's names of places (English and Chinese),
    /// the cities of the zones the system offers (Region/City only: the third level names
    /// counties), and the countries and regions by name in English and Chinese.
    public static func places(zones: [ZoneID]) -> Set<String> {
        var out = Set<String>()
        func add(_ name: String) {
            let folded = fold(name)
            guard !folded.isEmpty, !generic.contains(folded) else { return }
            if isCJK(folded) || folded.count >= 3 { out.insert(folded) }
        }
        for (name, _) in ZoneCatalog.places { add(name) }
        for zone in zones {
            let parts = zone.split(separator: "/")
            guard parts.count == 2, ZoneCatalog.regions.contains(String(parts[0])) else { continue }
            add(parts[1].replacingOccurrences(of: "_", with: " "))
        }
        let english = Locale(identifier: "en")
        let chinese = Locale(identifier: "zh-Hans")
        for code in Locale.Region.isoRegions.map(\.identifier) where code.count == 2 {
            if let name = english.localizedString(forRegionCode: code) { add(name) }
            if let name = chinese.localizedString(forRegionCode: code) { add(name) }
        }
        return out
    }

    /// What to look for of the account's names: each part of the full name and the short name,
    /// folded, of three characters or more.
    public static func personHints(fullName: String?, shortName: String?) -> [String] {
        var out: [String] = []
        for name in [fullName, shortName].compactMap({ $0 }) {
            for part in name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let folded = fold(String(part))
                if folded.count >= 3, !out.contains(folded) { out.append(folded) }
            }
        }
        return out
    }

    /// The judgement of one name. A possessive ("'s", "’s", "的") is a person; then a place name
    /// in it; then a part of the account's names. Latin names are matched as whole words (and
    /// runs of words: "new york"), Chinese ones anywhere in the name.
    public static func judge(_ name: String, places: Set<String>, personHints: [String]) -> Look {
        let folded = fold(name)
        guard !folded.isEmpty else { return .neutral }
        if folded.contains("的") || folded.range(of: #"\p{L}['’]s\b"#, options: .regularExpression) != nil { return .person }
        let words = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        func found(_ needle: String) -> Bool {
            if isCJK(needle) { return folded.contains(needle) }
            let parts = needle.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            guard !parts.isEmpty, parts.count <= words.count else { return false }
            for start in 0...(words.count - parts.count) where Array(words[start..<(start + parts.count)]) == parts { return true }
            return false
        }
        if places.contains(where: found) { return .place }
        if personHints.contains(where: found) { return .person }
        return .neutral
    }

    /// How many of the names are not neutral: all that leaves the macOS layer.
    public static func count(_ names: [String], places: Set<String>, personHints: [String]) -> Int {
        names.filter { judge($0, places: places, personHints: personHints) != .neutral }.count
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
    }
}
