import Foundation

// Asking the control interfaces discovery found what the client is doing. Pure apart from the
// injected `fetch`, so every outcome runs in tests; the macOS layer passes `LocalHTTP.get`.

/// What one control interface said.
public enum ClientReading: Equatable, Sendable {
    /// It answered: what the client is doing, and which program answered.
    case answered(ClientState, core: ClientCore)
    /// It is there but refused: it needs a secret ZoneCloak could not read (or read wrong).
    case locked
    /// Something answered, but not a control interface ZoneCloak understands, or one whose mode
    /// decides nothing about routing (`ClientAPI.modeDecidesRouting`).
    case notUnderstood
    /// Nothing answered.
    case unreachable
}

/// What ZoneCloak knows about the user's VPN client.
public struct ClientObservation: Equatable, Sendable {
    /// The clients that are running, by catalogue id.
    public var running: [String]
    public var status: Status
    /// Set when `status` speaks for a VPN with its own daemon (`DaemonVPNProbe.combine`): what was
    /// read of it beyond the lock's terms, for the advice and the window.
    public var daemonVPN: DaemonVPNObservation?

    public enum Status: Equatable, Sendable {
        /// No control interface was found that speaks for this Mac's traffic: none of the running
        /// clients has one, it is off, its mode decides nothing, or the only cores that answered
        /// do not carry the traffic (`ClientProbe.examine`).
        case noInterface
        /// One was found but it wants a secret that could not be read.
        case locked
        /// Read from a control interface: which client (when known), how it was found, and what
        /// it says.
        case read(ClientState, core: ClientCore, clientID: String?, source: DiscoverySource)
        /// Several answered and disagree: none of them is believed. (Cores with their TUN off
        /// that the system proxy points at beside a tunnel never end here: `ClientProbe.examine`.)
        case conflicting
    }

    public init(running: [String], status: Status, daemonVPN: DaemonVPNObservation? = nil) {
        self.running = running
        self.status = status
        self.daemonVPN = daemonVPN
    }
}

/// What `ClientProbe.examine` found.
public struct ClientExamination: Equatable, Sendable {
    public var observation: ClientObservation
    /// The interface the observation was read from: of those whose answers were believed, the
    /// one tried first. `nil` unless something was read.
    public var believed: ClientCandidate?

    public init(observation: ClientObservation, believed: ClientCandidate?) {
        self.observation = observation
        self.believed = believed
    }
}

public enum ClientProbe {
    public typealias Fetch = (_ address: LocalAddress, _ path: String, _ headers: [String: String])
        -> Result<LocalHTTP.Response, LocalHTTP.Failure>

    /// Reads one control interface: who answers, then mode and TUN, then the node.
    public static func read(_ endpoint: ClientEndpoint, fetch: Fetch) -> ClientReading {
        ask(endpoint, fetch: fetch).reading
    }

    /// `read`, and with an answer the ports on which the core takes connections to proxy
    /// (`ClientAPI.decodeProxyPorts`; none for Surge, whose answer has no TUN to be off either).
    static func ask(_ endpoint: ClientEndpoint, fetch: Fetch) -> (reading: ClientReading, proxyPorts: Set<Int>) {
        func get(_ path: ClientAPI.Path) -> Result<LocalHTTP.Response, LocalHTTP.Failure> {
            fetch(endpoint.address, path.rawValue, endpoint.headers)
        }
        func refused(_ response: LocalHTTP.Response) -> Bool { response.status == 401 || response.status == 403 }

        switch endpoint.dialect {
        case .surge:
            switch get(.surgeOutbound) {
            case .failure: return (.unreachable, [])
            case .success(let response):
                if refused(response) { return (.locked, []) }
                guard response.status == 200, let mode = ClientAPI.decodeSurgeOutbound(response.body) else { return (.notUnderstood, []) }
                return (.answered(ClientState(mode: mode, tunEnabled: nil, globalNode: nil), core: .surge), [])
            }
        case .clash:
            let core: ClientCore
            switch get(.version) {
            case .failure: return (.unreachable, [])
            case .success(let response):
                if refused(response) { return (.locked, []) }
                guard response.status == 200, let found = ClientAPI.decodeVersion(response.body) else { return (.notUnderstood, []) }
                core = found
            }
            guard case .success(let configs) = get(.configs), configs.status == 200 else { return (.notUnderstood, []) }
            // A sing-box without a global mode reports a label that routes nothing: it adds no
            // reason, and the path and the exit are judged on their own, as for a client without
            // an interface.
            guard ClientAPI.modeDecidesRouting(core: core, configs: configs.body) else { return (.notUnderstood, []) }
            var proxies: Data?
            if case .success(let answer) = get(.proxies), answer.status == 200 { proxies = answer.body }
            guard let state = ClientAPI.state(configs: configs.body, proxies: proxies, core: core) else { return (.notUnderstood, []) }
            return (.answered(state, core: core), ClientAPI.decodeProxyPorts(configs.body))
        }
    }

    /// `examine`, for callers that want the observation alone.
    public static func observe(running: [KnownClient], candidates: [ClientCandidate], tunInterface: String? = nil,
                               systemProxyPorts: Set<Int> = [], fetch: Fetch) -> ClientObservation {
        examine(running: running, candidates: candidates, tunInterface: tunInterface, systemProxyPorts: systemProxyPorts,
                fetch: fetch).observation
    }

    /// Tries every candidate and puts the answers together. Interfaces that answered with the
    /// same mode, TUN state and node count as one client seen twice (its socket and its port);
    /// answers that disagree are not believed.
    ///
    /// `tunInterface` is the interface the default route leaves by, given when it is known, and
    /// `systemProxyPorts` the ports on this Mac the system proxy points at
    /// (`systemProxyPorts(entries:script:)`). While the route is a tunnel:
    /// - A core with its TUN off that the system proxy points at is the client in proxy mode
    ///   beside another VPN (the built-in IKEv2, WireGuard, a company's tunnel). Apps that follow
    ///   the system proxy leave through its node, and so does the exit check; everything else
    ///   leaves by the tunnel. What it says goes before every other answer: its TUN being off
    ///   keeps the protected apps frozen, and turning its TUN on or the system proxy off ends that.
    ///   Of several such cores that disagree (the HTTP entry at one, the SOCKS entry at another)
    ///   one is still taken, since the TUN of each is off: one that does not send everything
    ///   through a node before one that does, then the one tried first.
    /// - Otherwise only answers from a core that may carry the tunnel's traffic (`mayCarry`)
    ///   count, and one that names the tunnel goes before one that does not.
    /// - With no such answer, a core the system proxy points at whose TUN is on under another
    ///   name (another VPN took the routes afterwards) still takes the connections of the apps
    ///   that follow the proxy: its mode stands. It goes before no answer that may carry the
    ///   tunnel and does not count beside one: it carries no clientTunOff, the one reason that
    ///   holds whatever the others say. Of several that disagree one is taken as above.
    /// When none is left, nothing was read.
    public static func examine(running: [KnownClient], candidates: [ClientCandidate], tunInterface: String? = nil,
                               systemProxyPorts: Set<Int> = [], fetch: Fetch) -> ClientExamination {
        var answers: [(state: ClientState, core: ClientCore, candidate: ClientCandidate, proxyPorts: Set<Int>)] = []
        var locked = false
        for candidate in candidates {
            let answer = ask(candidate.endpoint, fetch: fetch)
            switch answer.reading {
            case .answered(let state, let core): answers.append((state, core, candidate, answer.proxyPorts))
            case .locked: locked = true
            case .notUnderstood, .unreachable: continue
            }
        }
        if let tunnel = tunInterface, EnvironmentParse.path(ofInterface: tunnel) == .tunnel {
            // Whether the system proxy points at the core that listens on these ports: whatever
            // its TUN, the apps that follow the proxy send their connections there.
            func proxied(_ ports: Set<Int>) -> Bool { !ports.isDisjoint(with: systemProxyPorts) }
            let proxying = answers.filter { $0.state.tunEnabled == false && proxied($0.proxyPorts) }
            if let taken = proxying.first(where: { !$0.state.sendsEverythingThroughANode }) ?? proxying.first {
                // Believing none of them because they disagree would leave no client reason at
                // all, although clientTunOff is true of each. The one taken is the first that
                // says this state, so it is also the interface that is believed.
                answers = proxying.filter { $0.state == taken.state }
            } else {
                // Every trusted socket is tried and every core of this user asked, so a core the
                // user started by hand or one an old client left running answers too. Believed
                // while another client's tunnel carries the traffic, its rule mode and TUN off
                // would keep the apps frozen for good (field review VC-6): with its TUN off, or
                // on under another name, and no system proxy pointing at it, nothing reaches it.
                // A default route that is not a tunnel sets nothing aside: a client with its TUN
                // off may be carrying traffic through the system proxy.
                let carrying = answers.filter { mayCarry($0.state, through: tunnel) }
                if !carrying.isEmpty {
                    answers = carrying
                    let naming = answers.filter { $0.state.tunDevice == tunnel }
                    if !naming.isEmpty { answers = naming }
                } else {
                    // Nobody may carry the tunnel's traffic. A core the system proxy points at
                    // with its TUN on under another name stands then, and only then: beside an
                    // answer that may carry the tunnel it would differ from it in every case
                    // (its TUN is on, a Surge or a sing-box does not say), and two answers that
                    // disagree are no client reason at all. Several such cores that disagree are
                    // settled as the TUN-off ones above.
                    let kept = answers.filter { proxied($0.proxyPorts) }
                    let taken = kept.first(where: { !$0.state.sendsEverythingThroughANode }) ?? kept.first
                    answers = kept.filter { $0.state == taken?.state }
                }
            }
        }
        let ids = running.map(\.id)
        guard let first = answers.first else {
            return ClientExamination(observation: ClientObservation(running: ids, status: locked ? .locked : .noInterface), believed: nil)
        }
        guard answers.allSatisfy({ $0.state == first.state }) else {
            return ClientExamination(observation: ClientObservation(running: ids, status: .conflicting), believed: nil)
        }
        let owner = answers.compactMap(\.candidate.clientID).first
        let status = ClientObservation.Status.read(first.state, core: first.core, clientID: owner, source: first.candidate.source)
        return ClientExamination(observation: ClientObservation(running: ids, status: status), believed: first.candidate)
    }

    /// Whether a client that says `state` may be the one whose tunnel carries traffic that leaves
    /// by `tunnel`: not with its TUN off (even when it names that tunnel: mihomo repeats its
    /// settings while its TUN is not running), nor with a TUN of another name. One that does not
    /// say may be: sing-box never does, and Surge's answer has no TUN in it. A core that carries
    /// none of the tunnel's traffic still speaks for the apps that follow the system proxy when
    /// that points at it: always with its TUN off, and with a TUN of another name only when no
    /// answer may carry the tunnel (`examine`).
    static func mayCarry(_ state: ClientState, through tunnel: String) -> Bool {
        if state.tunEnabled == false { return false }
        if let device = state.tunDevice, device != tunnel { return false }
        return true
    }

    // MARK: The evidence of an echo

    /// The connections and proxies of the interface that was believed (`ClientExamination.believed`),
    /// for the evidence of an echo. No other interface is asked: a core that was set aside does
    /// not list the echo, or lists it with a verdict of its own, and neither says where the
    /// client that was read sent it. `nil` when nothing was read, when the client is Surge (its
    /// interface has no such list), and when the interface does not answer.
    public static func connections(of believed: ClientCandidate?, fetch: Fetch)
        -> (connections: [ClientConnection], proxies: [String: ClientProxy])? {
        guard let endpoint = believed?.endpoint, endpoint.dialect == .clash else { return nil }
        func get(_ path: ClientAPI.Path) -> Data? {
            guard case .success(let answer) = fetch(endpoint.address, path.rawValue, endpoint.headers), answer.status == 200 else { return nil }
            return answer.body
        }
        guard let connections = get(.connections).flatMap(ClientAPI.decodeConnections),
              let proxies = get(.proxies).flatMap(ClientAPI.decodeProxies) else { return nil }
        return (connections, proxies)
    }

    // MARK: The system proxy

    /// The ports on this Mac the system proxy sends connections to: those of its entries that
    /// name a loopback address, and those an auto-configuration script names (`script` is its
    /// text, when it is served on this Mac and could be read: `localScript`). An entry on
    /// another machine is no core of this Mac's.
    public static func systemProxyPorts(entries: [EnvironmentParse.ProxyEntry], script: String? = nil) -> Set<Int> {
        var ports = Set(entries.filter { EnvironmentParse.isLoopback($0.host.trimmingCharacters(in: .whitespaces)) }.map(\.port))
        if let script = script { ports.formUnion(scriptPorts(script)) }
        return ports.filter { (1...65_535).contains($0) }
    }

    /// Where an auto-configuration script is served, when that is on this Mac: plain HTTP on a
    /// loopback address with a port ("http://127.0.0.1:33331/commands/pac", as Clash Verge Rev
    /// sets it). `nil` for a script anywhere else: it is never fetched, and a script from the
    /// network is taken to name the network's proxies.
    public static func localScript(url: String) -> (address: LocalAddress, path: String)? {
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased().hasPrefix("http://") else { return nil }
        let rest = text.dropFirst("http://".count)
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        guard let address = LocalAddress(controller: String(rest[..<slash])) else { return nil }
        var path = String(rest[slash...])
        if let fragment = path.firstIndex(of: "#") { path = String(path[..<fragment]) }
        if path.isEmpty { path = "/" }
        // The path goes into the request line as it is.
        guard path.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else { return nil }
        return (address, path)
    }

    /// The loopback ports an auto-configuration script names as proxies: every "PROXY host:port"
    /// (or SOCKS, SOCKS4, SOCKS5, HTTP, HTTPS) written out in its text, whichever branch of the
    /// script returns it. That may be more than the script uses at one moment, which errs on the
    /// side of keeping a core that may be the proxy. A script that puts an address together from
    /// parts is not understood.
    static func scriptPorts(_ script: String) -> Set<Int> {
        let kinds: Set<String> = ["PROXY", "SOCKS", "SOCKS4", "SOCKS5", "HTTP", "HTTPS"]
        var ports: Set<Int> = []
        for piece in script.split(whereSeparator: { $0 == ";" || $0 == "\"" || $0 == "'" || $0 == "`" || $0.isNewline }) {
            let words = piece.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard words.count == 2, kinds.contains(words[0].uppercased()),
                  case .tcp(_, let port)? = LocalAddress(controller: String(words[1])) else { continue }
            ports.insert(port)
        }
        return ports
    }
}
