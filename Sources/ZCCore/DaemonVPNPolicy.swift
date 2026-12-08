import Foundation

// A VPN with its own daemon, on the helper's side (0.4.0): what root sees for itself, and the two
// rules that go by it.
//
// The DNS rule. The daemon answers DNS on an address of this Mac and forwards the queries into its
// tunnel; its answers are real addresses, so the fake-IP probe that settles the question for a
// Clash-type client can never pass. For this kind the helper goes by what it reads as root:
// - every DNS server the system uses is on this Mac, and every socket that can take those queries
//   belongs to root's daemon, running from the catalogued bundle where only root can have
//   installed it (`ClientIdentity.resolverOwnerIsDaemonVPN`); and
// - the default route goes through a tunnel: a daemon that is not connected forwards nothing
//   into a tunnel, whoever owns port 53 (it keeps answering on its loopback address while
//   disconnected and while it blocks all traffic, measured); and
// - the agent, when it read the daemon's state, does not report its tunnel down.
// Then DNS counts as going through the VPN, without the probe. Nothing changes for any other
// client: without such a daemon behind port 53 the rule of 0.3.1 decides as before
// (`HelperLoop.resolverIsClient`).
//
// The evidence rule. An exit in the Mac's own zone is taken only when something shows that the
// check went through the VPN (`HelperPolicy.consider`). For a Clash-type client that is its list
// of connections; this kind has none, but its daemon measures its own exit address. The agent
// says so when that address is the one its echo saw (`ExitProposalSubmission.Evidence.daemonExit`).
// The agent's word alone is not taken: the helper wants to see, itself, root's daemon running
// from the catalogued place and the default route in a tunnel (`vouchesForExit`). What the agent
// read from the tool it ran as the user is still the agent's word; what it is worth is that the
// address equals one a third party echoed, while root's daemon holds the route.
//
// Nothing here prints an address, a path or a name.

/// What the helper read as root about the VPNs with their own daemon.
public struct DaemonVPNHelperFacts: Equatable, Sendable {
    /// A root process runs the catalogued daemon from where only root can have installed it
    /// (`ClientIdentity.isDaemonVPNCode`).
    public var daemonRuns: Bool
    /// `ClientIdentity.resolverOwnerIsDaemonVPN`: `nil` when no DNS server is on this Mac.
    public var resolverOwnerIsDaemon: Bool?

    public init(daemonRuns: Bool, resolverOwnerIsDaemon: Bool?) {
        self.daemonRuns = daemonRuns
        self.resolverOwnerIsDaemon = resolverOwnerIsDaemon
    }

    /// From the process table, the system's DNS servers and the sockets on port 53, as the helper
    /// reads them. `stat` reads one path without following a final link (lstat).
    public init(table: [ProcessEntry], resolvers: [String], listeners: [ResolverListener], stat: (String) -> FileOwnership?) {
        // One answer per path: the table lists many processes and few of them are candidates.
        var checked: [String: Bool] = [:]
        daemonRuns = table.contains { entry in
            guard entry.uid == 0, let path = entry.executablePath else { return false }
            if let known = checked[path] { return known }
            let verdict = ClientIdentity.isDaemonVPNCode(executable: path, stat: stat)
            checked[path] = verdict
            return verdict
        }
        resolverOwnerIsDaemon = ClientIdentity.resolverOwnerIsDaemonVPN(resolvers: resolvers, listeners: listeners)
    }
}

public enum DaemonVPNPolicy {
    /// The conditions that say the route to the internet is no tunnel, or cannot be told. One of
    /// them holds whenever it is none (`EnvironmentCheck.conditions`).
    static let routeIsNoTunnel: Set<LeakCondition> = [.offline, .noTunnel, .proxyOnly, .proxyNotListening, .automaticProxy, .routeUnknown]

    /// Whether the default route goes through a tunnel, by the conditions the helper read itself.
    public static func tunnelCarriesRoute(_ conditions: Set<LeakCondition>) -> Bool {
        conditions.isDisjoint(with: routeIsNoTunnel)
    }

    /// The DNS rule (see the top of this file). The daemon holds its port 53 on this Mac also while
    /// disconnected, and in the error state the system resolver points at it while it blocks
    /// everything (measured): who answers says nothing about the tunnel being up. So the rule wants
    /// root's daemon running, the default route in a tunnel, and, when the agent read the client
    /// (`client`, from its last report), no word from it that the tunnel is down: `tunEnabled ==
    /// false` is what the agent reports for this kind in every state but connected
    /// (`DaemonVPNProbe.status`). The agent's word can only take the rule back, never make it pass:
    /// the route the helper reads may be another VPN's tunnel.
    public static func dnsGoesThroughDaemon(_ facts: DaemonVPNHelperFacts?, conditions: Set<LeakCondition>,
                                            client: ClientSummary? = nil) -> Bool {
        guard let facts = facts else { return false }
        if let client = client, client.status == .read, client.tunEnabled == false { return false }
        return facts.daemonRuns && facts.resolverOwnerIsDaemon == true && tunnelCarriesRoute(conditions)
    }

    /// Whether the helper's own facts stand behind an exit the agent says the daemon reported
    /// (see the top of this file). Never without an environment reading: a route nobody read is
    /// no tunnel.
    public static func vouchesForExit(_ facts: DaemonVPNHelperFacts?, environment: HelperEnvironment?) -> Bool {
        guard let facts = facts, let environment = environment else { return false }
        return facts.daemonRuns && tunnelCarriesRoute(environment.conditions)
    }
}

extension EnvironmentParse {
    /// Where queries to one DNS server leave. A server on this Mac is `.local` whatever interface
    /// the system binds its resolver to: a query to 127.0.0.0/8 or ::1 never leaves the machine,
    /// so the binding says nothing about it (0.3.1 read "bound to Wi-Fi" and judged the server to
    /// be outside the tunnel). Where the program behind it sends the query next is what the owner
    /// check and the probe decide. For any other server: the interface the resolver is bound to,
    /// when it is bound, else the route to the server (`route` is asked only then).
    public static func dnsPath(server: String, boundInterface: EnvironmentFacts.Path?, route: () -> EnvironmentFacts.Path) -> EnvironmentFacts.Path {
        let bare = server.split(separator: "%", maxSplits: 1).first.map(String.init) ?? server
        if isLoopback(bare) { return .local }
        return boundInterface ?? route()
    }
}
