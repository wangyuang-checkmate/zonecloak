import XCTest
@testable import ZCCore

/// Which core speaks for this Mac's traffic while the default route is a tunnel, for two defects
/// the review of 0.3.1 found. A core with its TUN off was set aside as a stray even when the
/// system proxy pointed at it: the user's client in proxy mode beside another VPN, whose TUN-off
/// answer 0.3.0 kept the apps frozen on (BRANCH-CLIENTS-1). And the evidence of an echo was asked
/// of whichever core answered first, not of the one that was believed (BRANCH-CLIENTS-2).
///
/// The second round found two ways that rule still let the apps run: a core the system proxy
/// points at was set aside when its TUN was on under another name than the route's tunnel, and
/// two such cores with their TUN off that disagreed were believed in nothing.
final class ClientSystemProxyTests: XCTestCase {
    // MARK: Made-up interfaces

    private func ok(_ json: String) -> LocalHTTP.Response { LocalHTTP.Response(status: 200, body: Data(json.utf8)) }

    /// Answers by address and path: nobody listens at another address, another path is a 404.
    private func answers(_ table: [LocalAddress: [String: LocalHTTP.Response]],
                         asked: ((LocalAddress, String, [String: String]) -> Void)? = nil) -> ClientProbe.Fetch {
        return { address, path, headers in
            asked?(address, path, headers)
            guard let byPath = table[address] else { return .failure(.nobodyListens) }
            return byPath[path].map { .success($0) } ?? .success(LocalHTTP.Response(status: 404))
        }
    }

    private let mihomoVersion = #"{"meta":true,"version":"v1.19.34"}"#
    private let singboxVersion = #"{"version":"sing-box 1.14.6","premium":true,"meta":true}"#
    private let mihomoProxies = #"{"proxies":{"GLOBAL":{"type":"Selector","now":"Node A"},"Node A":{"type":"Trojan"},"DIRECT":{"type":"Direct"}}}"#
    private let singboxProxies = #"""
    {"proxies":{"GLOBAL":{"type":"Fallback","name":"GLOBAL","all":["select"],"now":"select"},
    "select":{"type":"Selector","name":"select","now":"node-a","all":["node-a"]},"node-a":{"type":"Trojan","name":"node-a"}}}
    """#

    /// mihomo's /configs as 1.19.34 sends the fields used here: the ports of its listeners, the
    /// mode, and its TUN settings, which it repeats while the TUN is not running.
    private func configs(mode: String = "rule", tun: Bool = false, device: String? = "utun1024", http: Int = 0, socks: Int = 0,
                         mixed: Int = 0, redir: Int = 0, tproxy: Int = 0) -> String {
        let named = device.map { #","device":"\#($0)""# } ?? ""
        return #"{"port":\#(http),"socks-port":\#(socks),"redir-port":\#(redir),"tproxy-port":\#(tproxy),"mixed-port":\#(mixed),"#
            + #""mode":"\#(mode)","tun":{"enable":\#(tun)\#(named)}}"#
    }

    private func mihomo(_ configs: String, connections: String? = nil) -> [String: LocalHTTP.Response] {
        var table = ["/version": ok(mihomoVersion), "/configs": ok(configs), "/proxies": ok(mihomoProxies)]
        if let connections = connections { table["/connections"] = ok(connections) }
        return table
    }

    private func singbox(_ configs: String, connections: String? = nil) -> [String: LocalHTTP.Response] {
        var table = ["/version": ok(singboxVersion), "/configs": ok(configs), "/proxies": ok(singboxProxies)]
        if let connections = connections { table["/connections"] = ok(connections) }
        return table
    }

    /// Clash Verge Rev's core: its socket, and the controller port its settings file names.
    private let vergeSocket = LocalAddress.unix(path: "/var/run/clash-verge-service/users/501/verge-mihomo.sock")
    private let vergePort = LocalAddress.tcp(host: "127.0.0.1", port: 9097)
    /// A mihomo started by hand, found through its command line.
    private let strayPort = LocalAddress.tcp(host: "127.0.0.1", port: 9090)
    private let hiddifyPort = LocalAddress.tcp(host: "127.0.0.1", port: 16756)
    private let surgePort = LocalAddress.tcp(host: "127.0.0.1", port: 6170)
    private let clashxSocket = LocalAddress.unix(path: "/tmp/clashx_meta_ab12c.sock")

    private var verge: ClientCandidate {
        ClientCandidate(endpoint: ClientEndpoint(address: vergeSocket, dialect: .clash), clientID: "clash-verge-rev", source: .socket)
    }
    private var vergeByPort: ClientCandidate {
        ClientCandidate(endpoint: ClientEndpoint(address: vergePort, dialect: .clash, secret: "s3cret"), clientID: "clash-verge-rev",
                        source: .settingsFile)
    }
    private var stray: ClientCandidate {
        ClientCandidate(endpoint: ClientEndpoint(address: strayPort, dialect: .clash), clientID: nil, source: .commandLine)
    }
    private var hiddify: ClientCandidate {
        ClientCandidate(endpoint: ClientEndpoint(address: hiddifyPort, dialect: .clash, secret: "rnd16"), clientID: "hiddify",
                        source: .settingsFile)
    }
    private var surge: ClientCandidate {
        ClientCandidate(endpoint: ClientEndpoint(address: surgePort, dialect: .surge, secret: "k"), clientID: "surge", source: .settingsFile)
    }
    private var clashx: ClientCandidate {
        ClientCandidate(endpoint: ClientEndpoint(address: clashxSocket, dialect: .clash), clientID: "clashx-meta", source: .socket)
    }

    /// The client reasons of the lock, as the agent holds the observation and as the helper reads
    /// it back from the agent's summary.
    private func clientReasons(_ observation: ClientObservation, file: StaticString = #filePath, line: UInt = #line) -> [LockReason] {
        func reasons(_ client: ClientObservation) -> [LockReason] {
            let inputs = LockInputs(conditions: [], dnsPaths: [.tunnel], localResolverIsClient: nil, client: client,
                                    exit: .unconfirmed, systemZone: nil, acceptedZone: nil, automaticZone: false,
                                    locationServices: false, agentHeartbeatAge: 1, agentRegistered: true, power: .awake,
                                    transition: false, enabled: true, now: 1_000_000)
            return LockPolicy.reasons(inputs, limits: LockLimits()).filter { $0.kind == .client }
        }
        let held = reasons(observation)
        XCTAssertEqual(reasons(ClientObservation(summary: ClientSummary(observation, nodeEpoch: 0))), held,
                       "the helper reads the agent's summary the same way", file: file, line: line)
        return held
    }

    // MARK: The client in proxy mode beside another VPN (BRANCH-CLIENTS-1)

    /// Another VPN that is no proxy client holds the default route: the built-in IKEv2, WireGuard,
    /// a company's tunnel. The user's client runs beside it with its TUN off, as the system proxy.
    private let otherVPNs = ["ipsec0", "wg0", "utun4"]

    func testTheClientAsSystemProxyBesideAnotherVPNKeepsTheAppsFrozen() {
        let fetch = answers([vergeSocket: mihomo(configs(mixed: 7897))])
        let said = ClientState(mode: .rule, tunEnabled: false, tunDevice: "utun1024", globalNode: "Node A")
        for route in otherVPNs {
            let found = ClientProbe.examine(running: [], candidates: [verge], tunInterface: route, systemProxyPorts: [7897], fetch: fetch)
            XCTAssertEqual(found.observation.status, .read(said, core: .mihomo, clientID: "clash-verge-rev", source: .socket), route)
            XCTAssertEqual(found.believed, verge, route)
            XCTAssertEqual(clientReasons(found.observation), [.clientNotGlobal, .clientTunOff],
                           "\(route): apps that follow the proxy and apps that do not leave by different exits")
            XCTAssertFalse(ExitFollow.requestsAllowed(pathClear: true, client: found.observation), route)
            XCTAssertEqual(ClientProbe.observe(running: [], candidates: [verge], tunInterface: route, systemProxyPorts: [7897],
                                               fetch: fetch), found.observation, route)
        }
    }

    func testInGlobalModeItsTUNBeingOffStillStands() {
        let fetch = answers([vergeSocket: mihomo(configs(mode: "global", mixed: 7897))])
        for route in otherVPNs {
            let seen = ClientProbe.observe(running: [], candidates: [verge], tunInterface: route, systemProxyPorts: [7897], fetch: fetch)
            XCTAssertEqual(clientReasons(seen), [.clientTunOff], route)
        }
    }

    func testEveryPortTheCoreProxiesOnCounts() {
        let said = ClientState(mode: .rule, tunEnabled: false, tunDevice: "utun1024", globalNode: "Node A")
        for kept in [configs(http: 7890), configs(socks: 7890), configs(mixed: 7890), configs(http: 1080, socks: 7890, mixed: 1081)] {
            let seen = ClientProbe.observe(running: [], candidates: [stray], tunInterface: "ipsec0", systemProxyPorts: [7890],
                                           fetch: answers([strayPort: mihomo(kept)]))
            XCTAssertEqual(seen.status, .read(said, core: .mihomo, clientID: nil, source: .commandLine), kept)
        }
        // A transparent port takes no system proxy's connections, and another port is another program's.
        for dropped in [configs(redir: 7890), configs(tproxy: 7890), configs(mixed: 7891), configs()] {
            let seen = ClientProbe.observe(running: [], candidates: [stray], tunInterface: "ipsec0", systemProxyPorts: [7890],
                                           fetch: answers([strayPort: mihomo(dropped)]))
            XCTAssertEqual(seen.status, .noInterface, dropped)
        }
        // A listener the core does not have is port 0: no system proxy entry points there.
        XCTAssertEqual(ClientProbe.observe(running: [], candidates: [stray], tunInterface: "ipsec0", systemProxyPorts: [0],
                                           fetch: answers([strayPort: mihomo(configs())])).status, .noInterface)
    }

    func testAStrayCoreTheSystemProxyDoesNotPointAtIsStillSetAside() {
        // Field review VC-6: Hiddify's tunnel carries the traffic; a mihomo started by hand
        // listens on its usual ports with its TUN off, and nothing is sent to it.
        let hiddifyConfigs = #"{"mode":"Rule","mode-list":["Rule"],"tun":null}"#
        let fetch = answers([hiddifyPort: singbox(hiddifyConfigs), strayPort: mihomo(configs(device: nil, http: 7890, socks: 7891))])
        // No system proxy (or one on another machine, which gives no port), and Hiddify's own.
        for proxyPorts in [[], [12334], [8080, 12334]] as [Set<Int>] {
            let found = ClientProbe.examine(running: [], candidates: [hiddify, stray], tunInterface: "utun5",
                                            systemProxyPorts: proxyPorts, fetch: fetch)
            XCTAssertEqual(found.observation.status, .noInterface, "\(proxyPorts)")
            XCTAssertNil(found.believed, "\(proxyPorts)")
            XCTAssertEqual(clientReasons(found.observation), [], "\(proxyPorts)")
            XCTAssertTrue(ExitFollow.requestsAllowed(pathClear: true, client: found.observation), "\(proxyPorts)")
        }
    }

    func testTheProxyingCoreGoesBeforeTheTunnelsOwnClient() {
        // ClashX Meta's tunnel holds the route in global mode; the system proxy still points at
        // Clash Verge Rev's core, whose TUN is off. Apps that follow the proxy leave through the
        // second core's node, the rest through the first one's.
        let tunnel = configs(mode: "global", tun: true, device: "utun5", mixed: 7890)
        let fetch = answers([clashxSocket: mihomo(tunnel), vergeSocket: mihomo(configs(mode: "global", mixed: 7897))])
        let found = ClientProbe.examine(running: [], candidates: [clashx, verge], tunInterface: "utun5", systemProxyPorts: [7897],
                                        fetch: fetch)
        XCTAssertEqual(found.observation.status,
                       .read(ClientState(mode: .global, tunEnabled: false, tunDevice: "utun1024", globalNode: "Node A"), core: .mihomo,
                             clientID: "clash-verge-rev", source: .socket))
        XCTAssertEqual(found.believed, verge, "the exit check goes through the system proxy: its list holds the echo")
        XCTAssertEqual(clientReasons(found.observation), [.clientTunOff])

        // With the system proxy off, or pointing at the tunnel's own client, the second core is a
        // stray again and the tunnel's client is read.
        for proxyPorts in [[], [7890]] as [Set<Int>] {
            let found = ClientProbe.examine(running: [], candidates: [clashx, verge], tunInterface: "utun5",
                                            systemProxyPorts: proxyPorts, fetch: fetch)
            XCTAssertEqual(found.observation.status,
                           .read(ClientState(mode: .global, tunEnabled: true, tunDevice: "utun5", globalNode: "Node A"), core: .mihomo,
                                 clientID: "clashx-meta", source: .socket), "\(proxyPorts)")
            XCTAssertEqual(found.believed, clashx, "\(proxyPorts)")
            XCTAssertEqual(clientReasons(found.observation), [], "\(proxyPorts)")
        }
    }

    func testTheProxyingCoreGoesBeforeAClientThatDoesNotSayItsTUN() {
        // Surge's answer has no TUN in it, a sing-box never says: either may hold the tunnel, and
        // either way the core the system proxy points at has its TUN off.
        let switchable = #"{"mode":"Rule","mode-list":["Rule","Global","Direct"],"tun":null}"#
        let fetch = answers([surgePort: ["/v1/outbound": ok(#"{"mode":"proxy"}"#)], hiddifyPort: singbox(switchable),
                             vergeSocket: mihomo(configs(mode: "global", mixed: 7897))])
        for others in [[surge], [hiddify], [surge, hiddify]] {
            let found = ClientProbe.examine(running: [], candidates: others + [verge], tunInterface: "utun5", systemProxyPorts: [7897],
                                            fetch: fetch)
            XCTAssertEqual(found.believed, verge)
            XCTAssertEqual(clientReasons(found.observation), [.clientTunOff])
        }
    }

    func testACoreWhoseOwnTunnelHoldsTheRouteIsReadWhateverTheSystemProxySays() {
        // The usual case: the client is the system proxy and its own tunnel holds the route.
        let own = answers([vergeSocket: mihomo(configs(mode: "global", tun: true, device: "utun5", mixed: 7897))])
        let read = ClientObservation.Status.read(ClientState(mode: .global, tunEnabled: true, tunDevice: "utun5", globalNode: "Node A"),
                                                 core: .mihomo, clientID: "clash-verge-rev", source: .socket)
        for proxyPorts in [[], [7897]] as [Set<Int>] {
            XCTAssertEqual(ClientProbe.observe(running: [], candidates: [verge], tunInterface: "utun5", systemProxyPorts: proxyPorts,
                                               fetch: own).status, read, "\(proxyPorts)")
        }
    }

    // MARK: The system proxy's core with its TUN on under another name (second round)

    private let endsDirect = #"{"proxies":{"GLOBAL":{"type":"Selector","now":"DIRECT"},"Node A":{"type":"Trojan"},"DIRECT":{"type":"Direct"}}}"#

    func testTheSystemProxysCoreIsKeptWhenItsTUNIsOnUnderAnotherName() {
        // mihomo in rule mode with its TUN on utun1024 and its mixed port as the system proxy; a
        // company's VPN came up afterwards and took the routes. Apps that follow the proxy leave
        // by the core's rules, the rest by the company's tunnel: 0.3.0 said clientNotGlobal here.
        let fetch = answers([vergeSocket: mihomo(configs(tun: true, mixed: 7897))])
        let said = ClientState(mode: .rule, tunEnabled: true, tunDevice: "utun1024", globalNode: "Node A")
        for route in otherVPNs {
            let found = ClientProbe.examine(running: [], candidates: [verge], tunInterface: route, systemProxyPorts: [7897], fetch: fetch)
            XCTAssertEqual(found.observation.status, .read(said, core: .mihomo, clientID: "clash-verge-rev", source: .socket), route)
            XCTAssertEqual(found.believed, verge, route)
            XCTAssertEqual(clientReasons(found.observation), [.clientNotGlobal], "\(route): its TUN is on, so only its mode is a reason")
            XCTAssertFalse(ExitFollow.requestsAllowed(pathClear: true, client: found.observation), route)
        }
    }

    func testEveryModeThatIsNotGlobalThroughANodeStandsForSuchACore() {
        var direct = mihomo(configs(mode: "global", tun: true, mixed: 7897))
        direct["/proxies"] = ok(endsDirect)
        let tables = [mihomo(configs(mode: "direct", tun: true, mixed: 7897)), mihomo(configs(mode: "script", tun: true, mixed: 7897)), direct]
        for table in tables {
            let seen = ClientProbe.observe(running: [], candidates: [verge], tunInterface: "utun4", systemProxyPorts: [7897],
                                           fetch: answers([vergeSocket: table]))
            XCTAssertEqual(clientReasons(seen), [.clientNotGlobal])
            XCTAssertFalse(ExitFollow.requestsAllowed(pathClear: true, client: seen))
        }
    }

    func testInGlobalModeThroughANodeSuchACoreGivesNoReason() {
        // As before the change, when it was set aside: everything that reaches it goes through a
        // node, and whether that node and the other tunnel agree is for the exit checks to find.
        let fetch = answers([vergeSocket: mihomo(configs(mode: "global", tun: true, mixed: 7897))])
        let found = ClientProbe.examine(running: [], candidates: [verge], tunInterface: "utun4", systemProxyPorts: [7897], fetch: fetch)
        XCTAssertEqual(found.observation.status,
                       .read(ClientState(mode: .global, tunEnabled: true, tunDevice: "utun1024", globalNode: "Node A"), core: .mihomo,
                             clientID: "clash-verge-rev", source: .socket))
        XCTAssertEqual(clientReasons(found.observation), [])
        XCTAssertTrue(ExitFollow.requestsAllowed(pathClear: true, client: found.observation))
    }

    func testACoreWithItsTUNOnUnderAnotherNameIsSetAsideUnlessTheSystemProxyPointsAtIt() {
        // No system proxy, one on another port, and a core that takes no proxy connections at all:
        // nothing reaches it, and it is the stray of field review VC-6.
        let listening = answers([vergeSocket: mihomo(configs(tun: true, mixed: 7897))])
        for proxyPorts in [[], [7890], [0]] as [Set<Int>] {
            XCTAssertEqual(ClientProbe.observe(running: [], candidates: [verge], tunInterface: "utun4", systemProxyPorts: proxyPorts,
                                               fetch: listening).status, .noInterface, "\(proxyPorts)")
        }
        for deaf in [configs(tun: true), configs(tun: true, redir: 7897), configs(tun: true, tproxy: 7897)] {
            XCTAssertEqual(ClientProbe.observe(running: [], candidates: [verge], tunInterface: "utun4", systemProxyPorts: [7897],
                                               fetch: answers([vergeSocket: mihomo(deaf)])).status, .noInterface, deaf)
        }
    }

    func testSuchACoreDoesNotGoBeforeAnotherAnswer() {
        let kept = mihomo(configs(tun: true, mixed: 7897))
        // A core that names the route's tunnel goes before it, as before every answer that does not.
        let naming = answers([clashxSocket: mihomo(configs(mode: "global", tun: true, device: "utun5", mixed: 7890)), vergeSocket: kept])
        for candidates in [[clashx, verge], [verge, clashx]] {
            let found = ClientProbe.examine(running: [], candidates: candidates, tunInterface: "utun5", systemProxyPorts: [7897],
                                            fetch: naming)
            XCTAssertEqual(found.believed, clashx)
            XCTAssertEqual(clientReasons(found.observation), [])
        }
        // Beside a client that does not say its TUN (Surge, sing-box) the one that may carry the
        // tunnel is read, in whatever mode: the kept core has no say, and does not turn the two
        // into answers that disagree (which would leave no client reason at all).
        let surgeGlobal = answers([surgePort: ["/v1/outbound": ok(#"{"mode":"proxy"}"#)], vergeSocket: kept])
        let surgeRule = answers([surgePort: ["/v1/outbound": ok(#"{"mode":"rule"}"#)], vergeSocket: kept])
        let keptGlobal = answers([surgePort: ["/v1/outbound": ok(#"{"mode":"rule"}"#)],
                                  vergeSocket: mihomo(configs(mode: "global", tun: true, mixed: 7897))])
        for candidates in [[surge, verge], [verge, surge]] {
            var found = ClientProbe.examine(running: [], candidates: candidates, tunInterface: "utun5", systemProxyPorts: [7897],
                                            fetch: surgeGlobal)
            XCTAssertEqual(found.believed, surge)
            XCTAssertEqual(clientReasons(found.observation), [])
            found = ClientProbe.examine(running: [], candidates: candidates, tunInterface: "utun5", systemProxyPorts: [7897],
                                        fetch: surgeRule)
            XCTAssertEqual(found.believed, surge)
            XCTAssertEqual(clientReasons(found.observation), [.clientNotGlobal], "the carrier's rule mode still holds the apps")
            found = ClientProbe.examine(running: [], candidates: candidates, tunInterface: "utun5", systemProxyPorts: [7897],
                                        fetch: keptGlobal)
            XCTAssertEqual(found.believed, surge)
            XCTAssertEqual(clientReasons(found.observation), [.clientNotGlobal], "whatever the kept core's mode")
        }
        // Two kept cores that disagree (the HTTP entries at one, the SOCKS entry at another, each
        // with its TUN on under a name that is not the route's): one is taken, the one in rule
        // mode first, as for two with their TUN off.
        let two = answers([vergeSocket: mihomo(configs(mode: "global", tun: true, mixed: 7897)),
                           strayPort: mihomo(configs(mode: "rule", tun: true, device: "utun1024", socks: 7891))])
        for candidates in [[stray, verge], [verge, stray]] {
            let found = ClientProbe.examine(running: [], candidates: candidates, tunInterface: "utun5", systemProxyPorts: [7897, 7891],
                                            fetch: two)
            XCTAssertEqual(found.believed, stray)
            XCTAssertEqual(clientReasons(found.observation), [.clientNotGlobal])
        }
        // A core with its TUN off that the system proxy points at still goes before it: that one's
        // clientTunOff holds whatever this one says.
        let off = answers([strayPort: mihomo(configs(mode: "global", device: nil, socks: 7891)), vergeSocket: kept])
        for candidates in [[stray, verge], [verge, stray]] {
            let found = ClientProbe.examine(running: [], candidates: candidates, tunInterface: "utun5", systemProxyPorts: [7897, 7891],
                                            fetch: off)
            XCTAssertEqual(found.believed, stray)
            XCTAssertEqual(clientReasons(found.observation), [.clientTunOff])
        }
    }

    // MARK: Two cores with their TUN off that the system proxy points at (second round)

    func testTwoProxyingCoresThatDisagreeStillKeepTheAppsFrozen() {
        // The HTTP entries point at Clash Verge Rev's core, the SOCKS entry at a mihomo started by
        // hand. Both have their TUN off, in different modes: 0.3.1 believed neither, which left no
        // client reason at all.
        let fetch = answers([vergeSocket: mihomo(configs(mode: "global", mixed: 7897)),
                             strayPort: mihomo(configs(mode: "rule", device: nil, socks: 7891))])
        let rule = ClientState(mode: .rule, tunEnabled: false, globalNode: "Node A")
        for route in otherVPNs {
            for candidates in [[verge, stray], [stray, verge]] {
                let found = ClientProbe.examine(running: [], candidates: candidates, tunInterface: route, systemProxyPorts: [7897, 7891],
                                                fetch: fetch)
                // The one that is not in global mode: its answer stops the exit checks as well.
                XCTAssertEqual(found.observation.status, .read(rule, core: .mihomo, clientID: nil, source: .commandLine), route)
                XCTAssertEqual(found.believed, stray, route)
                XCTAssertEqual(clientReasons(found.observation), [.clientNotGlobal, .clientTunOff], route)
                XCTAssertFalse(ExitFollow.requestsAllowed(pathClear: true, client: found.observation), route)
            }
        }
    }

    func testOfProxyingCoresThatAllSendEverythingThroughANodeTheFirstIsTaken() {
        // Both in global mode, through different nodes: clientTunOff holds whichever is taken.
        var other = mihomo(configs(mode: "global", device: nil, socks: 7891))
        other["/proxies"] = ok(#"{"proxies":{"GLOBAL":{"type":"Selector","now":"Node B"},"Node B":{"type":"Trojan"}}}"#)
        let fetch = answers([vergeSocket: mihomo(configs(mode: "global", mixed: 7897)), strayPort: other])
        for (candidates, first) in [([verge, stray], verge), ([stray, verge], stray)] {
            let found = ClientProbe.examine(running: [], candidates: candidates, tunInterface: "utun4", systemProxyPorts: [7897, 7891],
                                            fetch: fetch)
            XCTAssertEqual(found.believed, first)
            XCTAssertEqual(clientReasons(found.observation), [.clientTunOff])
        }
    }

    func testTheProxyingCoreThatIsTakenIsNamedByItsOwnInterfacesOnly() {
        // Clash Verge Rev's core seen twice (its socket and its port) in global mode, and a core
        // started by hand in rule mode: the answer taken is nobody's, and is not given the name of
        // a client that said something else.
        let global = mihomo(configs(mode: "global", mixed: 7897))
        let fetch = answers([vergeSocket: global, vergePort: global, strayPort: mihomo(configs(mode: "rule", device: nil, socks: 7891))])
        let found = ClientProbe.examine(running: [], candidates: [verge, vergeByPort, stray], tunInterface: "utun4",
                                        systemProxyPorts: [7897, 7891], fetch: fetch)
        XCTAssertEqual(found.observation.status,
                       .read(ClientState(mode: .rule, tunEnabled: false, globalNode: "Node A"), core: .mihomo, clientID: nil,
                             source: .commandLine))
        XCTAssertEqual(found.believed, stray)

        // The other way round the client's own two interfaces agree, and the first of them is asked.
        let rule = mihomo(configs(mode: "rule", mixed: 7897))
        let swapped = answers([vergeSocket: rule, vergePort: rule, strayPort: mihomo(configs(mode: "global", device: nil, socks: 7891))])
        let again = ClientProbe.examine(running: [], candidates: [stray, vergeByPort, verge], tunInterface: "utun4",
                                        systemProxyPorts: [7897, 7891], fetch: swapped)
        XCTAssertEqual(again.observation.status,
                       .read(ClientState(mode: .rule, tunEnabled: false, tunDevice: "utun1024", globalNode: "Node A"), core: .mihomo,
                             clientID: "clash-verge-rev", source: .settingsFile))
        XCTAssertEqual(again.believed, vergeByPort)
        XCTAssertEqual(clientReasons(again.observation), [.clientNotGlobal, .clientTunOff])
    }

    // MARK: What the window calls the core that was believed (second round)

    func testACoreStartedByHandIsNotCalledByTheNameOfTheClientRunningBesideIt() {
        // Hiddify's tunnel holds the route, with its TUN on; the system proxy points at a mihomo
        // started by hand, whose TUN is off. The window said "Hiddify: turn on TUN mode".
        let global = #"{"mode":"Global","mode-list":["Rule","Global","Direct"],"tun":null}"#
        let onlyRule = #"{"mode":"Rule","mode-list":["Rule"],"tun":null}"#
        let running = ClientCatalog.all.filter { $0.id == "hiddify" }
        for hiddifys in [global, onlyRule] {
            let fetch = answers([hiddifyPort: singbox(hiddifys), strayPort: mihomo(configs(device: nil, mixed: 7890))])
            let seen = ClientProbe.observe(running: running, candidates: [hiddify, stray], tunInterface: "utun5", systemProxyPorts: [7890],
                                           fetch: fetch)
            XCTAssertEqual(seen, ClientObservation(running: ["hiddify"],
                                                   status: .read(ClientState(mode: .rule, tunEnabled: false, globalNode: "Node A"),
                                                                 core: .mihomo, clientID: nil, source: .commandLine)))
            let reasons = clientReasons(seen)
            XCTAssertEqual(reasons, [.clientNotGlobal, .clientTunOff])
            // The window as the agent would build it from that observation and the helper's lock.
            let helper = WindowSamples.helper(frozen: true, reasons: reasons + [.exitUnconfirmed], exit: .unconfirmed)
            var input = WindowSamples.input(helper, client: seen, exit: .unconfirmed)
            input.installed.append(AppCandidate(bundleID: "app.hiddify.com", name: "Hiddify", path: "/Applications/Hiddify.app", isRunning: true))
            let page = Page(input: input, ui: WindowUIState())
            XCTAssertNil(page.clientName)
            XCTAssertNil(page.clientApp)
            let yours = ["client": Strings.text(.adYourClientInText, .en)]
            XCTAssertEqual(page.advice(.turnOnTUN).info, Strings.text(.adTUNBesideText, .en, yours))
            XCTAssertEqual(page.advice(.turnOnTUN).actions, [])
            XCTAssertEqual(page.advice(.switchClientToGlobal).info, Strings.text(.adGlobalText, .en, yours))
            XCTAssertEqual(page.advice(.switchClientToGlobal).title, Strings.text(.adGlobalTitle, .en))
        }
    }

    func testCoresThatAreNotBehindTheSystemProxyStillDisagreeAsBefore() {
        // Without a tunnel on the route nothing is set aside and nothing goes first: two answers
        // that disagree are believed in nothing, as before.
        let fetch = answers([vergeSocket: mihomo(configs(mode: "global", mixed: 7897)),
                             strayPort: mihomo(configs(mode: "rule", device: nil, socks: 7891))])
        for route in [nil, "en0"] as [String?] {
            let found = ClientProbe.examine(running: [], candidates: [verge, stray], tunInterface: route, systemProxyPorts: [7897, 7891],
                                            fetch: fetch)
            XCTAssertEqual(found.observation.status, .conflicting, String(describing: route))
            XCTAssertNil(found.believed)
        }
    }

    func testWhatAClientSaysAboutNodesIsReadTheSameEverywhere() {
        // `ClientState.sendsEverythingThroughANode` is what the lock's clientNotGlobal and the
        // gate of the exit checks say, each in its own words.
        for mode in [ClientMode.global, .rule, .direct, .unknown] {
            for endsDirect in [false, true] {
                for tun in [true, false, nil] as [Bool?] {
                    let state = ClientState(mode: mode, tunEnabled: tun, globalNode: endsDirect ? nil : "Node A", globalEndsDirect: endsDirect)
                    let seen = ClientObservation(running: [], status: .read(state, core: .mihomo, clientID: nil, source: .socket))
                    XCTAssertEqual(state.sendsEverythingThroughANode, !clientReasons(seen).contains(.clientNotGlobal), "\(state)")
                    XCTAssertEqual(state.sendsEverythingThroughANode, ExitFollow.requestsAllowed(pathClear: true, client: seen), "\(state)")
                }
            }
        }
    }

    func testARouteThatIsNoTunnelAsksNothingOfTheSystemProxy() {
        let fetch = answers([vergeSocket: mihomo(configs(mixed: 7897))])
        let read = ClientObservation.Status.read(ClientState(mode: .rule, tunEnabled: false, tunDevice: "utun1024", globalNode: "Node A"),
                                                 core: .mihomo, clientID: "clash-verge-rev", source: .socket)
        for route in [nil, "en0", "bridge100", "ppp0"] as [String?] {
            for proxyPorts in [[], [7897], [1]] as [Set<Int>] {
                let seen = ClientProbe.observe(running: [], candidates: [verge], tunInterface: route, systemProxyPorts: proxyPorts,
                                               fetch: fetch)
                XCTAssertEqual(seen.status, read, "\(String(describing: route)) \(proxyPorts)")
            }
        }
    }

    // MARK: The system proxy's ports

    func testOnlyEntriesOnThisMacGiveAPort() {
        func entry(_ host: String, _ port: Int) -> EnvironmentParse.ProxyEntry { EnvironmentParse.ProxyEntry(host: host, port: port) }
        XCTAssertEqual(ClientProbe.systemProxyPorts(entries: []), [])
        // Clash Verge Rev sets all three entries to its mixed port.
        XCTAssertEqual(ClientProbe.systemProxyPorts(entries: [entry("127.0.0.1", 7897), entry("127.0.0.1", 7897), entry("127.0.0.1", 7897)]),
                       [7897])
        XCTAssertEqual(ClientProbe.systemProxyPorts(entries: [entry("127.0.0.1", 7890), entry("localhost", 7891), entry("::1", 7892),
                                                              entry(" 127.0.0.1 ", 7893), entry("127.8.9.1", 7894)]),
                       [7890, 7891, 7892, 7893, 7894])
        XCTAssertEqual(ClientProbe.systemProxyPorts(entries: [entry("proxy.example.com", 8080), entry("192.168.1.2", 7890),
                                                              entry("", 7890), entry("10.0.0.1", 3128)]), [],
                       "a proxy on another machine is no core of this Mac's")
        XCTAssertEqual(ClientProbe.systemProxyPorts(entries: [entry("127.0.0.1", 0), entry("127.0.0.1", -1), entry("127.0.0.1", 70_000)]), [],
                       "an entry without a port points nowhere")
        XCTAssertEqual(ClientProbe.systemProxyPorts(entries: [entry("192.168.1.2", 8080), entry("127.0.0.1", 7897)]), [7897])
    }

    func testAnAutoConfigurationScriptServedOnThisMacGivesItsPorts() {
        // Clash Verge Rev's script, with its mixed port filled in.
        let verge = """
        function FindProxyForURL(url, host) {
          return "PROXY 127.0.0.1:7897; SOCKS5 127.0.0.1:7897; DIRECT;";
        }
        """
        XCTAssertEqual(ClientProbe.scriptPorts(verge), [7897])
        XCTAssertEqual(ClientProbe.systemProxyPorts(entries: [], script: verge), [7897])
        XCTAssertEqual(ClientProbe.systemProxyPorts(entries: [EnvironmentParse.ProxyEntry(host: "127.0.0.1", port: 7890)], script: verge),
                       [7890, 7897])
        // Every branch counts, in any of the forms a script may return.
        let branches = """
        function FindProxyForURL(url, host) {
          if (isPlainHostName(host)) return 'DIRECT';
          if (shExpMatch(host, "*.example.com")) { return "SOCKS localhost:1080"; }
          if (host == "a") return "socks4 127.0.0.1:1081;HTTP [::1]:1082 ; HTTPS 127.0.0.1:1083";
          return `PROXY\t127.0.0.1:1084`;
        }
        """
        XCTAssertEqual(ClientProbe.scriptPorts(branches), [1080, 1081, 1082, 1083, 1084])
        // Proxies on other machines, and text that only looks like an entry.
        let none = """
        // PROXY settings for 127.0.0.1:9999 are below
        function FindProxyForURL(url, host) {
          var port = "127.0.0.1:7897";
          if (host == "127.0.0.1:7898") return "DIRECT";
          return "PROXY proxy.example.com:8080; PROXY 10.0.0.1:3128; PROXY 127.0.0.1; PROXY 127.0.0.1:0; DIRECT";
        }
        """
        XCTAssertEqual(ClientProbe.scriptPorts(none), [])
        XCTAssertEqual(ClientProbe.scriptPorts(""), [])
        XCTAssertEqual(ClientProbe.systemProxyPorts(entries: [], script: nil), [])
    }

    func testOnlyAScriptServedOnThisMacIsEverFetched() throws {
        let verge = try XCTUnwrap(ClientProbe.localScript(url: "http://127.0.0.1:33331/commands/pac"))
        XCTAssertEqual(verge.address, .tcp(host: "127.0.0.1", port: 33331))
        XCTAssertEqual(verge.path, "/commands/pac")
        let accepted: [(String, LocalAddress, String)] = [
            ("http://localhost:8000/proxy.pac?v=2", .tcp(host: "127.0.0.1", port: 8000), "/proxy.pac?v=2"),
            (" HTTP://[::1]:8000 ", .tcp(host: "::1", port: 8000), "/"),
            ("http://127.0.0.1:8000/a.pac#top", .tcp(host: "127.0.0.1", port: 8000), "/a.pac"),
        ]
        for (url, address, path) in accepted {
            let place = try XCTUnwrap(ClientProbe.localScript(url: url), url)
            XCTAssertEqual(place.address, address, url)
            XCTAssertEqual(place.path, path, url)
        }
        // Another machine, another scheme, no port, credentials, or a path that would break the
        // request line: nothing is fetched.
        for url in ["http://proxy.example.com/proxy.pac", "http://192.168.1.1:8080/proxy.pac", "https://127.0.0.1:8443/proxy.pac",
                    "file:///Users/me/proxy.pac", "http://127.0.0.1/proxy.pac", "http://user@127.0.0.1:8000/proxy.pac",
                    "http://127.0.0.1:8000/a b.pac", "http://127.0.0.1:8000/a\r\nHost: x", "http://127.0.0.1:8000/代理.pac",
                    "127.0.0.1:8000/proxy.pac", "http://", ""] {
            XCTAssertNil(ClientProbe.localScript(url: url), url)
        }
    }

    // MARK: Which interface is believed, and asked for the echo's evidence (BRANCH-CLIENTS-2)

    private let echoThroughNode = #"{"connections":[{"metadata":{"host":"echo.example"},"chains":["node-a","select"],"rule":"final"}]}"#
    private let echoDirect = #"{"connections":[{"metadata":{"host":"echo.example"},"chains":["DIRECT"],"rule":"Match"}]}"#

    func testTheFirstOfTheInterfacesThatAgreeIsBelieved() {
        // One client seen twice: its socket and its port.
        let same = mihomo(configs(mode: "global", tun: true, device: "utun5", mixed: 7897))
        let found = ClientProbe.examine(running: [], candidates: [verge, vergeByPort], tunInterface: "utun5",
                                        fetch: answers([vergeSocket: same, vergePort: same]))
        XCTAssertEqual(found.believed, verge)
        XCTAssertEqual(ClientProbe.examine(running: [], candidates: [vergeByPort, verge], tunInterface: "utun5",
                                           fetch: answers([vergeSocket: same, vergePort: same])).believed, vergeByPort)
    }

    func testNothingIsBelievedUnlessSomethingWasRead() {
        let tunnel = mihomo(configs(mode: "global", tun: true, device: nil))
        let switchable = #"{"mode":"Rule","mode-list":["Rule","Global","Direct"],"tun":null}"#
        // Answers that disagree.
        let disagree = ClientProbe.examine(running: [], candidates: [verge, hiddify], tunInterface: "utun5",
                                           fetch: answers([vergeSocket: tunnel, hiddifyPort: singbox(switchable)]))
        XCTAssertEqual(disagree.observation.status, .conflicting)
        XCTAssertNil(disagree.believed)
        // An interface that wants a secret.
        let refused = ClientProbe.examine(running: [], candidates: [hiddify], tunInterface: "utun5",
                                          fetch: answers([hiddifyPort: ["/version": LocalHTTP.Response(status: 401)]]))
        XCTAssertEqual(refused.observation.status, .locked)
        XCTAssertNil(refused.believed)
        // Nothing there, and nothing to try.
        XCTAssertNil(ClientProbe.examine(running: [], candidates: [verge], fetch: answers([:])).believed)
        XCTAssertNil(ClientProbe.examine(running: [], candidates: [], fetch: answers([:])).believed)
        // A stray alone, set aside.
        XCTAssertNil(ClientProbe.examine(running: [], candidates: [stray], tunInterface: "utun5",
                                         fetch: answers([strayPort: mihomo(configs(mixed: 7890))])).believed)
    }

    func testTheEchosEvidenceComesFromTheClientThatWasRead() throws {
        // A sing-box whose rules have a global mode holds the tunnel; a stray mihomo with its TUN
        // off is found first (its command line goes before the client's settings file) and has a
        // connection list of its own, in which its rules sent the echo's host out directly.
        let global = #"{"mode":"Global","mode-list":["Rule","Global","Direct"],"tun":null}"#
        var asked: [String] = []
        let fetch = answers([strayPort: mihomo(configs(mixed: 7890), connections: echoDirect),
                             hiddifyPort: singbox(global, connections: echoThroughNode)],
                            asked: { address, path, _ in asked.append("\(address) \(path)") })
        let found = ClientProbe.examine(running: [], candidates: [stray, hiddify], tunInterface: "utun5", fetch: fetch)
        XCTAssertEqual(found.observation.status, .read(ClientState(mode: .global, tunEnabled: nil, globalNode: "node-a"), core: .singbox,
                                                       clientID: "hiddify", source: .settingsFile))
        XCTAssertEqual(found.believed, hiddify)

        asked = []
        let evidence = try XCTUnwrap(ClientProbe.connections(of: found.believed, fetch: fetch))
        XCTAssertEqual(asked, ["127.0.0.1:16756 /connections", "127.0.0.1:16756 /proxies"], "the stray is not asked")
        XCTAssertEqual(ClientAPI.wentThroughNode(host: "echo.example", in: evidence.connections, proxies: evidence.proxies), true)
        // What asking the first core that answers gave: a direct exit that was none.
        let strays = try XCTUnwrap(ClientProbe.connections(of: stray, fetch: fetch))
        XCTAssertEqual(ClientAPI.wentThroughNode(host: "echo.example", in: strays.connections, proxies: strays.proxies), false)
    }

    func testTheSecretGoesWithTheQuestion() throws {
        var headersSeen: [[String: String]] = []
        let fetch = answers([vergePort: mihomo(configs(), connections: echoDirect)], asked: { _, _, headers in headersSeen.append(headers) })
        XCTAssertNotNil(ClientProbe.connections(of: vergeByPort, fetch: fetch))
        XCTAssertEqual(headersSeen.map { $0["Authorization"] }, ["Bearer s3cret", "Bearer s3cret"])
    }

    func testNoOtherInterfaceStandsInForTheOneThatWasBelieved() {
        var asked: [String] = []
        let fetch = answers([strayPort: mihomo(configs(), connections: echoDirect),
                             // The client's interface has gone, answers something else, or has no list.
                             vergeSocket: ["/connections": ok("<html>"), "/proxies": ok(mihomoProxies)],
                             surgePort: ["/v1/outbound": ok(#"{"mode":"proxy"}"#), "/connections": ok(echoDirect), "/proxies": ok(mihomoProxies)]],
                            asked: { address, path, _ in asked.append("\(address) \(path)") })
        XCTAssertNil(ClientProbe.connections(of: nil, fetch: fetch), "nothing was read")
        XCTAssertNil(ClientProbe.connections(of: surge, fetch: fetch), "Surge's interface has no connection list")
        XCTAssertEqual(asked, [], "and nothing is asked")
        XCTAssertNil(ClientProbe.connections(of: verge, fetch: fetch))
        XCTAssertNil(ClientProbe.connections(of: clashx, fetch: fetch), "nobody listens")
        XCTAssertNil(ClientProbe.connections(of: hiddify, fetch: answers([hiddifyPort: ["/connections": ok(echoThroughNode)]])),
                     "without the proxies the chain cannot be read")
        XCTAssertFalse(asked.contains { $0.hasPrefix("127.0.0.1:9090") }, "the stray is never asked: \(asked)")

        // Surge believed beside a stray: the stray's list is not Surge's.
        let found = ClientProbe.examine(running: [], candidates: [stray, surge], tunInterface: "utun5", fetch: fetch)
        XCTAssertEqual(found.believed, surge)
        XCTAssertNil(ClientProbe.connections(of: found.believed, fetch: fetch))
    }
}
