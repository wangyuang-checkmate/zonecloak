import Foundation

// Asking the control interfaces discovery found what the client is doing. Pure apart from the
// injected `fetch`, so every outcome runs in tests; the macOS layer passes `LocalHTTP.get`.

/// What one control interface said.
public enum ClientReading: Equatable, Sendable {
    /// It answered: what the client is doing, and which program answered.
    case answered(ClientState, core: ClientCore)
    /// It is there but refused: it needs a secret ZoneCloak could not read (or read wrong).
    case locked
    /// Something answered, but not a control interface ZoneCloak understands.
    case notUnderstood
    /// Nothing answered.
    case unreachable
}

/// What ZoneCloak knows about the user's VPN client.
public struct ClientObservation: Equatable, Sendable {
    /// The clients that are running, by catalogue id.
    public var running: [String]
    public var status: Status

    public enum Status: Equatable, Sendable {
        /// No control interface was found (none of the running clients has one, or it is off).
        case noInterface
        /// One was found but it wants a secret that could not be read.
        case locked
        /// Read from a control interface: which client (when known), how it was found, and what
        /// it says.
        case read(ClientState, core: ClientCore, clientID: String?, source: DiscoverySource)
        /// Several answered and disagree: none of them is believed.
        case conflicting
    }

    public init(running: [String], status: Status) {
        self.running = running
        self.status = status
    }
}

public enum ClientProbe {
    public typealias Fetch = (_ address: LocalAddress, _ path: String, _ headers: [String: String])
        -> Result<LocalHTTP.Response, LocalHTTP.Failure>

    /// Reads one control interface: who answers, then mode and TUN, then the node.
    public static func read(_ endpoint: ClientEndpoint, fetch: Fetch) -> ClientReading {
        func get(_ path: ClientAPI.Path) -> Result<LocalHTTP.Response, LocalHTTP.Failure> {
            fetch(endpoint.address, path.rawValue, endpoint.headers)
        }
        func refused(_ response: LocalHTTP.Response) -> Bool { response.status == 401 || response.status == 403 }

        switch endpoint.dialect {
        case .surge:
            switch get(.surgeOutbound) {
            case .failure: return .unreachable
            case .success(let response):
                if refused(response) { return .locked }
                guard response.status == 200, let mode = ClientAPI.decodeSurgeOutbound(response.body) else { return .notUnderstood }
                return .answered(ClientState(mode: mode, tunEnabled: nil, globalNode: nil), core: .surge)
            }
        case .clash:
            let core: ClientCore
            switch get(.version) {
            case .failure: return .unreachable
            case .success(let response):
                if refused(response) { return .locked }
                guard response.status == 200, let found = ClientAPI.decodeVersion(response.body) else { return .notUnderstood }
                core = found
            }
            guard case .success(let configs) = get(.configs), configs.status == 200 else { return .notUnderstood }
            var proxies: Data?
            if case .success(let answer) = get(.proxies), answer.status == 200 { proxies = answer.body }
            guard let state = ClientAPI.state(configs: configs.body, proxies: proxies) else { return .notUnderstood }
            return .answered(state, core: core)
        }
    }

    /// Tries every candidate and puts the answers together. Interfaces that answered with the
    /// same mode, TUN state and node count as one client seen twice (its socket and its port);
    /// answers that disagree are not believed. `tunInterface` is the interface the default
    /// route leaves by: when it is known, an answer naming another TUN interface is not this
    /// Mac's VPN.
    public static func observe(running: [KnownClient], candidates: [ClientCandidate], tunInterface: String? = nil,
                               fetch: Fetch) -> ClientObservation {
        var answers: [(state: ClientState, core: ClientCore, candidate: ClientCandidate)] = []
        var locked = false
        for candidate in candidates {
            switch read(candidate.endpoint, fetch: fetch) {
            case .answered(let state, let core): answers.append((state, core, candidate))
            case .locked: locked = true
            case .notUnderstood, .unreachable: continue
            }
        }
        if let tunInterface = tunInterface {
            let carrying = answers.filter { $0.state.tunDevice == tunInterface }
            if !carrying.isEmpty { answers = carrying }
        }
        let ids = running.map(\.id)
        guard let first = answers.first else {
            return ClientObservation(running: ids, status: locked ? .locked : .noInterface)
        }
        guard answers.allSatisfy({ $0.state == first.state }) else {
            return ClientObservation(running: ids, status: .conflicting)
        }
        let owner = answers.compactMap(\.candidate.clientID).first
        return ClientObservation(running: ids, status: .read(first.state, core: first.core, clientID: owner,
                                                             source: first.candidate.source))
    }
}
