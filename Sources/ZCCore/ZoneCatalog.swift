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

/// Validation, canonical spelling, equivalence and offline search of time zone identifiers.
///
/// The catalog does no I/O. The platform layer gives it the identifiers that exist on this system:
/// the names found under /usr/share/zoneinfo that Foundation also resolves.
public struct ZoneCatalog: Sendable {

    /// The regions of real places. "Etc" and the legacy top-level names are not accepted on purpose.
    public static let regions: Set<String> = [
        "Africa", "America", "Antarctica", "Arctic", "Asia", "Atlantic", "Australia", "Europe", "Indian", "Pacific",
    ]

    /// Zones that were renamed recently enough that software with an older bundled time zone
    /// library may not know the new name: new name -> the long-standing one.
    ///
    /// The old names stay valid as links (file "backward" of the IANA database), so every runtime,
    /// old or new, accepts them. An identifier that a runtime does not know is worse than useless:
    /// ICU, for one, then falls back to detecting the system zone, which is the real one.
    public static let recentRenames: [ZoneID: ZoneID] = [
        "Europe/Kyiv": "Europe/Kiev",              // renamed in tzdata 2022b
        "America/Nuuk": "America/Godthab",         // 2020a
        "Pacific/Kanton": "Pacific/Enderbury",     // 2021b
        "Asia/Yangon": "Asia/Rangoon",             // 2016g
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

    /// The spelling to hand to apps: a recently renamed zone is given under its long-standing
    /// name when this system knows that name, so that old and new software both accept it.
    public func canonicalize(_ raw: String) -> ZoneID? {
        if let old = ZoneCatalog.recentRenames[raw], let valid = validate(old) {
            return valid
        }
        return validate(raw)
    }

    // MARK: Equivalence

    /// Follows the database's link table to the name a zone is an alias of.
    public static func resolve(_ name: String) -> String {
        ZoneLinks.targets[name] ?? name
    }

    /// Whether two identifiers name the same zone. Engines report different spellings for one
    /// zone (ICU says Europe/Kiev where the database says Europe/Kyiv), so a reported zone is
    /// never compared with the wanted one as a string.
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

        for zone in names {
            let city = zone.split(separator: "/").last.map(String.init) ?? zone
            offer(zone, city.replacingOccurrences(of: "_", with: " "))
        }
        for (place, zone) in ZoneCatalog.places {
            offer(zone, place)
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

    // MARK: Place names

    /// Places people search for that are not zone names themselves, and Chinese names of the
    /// cities that are. Every target is a current zone identifier; a test checks them all.
    static let places: [(String, ZoneID)] = [
        // East and South-East Asia
        ("Beijing", "Asia/Shanghai"), ("北京", "Asia/Shanghai"), ("上海", "Asia/Shanghai"),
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
