import Foundation

// The environment check: what this Mac shows to other apps, judged around the VPN.
//
// The macOS layer collects `EnvironmentFacts` without sending anything out of this Mac: settings
// it can read, the list of listening sockets (or, where the system gives none, a connection on the
// loopback interface), and route lookups that only consult the routing table.
// The facts hold names (the system zone, the zone a stored city belongs to) and stay in memory.
// What leaves this file (the window, the command line, the copied report) is the assessment: one
// line per item saying what is the case and what to do about it, never a zone name, a city, a
// computer name or an address. Those are the very things the check is about keeping from other
// apps, and a report is made to be pasted somewhere else.

/// What the environment check looked at.
public struct EnvironmentFacts: Equatable, Sendable {
    /// Which kind of interface traffic to a destination would leave through, from a route lookup.
    public enum Path: String, Equatable, Sendable {
        /// A tunnel interface (utun, ipsec, ppp…): the VPN carries it.
        case tunnel
        /// Wi-Fi, Ethernet and the like: it leaves outside any VPN.
        case physical
        /// The loopback interface: a program on this Mac answers.
        case local
        /// There is no route: nothing of this kind leaves at all.
        case none
        /// An interface of another kind, or one that could not be told.
        case unknown
    }

    /// The proxy the system settings name for web traffic.
    public enum Proxy: Equatable, Sendable {
        case none
        /// A proxy on this Mac (a client in system-proxy mode). `listening`: something accepts
        /// connections on every port the settings name.
        case local(listening: Bool)
        /// A proxy on another machine.
        case remote
        /// Proxy auto-configuration: where traffic goes is decided address by address.
        case automatic
    }

    /// The macOS version and build, for the report's first line.
    public var os: String
    public var sip: SIPState
    /// The system zone as /etc/localtime names it; `nil` when the link is not in the standard form.
    public var systemZone: ZoneID?
    /// The zones the stored "selected city" entries of the system belong to, one per entry that
    /// exists. `nil` for an entry whose zone cannot be read.
    public var storedCityZones: [ZoneID?]
    /// `nil` when it could not be read.
    public var locationServices: Bool?
    /// `nil` when it could not be read: macOS keeps this switch in an undocumented place.
    public var automaticZone: Bool?
    /// `automaticZone` comes from where current systems keep the switch. When it does not, it is
    /// an older record, which is not taken for the setting (on the runners it said "on" while the
    /// switch was off).
    public var automaticZoneConfirmed: Bool
    public var proxy: Proxy
    public var ipv4: Path
    public var ipv6: Path
    /// One entry per DNS server the system uses.
    public var dns: [Path]
    /// A DNS server lies in 198.18.0.0/15, the range proxy clients use for made-up answers.
    public var fakeIPDNS: Bool
    /// A Wi-Fi or Ethernet interface has a global IPv6 address, whose prefix names the provider.
    public var globalIPv6OnPhysical: Bool
    /// The computer's names (the one in Sharing, the local host name) look like they carry a
    /// person's name. `nil` when they could not be read.
    public var computerNameLooksPersonal: Bool?

    public init(os: String = "", sip: SIPState = .unknown, systemZone: ZoneID? = nil, storedCityZones: [ZoneID?] = [],
                locationServices: Bool? = nil, automaticZone: Bool? = nil, automaticZoneConfirmed: Bool = false, proxy: Proxy = .none,
                ipv4: Path = .unknown, ipv6: Path = .unknown, dns: [Path] = [], fakeIPDNS: Bool = false,
                globalIPv6OnPhysical: Bool = false, computerNameLooksPersonal: Bool? = nil) {
        self.os = os
        self.sip = sip
        self.systemZone = systemZone
        self.storedCityZones = storedCityZones
        self.locationServices = locationServices
        self.automaticZone = automaticZone
        self.automaticZoneConfirmed = automaticZoneConfirmed
        self.proxy = proxy
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.dns = dns
        self.fakeIPDNS = fakeIPDNS
        self.globalIPv6OnPhysical = globalIPv6OnPhysical
        self.computerNameLooksPersonal = computerNameLooksPersonal
    }
}

public enum EnvironmentVerdict: String, Codable, Sendable, CaseIterable {
    /// Nothing to do.
    case good
    /// Worth knowing; not a leak in itself.
    case info
    /// Something other apps can see, or that cannot be judged from here.
    case attention
    /// Other apps can learn the real location, or protection does not work as intended.
    case problem
}

/// One conclusion of the environment check: what is the case and, where something can be done,
/// what to do.
public struct EnvironmentLine: Equatable, Codable, Sendable {
    /// Stable: the window's control identifiers and the tests use it.
    public var id: String
    public var verdict: EnvironmentVerdict
    public var text: String
    public var advice: String?

    public init(id: String, verdict: EnvironmentVerdict, text: String, advice: String? = nil) {
        self.id = id
        self.verdict = verdict
        self.text = text
        self.advice = advice
    }
}

/// The environment check as the window shows it: not run in this session, under way, or what it found.
public enum EnvironmentState: Equatable, Sendable {
    case never
    case running
    /// The facts stay in memory (they hold names); the window turns them into conclusions.
    case finished(EnvironmentFacts, target: ZoneID?)
    case failed(String)
}

public enum EnvironmentCheck {
    /// The items, in the order they are shown: what decides whether other apps see the real
    /// address first, then the zone, then what the system keeps about the place.
    public static let ids = ["vpn", "ipv6", "ipv6Address", "dns", "zone", "city", "location", "automaticZone", "computerName", "sip"]

    /// The conclusions. `target` is the zone the user wants apps to see (ZoneCloak's zone), `nil`
    /// while none is chosen.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public static func assess(_ facts: EnvironmentFacts, target: ZoneID?, language: Language) -> [EnvironmentLine] {
        func t(_ key: StringKey) -> String { Strings.text(key, language) }
        func line(_ id: String, _ verdict: EnvironmentVerdict, _ text: StringKey, _ advice: StringKey? = nil) -> EnvironmentLine {
            EnvironmentLine(id: id, verdict: verdict, text: t(text), advice: advice.map(t))
        }
        var lines: [EnvironmentLine] = []

        // Does the VPN carry the traffic? Judged from where IPv4 traffic to the internet goes and
        // from the proxy the system names. With a tunnel, the system proxy changes nothing that
        // matters here: what follows it ends up in the same client, through the tunnel.
        switch (facts.ipv4, facts.proxy) {
        case (.tunnel, _):
            lines.append(line("vpn", .good, .envVPNTunnel))
        case (_, .local(listening: false)):
            lines.append(line("vpn", .problem, .envVPNProxyNotListening, .envAdviceProxyNotListening))
        case (.none, _):
            lines.append(line("vpn", .info, .envVPNOffline))
        case (.physical, .none):
            lines.append(line("vpn", .problem, .envVPNNone, .envAdviceUseTUN))
        case (.unknown, .none), (.local, .none):
            lines.append(line("vpn", .attention, .envVPNUnknown))
        case (_, .local(listening: true)):
            lines.append(line("vpn", .problem, .envVPNProxyOnly, .envAdviceUseTUN))
        case (_, .remote):
            lines.append(line("vpn", .problem, .envVPNProxyRemote, .envAdviceUseTUN))
        case (_, .automatic):
            lines.append(line("vpn", .attention, .envVPNAutomaticProxy, .envAdviceUseTUN))
        }

        switch facts.ipv6 {
        case .none: lines.append(line("ipv6", .good, .envIPv6None))
        case .tunnel: lines.append(line("ipv6", .good, .envIPv6Tunnel))
        case .physical: lines.append(line("ipv6", .problem, .envIPv6Physical, .envAdviceIPv6LinkLocal))
        case .local, .unknown: lines.append(line("ipv6", .attention, .envIPv6Unknown))
        }

        lines.append(facts.globalIPv6OnPhysical
            ? line("ipv6Address", .problem, .envIPv6AddressPresent, .envAdviceIPv6LinkLocal)
            : line("ipv6Address", .good, .envIPv6AddressAbsent))

        if facts.dns.contains(.physical) {
            lines.append(line("dns", .problem, .envDNSPhysical, .envAdviceDNS))
        } else if facts.dns.isEmpty || facts.dns.contains(.unknown) {
            lines.append(line("dns", .attention, .envDNSUnknown))
        } else if facts.dns.contains(.local) {
            lines.append(line("dns", .attention, .envDNSLocal, .envAdviceDNSLocal))
        } else if facts.dns.allSatisfy({ $0 == .none }) {
            lines.append(line("dns", .info, .envDNSNoRoute))
        } else {
            // Every server is reached through the tunnel (those without a route send nothing).
            lines.append(facts.fakeIPDNS ? line("dns", .good, .envDNSFakeIP) : line("dns", .good, .envDNSTunnel))
        }

        if let system = facts.systemZone {
            if let target = target {
                lines.append(Planner.same(system, target)
                    ? line("zone", .good, .envZoneIsTarget)
                    : line("zone", .attention, .envZoneNotTarget, .envAdviceSetSystemZone))
            } else {
                lines.append(line("zone", .info, .envZoneNoTarget, .envAdviceChooseZone))
            }
        } else {
            lines.append(line("zone", .attention, .envZoneLinkUnusual, .envAdviceSetSystemZone))
        }

        if facts.storedCityZones.isEmpty {
            lines.append(line("city", .good, .envCityNone))
        } else if facts.storedCityZones.contains(where: { zone in
            guard let zone = zone, let system = facts.systemZone else { return false }
            return !Planner.same(zone, system)
        }) {
            lines.append(line("city", .problem, .envCityOther, .envAdviceCity))
        } else if facts.storedCityZones.contains(where: { $0 == nil }) || facts.systemZone == nil {
            lines.append(line("city", .attention, .envCityUnreadable, .envAdviceCity))
        } else {
            lines.append(line("city", .good, .envCitySame))
        }

        switch facts.locationServices {
        case true?: lines.append(line("location", .attention, .envLocationOn, .envAdviceLocation))
        case false?: lines.append(line("location", .good, .envLocationOff))
        case nil: lines.append(line("location", .attention, .envLocationUnknown, .envAdviceLocation))
        }

        // Without Location Services there is no location for the switch to act on.
        if facts.locationServices == false {
            lines.append(line("automaticZone", .good, .envAutomaticZoneMoot))
        } else {
            // Only the place current systems keep the switch counts. The older record is not
            // taken either way: on macOS 15, 26 and 27 it said "on" while the switch was off.
            switch (facts.automaticZone, facts.automaticZoneConfirmed) {
            case (true?, true):
                lines.append(line("automaticZone", .problem, .envAutomaticZoneOn, .envAdviceAutomaticZone))
            case (false?, true):
                lines.append(line("automaticZone", .good, .envAutomaticZoneOff))
            case (_?, false):
                lines.append(line("automaticZone", .attention, .envAutomaticZoneOldRecord, .envAdviceAutomaticZone))
            case (nil, _):
                lines.append(line("automaticZone", .attention, .envAutomaticZoneUnknown, .envAdviceAutomaticZone))
            }
        }

        switch facts.computerNameLooksPersonal {
        case true?: lines.append(line("computerName", .attention, .envComputerNamePersonal, .envAdviceComputerName))
        case false?: lines.append(line("computerName", .good, .envComputerNameGeneric))
        case nil: lines.append(line("computerName", .attention, .envComputerNameUnknown, .envAdviceComputerName))
        }

        switch facts.sip {
        case .enabled: lines.append(line("sip", .info, .envSIPOn))
        case .disabled: lines.append(line("sip", .info, .envSIPOff))
        case .unknown: lines.append(line("sip", .info, .envSIPUnknown))
        }
        return lines
    }

    /// The word a verdict is written with in a text report.
    public static func word(_ verdict: EnvironmentVerdict, _ language: Language) -> String {
        switch verdict {
        case .good: return Strings.text(.envVerdictGood, language)
        case .info: return Strings.text(.envVerdictInfo, language)
        case .attention: return Strings.text(.envVerdictAttention, language)
        case .problem: return Strings.text(.envVerdictProblem, language)
        }
    }

    /// The report as text: what the window copies and the command line prints. Conclusions only.
    public static func render(_ lines: [EnvironmentLine], version: String, os: String, language: Language) -> String {
        var out = [Strings.text(.envReportTitle, language, ["version": version, "os": os]),
                   Strings.text(.envReportPrivacy, language)]
        for line in lines {
            out.append("[\(word(line.verdict, language))] \(line.text)")
            if let advice = line.advice { out.append("    → \(advice)") }
        }
        return out.joined(separator: "\n")
    }

    /// The report for scripts: the same conclusions.
    public static func json(_ lines: [EnvironmentLine], version: String, os: String) -> String {
        struct Report: Encodable {
            let version: String
            let os: String
            let items: [EnvironmentLine]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let report = Report(version: version, os: os, items: lines)
        return (try? encoder.encode(report)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// The parts of reading the environment that do not need a Mac: turning what the system hands
/// over (interface names, proxy entries, the socket list, stored preferences) into facts.
public enum EnvironmentParse {
    /// One proxy entry of the system settings (web, secure web, SOCKS).
    public struct ProxyEntry: Equatable, Sendable {
        public var host: String
        public var port: Int

        public init(host: String, port: Int) {
            self.host = host
            self.port = port
        }
    }

    /// What kind of interface a name stands for. macOS names tunnels utun (the VPN and proxy
    /// clients, Network Extension tunnels), ipsec and ppp (the built-in VPN types); Wi-Fi and
    /// Ethernet are en, bridges (Thunderbolt) bridge.
    public static func path(ofInterface name: String?) -> EnvironmentFacts.Path {
        guard let name = name, !name.isEmpty else { return .unknown }
        func starts(_ prefixes: [String]) -> Bool {
            prefixes.contains { prefix in
                let number = name.dropFirst(prefix.count)
                return name.hasPrefix(prefix) && !number.isEmpty && number.allSatisfy(\.isNumber)
            }
        }
        if starts(["utun", "ipsec", "ppp", "tun", "tap", "wg"]) { return .tunnel }
        if starts(["en", "bridge"]) { return .physical }
        if starts(["lo"]) { return .local }
        return .unknown
    }

    /// Addresses on this Mac itself.
    public static func isLoopback(_ host: String) -> Bool {
        let lowered = host.lowercased()
        if lowered == "localhost" { return true }
        guard let address = IPAddress(host) else { return false }
        switch address.family {
        case .ipv4: return address.bytes.first == 127
        case .ipv6: return address.bytes == [UInt8](repeating: 0, count: 15) + [1]
        }
    }

    /// The range proxy clients answer DNS queries from in fake-IP mode (198.18.0.0/15).
    public static func isFakeIP(_ text: String) -> Bool {
        guard let address = IPAddress(text), address.family == .ipv4 else { return false }
        return address.bytes[0] == 198 && (address.bytes[1] & 0xFE) == 18
    }

    /// A link-local address (169.254.0.0/16, fe80::/10). A route that would leave from one does
    /// not reach the internet: macOS keeps such routes through its own tunnel interfaces.
    public static func isLinkLocal(_ text: String) -> Bool {
        guard let address = IPAddress(text) else { return false }
        switch address.family {
        case .ipv4: return address.bytes[0] == 169 && address.bytes[1] == 254
        case .ipv6: return address.bytes[0] == 0xFE && (address.bytes[1] & 0xC0) == 0x80
        }
    }

    /// A global unicast IPv6 address (2000::/3): one the provider hands out, routable on the internet.
    public static func isGlobalIPv6(_ text: String) -> Bool {
        guard let address = IPAddress(text), address.family == .ipv6 else { return false }
        return (address.bytes[0] & 0xE0) == 0x20
    }

    /// The system proxy, from its enabled entries. `automatic`: auto-configuration (a script or
    /// discovery) is on, which decides on its own. `isListening` is only asked about entries on
    /// this Mac.
    public static func proxy(entries: [ProxyEntry], automatic: Bool, isListening: (ProxyEntry) -> Bool) -> EnvironmentFacts.Proxy {
        if automatic { return .automatic }
        let named = entries.map { ProxyEntry(host: $0.host.trimmingCharacters(in: .whitespaces), port: $0.port) }.filter { !$0.host.isEmpty }
        if named.isEmpty { return .none }
        guard named.allSatisfy({ isLoopback($0.host) }) else { return .remote }
        return .local(listening: named.allSatisfy(isListening))
    }

    /// Whether `netstat` printed a socket list at all (its header line). On macOS 27.0.1 it
    /// printed nothing, which must not be read as "nothing listens".
    public static func isSocketList(_ output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("Proto ") }
    }

    /// The TCP ports something listens on for connections from this Mac, from the output of
    /// `netstat -an -p tcp`: sockets in LISTEN on the loopback address or on all addresses.
    /// A socket bound to one other address does not take connections to 127.0.0.1.
    public static func listeningPorts(netstat output: String) -> Set<Int> {
        var ports: Set<Int> = []
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 6, fields[0].hasPrefix("tcp"), fields.last == "LISTEN" else { continue }
            let local = fields[3]
            guard let dot = local.lastIndex(of: "."), let port = Int(local[local.index(after: dot)...]) else { continue }
            let host = String(local[..<dot])
            if host == "*" || isLoopback(host) { ports.insert(port) }
        }
        return ports
    }

    /// The zone of the dictionary macOS keeps as `com.apple.preferences.timezone.selected_city`.
    public static func cityZone(selectedCity: [String: Any]) -> ZoneID? {
        guard let name = selectedCity["TimeZoneName"] as? String, looksLikeZone(name) else { return nil }
        return name
    }

    /// The zone in the array macOS has kept as `com.apple.TimeZonePref.Last_Selected_City`:
    /// latitude, longitude, a number, the zone, the country code, the city and more. The
    /// position is not relied on: the first element that names a zone is taken.
    public static func cityZone(lastSelectedCity: [Any]) -> ZoneID? {
        for element in lastSelectedCity {
            if let text = element as? String, looksLikeZone(text) { return text }
        }
        return nil
    }

    /// "Region/City" or deeper ("America/Argentina/Salta"): what zone names look like, unlike
    /// coordinates, country codes and city names.
    static func looksLikeZone(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return text == "UTC" || text == "GMT" }
        return parts.allSatisfy { part in
            guard let first = part.first, first.isLetter, first.isUppercase else { return false }
            return part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "+" }
        }
    }

    /// Whether a computer name looks like it names a person: it has the possessive macOS puts
    /// in the default name ("Anna's MacBook Pro", "张三的 MacBook Air"), or one of its words
    /// begins with the account's short name, its full name or a word of the full name
    /// ("Annas-MacBook-Pro" is what becomes of the first as a local host name).
    public static func nameLooksPersonal(_ name: String, userName: String, fullName: String) -> Bool {
        let lowered = name.lowercased()
        if lowered.contains("'s") || lowered.contains("’s") || name.contains("的") { return true }
        func isCJK(_ text: String) -> Bool { text.unicodeScalars.contains { $0.value >= 0x2E80 } }
        let tokens = lowered.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
        var words = fullName.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "." }).map(String.init)
        words.append(fullName.lowercased().filter { !$0.isWhitespace })
        words.append(userName.lowercased())
        // Words of the default names, and account names that are not a person's.
        let generic: Set<String> = ["mac", "macbook", "imac", "pro", "air", "mini", "studio", "neo", "user", "admin", "home", "apple"]
        return words.contains { word in
            if isCJK(word) { return word.count >= 2 && lowered.contains(word) }
            // Short pieces ("li", "al") begin far too many ordinary words.
            return word.count >= 3 && !generic.contains(word) && tokens.contains { $0.hasPrefix(word) }
        }
    }
}
