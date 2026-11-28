import Foundation

// Exit synchronisation: finding the time zone of the network exit this Mac is currently using.
//
// Like the planner, this is a pure state machine: events in, actions out. It opens no connection,
// reads no clock and draws no random number. Time arrives in `SyncInput`, requests leave as
// `SyncAction.request`, their answers come back as `SyncEvent.answer`, and the salt of the home
// fingerprint is handed in by the caller.
//
// One run, in the order of the design:
//
//   1. echo      ask one IPv4 echo endpoint for the exit address. Home prefix -> homeNetwork.
//                Same address as the last commit -> unchanged. Otherwise a second, different
//                endpoint has to report the same address, or the outcome is splitRouting.
//   2. IPv6      one IPv6-only echo. An address inside the home prefix -> ipv6Bypass.
//   3. recheck   2.5 s after step 1 the echo must still give the same address, or the run is
//                abandoned as unstable and tried again later.
//   4. locate    the single-zone services are asked; two that agree decide the zone. A service
//                that lists every zone of the country may contradict the decision, never make it.
//   5. home      the exit lies in the user's own zone: home network, unless a recorded
//                fingerprint shows it to be another network.
//   6. commit    the zone leaves as `SyncAction.commit`. Nothing is restarted from here.
//
// The rule everything else serves: a failure never moves the disguise towards the real zone.
// Whatever goes wrong, the outcome is one that commits nothing. The zone in a commit always
// comes out of step 4; the real zone is only ever compared against (`Stepper.isRealZone`).

// MARK: - Configuration

/// Every duration of the exit sync, in seconds.
public struct SyncTiming: Equatable, Codable, Sendable {
    /// After a network path change or a wake, this long has to pass without another one before a
    /// run: the seconds before a tunnel is up are when the real address would be shown to a third party.
    public var settleDelay: Double = 10
    /// Least time between the end of one run and the start of the next.
    public var minInterval: Double = 15
    /// Polling period while a managed app is running (a proxy that switches exits by rule causes no system event).
    public var pollInterval: Double = 600
    /// Pause between the first echo and the one that has to confirm it.
    public var recheckDelay: Double = 2.5
    /// How long one request may take.
    public var requestTimeout: Double = 8
    /// How long an endpoint that answered 403 or 429 is left alone.
    public var endpointCooldown: Double = 3600
    /// When to try again after a run saw the exit change under it.
    public var unstableRetry: Double = 30
    /// A keep-warm exit check that no fresh run has answered by then is answered "not confirmed".
    public var exitCheckTimeout: Double = 60

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys, _ fallback: Double) throws -> Double {
            try container.decodeIfPresent(Double.self, forKey: key) ?? fallback
        }
        let defaults = SyncTiming()
        settleDelay = try value(.settleDelay, defaults.settleDelay)
        minInterval = try value(.minInterval, defaults.minInterval)
        pollInterval = try value(.pollInterval, defaults.pollInterval)
        recheckDelay = try value(.recheckDelay, defaults.recheckDelay)
        requestTimeout = try value(.requestTimeout, defaults.requestTimeout)
        endpointCooldown = try value(.endpointCooldown, defaults.endpointCooldown)
        unstableRetry = try value(.unstableRetry, defaults.unstableRetry)
        exitCheckTimeout = try value(.exitCheckTimeout, defaults.exitCheckTimeout)
    }
}

/// One service the sync may ask.
public struct SyncEndpoint: Equatable, Codable, Sendable {
    /// An opaque name: requests, answers, logs and cool-downs refer to the endpoint by it.
    public var id: String
    /// An https address. A geolocation endpoint carries `{ip}` where the address to look up goes.
    public var url: String
    public var decoder: DecoderKind
    /// The address family the request has to travel over. For an echo endpoint this is also the
    /// family of the address it is expected to report.
    public var family: IPFamily

    public init(id: String, url: String, decoder: DecoderKind, family: IPFamily) {
        self.id = id
        self.url = url
        self.decoder = decoder
        self.family = family
    }

    public static let addressPlaceholder = "{ip}"

    public var role: EndpointRole { decoder.role }

    /// The host the address names, as far as a well-formed address goes. Two endpoints on one
    /// host are one service: one of them cannot confirm what the other says.
    var host: String {
        String(url.dropFirst("https://".count).prefix { $0 != "/" && $0 != "?" && $0 != "#" }).lowercased()
    }

    /// Whether the machine will use this endpoint at all. The list can be edited by hand, so an
    /// entry that is not a plain https address of the right shape is skipped, not repaired.
    public var isWellFormed: Bool {
        let idBytes = Array(id.utf8)
        guard !idBytes.isEmpty, idBytes.count <= 64, id != Sync.referenceEndpointID else { return false }
        // The id appears in log lines.
        guard idBytes.allSatisfy({ byte in
            (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
                || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".")
        }) else { return false }
        return SyncEndpoint.isAcceptable(url: url, takesAddress: role != .echo)
    }

    static func isAcceptable(url: String, takesAddress: Bool) -> Bool {
        let bytes = Array(url.utf8)
        guard url.hasPrefix("https://"), bytes.count > 8, bytes.count <= 512 else { return false }
        // Printable ASCII without spaces: nothing that needs escaping.
        guard bytes.allSatisfy({ $0 > 0x20 && $0 < 0x7f }) else { return false }
        let braces = bytes.filter { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "}") }.count
        guard takesAddress else { return braces == 0 }
        return braces == 2 && url.components(separatedBy: addressPlaceholder).count == 2
    }
}

extension SyncEndpoint {
    /// The services experiment S12 found usable, under the names it recorded them by.
    ///
    /// Order matters within a kind: the first usable IPv4 echo endpoint gives the address, and
    /// the next one on another host has to confirm it. The two addresses of the Cloudflare
    /// trace come last, next to each other: they are one service reached in two ways.
    ///
    /// Left out on purpose: reallyfreegeoip.org (answered a script with a 403 challenge page) and
    /// ipapi.co (answered 429).
    public static let defaults: [SyncEndpoint] = [
        // Echo over IPv4.
        SyncEndpoint(id: "icanhazip-v4", url: "https://ipv4.icanhazip.com/", decoder: .plainAddress, family: .ipv4),
        SyncEndpoint(id: "amazon", url: "https://checkip.amazonaws.com/", decoder: .plainAddress, family: .ipv4),
        SyncEndpoint(id: "akamai", url: "https://whatismyip.akamai.com/", decoder: .plainAddress, family: .ipv4),
        SyncEndpoint(id: "ipify", url: "https://api.ipify.org/", decoder: .plainAddress, family: .ipv4),
        SyncEndpoint(id: "cloudflare-v4-literal", url: "https://1.1.1.1/cdn-cgi/trace", decoder: .cloudflareTrace, family: .ipv4),
        SyncEndpoint(id: "cloudflare-trace", url: "https://www.cloudflare.com/cdn-cgi/trace", decoder: .cloudflareTrace, family: .ipv4),

        // Echo over IPv6. UNVERIFIED: the runner of experiment S12 had no IPv6, so these three
        // addresses were tried but never answered. They are the IPv6 counterparts of services
        // whose IPv4 answers were recorded, and their answers are assumed to have the same
        // formats. If one of them does not behave like that, the request fails or does not
        // decode, and the sync carries on as on a network without IPv6.
        SyncEndpoint(id: "cloudflare-v6-literal", url: "https://[2606:4700:4700::1111]/cdn-cgi/trace", decoder: .cloudflareTrace, family: .ipv6),
        SyncEndpoint(id: "icanhazip-v6", url: "https://ipv6.icanhazip.com/", decoder: .plainAddress, family: .ipv6),
        SyncEndpoint(id: "ipify-v6", url: "https://api6.ipify.org/", decoder: .plainAddress, family: .ipv6),

        // Geolocation with a single zone and a network number. Any two that agree decide the zone.
        // These requests go over IPv4 as well, the way the address they ask about was found.
        SyncEndpoint(id: "geojs", url: "https://get.geojs.io/v1/ip/geo/{ip}.json", decoder: .geojs, family: .ipv4),
        SyncEndpoint(id: "ipinfo", url: "https://ipinfo.io/{ip}/json", decoder: .ipinfo, family: .ipv4),
        SyncEndpoint(id: "ipwho", url: "https://ipwho.is/{ip}", decoder: .ipwhois, family: .ipv4),

        // Lists every zone of the country: only ever a cross-check.
        SyncEndpoint(id: "freeipapi", url: "https://free.freeipapi.com/api/json/{ip}", decoder: .freeipapi, family: .ipv4),
    ]
}

public struct SyncConfig: Equatable, Codable, Sendable {
    public var endpoints: [SyncEndpoint] = SyncEndpoint.defaults
    /// An https address of the user's choosing that answers in the Cloudflare trace format. When
    /// set, it is asked in place of the first echo endpoint, so that the probe takes whatever
    /// route the user's proxy rules give that site.
    public var referenceSite: String?
    public var timing = SyncTiming()

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.endpoints) {
            // An entry this version cannot read (a decoder kind added later, a slip of the hand)
            // must not cost the whole file: it is skipped.
            endpoints = try container.decode([Readable<SyncEndpoint>].self, forKey: .endpoints).compactMap(\.value)
        }
        referenceSite = try container.decodeIfPresent(String.self, forKey: .referenceSite)
        timing = try container.decodeIfPresent(SyncTiming.self, forKey: .timing) ?? SyncTiming()
    }

    private struct Readable<Value: Decodable>: Decodable {
        var value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }
}

/// What the platform layer tells the machine with every event.
public struct SyncInput: Sendable {
    public var now: Timestamp
    /// The zone this Mac is really in (`Planner.realZone`). The machine only ever compares against it.
    public var realZone: ZoneID
    /// Whether an app with a rule is running. Polling happens only then.
    public var managedAppRunning: Bool
    public var catalog: ZoneCatalog

    public init(now: Timestamp, realZone: ZoneID, managedAppRunning: Bool, catalog: ZoneCatalog) {
        self.now = now
        self.realZone = realZone
        self.managedAppRunning = managedAppRunning
        self.catalog = catalog
    }
}

// MARK: - Events in, actions out

/// Why a request produced nothing usable. The transport reports the first three; the machine
/// finds the others itself when it looks at a body.
public enum SyncFailure: Equatable, Sendable {
    case timeout
    /// The service answered with this HTTP status instead of a success.
    case http(Int)
    /// The request could not be delivered: no network, no route for this address family, no such host.
    case noRoute
    /// The body is not what the endpoint's decoder expects.
    case undecodable
    /// An echo endpoint reported an address of the other family than the one it is asked over.
    case wrongFamily
    /// A geolocation answer that says it is about another address than the one asked about.
    case wrongSubject
    /// A zone name of the right shape that this Mac does not know.
    case unknownZone

    public var label: String {
        switch self {
        case .timeout: return "timeout"
        case .http(let status): return "http \(status)"
        case .noRoute: return "no route"
        case .undecodable: return "undecodable"
        case .wrongFamily: return "wrong address family"
        case .wrongSubject: return "answer about another address"
        case .unknownZone: return "unknown zone"
        }
    }
}

public enum SyncAnswer: Equatable, Sendable {
    /// The body of a successful answer, as received. The machine decodes it.
    case body(Data)
    case failure(SyncFailure)
}

public enum SyncEvent: Equatable, Sendable {
    /// The tool has just started. Treated like a wake: the network gets time to settle first.
    case toolStarted
    /// The network path changed (interface, default route, proxy settings).
    case pathChanged
    /// The Mac woke from sleep.
    case woke
    /// The user asked for a sync now.
    case manual
    /// The tool is starting an app. The launch does not wait for anything that follows from this.
    case appLaunching
    /// A wake-up the machine asked for, or any other moment the platform wants the machine to look at the clock.
    case tick
    /// The outcome of the request with this id.
    case answer(requestID: Int, result: SyncAnswer)
    /// The user confirms the VPN is off and asks to remember this network as home. The salt is
    /// random text made by the caller; the machine has no randomness of its own.
    case recordHome(salt: String)
    case forgetHome
    /// The engine wants a fresh exit check before a keep-warm launch (`Action.requestExitCheck`).
    case exitCheckRequested(BundleID)
}

/// One HTTPS GET for the transport to carry out.
public struct SyncRequest: Equatable, Sendable, CustomStringConvertible {
    /// Comes back in `SyncEvent.answer`. Never reused.
    public var id: Int
    public var endpoint: String
    /// For a geolocation request this contains the exit address: it must not be logged.
    public var url: String
    public var family: IPFamily
    /// The machine fails the request itself at this time; the transport may give up then too.
    public var deadline: Timestamp

    public init(id: Int, endpoint: String, url: String, family: IPFamily, deadline: Timestamp) {
        self.id = id
        self.endpoint = endpoint
        self.url = url
        self.family = family
        self.deadline = deadline
    }

    /// Without the URL, so that printing a request or an action cannot put an address into a log.
    public var description: String { "request \(id) to \(endpoint)" }
}

public enum HomeRecordFailure: Equatable, Sendable {
    /// The salt is too short to be one.
    case badSalt
    /// The exit address could not be established.
    case unavailable
    /// Two echo endpoints reported different addresses: a proxy is still routing some traffic.
    case splitRouting
    /// The network changed while recording, or the request was withdrawn.
    case interrupted
}

public enum SyncAction: Equatable, Sendable {
    case request(SyncRequest)
    /// The exit's zone, validated. The engine takes it as `Event.syncCommitted`.
    case commit(ZoneID)
    /// A run ended with this outcome.
    case finished(SyncOutcome)
    /// The answer to `SyncEvent.exitCheckRequested`. The engine takes it as `Event.exitChecked`.
    case exitChecked(bundleID: BundleID, confirmed: Bool)
    /// The home fingerprint was stored. `ipv6`: the home network had IPv6. `networks`: how many network numbers were learned.
    case homeRecorded(ipv6: Bool, networks: Int)
    case homeRecordFailed(HomeRecordFailure)
    /// `SyncState.persisted` changed: write it to disk.
    case persist
    /// Send `.tick` no later than this time. Every step states the machine's whole need: the
    /// wake of the latest step replaces any earlier one, and after a step that returns none the
    /// machine does not need to be woken at all.
    case wake(at: Timestamp)
    case log(String)

    /// What the engine has to be told, for the two actions that concern it.
    public var engineEvent: Event? {
        switch self {
        case .commit(let zone): return .syncCommitted(zone)
        case .exitChecked(let bundleID, let confirmed): return .exitChecked(bundleID: bundleID, confirmed: confirmed)
        default: return nil
        }
    }
}

// MARK: - Results

public enum SyncOutcome: Equatable, Sendable {
    /// A non-home exit whose zone was established and handed to the engine.
    case committed(ZoneID)
    /// The exit address is the one of the last commit.
    case unchanged
    /// This is the user's own network: the disguise stays as it is, a warning is shown, polling stops.
    case homeNetwork
    /// Two echo endpoints saw different addresses: traffic leaves through more than one exit.
    case splitRouting
    /// IPv4 leaves through the tunnel while IPv6 leaves from the home network.
    case ipv6Bypass
    /// The exit address changed while it was being measured.
    case unstable
    /// The geolocation services did not produce two agreeing answers, or the cross-check contradicted them.
    case uncertain
    /// Too few endpoints could be used or reached.
    case unavailable

    /// Whether this is the answer "yes, the traffic leaves through a non-home exit" that a
    /// keep-warm launch needs. Every doubt is a no.
    public var confirmsExit: Bool {
        switch self {
        case .committed, .unchanged: return true
        case .homeNetwork, .splitRouting, .ipv6Bypass, .unstable, .uncertain, .unavailable: return false
        }
    }

    public var label: String {
        switch self {
        case .committed(let zone): return "committed \(zone)"
        case .unchanged: return "unchanged"
        case .homeNetwork: return "home network"
        case .splitRouting: return "split routing"
        case .ipv6Bypass: return "IPv6 bypass"
        case .unstable: return "unstable"
        case .uncertain: return "uncertain"
        case .unavailable: return "unavailable"
        }
    }

    /// The warning the menu shows for this outcome, if it calls for one.
    public var attention: AttentionKind? {
        switch self {
        case .homeNetwork: return .homeNetwork
        case .ipv6Bypass: return .ipv6Bypass
        default: return nil
        }
    }
}

/// How the most recent run ended, in a form that is safe to show.
public struct SyncStatus: Equatable, Sendable {
    public var outcome: SyncOutcome
    public var at: Timestamp
    /// The exit address the run saw, already truncated.
    public var exit: String?

    public init(outcome: SyncOutcome, at: Timestamp, exit: String? = nil) {
        self.outcome = outcome
        self.at = at
        self.exit = exit
    }

    public var summary: String {
        exit.map { "\(outcome.label) (exit \($0))" } ?? outcome.label
    }
}

// MARK: - State

/// What is remembered about the user's own network, so that it can be recognised without being
/// written down: salted SHA-256 digests of the IPv4 /24, of the IPv6 /48 and of the network
/// numbers. A /24 can be found by trying all of them, so this keeps the prefix from being read
/// in passing, no more.
public struct HomeFingerprint: Equatable, Codable, Sendable {
    public static let currentScheme = 1

    /// How the digests were built. A fingerprint of another scheme cannot be compared with
    /// anything and counts as "none recorded".
    public var scheme: Int
    public var salt: String
    public var ipv4: String
    /// `nil` when the home network had no IPv6.
    public var ipv6: String?
    /// One digest per network number (ASN) the services reported for the home address.
    public var asns: [String]

    init(salt: String, ipv4: IPAddress, ipv6: IPAddress?, asns: [UInt32]) {
        scheme = HomeFingerprint.currentScheme
        self.salt = salt
        self.ipv4 = HomeFingerprint.digest(salt, "ipv4/24", ipv4.sitePrefix)
        self.ipv6 = ipv6.map { HomeFingerprint.digest(salt, "ipv6/48", $0.sitePrefix) }
        // Sorted as digests, so that their order says nothing about the numbers.
        self.asns = asns.map { HomeFingerprint.digest(salt, "asn", Array(String($0).utf8)) }.sorted()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        scheme = try container.decodeIfPresent(Int.self, forKey: .scheme) ?? HomeFingerprint.currentScheme
        salt = try container.decode(String.self, forKey: .salt)
        ipv4 = try container.decode(String.self, forKey: .ipv4)
        ipv6 = try container.decodeIfPresent(String.self, forKey: .ipv6)
        asns = try container.decodeIfPresent([String].self, forKey: .asns) ?? []
    }

    static func digest(_ salt: String, _ label: String, _ value: [UInt8]) -> String {
        SHA256.hex(Array(salt.utf8) + [0] + Array(label.utf8) + [0] + value)
    }

    var isUsable: Bool {
        scheme == HomeFingerprint.currentScheme && !salt.isEmpty && ipv4.utf8.count == 64
    }

    /// Whether the address lies in the recorded home prefix of its family.
    func contains(_ address: IPAddress) -> Bool {
        switch address.family {
        case .ipv4: return HomeFingerprint.digest(salt, "ipv4/24", address.sitePrefix) == ipv4
        case .ipv6: return ipv6 != nil && HomeFingerprint.digest(salt, "ipv6/48", address.sitePrefix) == ipv6
        }
    }

    func knows(asn: UInt32) -> Bool {
        asns.contains(HomeFingerprint.digest(salt, "asn", Array(String(asn).utf8)))
    }

    /// Whether these network numbers show the exit to be a network other than home. That takes
    /// evidence on both sides: with no number recorded, or none reported now, nothing is shown.
    func provesOtherNetwork(_ seen: Set<UInt32>) -> Bool {
        !asns.isEmpty && !seen.isEmpty && !seen.contains(where: { knows(asn: $0) })
    }
}

/// The part of the sync state that is written to disk. It holds no address and no network number.
public struct SyncPersisted: Equatable, Codable, Sendable {
    public var home: HomeFingerprint?
    /// Endpoints that answered 403 or 429: id -> the time until which they are skipped.
    public var cooldowns: [String: Timestamp] = [:]

    public init() {}

    // A file from an older version lacks fields added later; they get the default instead of failing.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        home = try container.decodeIfPresent(HomeFingerprint.self, forKey: .home)
        cooldowns = try container.decodeIfPresent([String: Timestamp].self, forKey: .cooldowns) ?? [:]
    }
}

/// One run in progress. Not persisted.
struct SyncRun: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case sync
        case recordHome(salt: String)
    }

    enum Phase: Equatable, Sendable {
        case echoFirst
        case echoSecond
        case ipv6
        /// Waiting for the pause before the confirming echo to pass.
        case recheckWait
        case recheck
        case geo
    }

    enum Purpose: Equatable, Sendable {
        case echoFirst
        case echoSecond
        case ipv6
        case recheck
        case zone
        case zoneList
    }

    struct InFlight: Equatable, Sendable {
        var endpoint: String
        /// Position of the endpoint in the configuration.
        var order: Int
        var decoder: DecoderKind
        var family: IPFamily
        var purpose: Purpose
        var deadline: Timestamp
    }

    struct Echo: Equatable, Sendable {
        var endpoint: String
        var host: String
        var address: IPAddress
        var at: Timestamp
    }

    struct Vote: Equatable, Sendable {
        var order: Int
        /// As the catalog spells it on this Mac.
        var zone: ZoneID
    }

    var number: Int
    var kind: Kind
    var phase: Phase = .echoFirst
    var requests: [Int: InFlight] = [:]
    /// Every endpoint asked in this run so far: an echo endpoint that failed is not asked again.
    var asked: Set<String> = []
    /// The answer of step 1: the exit address this run is about.
    var first: Echo?
    /// The endpoint that confirmed it.
    var confirmedBy: String?
    var rechecked: Set<String> = []
    var recheckAt: Timestamp?
    /// The IPv6 address seen while recording the home network.
    var exitV6: IPAddress?
    /// Usable single-zone answers, in the order they arrived.
    var votes: [Vote] = []
    var lists: [[String]] = []
    var asns: Set<UInt32> = []
    var decided: ZoneID?
    var recorded = false

    init(number: Int, kind: Kind) {
        self.number = number
        self.kind = kind
    }
}

public struct SyncState: Equatable, Sendable {
    // Persisted.
    public var persisted = SyncPersisted()

    // Volatile. Everything below starts empty after a restart, and addresses exist only here:
    // `IPAddress` is not `Codable`, so none of it can be written out by mistake.
    var run: SyncRun?
    public internal(set) var status: SyncStatus?
    /// The exit address and zone of the last commit made since the tool started.
    var lastCommitted: Commit?
    var lastRunEnded: Timestamp?
    /// A path change or a wake is waiting for the network to settle until then.
    var settleUntil: Timestamp?
    /// The user asked for a run: it does not wait for the network to settle.
    var manualPending = false
    /// A run is wanted as soon as the network has settled (an app launch, an exit check).
    var soonPending = false
    var retryAt: Timestamp?
    /// The salt of a home recording that has not started yet.
    var homePending: String?
    var exitChecks: [ExitCheck] = []
    var nextRequestID = 1
    var runCount = 0

    struct Commit: Equatable, Sendable {
        var address: IPAddress
        var zone: ZoneID
    }

    struct ExitCheck: Equatable, Sendable {
        var bundleID: BundleID
        /// Only a run with this number or a later one began after the check was asked for.
        var fromRun: Int
        var deadline: Timestamp
    }

    public init() {}

    public init(persisted: SyncPersisted) {
        self.persisted = persisted
    }

    public var isRunning: Bool { run != nil }

    /// Whether a home network has been recorded in a form this version can use.
    public var hasHomeFingerprint: Bool { persisted.home?.isUsable ?? false }
}

// MARK: - The machine

public enum Sync {

    /// The name under which the user's reference site appears in requests, logs and cool-downs.
    public static let referenceEndpointID = "reference"

    /// A salt shorter than this many bytes is refused: it would not be doing a salt's work.
    public static let minSaltBytes = 16

    /// A run asks at most this many configured endpoints; a longer list is cut off.
    static let maxEndpoints = 32

    /// Advances the machine by one event and returns what the platform layer has to do, in order.
    /// When the persisted part changed, `.persist` comes first. At most one `.wake` is returned, last.
    ///
    /// The platform layer's part:
    /// - It sends `.toolStarted` once, `.pathChanged` and `.woke` as the system reports them,
    ///   `.manual`, `.appLaunching` and `.exitCheckRequested` as they happen, and `.tick` at the
    ///   time of the latest `.wake` and whenever the set of running managed apps has changed.
    /// - It carries out each `.request` as one HTTPS GET over the given address family and
    ///   reports back with `.answer`: the body of a successful answer (a few kilobytes at most),
    ///   or `.http(status)`, `.timeout`, `.noRoute`.
    /// - It hands `.commit` and `.exitChecked` to the engine (`SyncAction.engineEvent`) and
    ///   writes `state.persisted` to disk on `.persist`.
    public static func step(_ state: inout SyncState, config: SyncConfig, input: SyncInput, event: SyncEvent) -> [SyncAction] {
        var stepper = Stepper(state: state, config: config, input: input)
        stepper.take(event)
        state = stepper.s
        return stepper.out
    }

    /// The answer to the engine's `Action.requestExitCheck`, from the outcome of one fresh run:
    /// confirmed only when that run ended on a non-home exit, committed or unchanged. The machine
    /// produces the same answer itself as `SyncAction.exitChecked` when it is sent
    /// `SyncEvent.exitCheckRequested`.
    public static func exitChecked(_ bundleID: BundleID, by outcome: SyncOutcome) -> Event {
        .exitChecked(bundleID: bundleID, confirmed: outcome.confirmsExit)
    }
}

private struct Stepper {
    struct Slot {
        var order: Int
        var endpoint: SyncEndpoint
    }

    enum Reference {
        case none
        case site(Slot)
        /// Set, but not an address the machine will use. Falling back to the ordinary endpoints
        /// would measure a route the user did not ask about, so nothing is asked at all.
        case unusable
    }

    var s: SyncState
    let c: SyncConfig
    let i: SyncInput
    var out: [SyncAction] = []

    /// The configured endpoints the machine will use, in order: well formed, one per id, and
    /// one per host among the services whose agreement decides the zone.
    private let roster: [Slot]
    private let reference: Reference

    init(state: SyncState, config: SyncConfig, input: SyncInput) {
        s = state
        c = config
        i = input

        var slots: [Slot] = []
        var ids: Set<String> = []
        var locators: Set<String> = []
        for (order, endpoint) in config.endpoints.enumerated() where endpoint.isWellFormed && !ids.contains(endpoint.id) {
            if endpoint.role == .zone {
                // The same service listed twice would agree with itself and pass for two.
                if locators.contains(endpoint.host) { continue }
                locators.insert(endpoint.host)
            }
            ids.insert(endpoint.id)
            slots.append(Slot(order: order, endpoint: endpoint))
            if slots.count == Sync.maxEndpoints { break }
        }
        roster = slots

        if let site = config.referenceSite {
            if SyncEndpoint.isAcceptable(url: site, takesAddress: false) {
                reference = .site(Slot(order: -1, endpoint: SyncEndpoint(id: Sync.referenceEndpointID, url: site,
                                                                         decoder: .cloudflareTrace, family: .ipv4)))
            } else {
                reference = .unusable
            }
        } else {
            reference = .none
        }
    }

    private var now: Timestamp { i.now }

    // A duration of zero in a configuration must not make the machine spin: at most one run a
    // second, and a request always gets a moment to be answered.
    private var gap: Double { max(c.timing.minInterval, 1) }
    private var patience: Double { max(c.timing.requestTimeout, 1) }

    private var home: HomeFingerprint? {
        guard let home = s.persisted.home, home.isUsable else { return nil }
        return home
    }

    // MARK: One step

    mutating func take(_ event: SyncEvent) {
        let before = s.persisted

        clampToClock()
        handle(event)
        expireRequests()
        advanceRecheck()
        expireExitChecks()
        startRunIfDue()
        scheduleWake()

        if s.persisted != before { out.insert(.persist, at: 0) }
    }

    /// Time is the wall clock, and that can be set back. No deadline may then lie further ahead
    /// than the duration it was made from, or the machine would sit still until the old time
    /// comes round again.
    private mutating func clampToClock() {
        let timing = c.timing
        if let ended = s.lastRunEnded, ended > now { s.lastRunEnded = now }
        if let until = s.settleUntil { s.settleUntil = min(until, now + timing.settleDelay) }
        if let at = s.retryAt { s.retryAt = min(at, now + timing.unstableRetry) }
        for (id, until) in s.persisted.cooldowns where until > now + timing.endpointCooldown {
            s.persisted.cooldowns[id] = now + timing.endpointCooldown
        }
        for index in s.exitChecks.indices {
            s.exitChecks[index].deadline = min(s.exitChecks[index].deadline, now + timing.exitCheckTimeout)
        }
        if let run = s.run {
            let latestDeadline = now + patience
            for (id, flight) in run.requests where flight.deadline > latestDeadline {
                s.run?.requests[id]?.deadline = latestDeadline
            }
            let latestRecheck = now + timing.recheckDelay
            if let at = run.recheckAt, at > latestRecheck { s.run?.recheckAt = latestRecheck }
        }
    }

    private mutating func handle(_ event: SyncEvent) {
        switch event {
        case .toolStarted, .pathChanged, .woke:
            // Whatever is in flight was measured on a network that is no longer the current one.
            abandonRun()
            s.settleUntil = now + c.timing.settleDelay

        case .manual:
            // A run in progress is left alone and is the answer to this request.
            if s.run == nil { s.manualPending = true }

        case .appLaunching:
            if s.run == nil { s.soonPending = true }

        case .tick:
            break

        case .answer(let requestID, let result):
            // Not waited for: a previous run, an abandoned run, a request that already timed out.
            guard let flight = s.run?.requests.removeValue(forKey: requestID) else { break }
            switch result {
            case .failure(let failure):
                failed(flight, failure)
            case .body(let body):
                if let decoded = Decoders.decode(flight.decoder, body) {
                    accept(flight, decoded)
                } else {
                    failed(flight, .undecodable)
                }
            }

        case .recordHome(let salt):
            let length = salt.utf8.count
            guard length >= Sync.minSaltBytes, length <= 256 else {
                out.append(.homeRecordFailed(.badSalt))
                break
            }
            s.homePending = salt

        case .forgetHome:
            s.persisted.home = nil
            s.homePending = nil
            if case .recordHome = s.run?.kind { abandonRun() }

        case .exitCheckRequested(let bundleID):
            // A run that is already under way began before the question was asked: only the next one counts.
            s.exitChecks.removeAll { $0.bundleID == bundleID }
            s.exitChecks.append(SyncState.ExitCheck(bundleID: bundleID, fromRun: s.runCount + 1,
                                                    deadline: now + c.timing.exitCheckTimeout))
            s.soonPending = true
        }
    }

    // MARK: Endpoints

    private func available(_ id: String) -> Bool {
        guard let until = s.persisted.cooldowns[id] else { return true }
        return now >= until
    }

    private func echoSlots(_ family: IPFamily) -> [Slot] {
        roster.filter { $0.endpoint.role == .echo && $0.endpoint.family == family && available($0.endpoint.id) }
    }

    private func slots(_ role: EndpointRole) -> [Slot] {
        roster.filter { $0.endpoint.role == role && available($0.endpoint.id) }
    }

    /// Who may give the exit address first: the reference site alone when one is set.
    private func firstEchoCandidates() -> [Slot] {
        switch reference {
        case .none: return echoSlots(.ipv4)
        case .site(let slot): return available(slot.endpoint.id) ? [slot] : []
        case .unusable: return []
        }
    }

    /// Who may confirm it: an endpoint on another host than the one that gave it.
    private func secondEchoCandidates() -> [Slot] {
        guard let run = s.run, let first = run.first else { return [] }
        return echoSlots(.ipv4).filter { !run.asked.contains($0.endpoint.id) && $0.endpoint.host != first.host }
    }

    private func slot(id: String) -> Slot? {
        if case .site(let slot) = reference, slot.endpoint.id == id { return slot }
        return roster.first { $0.endpoint.id == id }
    }

    private mutating func send(_ slot: Slot, _ purpose: SyncRun.Purpose, about address: IPAddress? = nil) {
        let id = s.nextRequestID
        s.nextRequestID += 1
        let endpoint = slot.endpoint
        var url = endpoint.url
        if let address = address {
            url = url.replacingOccurrences(of: SyncEndpoint.addressPlaceholder, with: address.fullText)
        }
        let deadline = now + patience
        s.run?.requests[id] = SyncRun.InFlight(endpoint: endpoint.id, order: slot.order, decoder: endpoint.decoder,
                                               family: endpoint.family, purpose: purpose, deadline: deadline)
        s.run?.asked.insert(endpoint.id)
        out.append(.request(SyncRequest(id: id, endpoint: endpoint.id, url: url, family: endpoint.family, deadline: deadline)))
    }

    // MARK: Answers

    private mutating func failed(_ flight: SyncRun.InFlight, _ failure: SyncFailure) {
        if case .http(let status) = failure, status == 403 || status == 429 {
            // The service refuses this client or is rate-limiting it: asking again only makes that worse.
            s.persisted.cooldowns[flight.endpoint] = now + c.timing.endpointCooldown
        }
        out.append(.log("sync: \(flight.endpoint) failed (\(failure.label))"))

        switch flight.purpose {
        case .echoFirst:
            askFirstEcho()
        case .echoSecond:
            askSecondEcho()
        case .ipv6:
            // "No route" is a network without IPv6, which is normal and ends the question.
            // Any other failure may be this endpoint's own, so the next one is asked.
            if failure == .noRoute { afterIPv6() } else { askIPv6() }
        case .recheck:
            askRecheck()
        case .zone, .zoneList:
            weighGeo()
        }
    }

    private mutating func accept(_ flight: SyncRun.InFlight, _ decoded: Decoded) {
        guard let run = s.run else { return }

        switch (flight.purpose, decoded) {
        case (.echoFirst, .address(let address)):
            guard address.family == flight.family else { failed(flight, .wrongFamily); return }
            let echo = SyncRun.Echo(endpoint: flight.endpoint, host: slot(id: flight.endpoint)?.endpoint.host ?? "",
                                    address: address, at: now)
            s.run?.first = echo
            if run.kind == .sync {
                if let home = home, home.contains(address) {
                    // Step 1: the recorded home network. The run stops before the home address
                    // is handed to any geolocation service.
                    finish(.homeNetwork)
                    return
                }
                if let last = s.lastCommitted, last.address == address {
                    finish(.unchanged)
                    return
                }
                // Before anyone else is told the address: is everything that a changed exit needs there?
                guard slots(.zone).count >= 2, !secondEchoCandidates().isEmpty else {
                    finish(.unavailable)
                    return
                }
            }
            askSecondEcho()

        case (.echoSecond, .address(let address)):
            guard address.family == flight.family else { failed(flight, .wrongFamily); return }
            guard let first = run.first, address == first.address else {
                finish(.splitRouting)
                return
            }
            s.run?.confirmedBy = flight.endpoint
            askIPv6()

        case (.ipv6, .address(let address)):
            guard address.family == flight.family else { failed(flight, .wrongFamily); return }
            switch run.kind {
            case .sync:
                if let home = home, home.contains(address) {
                    // Step 2: IPv4 leaves somewhere else, IPv6 still leaves from home.
                    finish(.ipv6Bypass)
                    return
                }
            case .recordHome:
                s.run?.exitV6 = address
            }
            afterIPv6()

        case (.recheck, .address(let address)):
            // Step 3: the same address as in step 1, or the exit was changing while it was measured.
            guard let first = run.first, address == first.address else {
                finish(.unstable)
                return
            }
            askGeo()

        case (.zone, .zone(let answer)):
            if let subject = answer.subject, subject != run.first?.address { failed(flight, .wrongSubject); return }
            if let asn = answer.asn { s.run?.asns.insert(asn) }
            guard let zone = i.catalog.canonicalize(answer.zone) else { failed(flight, .unknownZone); return }
            s.run?.votes.append(SyncRun.Vote(order: flight.order, zone: zone))
            weighGeo()

        case (.zoneList, .zoneList(let answer)):
            if let subject = answer.subject, subject != run.first?.address { failed(flight, .wrongSubject); return }
            if let asn = answer.asn { s.run?.asns.insert(asn) }
            s.run?.lists.append(answer.zones)
            weighGeo()

        default:
            // Cannot happen: the decoder kind fixes both the purpose and the shape of the answer.
            failed(flight, .undecodable)
        }
    }

    // MARK: Steps 1 to 3: the exit address

    private mutating func askFirstEcho() {
        guard let run = s.run else { return }
        guard let next = firstEchoCandidates().first(where: { !run.asked.contains($0.endpoint.id) }) else {
            finish(.unavailable)
            return
        }
        s.run?.phase = .echoFirst
        send(next, .echoFirst)
    }

    private mutating func askSecondEcho() {
        guard let next = secondEchoCandidates().first else {
            finish(.unavailable)
            return
        }
        s.run?.phase = .echoSecond
        send(next, .echoSecond)
    }

    private mutating func askIPv6() {
        guard let run = s.run else { return }
        let wanted: Bool
        switch run.kind {
        // An IPv6 address means something to a sync only next to a recorded home prefix. Without
        // one the question is not put, and one address fewer is shown to a third party.
        case .sync: wanted = home?.ipv6 != nil
        case .recordHome: wanted = true
        }
        guard wanted, let next = echoSlots(.ipv6).first(where: { !run.asked.contains($0.endpoint.id) }) else {
            afterIPv6()
            return
        }
        s.run?.phase = .ipv6
        send(next, .ipv6)
    }

    private mutating func afterIPv6() {
        guard let run = s.run, let first = run.first else { return }
        switch run.kind {
        case .recordHome:
            askGeo()
        case .sync:
            let at = first.at + c.timing.recheckDelay
            s.run?.recheckAt = at
            if now >= at {
                askRecheck()
            } else {
                s.run?.phase = .recheckWait
            }
        }
    }

    private mutating func advanceRecheck() {
        guard let run = s.run, run.phase == .recheckWait, let at = run.recheckAt, now >= at else { return }
        askRecheck()
    }

    private mutating func askRecheck() {
        guard let run = s.run, let first = run.first else { return }
        // The endpoint that gave the address, then the one that confirmed it. When neither
        // answers any more, the network is not what it was a moment ago.
        let order = [first.endpoint] + (run.confirmedBy.map { [$0] } ?? [])
        let candidates = order.filter { !run.rechecked.contains($0) && available($0) }.compactMap { slot(id: $0) }
        guard let next = candidates.first else {
            finish(.unstable)
            return
        }
        s.run?.phase = .recheck
        s.run?.rechecked.insert(next.endpoint.id)
        send(next, .recheck)
    }

    // MARK: Steps 4 to 6: the zone

    private mutating func askGeo() {
        guard let run = s.run, let first = run.first else { return }
        let zones = slots(.zone)
        if run.kind == .sync, zones.count < 2 {
            finish(.unavailable)
            return
        }
        s.run?.phase = .geo
        for slot in zones { send(slot, .zone, about: first.address) }
        for slot in slots(.zoneList) { send(slot, .zoneList, about: first.address) }
        weighGeo()
    }

    /// Looks at the geolocation answers so far and ends the run as soon as its outcome is certain.
    private mutating func weighGeo() {
        guard let run = s.run, run.phase == .geo else { return }
        let pendingZones = run.requests.values.filter { $0.purpose == .zone }.count
        let pendingLists = run.requests.values.filter { $0.purpose == .zoneList }.count

        if case .recordHome(let salt) = run.kind {
            // Only the network numbers are wanted: wait for everyone who may still answer.
            if pendingZones + pendingLists == 0 { recordHome(salt: salt) }
            return
        }

        var decided = run.decided
        if decided == nil {
            decided = agreement(run.votes)
            s.run?.decided = decided
        }
        guard let zone = decided else {
            // Step 4: no two answers agree, and none that is still to come could change that.
            if pendingZones == 0 || run.votes.count + pendingZones < 2 { finish(.uncertain) }
            return
        }
        // Decided, but a list service that has not answered yet may still contradict it.
        guard pendingLists == 0 else { return }
        if run.lists.contains(where: { list in !list.contains { same($0, zone) } }) {
            finish(.uncertain)
            return
        }
        // In the user's own zone only the network numbers tell another network from home, and
        // the answer that says "home" may be the one still on its way: everyone is heard first.
        if pendingZones > 0, home != nil, isRealZone(zone) { return }
        conclude(zone)
    }

    /// The zone of the first two answers that agree. Of the names those answers gave, the one
    /// from the endpoint that comes first in the configuration is used, so that which of the two
    /// happened to arrive first does not decide the spelling. (With three answers under two
    /// names, which pair completes first still does: it is the catalog's choice of one spelling
    /// per zone that makes names unique, not this.)
    private func agreement(_ votes: [SyncRun.Vote]) -> ZoneID? {
        for (index, vote) in votes.enumerated() {
            let allies = votes[..<index].filter { same($0.zone, vote.zone) }
            if allies.isEmpty { continue }
            return (allies + [vote]).min { $0.order < $1.order }?.zone
        }
        return nil
    }

    /// Whether two names are the same zone. A list entry is compared both as it was sent and as
    /// this Mac spells it.
    private func same(_ a: String, _ b: String) -> Bool {
        if ZoneCatalog.equivalent(a, b) { return true }
        guard let known = i.catalog.canonicalize(a) else { return false }
        return ZoneCatalog.equivalent(known, b)
    }

    /// The only place the real zone is looked at. It is compared, never returned: no zone the
    /// machine hands out is taken from here.
    private func isRealZone(_ zone: ZoneID) -> Bool {
        same(i.realZone, zone)
    }

    private mutating func conclude(_ decided: ZoneID) {
        guard let run = s.run, let first = run.first else { return }

        // One spelling per zone for as long as the tool runs: a zone that merely comes back
        // under its other name must not look like a new zone to the engine.
        var zone = decided
        if let last = s.lastCommitted, ZoneCatalog.equivalent(last.zone, zone) { zone = last.zone }

        if isRealZone(zone) {
            // Step 5: the exit is in the user's own zone. That is the home network, unless a
            // recorded fingerprint proves this to be someone else's network in the same zone.
            // Without a fingerprint, and whenever the network numbers do not settle it, it is home.
            guard let home = home, home.provesOtherNetwork(run.asns) else {
                finish(.homeNetwork)
                return
            }
        }

        // Step 6.
        s.lastCommitted = SyncState.Commit(address: first.address, zone: zone)
        out.append(.commit(zone))
        finish(.committed(zone))
    }

    private mutating func recordHome(salt: String) {
        guard let run = s.run, let first = run.first else { return }
        let fingerprint = HomeFingerprint(salt: salt, ipv4: first.address, ipv6: run.exitV6, asns: Array(run.asns))
        s.persisted.home = fingerprint
        s.run?.recorded = true
        out.append(.homeRecorded(ipv6: fingerprint.ipv6 != nil, networks: fingerprint.asns.count))
        finish(.homeNetwork)
    }

    // MARK: Ending a run

    private mutating func finish(_ outcome: SyncOutcome) {
        guard let run = s.run else { return }
        s.run = nil
        s.lastRunEnded = now
        s.status = SyncStatus(outcome: outcome, at: now, exit: run.first?.address.redacted)

        if case .recordHome = run.kind, !run.recorded {
            out.append(.homeRecordFailed(outcome == .splitRouting ? .splitRouting : .unavailable))
        }
        if outcome == .unstable { s.retryAt = now + c.timing.unstableRetry }

        // A keep-warm check is answered by a run that began after it was asked for, never by an older one.
        let answered = s.exitChecks.filter { $0.fromRun <= run.number }
        s.exitChecks.removeAll { $0.fromRun <= run.number }
        for check in answered {
            out.append(.exitChecked(bundleID: check.bundleID, confirmed: outcome.confirmsExit))
        }

        out.append(.finished(outcome))
        out.append(.log("sync: " + (s.status?.summary ?? outcome.label)))
    }

    /// Drops the run without an outcome. Answers to its requests are stale from here on.
    private mutating func abandonRun() {
        guard let run = s.run else { return }
        s.run = nil
        s.lastRunEnded = now
        if case .recordHome = run.kind { out.append(.homeRecordFailed(.interrupted)) }
        // Whoever was waiting for this run's answer still needs a run.
        if !s.exitChecks.isEmpty { s.soonPending = true }
        out.append(.log("sync: run abandoned"))
    }

    // MARK: Time

    private mutating func expireRequests() {
        guard let run = s.run else { return }
        let due = run.requests.filter { $0.value.deadline <= now }.keys.sorted()
        for id in due {
            // An earlier timeout in this loop may have ended the run or replaced its requests.
            guard let flight = s.run?.requests.removeValue(forKey: id) else { continue }
            failed(flight, .timeout)
        }
    }

    private mutating func expireExitChecks() {
        let now = self.now
        let late = s.exitChecks.filter { $0.deadline <= now }
        guard !late.isEmpty else { return }
        s.exitChecks.removeAll { $0.deadline <= now }
        // Not knowing is a no: the app is not started in the background.
        for check in late { out.append(.exitChecked(bundleID: check.bundleID, confirmed: false)) }
    }

    /// In the home network the disguise stays and polling stops, until something that can mean
    /// "the VPN is back" happens: a path change, a wake, a manual sync, an app launch.
    private var pollingSuspended: Bool { s.status?.outcome == .homeNetwork }

    private var pollAt: Timestamp { s.lastRunEnded.map { $0 + c.timing.pollInterval } ?? now }

    /// When the next run is due and of what kind; `nil` when nothing calls for one. Both the
    /// decision to start a run and the wake-up the machine asks for come from here.
    private func nextRun() -> (at: Timestamp, kind: SyncRun.Kind)? {
        // No sooner than the minimum interval after the last run; at once when there was none.
        let gate = s.lastRunEnded.map { $0 + gap } ?? now
        // Everything else also waits for the network to settle.
        let settled = max(gate, s.settleUntil ?? gate)

        // Recording the home network waits like the rest: the user has usually just switched the
        // VPN off, and an address caught while the tunnel is still coming down would be
        // remembered as home.
        if let salt = s.homePending { return (settled, .recordHome(salt: salt)) }
        // A manual sync is the one thing that does not wait for the network to settle.
        if s.manualPending { return (gate, .sync) }

        var times: [Timestamp] = []
        if s.settleUntil != nil || s.soonPending { times.append(settled) }
        if let retry = s.retryAt { times.append(max(settled, retry)) }
        if i.managedAppRunning, !pollingSuspended { times.append(max(settled, pollAt)) }
        return times.min().map { ($0, .sync) }
    }

    private mutating func startRunIfDue() {
        guard s.run == nil, let next = nextRun(), now >= next.at else { return }
        let kind = next.kind

        // This run serves every reason there was for one. A settle delay that has not passed
        // stays: the run it stands for is still to come.
        s.homePending = nil
        s.manualPending = false
        s.soonPending = false
        s.retryAt = nil
        if let until = s.settleUntil, now >= until { s.settleUntil = nil }

        s.runCount += 1
        s.run = SyncRun(number: s.runCount, kind: kind)
        s.persisted.cooldowns = s.persisted.cooldowns.filter { now < $0.value }

        if kind == .sync, i.realZone.isEmpty {
            // Without the real zone, home and away cannot be told apart.
            out.append(.log("sync: the real zone is not known"))
            finish(.unavailable)
            return
        }
        if case .unusable = reference {
            out.append(.log("sync: the reference site is not a usable https address"))
        }
        askFirstEcho()
    }

    private mutating func scheduleWake() {
        var times = s.exitChecks.map(\.deadline)
        if let run = s.run {
            times += run.requests.values.map(\.deadline)
            if run.phase == .recheckWait, let at = run.recheckAt { times.append(at) }
        } else if let next = nextRun() {
            times.append(next.at)
        }
        // Everything that was due has been dealt with above, so this lies ahead. Should it not,
        // an immediate wake-up is still better than none.
        if let next = times.min() { out.append(.wake(at: max(next, now))) }
    }
}
