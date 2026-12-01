import Foundation

/// One search hit: a zone and the text that matched.
public struct ZoneMatch: Equatable, Sendable {
    public var zone: ZoneID
    /// What to show: the matched place name, in the language it was matched in.
    public var label: String

    public init(zone: ZoneID, label: String) {
        self.zone = zone
        self.label = label
    }
}

/// Validation, choice of spelling, equivalence and offline search of time zone identifiers.
///
/// The catalog does no I/O. The platform layer gives it the identifiers this system itself
/// offers (Foundation's list of known identifiers, which is also what System Settings can set).
public struct ZoneCatalog: Sendable {

    /// The regions of real places. "Etc" and the legacy top-level names are not accepted on purpose.
    public static let regions: Set<String> = [
        "Africa", "America", "Antarctica", "Arctic", "Asia", "Atlantic", "Australia", "Europe", "Indian", "Pacific",
    ]

    private let names: Set<String>

    public init(names: [String]) {
        self.names = Set(names.filter(ZoneCatalog.isWellFormed))
    }

    /// Every identifier the catalog accepts, sorted.
    public var all: [ZoneID] { names.sorted() }

    // MARK: Validation

    /// Syntax only: Region/City or Region/Area/City, a real region, plain characters.
    ///
    /// This is what keeps out abbreviations (EST), POSIX strings (EST5EDT) and offset forms.
    /// "GMT+8" must never reach an app: POSIX reads it as eight hours *behind* UTC while ICU reads
    /// it as eight hours ahead, so two parts of the same process would disagree by sixteen hours.
    public static func isWellFormed(_ raw: String) -> Bool {
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return false }
        guard regions.contains(String(parts[0])) else { return false }
        for part in parts {
            guard let first = part.unicodeScalars.first, isLetter(first) else { return false }
            for scalar in part.unicodeScalars {
                guard isLetter(scalar) || isDigit(scalar) || scalar == "_" || scalar == "-" || scalar == "+" else { return false }
            }
        }
        return true
    }

    /// Whether a zone name may be put into an app's environment. Besides place names that is the
    /// zone a system set to universal time is in: it is never offered as a target, but an app
    /// "kept real" on such a system has to be pinned to it, and the two names are unambiguous
    /// for every reader (no sign to misread, unlike "GMT+8").
    public static func isPassable(_ raw: String) -> Bool {
        isWellFormed(raw) || raw == "UTC" || raw == "GMT"
    }

    private static func isLetter(_ s: Unicode.Scalar) -> Bool {
        (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122)
    }

    private static func isDigit(_ s: Unicode.Scalar) -> Bool {
        s.value >= 48 && s.value <= 57
    }

    /// The identifier itself when it is well formed and exists on this system, otherwise `nil`.
    /// Cheap enough to be called again right before an environment is built.
    public func validate(_ raw: String) -> ZoneID? {
        guard ZoneCatalog.isWellFormed(raw), names.contains(raw) else { return nil }
        return raw
    }

    /// The name to use on this system for a zone that may have been given under another of its
    /// names (an address lookup says Asia/Kolkata where this system offers Asia/Calcutta).
    ///
    /// A name this system offers is kept as it is. Otherwise the zone's other names are tried,
    /// today's preferred one first. Measured with Chromium, Firefox and Safari: whichever of its
    /// names a zone is given by, each browser reports the same name as it does when the system
    /// itself is in that zone, so staying inside the system's own list is all that matters.
    public func canonicalize(_ raw: String) -> ZoneID? {
        if let valid = validate(raw) { return valid }
        guard ZoneCatalog.isWellFormed(raw) else { return nil }
        let first = ZoneCatalog.resolve(raw)
        var candidates: [String] = []
        if let modern = ZoneLinks.modern[first] { candidates.append(modern) }
        candidates.append(first)
        candidates.append(contentsOf: ZoneCatalog.otherNames[first] ?? [])
        for candidate in candidates {
            if let valid = validate(candidate) { return valid }
        }
        return nil
    }

    // MARK: Equivalence

    /// The first name of the list a zone name belongs to; the name itself when it has no other names.
    public static func resolve(_ name: String) -> String {
        let first = ZoneLinks.canonical[name] ?? name
        return universal[first] ?? first
    }

    /// The name lists keep Coordinated Universal Time and Greenwich Mean Time apart. For
    /// everything compared here they are one zone: the clock is the same at all times, Foundation
    /// calls a system that is set to UTC "GMT", and JavaScript engines report "UTC" for both.
    /// Neither can be a target (only places can), so this only ever decides whether a reported
    /// name is the system's own zone.
    private static let universal: [String: String] = ["Etc/UTC": "Etc/GMT"]

    /// The other names of each zone, by the first name of its list.
    static let otherNames: [String: [String]] = {
        var out: [String: [String]] = [:]
        for (name, first) in ZoneLinks.canonical { out[first, default: []].append(name) }
        return out.mapValues { $0.sorted() }
    }()

    /// Whether two identifiers name the same zone. Engines report different spellings for one
    /// zone (Chromium says Europe/Kiev where Firefox says Europe/Kyiv), so a reported zone is
    /// never compared with the wanted one as a string. Zones that only share their clock
    /// (Europe/Stockholm and Europe/Berlin) are different zones: a web page sees the name.
    public static func equivalent(_ a: String, _ b: String) -> Bool {
        a == b || resolve(a) == resolve(b)
    }

    // MARK: Search

    /// Offline search by place name, in English or Chinese. Exact matches come first, then
    /// prefixes, then matches at the start of a later word, then any substring.
    public func search(_ query: String, limit: Int = 20) -> [ZoneMatch] {
        let needle = ZoneCatalog.fold(query)
        guard !needle.isEmpty, limit > 0 else { return [] }

        var best: [ZoneID: (rank: Int, label: String)] = [:]
        func offer(_ zone: ZoneID, _ label: String) {
            guard names.contains(zone) else { return }
            let hay = ZoneCatalog.fold(label)
            let rank: Int
            if hay == needle {
                rank = 0
            } else if hay.hasPrefix(needle) {
                rank = 1
            } else if hay.contains(" " + needle) {
                rank = 2
            } else if hay.contains(needle) {
                rank = 3
            } else {
                return
            }
            if let current = best[zone], current.rank <= rank { return }
            best[zone] = (rank, label)
        }

        func city(_ zone: String) -> String {
            (zone.split(separator: "/").last.map(String.init) ?? zone).replacingOccurrences(of: "_", with: " ")
        }
        for zone in names {
            offer(zone, city(zone))
            // A zone this system lists under an old name (Asia/Calcutta, Europe/Kiev) is also
            // found by what its city is called today, and the other way round.
            let first = ZoneCatalog.resolve(zone)
            for other in [first] + (ZoneCatalog.otherNames[first] ?? []) where other != zone && ZoneCatalog.isWellFormed(other) {
                offer(zone, city(other))
            }
        }
        for (place, zone) in ZoneCatalog.places {
            // The table uses today's names; the hit is whatever this system calls that zone.
            if let local = canonicalize(zone) { offer(local, place) }
        }

        return best
            .map { (zone: $0.key, rank: $0.value.rank, label: $0.value.label) }
            .sorted { a, b in
                if a.rank != b.rank { return a.rank < b.rank }
                if a.label.count != b.label.count { return a.label.count < b.label.count }
                return a.zone < b.zone
            }
            .prefix(limit)
            .map { ZoneMatch(zone: $0.zone, label: $0.label) }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Display

    /// "UTC+9", "UTC+5:30", "UTC-3:30", "UTC".
    public static func offsetLabel(seconds: Int) -> String {
        if seconds == 0 { return "UTC" }
        let sign = seconds < 0 ? "-" : "+"
        let minutes = abs(seconds) / 60
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "UTC\(sign)\(hours)" : "UTC\(sign)\(hours):" + (rest < 10 ? "0\(rest)" : "\(rest)")
    }

    /// What a zone is called where one is chosen: its city, in Chinese when the table has a
    /// Chinese name for it (the first one listed for a zone is the name of the zone's own city).
    public static func label(for zone: ZoneID, language: Language) -> String {
        let city = (zone.split(separator: "/").last.map(String.init) ?? zone).replacingOccurrences(of: "_", with: " ")
        guard language == .zhHans else { return city }
        let wanted = resolve(zone)
        let chinese = places.first { place in
            resolve(place.1) == wanted && place.0.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
        }
        return chinese?.0 ?? city
    }

    /// Zones offered before anything is typed: where most people who use the tool pretend to be,
    /// or are. Each under the name this system has for it; those it does not have are left out.
    public var common: [ZoneID] {
        var seen = Set<ZoneID>()
        return ZoneCatalog.commonZones.compactMap { canonicalize($0) }.filter { seen.insert($0).inserted }
    }

    static let commonZones: [ZoneID] = [
        "Asia/Shanghai", "Asia/Hong_Kong", "Asia/Taipei", "Asia/Tokyo", "Asia/Seoul", "Asia/Singapore", "Asia/Kolkata", "Asia/Dubai",
        "Europe/London", "Europe/Paris", "Europe/Berlin", "Europe/Moscow",
        "America/New_York", "America/Chicago", "America/Los_Angeles", "America/Sao_Paulo",
        "Australia/Sydney", "Pacific/Auckland",
    ]

    // MARK: Place names

    /// Places people search for that are not zone names themselves, and Chinese names of the
    /// cities that are. Targets are today's names of the zones; a test checks that each can be
    /// turned into a name this system offers.
    static let places: [(String, ZoneID)] = [
        // East and South-East Asia
        ("上海", "Asia/Shanghai"), ("Beijing", "Asia/Shanghai"), ("北京", "Asia/Shanghai"),
        ("Shenzhen", "Asia/Shanghai"), ("深圳", "Asia/Shanghai"), ("Guangzhou", "Asia/Shanghai"), ("广州", "Asia/Shanghai"),
        ("Hangzhou", "Asia/Shanghai"), ("杭州", "Asia/Shanghai"), ("Chengdu", "Asia/Shanghai"), ("成都", "Asia/Shanghai"),
        ("乌鲁木齐", "Asia/Urumqi"), ("香港", "Asia/Hong_Kong"), ("澳门", "Asia/Macau"), ("台北", "Asia/Taipei"),
        ("东京", "Asia/Tokyo"), ("Osaka", "Asia/Tokyo"), ("大阪", "Asia/Tokyo"), ("Kyoto", "Asia/Tokyo"), ("京都", "Asia/Tokyo"),
        ("首尔", "Asia/Seoul"), ("Busan", "Asia/Seoul"), ("釜山", "Asia/Seoul"),
        ("新加坡", "Asia/Singapore"), ("曼谷", "Asia/Bangkok"), ("吉隆坡", "Asia/Kuala_Lumpur"),
        ("雅加达", "Asia/Jakarta"), ("马尼拉", "Asia/Manila"),
        ("胡志明市", "Asia/Ho_Chi_Minh"), ("Saigon", "Asia/Ho_Chi_Minh"), ("Hanoi", "Asia/Ho_Chi_Minh"), ("河内", "Asia/Ho_Chi_Minh"),
        // South and West Asia
        ("加尔各答", "Asia/Kolkata"), ("Mumbai", "Asia/Kolkata"), ("孟买", "Asia/Kolkata"),
        ("Delhi", "Asia/Kolkata"), ("新德里", "Asia/Kolkata"), ("Bangalore", "Asia/Kolkata"), ("班加罗尔", "Asia/Kolkata"),
        ("卡拉奇", "Asia/Karachi"), ("达卡", "Asia/Dhaka"), ("迪拜", "Asia/Dubai"),
        ("Abu Dhabi", "Asia/Dubai"), ("阿布扎比", "Asia/Dubai"), ("利雅得", "Asia/Riyadh"), ("德黑兰", "Asia/Tehran"),
        // Europe
        ("伦敦", "Europe/London"), ("Manchester", "Europe/London"), ("曼彻斯特", "Europe/London"), ("Edinburgh", "Europe/London"),
        ("巴黎", "Europe/Paris"), ("柏林", "Europe/Berlin"), ("Frankfurt", "Europe/Berlin"), ("法兰克福", "Europe/Berlin"),
        ("Munich", "Europe/Berlin"), ("慕尼黑", "Europe/Berlin"), ("Hamburg", "Europe/Berlin"),
        ("阿姆斯特丹", "Europe/Amsterdam"), ("马德里", "Europe/Madrid"), ("Barcelona", "Europe/Madrid"), ("巴塞罗那", "Europe/Madrid"),
        ("罗马", "Europe/Rome"), ("Milan", "Europe/Rome"), ("米兰", "Europe/Rome"),
        ("苏黎世", "Europe/Zurich"), ("Geneva", "Europe/Zurich"), ("日内瓦", "Europe/Zurich"),
        ("斯德哥尔摩", "Europe/Stockholm"), ("伊斯坦布尔", "Europe/Istanbul"),
        ("莫斯科", "Europe/Moscow"), ("Saint Petersburg", "Europe/Moscow"), ("圣彼得堡", "Europe/Moscow"),
        // The Americas
        ("纽约", "America/New_York"), ("Boston", "America/New_York"), ("波士顿", "America/New_York"),
        ("Washington", "America/New_York"), ("华盛顿", "America/New_York"), ("Miami", "America/New_York"), ("迈阿密", "America/New_York"),
        ("Atlanta", "America/New_York"), ("亚特兰大", "America/New_York"), ("Philadelphia", "America/New_York"), ("费城", "America/New_York"),
        ("芝加哥", "America/Chicago"), ("Dallas", "America/Chicago"), ("达拉斯", "America/Chicago"),
        ("Houston", "America/Chicago"), ("休斯敦", "America/Chicago"), ("丹佛", "America/Denver"),
        ("洛杉矶", "America/Los_Angeles"), ("San Francisco", "America/Los_Angeles"), ("旧金山", "America/Los_Angeles"),
        ("Seattle", "America/Los_Angeles"), ("西雅图", "America/Los_Angeles"), ("San Jose", "America/Los_Angeles"),
        ("Las Vegas", "America/Los_Angeles"), ("拉斯维加斯", "America/Los_Angeles"), ("San Diego", "America/Los_Angeles"),
        ("多伦多", "America/Toronto"), ("Montreal", "America/Toronto"), ("蒙特利尔", "America/Toronto"),
        ("Ottawa", "America/Toronto"), ("渥太华", "America/Toronto"), ("温哥华", "America/Vancouver"),
        ("墨西哥城", "America/Mexico_City"), ("圣保罗", "America/Sao_Paulo"),
        ("Rio de Janeiro", "America/Sao_Paulo"), ("里约热内卢", "America/Sao_Paulo"),
        ("布宜诺斯艾利斯", "America/Argentina/Buenos_Aires"),
        // Oceania and Africa
        ("悉尼", "Australia/Sydney"), ("Canberra", "Australia/Sydney"), ("堪培拉", "Australia/Sydney"),
        ("墨尔本", "Australia/Melbourne"), ("奥克兰", "Pacific/Auckland"), ("Wellington", "Pacific/Auckland"), ("惠灵顿", "Pacific/Auckland"),
        ("檀香山", "Pacific/Honolulu"), ("Hawaii", "Pacific/Honolulu"), ("夏威夷", "Pacific/Honolulu"),
        ("开罗", "Africa/Cairo"), ("约翰内斯堡", "Africa/Johannesburg"), ("Cape Town", "Africa/Johannesburg"), ("开普敦", "Africa/Johannesburg"),
        ("拉各斯", "Africa/Lagos"), ("内罗毕", "Africa/Nairobi"),
    ]
}
