import AppKit
import CoreLocation
import Darwin
import Foundation
import SystemConfiguration
import ZCCore

// What the 0.3.0 agent reads and does on macOS, as its own user (spec v2 §4). Every decision is in
// ZCCore (`ProtectionAgent`, `AgentService`, `AgentFixes`, `RestartNeeds`, `AgentFreezer`); these
// types only ask the system and carry out what they are told. The blocking ones say so: they run
// on a queue of the app's, never on the main thread.

// MARK: - The VPN client, read every two seconds

/// Reads the client: a full discovery (`ClientFacts.discover`), or only the interfaces the last
/// discovery found (`ClientFacts.examine`: a few local GETs). Blocking; use from one serial queue.
public final class ClientReader {
    private var candidates: [ClientCandidate] = []
    private var running: [KnownClient] = []
    /// The interface the last read believed; `nil` when it read nothing.
    private var believed: ClientCandidate?

    public init() {}

    /// One read. A VPN with its own daemon among the clients the last discovery recognised is
    /// asked as well, by its own tool (`DaemonVPNRunner`), at the same cadence and no more often;
    /// `protectedApps` (the helper's list) is what its split-tunnel list is held against.
    public func read(full: Bool, protectedApps: [ProtectedApp] = []) -> ClientObservation {
        let examination: ClientExamination
        if full || candidates.isEmpty {
            let found = ClientFacts.discover()
            candidates = found.candidates
            running = ClientDiscovery.recognised(found.facts)
            examination = found.examination
        } else {
            examination = ClientFacts.examine(running: running, candidates: candidates)
        }
        believed = examination.believed
        guard let known = DaemonVPNProbe.client(among: running) else { return examination.observation }
        return DaemonVPNProbe.combine(clashType: examination.observation,
                                      daemon: DaemonVPNRunner.observe(known, protectedApps: protectedApps))
    }

    /// For a VPN with its own daemon, in place of `connections`: its status read again, and the
    /// exit address its daemon stands behind (`DaemonVPNObservation.vouchedExit`); `nil` when
    /// there is none, or the client is not (or no longer) one the last discovery recognised.
    public func daemonExit(clientID: String, protectedApps: [ProtectedApp]) -> IPAddress? {
        guard let known = running.first(where: { $0.id == clientID && $0.daemon != nil }) else { return nil }
        return DaemonVPNRunner.observe(known, protectedApps: protectedApps)?.vouchedExit
    }

    /// The client's connections and proxies, for the evidence of an echo: from the interface the
    /// last read believed and no other (`ClientProbe.connections`). `nil` when it read nothing,
    /// when the client has no such list, and when the interface does not answer.
    public func connections() -> ([ClientConnection], [String: ClientProxy])? {
        let found = ClientProbe.connections(of: believed, fetch: { address, path, headers in
            LocalHTTP.get(address, path: path, headers: headers, timeout: 1.5)
        })
        return found.map { ($0.connections, $0.proxies) }
    }
}

// MARK: - The exit's echo and geolocation

/// Carries out ExitFollow's HTTPS GETs (spec v2 §4): an ephemeral session (nothing on disk), no
/// cookies, no cache, no stored credentials, a fixed User-Agent that names no product (the one the
/// services were measured with, S12), and time limits. The request takes the route every app's
/// takes: the helper's route check gates whether it is made at all, and right before it is sent the
/// route to the internet for its family must go through a tunnel. The helper's word reaches the
/// agent seconds after a TUN stops (its routing socket sees it at once, the agent hears it with the
/// next status): a request in between would leave by the physical interface, and the echo or
/// geolocation service would see this network's own address (review: agent-gate-lags-tunnel).
///
/// What comes back is bounded here, not only where it is decoded: no more than the decoders read
/// is taken from the network at all, and no redirect is followed (the services answer where they
/// are asked; a redirect would send the next request, from this Mac's exit, to a host nobody chose).
public final class ExitTransport {
    static let userAgent = "curl/8.7.1"
    private let session: CappedSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // A fixed language: CFNetwork would otherwise add the user's preferred languages.
        configuration.httpAdditionalHeaders = ["User-Agent": ExitTransport.userAgent, "Accept": "*/*", "Accept-Language": "en"]
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 10
        configuration.waitsForConnectivity = false
        session = CappedSession(configuration: configuration)
    }

    /// One GET; `completion` runs on the main queue. Not sent, and answered "no route", when the
    /// route to the internet does not go through a tunnel at that moment.
    public func fetch(_ request: SyncRequest, completion: @escaping (SyncAnswer) -> Void) {
        guard let url = URL(string: request.url), url.scheme == "https" else {
            return DispatchQueue.main.async { completion(.failure(.noRoute)) }
        }
        let session = self.session
        DispatchQueue.global(qos: .utility).async {
            guard EnvironmentProbe.internetGoesThroughTunnel(request.family) else {
                return DispatchQueue.main.async { completion(.failure(.noRoute)) }
            }
            ExitTransport.send(url, on: session, completion: completion)
        }
    }

    private static func send(_ url: URL, on session: CappedSession, completion: @escaping (SyncAnswer) -> Void) {
        session.get(url, cap: Decoders.maxBodyBytes) { result in
            let answer: SyncAnswer
            switch result {
            case .success(let data): answer = .body(data)
            case .failure(.timeout): answer = .failure(.timeout)
            case .failure(.http(let status)): answer = .failure(.http(status))
            // An answer, but not one any decoder takes: too long, or a redirect elsewhere.
            case .failure(.tooLarge), .failure(.redirectRefused): answer = .failure(.undecodable)
            case .failure(.unreachable), .failure(.file): answer = .failure(.noRoute)
            }
            DispatchQueue.main.async { completion(answer) }
        }
    }
}

// MARK: - DNS and Location Services

public enum AgentReads {
    /// The fake-IP probe (`DNSProbe`): a fresh random name resolved for IPv4 through the system
    /// resolver, given `limit` seconds. `completion` runs once, on the main queue. The system's DNS
    /// servers are read right before the lookup and right after it (State:/Network/Global/DNS,
    /// the key the helper reads in `Helper.dnsServers`): the word is one on those servers, and no
    /// word at all when they changed in between (`DNSProbe.reading`, review LOCK-1).
    public static func probeDNS(limit: Double = 5, completion: @escaping (DNSProbe.Reading) -> Void) {
        let random = (0..<DNSProbe.randomBytes).map { _ in UInt8.random(in: 0...255) }
        guard let name = DNSProbe.name(random: random) else { return DispatchQueue.main.async { completion(DNSProbe.Reading.unknown) } }
        let gate = Gate(completion)
        DispatchQueue.global(qos: .utility).async {
            let before = EnvironmentProbe.dnsServers()
            // A DNS server on this Mac is asked itself, not through the system resolver, which
            // answers from the servers of before for a moment after a change (`DNSProbe.word`).
            let word = DNSProbe.word(servers: before, lookup: { AgentReads.lookup(name) },
                                     ask: { AgentReads.ask(server: $0, name: name) })
            let after = EnvironmentProbe.dnsServers()
            gate.call(DNSProbe.reading(word: word, serversBefore: before, serversAfter: after))
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit) { gate.call(DNSProbe.Reading.unknown) }
    }

    /// One question for the IPv4 addresses of `name`, sent over UDP straight to the DNS server at
    /// `server` (a loopback address, numeric: nothing is looked up to reach it, and nothing leaves
    /// this Mac), with two seconds for its answer. The bytes are `DNSWire`'s. No answer, a refusal
    /// (nobody listens there) or anything that is no reply to this question: failed.
    static func ask(server: String, name: String) -> DNSProbe.Outcome {
        let id = UInt16.random(in: 0...UInt16.max)
        guard let query = DNSWire.query(name: name, id: id) else { return .failed }
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_protocol = IPPROTO_UDP
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(server, "53", &hints, &found) == 0, let info = found else { return .failed }
        defer { freeaddrinfo(found) }
        let socket = Darwin.socket(info.pointee.ai_family, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { return .failed }
        defer { close(socket) }
        var wait = timeval(tv_sec: 2, tv_usec: 0)
        guard setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size)) == 0,
              connect(socket, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0,
              send(socket, query, query.count, 0) == query.count else { return .failed }
        var buffer = [UInt8](repeating: 0, count: 1500)
        let count = recv(socket, &buffer, buffer.count, 0)
        guard count > 0 else { return .failed }
        return DNSWire.outcome(reply: Array(buffer[0..<count]), id: id)
    }

    static func lookup(_ name: String) -> DNSProbe.Outcome {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var found: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(name, nil, &hints, &found)
        guard status == 0 else { return status == EAI_NONAME ? .notFound : .failed }
        defer { freeaddrinfo(found) }
        var addresses: [String] = []
        var cursor = found
        while let entry = cursor {
            defer { cursor = entry.pointee.ai_next }
            guard let address = entry.pointee.ai_addr, entry.pointee.ai_family == AF_INET else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, entry.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(cString: host))
            }
        }
        return .addresses(addresses)
    }

    /// Location Services as the user's session sees them: the effect the helper's fix is checked by.
    public static func locationServices(completion: @escaping (Bool?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let on = CLLocationManager.locationServicesEnabled()
            DispatchQueue.main.async { completion(on) }
        }
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var completion: ((DNSProbe.Reading) -> Void)?

        init(_ completion: @escaping (DNSProbe.Reading) -> Void) { self.completion = completion }

        func call(_ value: DNSProbe.Reading) {
            lock.lock()
            let run = completion
            completion = nil
            lock.unlock()
            guard let run = run else { return }
            DispatchQueue.main.async { run(value) }
        }
    }
}

// MARK: - The agent's own fixes: the user's global preferences

/// The region format (`AppleLocale`) and the stored cities of the user's own global domain
/// (kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost). The values
/// stay in memory and in the agent's state file; nothing is logged.
public enum AgentPreferences {
    static let regionKey = "AppleLocale"

    public static func facts() -> FixFacts {
        let region = (copy(regionKey) as? String) ?? Locale.current.identifier
        var cities: [FixFacts.CityKey: Data] = [:]
        for name in FixFacts.CityKey.names {
            guard let value = copy(name) else { continue }
            guard let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) else { continue }
            cities[FixFacts.CityKey(scope: .currentUser, name: name)] = data
        }
        return FixFacts(cityKeys: cities, uplinkHasIPv4: true, regionFormat: region)
    }

    /// Writes one step and reads it back.
    public static func apply(_ step: FixStep) -> Bool {
        switch (step.target, step.value) {
        case (.regionFormat, .text(let format)):
            set(regionKey, format as CFString)
            return (copy(regionKey) as? String) == format
        case (.cityKey(let key), .absent) where key.scope == .currentUser:
            set(key.name, nil)
            return copy(key.name) == nil
        case (.cityKey(let key), .blob(let data)) where key.scope == .currentUser:
            guard let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return false }
            set(key.name, value as CFPropertyList)
            return copy(key.name) != nil
        default:
            return false
        }
    }

    private static func copy(_ key: String) -> CFPropertyList? {
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private static func set(_ key: String, _ value: CFPropertyList?) {
        CFPreferencesSetValue(key as CFString, value, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
}

// MARK: - Processes: the own freeze, the instances of protected apps, restarts

public enum AgentProcesses {
    /// `p_stat` of a stopped process, and of one that exited and is not reaped (xnu bsd/sys/proc.h).
    static let stoppedState: Int8 = 4
    static let zombieState: Int8 = 5

    /// The process table as the agent sees it (sysctl KERN_PROC_ALL): every process, with the
    /// executable's path and coalition read for its own user's processes only, and the pids the
    /// kernel shows stopped or exited. When more processes appeared between the size and the list
    /// than the room left for them (ENOMEM, a burst of forks), it asks again with more room, as the
    /// helper's `ProcessTable.list` does; `nil` when it still has no list. The reading itself is
    /// `AgentFreezer.readList`, which the tests run against a stand-in for sysctl: only Darwin's
    /// `sysctl` and the entry's layout are handed in here (review BRANCH-RUNTIME-3).
    /// Never an empty table: the own freeze would read it as "every process it stopped is gone"
    /// and forget them (review RT-1).
    public static func table() -> (table: [ProcessEntry], stopped: Set<Int32>)? {
        let listed = AgentFreezer.readList(name: [CTL_KERN, KERN_PROC, KERN_PROC_ALL], filler: kinfo_proc(),
                                           sysctl: { name, nameLength, old, oldSize, new, newSize in
                                               Darwin.sysctl(name, nameLength, old, oldSize, new, newSize)
                                           })
        guard let list = listed else { return nil }
        let own = getuid()
        var entries: [ProcessEntry] = []
        var stopped: Set<Int32> = []
        for info in list {
            let pid = info.kp_proc.p_pid
            guard pid > 0 else { continue }
            let uid = info.kp_eproc.e_ucred.cr_uid
            let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self) }
            let started = info.kp_proc.p_un.__p_starttime
            let start = Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000
            let mine = uid == own
            entries.append(ProcessEntry(pid: pid, ppid: info.kp_eproc.e_ppid, uid: uid, executablePath: mine ? path(pid) : nil, name: name,
                                        startTime: start, coalition: mine ? ProcessCoalitions.ids(pid: pid)?.resource : nil))
            if info.kp_proc.p_stat == stoppedState || info.kp_proc.p_stat == zombieState { stopped.insert(pid) }
        }
        // A list without a single process (not even launchd or the agent itself) is no list.
        return entries.isEmpty ? nil : (entries, stopped)
    }

    static func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        return length > 0 ? String(cString: buffer) : nil
    }

    /// SIGSTOP, to pids of a table read a moment ago. Never to pid 1 or below (kill reads 0 and
    /// negative numbers as groups); the kernel refuses another user's processes to a process that is
    /// not root. Nothing is continued by a bare pid: the thaw goes by record (`continueRecorded`).
    public static func stop(_ pids: [Int32]) {
        for pid in pids where pid > 1 { _ = kill(pid, SIGSTOP) }
    }

    /// SIGCONT to the process a record of the own freeze names, as the helper's
    /// `ProcessTable.signal` does: judged at the moment of the signal on what the kernel says about
    /// the pid, never on a table, and sent only while the pid holds the recorded start time and runs
    /// as this user (`AgentFreezer.continueRecord`). The pid could still be taken over between the
    /// look and the signal; the window is a few microseconds, as in the helper.
    public static func continueRecorded(_ record: FrozenRecord) -> AgentFreezer.ThawResult {
        AgentFreezer.continueRecord(record, ownUID: getuid(), look: AgentProcesses.lookAt, send: AgentProcesses.sendContinue)
    }

    /// What the kernel says about a pid now (`proc_pidinfo` PROC_PIDTBSDINFO, the call and the start
    /// time the helper's `ProcessTable.runState` reads; the start is the same `p_start` the process
    /// table gives). The kernel answers it about this user's own processes only (EPERM otherwise),
    /// and, with no argument, not about a zombie (ESRCH).
    static func lookAt(_ pid: Int32) -> AgentFreezer.Look {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let got = withUnsafeMutableBytes(of: &info) { proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0.baseAddress, size) }
        guard got == size else { return got > 0 ? .unreadable : AgentFreezer.Look.failed(errno: errno) }
        return .running(start: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000, uid: info.pbi_uid)
    }

    /// SIGCONT to one pid: `nil` when the kernel took it, else its `errno`.
    static func sendContinue(_ pid: Int32) -> Int32? {
        kill(pid, SIGCONT) == 0 ? nil : errno
    }

    /// What the own freeze never stops: ZoneCloak, and the VPN clients that run (their bundles and
    /// the coalitions of their main processes, where their web views run).
    public static func freezeExclusions() -> (ownBundle: String?, clientBundles: [String], clientCoalitions: Set<UInt64>) {
        let known = Set(ClientCatalog.all.flatMap(\.bundleIDs).map { $0.lowercased() })
        var bundles: [String] = []
        var coalitions: Set<UInt64> = []
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier?.lowercased(), known.contains(id) else { continue }
            if let path = app.bundleURL?.path { bundles.append(path) }
            if let coalition = ProcessCoalitions.ids(pid: app.processIdentifier)?.resource, coalition != 0 { coalitions.insert(coalition) }
        }
        let own = Bundle.main.bundlePath.hasSuffix(".app") ? Bundle.main.bundlePath : nil
        return (own, bundles, coalitions)
    }

    private static var runtimes: [String: (stamp: Date?, runtime: ZonePinningRuntime?)] = [:]
    private static let runtimesLock = NSLock()

    /// The running instances of the protected apps, with what the restart advice needs.
    public static func instances(of apps: [ProtectedApp]) -> [RunningInstance] {
        var found: [RunningInstance] = []
        for app in apps {
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID) {
                let pid = running.processIdentifier
                guard pid > 1, let facts = ProcProbe.facts(pid: pid) else { continue }
                var variable: Bool?
                if let buffer = ProcProbe.argumentsBuffer(pid: pid), let parsed = ProcArgs.parse(buffer) {
                    switch parsed.environment {
                    case .readable(let tz, _): variable = tz != nil || parsed.xpcTZ != nil
                    case .unreadable: variable = parsed.xpcTZ != nil ? true : nil
                    }
                }
                found.append(RunningInstance(bundleID: app.bundleID, pid: pid, startTime: facts.start, hasZoneVariable: variable,
                                             runtime: running.bundleURL.flatMap { runtime(of: $0) }))
            }
        }
        return found
    }

    /// The bundle's runtime, kept per bundle until the bundle changes.
    static func runtime(of bundle: URL) -> ZonePinningRuntime? {
        let files = FileManager.default
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        let stamp = (try? files.attributesOfItem(atPath: contents.path))?[.modificationDate] as? Date
        runtimesLock.lock()
        if let known = runtimes[bundle.path], known.stamp == stamp {
            runtimesLock.unlock()
            return known.runtime
        }
        runtimesLock.unlock()
        func names(_ directory: String) -> [String] {
            (try? files.contentsOfDirectory(atPath: contents.appendingPathComponent(directory).path)) ?? []
        }
        var head: Data?
        if let executable = Bundle(url: bundle)?.executableURL, let handle = try? FileHandle(forReadingFrom: executable) {
            head = try? handle.read(upToCount: 64 * 1024)
            try? handle.close()
        }
        let found = ZonePinningRuntime.detect(frameworks: names("Frameworks"), contents: (try? files.contentsOfDirectory(atPath: contents.path)) ?? [],
                                              plugIns: names("PlugIns"), executableHead: head)
        runtimesLock.lock()
        runtimes[bundle.path] = (stamp, found)
        runtimesLock.unlock()
        return found
    }
}

/// Quits apps normally and opens them again, with no zone of their own (no environment is handed
/// to them): they read the system zone as it is now. On the main thread.
@MainActor
public enum AppRelauncher {
    static let quitPatience: Double = 20

    public static func relaunch(_ bundleIDs: [BundleID], completion: @escaping (Bool) -> Void) {
        var targets: [(running: [NSRunningApplication], url: URL)] = []
        for bundleID in bundleIDs {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            guard let url = running.first?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { continue }
            targets.append((running, url))
        }
        guard !targets.isEmpty else { return completion(false) }
        for target in targets { for app in target.running { _ = app.terminate() } }
        let asked = Date()
        let timer = Timer(timeInterval: 0.2, repeats: true) { timer in
            MainActor.assumeIsolated {
                let gone = targets.allSatisfy { target in
                    target.running.allSatisfy { $0.isTerminated || ProcProbe.isGone(pid: $0.processIdentifier) }
                }
                guard gone || Date().timeIntervalSince(asked) > AppRelauncher.quitPatience else { return }
                timer.invalidate()
                // An app that did not quit (a question it asks before quitting) is not opened twice.
                let quit = targets.filter { target in
                    target.running.allSatisfy { $0.isTerminated || ProcProbe.isGone(pid: $0.processIdentifier) }
                }
                for target in quit {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = false
                    configuration.addsToRecentItems = false
                    NSWorkspace.shared.openApplication(at: target.url, configuration: configuration, completionHandler: nil)
                }
                completion(quit.count == targets.count)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}

// MARK: - Changes of the network

/// Calls back on the main queue when what can move the exit changes (spec v2 §2.4): the primary
/// interface or the default route (State:/Network/Global/IPv4 and /IPv6), the DNS servers
/// (/DNS), the proxy settings (/Proxies). A notice whose values did not change (the store
/// reports every write) is no change.
public final class NetworkWatch {
    static let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6", "State:/Network/Global/DNS",
                       "State:/Network/Global/Proxies"]

    private var store: SCDynamicStore?
    private var signature: String
    private let onChange: () -> Void

    public init?(onChange: @escaping () -> Void) {
        self.onChange = onChange
        signature = ""
        var context = SCDynamicStoreContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        context.info = Unmanaged.passUnretained(self).toOpaque()
        guard let store = SCDynamicStoreCreate(nil, "dev.lumen.agent" as CFString, { _, _, info in
            guard let info = info else { return }
            Unmanaged<NetworkWatch>.fromOpaque(info).takeUnretainedValue().changed()
        }, &context) else { return nil }
        self.store = store
        signature = NetworkWatch.signature(store)
        guard SCDynamicStoreSetNotificationKeys(store, NetworkWatch.keys as CFArray, nil),
              SCDynamicStoreSetDispatchQueue(store, DispatchQueue.main) else { return nil }
    }

    deinit {
        if let store = store { SCDynamicStoreSetDispatchQueue(store, nil) }
    }

    private func changed() {
        guard let store = store else { return }
        let now = NetworkWatch.signature(store)
        guard now != signature else { return }
        signature = now
        onChange()
    }

    /// The values that count, in a stable order: the primary interface and router of each family,
    /// the DNS servers, every proxy setting.
    static func signature(_ store: SCDynamicStore) -> String {
        var parts: [String] = []
        for key in keys {
            guard let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] else {
                parts.append(key + "=none")
                continue
            }
            let wanted: [String]
            switch key {
            case "State:/Network/Global/DNS": wanted = ["ServerAddresses"]
            case "State:/Network/Global/Proxies": wanted = value.keys.sorted()
            default: wanted = ["PrimaryInterface", "Router"]
            }
            parts.append(key + "=" + wanted.map { "\($0):\(value[$0].map { "\($0)" } ?? "-")" }.joined(separator: ","))
        }
        return parts.joined(separator: ";")
    }
}
