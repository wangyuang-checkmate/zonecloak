import XCTest
@testable import ZCCore

/// Reading the VPN client's control interfaces and putting the answers together, for the two
/// defects the field review of 0.3.0 found here: a sing-box whose mode decides nothing was read as
/// rule mode (VC-4), and a core that carries no traffic was believed while another client's tunnel
/// carried it (VC-6). Each case is followed to what the helper's lock and the exit check make of it.
final class ClientProbeTests: XCTestCase {
    // MARK: Made-up interfaces

    private func ok(_ json: String) -> LocalHTTP.Response { LocalHTTP.Response(status: 200, body: Data(json.utf8)) }

    /// Answers by address and path: nobody listens at another address, another path is a 404.
    private func answers(_ table: [LocalAddress: [String: LocalHTTP.Response]],
                         asked: ((LocalAddress, String) -> Void)? = nil) -> ClientProbe.Fetch {
        return { address, path, _ in
            asked?(address, path)
            guard let byPath = table[address] else { return .failure(.nobodyListens) }
            return byPath[path].map { .success($0) } ?? .success(LocalHTTP.Response(status: 404))
        }
    }

    private let singboxVersion = #"{"version":"sing-box 1.14.6","premium":true,"meta":true}"#
    private let mihomoVersion = #"{"meta":true,"version":"v1.19.34"}"#
    /// Hiddify's answer: its settings have no clash_mode rules, so the list holds the default
    /// label alone.
    private let hiddifyConfigs = #"{"mode":"Rule","mode-list":["Rule"],"tun":null}"#
    /// A sing-box whose rules switch between the usual three modes.
    private let switchableConfigs = #"{"mode":"Rule","mode-list":["Rule","Global","Direct"],"tun":null}"#
    /// sing-box's own GLOBAL group is a Fallback whose `now` is the default outbound.
    private let singboxProxies = #"""
    {"proxies":{"GLOBAL":{"type":"Fallback","name":"GLOBAL","all":["select"],"now":"select"},
    "select":{"type":"Selector","name":"select","now":"node-a","all":["node-a"]},"node-a":{"type":"Trojan","name":"node-a"}}}
    """#
    private let mihomoProxies = #"{"proxies":{"GLOBAL":{"type":"Selector","now":"Node A"},"Node A":{"type":"Trojan"}}}"#

    /// Hiddify's controller, from its settings file.
    private let hiddifyPort = LocalAddress.tcp(host: "127.0.0.1", port: 16756)
    /// A mihomo the user started by hand, found through its command line.
    private let strayPort = LocalAddress.tcp(host: "127.0.0.1", port: 9090)
    /// A client's socket.
    private let clientSocket = LocalAddress.unix(path: "/tmp/clashx_meta_ab12c.sock")

    private var hiddify: KnownClient { ClientCatalog.all.first { $0.id == "hiddify" }! }

    private var hiddifyCandidate: ClientCandidate {
        ClientCandidate(endpoint: ClientEndpoint(address: hiddifyPort, dialect: .clash, secret: "rnd16"), clientID: "hiddify",
                        source: .settingsFile)
    }

    private var strayCandidate: ClientCandidate {
        ClientCandidate(endpoint: ClientEndpoint(address: strayPort, dialect: .clash), clientID: nil, source: .commandLine)
    }

    private func socketCandidate(_ client: String?) -> ClientCandidate {
        ClientCandidate(endpoint: ClientEndpoint(address: clientSocket, dialect: .clash), clientID: client, source: .socket)
    }

    private func mihomo(_ configs: String) -> [String: LocalHTTP.Response] {
        ["/version": ok(mihomoVersion), "/configs": ok(configs), "/proxies": ok(mihomoProxies)]
    }

    private func singbox(_ configs: String) -> [String: LocalHTTP.Response] {
        ["/version": ok(singboxVersion), "/configs": ok(configs), "/proxies": ok(singboxProxies)]
    }

    /// The client reasons of the lock: as the agent holds the observation, and as the helper reads
    /// it back from the agent's summary. Every other fact is left out of the question.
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

    // MARK: A sing-box mode that decides nothing (VC-4)

    func testHiddifysRuleLabelIsNotReadAsRuleMode() {
        var asked: [String] = []
        let fetch = answers([hiddifyPort: singbox(hiddifyConfigs)], asked: { asked.append($1) })
        XCTAssertEqual(ClientProbe.read(hiddifyCandidate.endpoint, fetch: fetch), .notUnderstood)
        XCTAssertEqual(asked, ["/version", "/configs"], "nothing more is asked of it")

        let seen = ClientProbe.observe(running: [hiddify], candidates: [hiddifyCandidate], tunInterface: "utun5", fetch: fetch)
        XCTAssertEqual(seen, ClientObservation(running: ["hiddify"], status: .noInterface))
        XCTAssertEqual(clientReasons(seen), [], "no client reason: no advice to switch to a global mode that is not there")
        XCTAssertTrue(ExitFollow.requestsAllowed(pathClear: true, client: seen), "the exit is measured")
        XCTAssertFalse(ExitFollow.requestsAllowed(pathClear: false, client: seen), "but only while the path is clear")
        XCTAssertEqual(ClientProbe.observe(running: [hiddify], candidates: [hiddifyCandidate], fetch: fetch).status, .noInterface,
                       "whatever the route")
    }

    func testEverySingBoxModeWithoutAGlobalOneIsNotUnderstood() {
        let unswitchable = [
            hiddifyConfigs,
            // Every field sing-box 1.14.6 sends.
            #"{"port":0,"socks-port":0,"redir-port":0,"tproxy-port":0,"mixed-port":0,"allow-lan":false,"bind-address":"*","#
                + #""mode":"Rule","mode-list":["Rule"],"log-level":"info","ipv6":false,"tun":null}"#,
            // Rules with a direct mode only, switched to it: the exit check sees a direct exit for itself.
            #"{"mode":"Direct","mode-list":["Rule","Direct"],"tun":null}"#,
            // Labels of the user's own.
            #"{"mode":"Proxy","mode-list":["Proxy","Rule"],"tun":null}"#,
            // sing-box before 1.10.3 does not list its modes.
            #"{"mode":"Rule","tun":null}"#,
            #"{"mode":"Global","tun":null}"#,
        ]
        for configs in unswitchable {
            let fetch = answers([hiddifyPort: singbox(configs)])
            XCTAssertEqual(ClientProbe.read(hiddifyCandidate.endpoint, fetch: fetch), .notUnderstood, configs)
            XCTAssertEqual(ClientProbe.observe(running: [hiddify], candidates: [hiddifyCandidate], fetch: fetch).status, .noInterface,
                           configs)
        }
    }

    func testASingBoxWhoseRulesHaveAGlobalModeIsReadAsBefore() {
        let fetch = answers([hiddifyPort: singbox(switchableConfigs)])
        let ruleMode = ClientState(mode: .rule, tunEnabled: nil, globalNode: "node-a")
        XCTAssertEqual(ClientProbe.read(hiddifyCandidate.endpoint, fetch: fetch), .answered(ruleMode, core: .singbox))
        let seen = ClientProbe.observe(running: [hiddify], candidates: [hiddifyCandidate], tunInterface: "utun5", fetch: fetch)
        XCTAssertEqual(seen.status, .read(ruleMode, core: .singbox, clientID: "hiddify", source: .settingsFile))
        XCTAssertEqual(clientReasons(seen), [.clientNotGlobal], "its rules may send connections out directly, and global mode is there")
        XCTAssertFalse(ExitFollow.requestsAllowed(pathClear: true, client: seen))

        // Switched to global mode, its label written in any case.
        for configs in [#"{"mode":"Global","mode-list":["Rule","Global","Direct"],"tun":null}"#,
                        #"{"mode":"global","mode-list":["rule","global"],"tun":null}"#] {
            let fetch = answers([hiddifyPort: singbox(configs)])
            let seen = ClientProbe.observe(running: [hiddify], candidates: [hiddifyCandidate], tunInterface: "utun5", fetch: fetch)
            XCTAssertEqual(seen.status, .read(ClientState(mode: .global, tunEnabled: nil, globalNode: "node-a"), core: .singbox,
                                              clientID: "hiddify", source: .settingsFile), configs)
            XCTAssertEqual(clientReasons(seen), [], configs)
            XCTAssertTrue(ExitFollow.requestsAllowed(pathClear: true, client: seen), configs)
        }
    }

    func testOnlySingBoxIsAskedForItsModes() {
        // mihomo's modes are built in: its rule mode is rule mode, list or no list.
        for configs in [#"{"mode":"rule","tun":{"enable":true,"device":"utun5"}}"#,
                        #"{"mode":"rule","mode-list":["Rule"],"tun":{"enable":true,"device":"utun5"}}"#] {
            let fetch = answers([clientSocket: mihomo(configs)])
            XCTAssertEqual(ClientProbe.read(ClientEndpoint(address: clientSocket, dialect: .clash), fetch: fetch),
                           .answered(ClientState(mode: .rule, tunEnabled: true, tunDevice: "utun5", globalNode: "Node A"), core: .mihomo),
                           configs)
        }
        let other = answers([strayPort: ["/version": ok(#"{"premium":true,"version":"2023.08.17"}"#), "/configs": ok(hiddifyConfigs)]])
        XCTAssertEqual(ClientProbe.read(strayCandidate.endpoint, fetch: other),
                       .answered(ClientState(mode: .rule, tunEnabled: nil, globalNode: nil), core: .otherClash))
    }

    // MARK: A core that does not carry the traffic (VC-6)

    /// mihomo in rule mode with its TUN off, started by hand, while another client's tunnel (here
    /// Hiddify's) carries the traffic.
    private let strayConfigs = #"{"mode":"rule","tun":{"enable":false}}"#

    func testACoreWithItsTUNOffDoesNotSpeakForTheTunnel() {
        let fetch = answers([hiddifyPort: singbox(hiddifyConfigs), strayPort: mihomo(strayConfigs)])
        let candidates = [hiddifyCandidate, strayCandidate]
        let seen = ClientProbe.observe(running: [hiddify], candidates: candidates, tunInterface: "utun5", fetch: fetch)
        XCTAssertEqual(seen, ClientObservation(running: ["hiddify"], status: .noInterface))
        XCTAssertEqual(clientReasons(seen), [])
        XCTAssertTrue(ExitFollow.requestsAllowed(pathClear: true, client: seen))

        // A route that is not a tunnel sets nothing aside: the core may be the client, carrying
        // traffic through the system proxy, and what it says stands.
        let stray = ClientState(mode: .rule, tunEnabled: false, globalNode: "Node A")
        for route in [nil, "en0", "bridge100"] as [String?] {
            let seen = ClientProbe.observe(running: [hiddify], candidates: candidates, tunInterface: route, fetch: fetch)
            XCTAssertEqual(seen.status, .read(stray, core: .mihomo, clientID: nil, source: .commandLine), "\(String(describing: route))")
            XCTAssertEqual(clientReasons(seen), [.clientNotGlobal, .clientTunOff])
        }
    }

    func testACoreWhoseTUNIsAnotherTunnelIsSetAside() {
        let leftover = #"{"mode":"rule","tun":{"enable":true,"device":"utun9"}}"#
        let fetch = answers([strayPort: mihomo(leftover)])
        XCTAssertEqual(ClientProbe.observe(running: [], candidates: [strayCandidate], tunInterface: "utun5", fetch: fetch).status,
                       .noInterface)
        XCTAssertEqual(ClientProbe.observe(running: [], candidates: [strayCandidate], tunInterface: "utun9", fetch: fetch).status,
                       .read(ClientState(mode: .rule, tunEnabled: true, tunDevice: "utun9", globalNode: "Node A"), core: .mihomo,
                             clientID: nil, source: .commandLine),
                       "when its tunnel is the route, it is the client")
    }

    func testACoreThatNamesTheRoutesTunnelIsStillRead() {
        let carrying = #"{"mode":"rule","tun":{"enable":true,"device":"utun5","stack":"mixed"}}"#
        let fetch = answers([clientSocket: mihomo(carrying), strayPort: mihomo(strayConfigs)])
        let seen = ClientProbe.observe(running: [], candidates: [socketCandidate("clashx-meta"), strayCandidate],
                                       tunInterface: "utun5", fetch: fetch)
        XCTAssertEqual(seen.status, .read(ClientState(mode: .rule, tunEnabled: true, tunDevice: "utun5", globalNode: "Node A"),
                                          core: .mihomo, clientID: "clashx-meta", source: .socket))
        XCTAssertEqual(clientReasons(seen), [.clientNotGlobal], "the client that carries the traffic is in rule mode")
    }

    func testTheClientIsNamedAfterTheAnswerThatIsBelieved() {
        // A core Clash Verge Rev left running (it can outlive its window), tried first, and the
        // client whose tunnel carries the traffic.
        let vergeSocket = LocalAddress.unix(path: "/var/run/clash-verge-service/users/501/verge-mihomo.sock")
        let fetch = answers([vergeSocket: mihomo(strayConfigs),
                             clientSocket: mihomo(#"{"mode":"global","tun":{"enable":true,"device":"utun5"}}"#)])
        let candidates = [ClientCandidate(endpoint: ClientEndpoint(address: vergeSocket, dialect: .clash), clientID: "clash-verge-rev",
                                          source: .socket),
                          socketCandidate("clashx-meta")]
        let seen = ClientProbe.observe(running: [], candidates: candidates, tunInterface: "utun5", fetch: fetch)
        XCTAssertEqual(seen.status, .read(ClientState(mode: .global, tunEnabled: true, tunDevice: "utun5", globalNode: "Node A"),
                                          core: .mihomo, clientID: "clashx-meta", source: .socket))
        XCTAssertEqual(clientReasons(seen), [])
    }

    func testAnAnswerThatDoesNotSayItsTUNIsKept() {
        // sing-box never says, Surge's answer has no TUN, and a mihomo may name no device: any of
        // them may carry the traffic.
        let global = #"{"mode":"Global","mode-list":["Rule","Global","Direct"],"tun":null}"#
        let fetch = answers([hiddifyPort: singbox(global), strayPort: mihomo(strayConfigs)])
        let seen = ClientProbe.observe(running: [hiddify], candidates: [hiddifyCandidate, strayCandidate], tunInterface: "utun5",
                                       fetch: fetch)
        XCTAssertEqual(seen.status, .read(ClientState(mode: .global, tunEnabled: nil, globalNode: "node-a"), core: .singbox,
                                          clientID: "hiddify", source: .settingsFile))
        XCTAssertEqual(clientReasons(seen), [])

        let unnamed = answers([clientSocket: mihomo(#"{"mode":"global","tun":{"enable":true}}"#)])
        XCTAssertEqual(ClientProbe.observe(running: [], candidates: [socketCandidate(nil)], tunInterface: "utun5", fetch: unnamed).status,
                       .read(ClientState(mode: .global, tunEnabled: true, globalNode: "Node A"), core: .mihomo, clientID: nil,
                             source: .socket))

        // One that names the tunnel goes before one that does not say, as before.
        let both = answers([hiddifyPort: singbox(global), clientSocket: mihomo(#"{"mode":"rule","tun":{"enable":true,"device":"utun5"}}"#)])
        XCTAssertEqual(ClientProbe.observe(running: [], candidates: [hiddifyCandidate, socketCandidate(nil)], tunInterface: "utun5",
                                           fetch: both).status,
                       .read(ClientState(mode: .rule, tunEnabled: true, tunDevice: "utun5", globalNode: "Node A"), core: .mihomo,
                             clientID: nil, source: .socket))
        XCTAssertEqual(ClientProbe.observe(running: [], candidates: [hiddifyCandidate, socketCandidate(nil)], fetch: both).status,
                       .conflicting, "without the route nothing settles it")
    }

    func testWhenNoAnswerIsLeftALockedInterfaceStillShows() {
        let fetch = answers([strayPort: mihomo(strayConfigs),
                             hiddifyPort: ["/version": LocalHTTP.Response(status: 401, body: Data(#"{"message":"Unauthorized"}"#.utf8))]])
        XCTAssertEqual(ClientProbe.observe(running: [hiddify], candidates: [hiddifyCandidate, strayCandidate], tunInterface: "utun5",
                                           fetch: fetch),
                       ClientObservation(running: ["hiddify"], status: .locked))
    }

    func testATUNThatIsOffCarriesNothingWhateverItNames() {
        // mihomo answers with its TUN settings while the TUN is not running.
        let fetch = answers([strayPort: mihomo(#"{"mode":"global","tun":{"enable":false,"device":"utun5"}}"#)])
        XCTAssertEqual(ClientProbe.observe(running: [], candidates: [strayCandidate], tunInterface: "utun5", fetch: fetch).status,
                       .noInterface)
    }

    func testWhichAnswersMayCarryTheTraffic() {
        func state(_ tun: Bool?, _ device: String?) -> ClientState {
            ClientState(mode: .rule, tunEnabled: tun, tunDevice: device, globalNode: nil)
        }
        XCTAssertTrue(ClientProbe.mayCarry(state(true, "utun5"), through: "utun5"))
        XCTAssertTrue(ClientProbe.mayCarry(state(true, nil), through: "utun5"))
        XCTAssertTrue(ClientProbe.mayCarry(state(nil, nil), through: "utun5"))
        XCTAssertTrue(ClientProbe.mayCarry(state(nil, "utun5"), through: "utun5"))
        XCTAssertFalse(ClientProbe.mayCarry(state(false, nil), through: "utun5"))
        XCTAssertFalse(ClientProbe.mayCarry(state(false, "utun5"), through: "utun5"))
        XCTAssertFalse(ClientProbe.mayCarry(state(true, "utun9"), through: "utun5"))
        XCTAssertFalse(ClientProbe.mayCarry(state(nil, "utun50"), through: "utun5"))
        XCTAssertFalse(ClientProbe.mayCarry(state(true, "Meta"), through: "utun5"))
    }
}
