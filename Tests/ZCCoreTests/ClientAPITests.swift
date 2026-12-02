import XCTest
@testable import ZCCore

/// The read-only interface of the VPN client. The answers below are shaped after mihomo's API
/// documentation and sing-box's clash_api source (field names and meanings); answers recorded
/// from a real mihomo come with experiment K1.
final class ClientAPITests: XCTestCase {
    func testOnlyAnAddressOnThisMacIsAccepted() {
        let accepted: [(String, LocalAddress)] = [
            ("127.0.0.1:9090", .tcp(host: "127.0.0.1", port: 9090)),
            ("http://127.0.0.1:9090/", .tcp(host: "127.0.0.1", port: 9090)),
            (" localhost:9097 ", .tcp(host: "127.0.0.1", port: 9097)),
            ("[::1]:9090", .tcp(host: "::1", port: 9090)),
            // Wildcards mean "every address of this Mac": reached on loopback.
            (":9090", .tcp(host: "127.0.0.1", port: 9090)),
            ("0.0.0.0:9090", .tcp(host: "127.0.0.1", port: 9090)),
            ("[::]:9090", .tcp(host: "127.0.0.1", port: 9090)),
            ("127.0.0.2:17650", .tcp(host: "127.0.0.2", port: 17650)),
        ]
        for (text, address) in accepted { XCTAssertEqual(LocalAddress(controller: text), address, text) }
        XCTAssertEqual(LocalAddress(controller: "[::1]:9090")?.description, "[::1]:9090")
        // The secret goes with every request: never to another machine, never over another scheme.
        for text in ["192.168.1.2:9090", "example.com:9090", "https://127.0.0.1:9090", "127.0.0.1", "127.0.0.1:0",
                     "127.0.0.1:70000", "127.0.0.1:9090/ui", "user@127.0.0.1:9090", "127.0.0.1:09090", "127.0.0.1:9090?x",
                     "::1:9090", "", "http://", "127.0.0.1: 9090", "10.0.0.1:9090"] {
            XCTAssertNil(LocalAddress(controller: text), text)
        }
    }

    func testTheSecretIsOnlyAHeaderInTheClientsDialect() {
        let clash = ClientEndpoint(address: .tcp(host: "127.0.0.1", port: 9090), dialect: .clash, secret: "s3cret")
        XCTAssertEqual(clash.headers["Authorization"], "Bearer s3cret")
        XCTAssertNil(ClientEndpoint(address: .unix(path: "/tmp/x.sock"), dialect: .clash).headers["Authorization"],
                     "no secret: no header")
        let surge = ClientEndpoint(address: .tcp(host: "127.0.0.1", port: 6170), dialect: .surge, secret: "k")
        XCTAssertEqual(surge.headers["X-Key"], "k")
        XCTAssertNil(surge.headers["Authorization"])
        for path in ClientAPI.Path.allCases { XCTAssertFalse(path.rawValue.contains("s3cret")) }
        XCTAssertEqual(Set(ClientAPI.Path.allCases.map(\.rawValue)),
                       ["/version", "/configs", "/proxies", "/connections", "/v1/outbound"], "reads only")
    }

    func testTheProgramBehindTheInterfaceIsToldFromItsVersion() {
        XCTAssertEqual(ClientAPI.decodeVersion(Data(#"{"meta":true,"version":"v1.19.34"}"#.utf8)), .mihomo)
        XCTAssertEqual(ClientAPI.decodeVersion(Data(#"{"version":"sing-box 1.14.6","premium":true,"meta":true}"#.utf8)), .singbox)
        XCTAssertEqual(ClientAPI.decodeVersion(Data(#"{"premium":true,"version":"2023.08.17"}"#.utf8)), .otherClash)
        XCTAssertNil(ClientAPI.decodeVersion(Data(#"{"hello":"clash"}"#.utf8)))
        XCTAssertNil(ClientAPI.decodeVersion(Data("<html>".utf8)))
    }

    func testSingBoxAndSurgeAnswersAreReadToo() throws {
        // sing-box: mode in capitals, tun always null.
        let singbox = try XCTUnwrap(ClientAPI.decodeConfigs(Data(#"{"port":0,"mode":"Global","mode-list":["Rule","Global","Direct"],"tun":null}"#.utf8)))
        XCTAssertEqual(singbox.mode, .global)
        XCTAssertNil(singbox.tunEnabled)
        let mihomo = try XCTUnwrap(ClientAPI.decodeConfigs(Data(#"{"mode":"rule","tun":{"enable":true,"device":"utun1024","stack":"mixed"}}"#.utf8)))
        XCTAssertEqual(mihomo.tunDevice, "utun1024")
        XCTAssertNil(ClientAPI.decodeConfigs(Data(#"{"tun":{"enable":true,"device":""}}"#.utf8))?.tunDevice ?? nil)
        XCTAssertEqual(ClientAPI.decodeSurgeOutbound(Data(#"{"mode":"proxy"}"#.utf8)), .global)
        XCTAssertEqual(ClientAPI.decodeSurgeOutbound(Data(#"{"mode":"rule"}"#.utf8)), .rule)
        XCTAssertEqual(ClientAPI.decodeSurgeOutbound(Data(#"{"mode":"direct"}"#.utf8)), .direct)
        XCTAssertNil(ClientAPI.decodeSurgeOutbound(Data(#"{"policy":"x"}"#.utf8)))
        XCTAssertTrue(ClientProxy(name: "lowest", type: "Balancer").isGroup, "Hiddify's groups")
    }

    /// sing-box's mode is a label its own rules compare with: it decides routing only when the
    /// rules have a global mode, which `mode-list` shows (field review VC-4).
    func testASingBoxModeDecidesRoutingOnlyWithAGlobalModeInItsList() {
        // Hiddify: no clash_mode rules, so the list holds only the default label.
        let hiddify = Data(#"{"mode":"Rule","mode-list":["Rule"],"tun":null}"#.utf8)
        // The same with every field sing-box 1.14.6 sends (its configSchema, in order).
        let whole = Data((#"{"port":0,"socks-port":0,"redir-port":0,"tproxy-port":0,"mixed-port":0,"allow-lan":false,"#
                          + #""bind-address":"*","mode":"Rule","mode-list":["Rule"],"log-level":"info","ipv6":false,"tun":null}"#).utf8)
        let switchable = Data(#"{"mode":"Rule","mode-list":["Rule","Global","Direct"],"tun":null}"#.utf8)
        XCTAssertEqual(ClientAPI.decodeModeList(hiddify), ["Rule"])
        XCTAssertEqual(ClientAPI.decodeModeList(whole), ["Rule"])
        XCTAssertEqual(ClientAPI.decodeModeList(switchable), ["Rule", "Global", "Direct"])
        XCTAssertEqual(ClientAPI.decodeModeList(Data(#"{"mode-list":["Rule",1,null,"Global"]}"#.utf8)), ["Rule", "Global"],
                       "only labels are read")
        for unlisted in [#"{"mode":"Rule","tun":null}"#, #"{"mode":"Rule","mode-list":null}"#, #"{"mode-list":"Global"}"#, "[]", "x"] {
            XCTAssertNil(ClientAPI.decodeModeList(Data(unlisted.utf8)), unlisted)
        }

        XCTAssertFalse(ClientAPI.modeDecidesRouting(core: .singbox, configs: hiddify))
        XCTAssertFalse(ClientAPI.modeDecidesRouting(core: .singbox, configs: whole))
        XCTAssertTrue(ClientAPI.modeDecidesRouting(core: .singbox, configs: switchable))
        // Its rules compare labels ignoring case; only the label itself counts.
        XCTAssertTrue(ClientAPI.modeDecidesRouting(core: .singbox, configs: Data(#"{"mode":"rule","mode-list":["rule","global"]}"#.utf8)))
        XCTAssertTrue(ClientAPI.modeDecidesRouting(core: .singbox, configs: Data(#"{"mode":"Rule","mode-list":["GLOBAL","Rule"]}"#.utf8)))
        for list in [#"["Rule","Direct"]"#, #"["Rule","Global Proxy"]"#, #"["Rule"," Global"]"#, "[]"] {
            XCTAssertFalse(ClientAPI.modeDecidesRouting(core: .singbox, configs: Data(#"{"mode":"Rule","mode-list":\#(list)}"#.utf8)), list)
        }
        // sing-box before 1.10.3 does not list its modes: nothing shows a global mode.
        XCTAssertFalse(ClientAPI.modeDecidesRouting(core: .singbox, configs: Data(#"{"mode":"Rule","tun":null}"#.utf8)))
        XCTAssertFalse(ClientAPI.modeDecidesRouting(core: .singbox, configs: Data(#"{"mode":"Global","tun":null}"#.utf8)))
        XCTAssertFalse(ClientAPI.modeDecidesRouting(core: .singbox, configs: Data("not json".utf8)))

        // Other cores' modes are built in, whatever else their answer holds.
        let mihomoRule = Data(#"{"mode":"rule","tun":{"enable":true}}"#.utf8)
        for core in [ClientCore.mihomo, .otherClash, .surge] {
            XCTAssertTrue(ClientAPI.modeDecidesRouting(core: core, configs: mihomoRule), "\(core)")
            XCTAssertTrue(ClientAPI.modeDecidesRouting(core: core, configs: hiddify), "\(core)")
        }
    }

    func testTheModeAndTUNAreReadFromConfigs() throws {
        let global = Data(#"{"port": 0, "mixed-port": 7890, "mode": "global", "tun": {"enable": true, "stack": "system"}}"#.utf8)
        let read = try XCTUnwrap(ClientAPI.decodeConfigs(global))
        XCTAssertEqual(read.mode, .global)
        XCTAssertEqual(read.tunEnabled, true)
        XCTAssertEqual(ClientAPI.decodeConfigs(Data(#"{"mode": "Rule"}"#.utf8))?.mode, .rule)
        XCTAssertNil(ClientAPI.decodeConfigs(Data(#"{"mode": "Rule"}"#.utf8))?.tunEnabled ?? nil, "not said is not known")
        XCTAssertEqual(ClientAPI.decodeConfigs(Data(#"{"mode": "direct", "tun": {"enable": false}}"#.utf8))?.tunEnabled, false)
        XCTAssertEqual(ClientAPI.decodeConfigs(Data(#"{"mode": "script"}"#.utf8))?.mode, .unknown)
        XCTAssertNil(ClientAPI.decodeConfigs(Data("[1,2]".utf8)))
        XCTAssertNil(ClientAPI.decodeConfigs(Data("not json".utf8)))
    }

    private let proxies = Data("""
    {"proxies": {
      "GLOBAL": {"name": "GLOBAL", "type": "Selector", "now": "Proxy", "all": ["DIRECT", "Proxy", "Auto"]},
      "Proxy": {"name": "Proxy", "type": "Selector", "now": "Auto", "all": ["Auto", "Node A", "Node B"]},
      "Auto": {"name": "Auto", "type": "URLTest", "now": "Node B", "all": ["Node A", "Node B"], "fixed": ""},
      "Node A": {"name": "Node A", "type": "Shadowsocks", "udp": true},
      "Node B": {"name": "Node B", "type": "Trojan", "udp": true},
      "Balance": {"name": "Balance", "type": "LoadBalance", "all": ["Node A", "Node B"]},
      "LoopX": {"name": "LoopX", "type": "Selector", "now": "LoopY"},
      "LoopY": {"name": "LoopY", "type": "Selector", "now": "LoopX"},
      "DIRECT": {"name": "DIRECT", "type": "Direct", "udp": true},
      "REJECT": {"name": "REJECT", "type": "Reject"}
    }}
    """.utf8)

    func testGlobalModesNodeIsFoundThroughNestedGroups() throws {
        let table = try XCTUnwrap(ClientAPI.decodeProxies(proxies))
        XCTAssertEqual(ClientAPI.resolve("GLOBAL", in: table), "Node B")
        XCTAssertEqual(ClientAPI.resolve("Node A", in: table), "Node A")
        XCTAssertNil(ClientAPI.resolve("Balance", in: table), "load balancing picks per connection")
        XCTAssertNil(ClientAPI.resolve("LoopX", in: table), "a loop is not followed for ever")
        XCTAssertNil(ClientAPI.resolve("Missing", in: table))
        let state = try XCTUnwrap(ClientAPI.state(configs: Data(#"{"mode": "global", "tun": {"enable": true}}"#.utf8), proxies: proxies))
        XCTAssertEqual(state, ClientState(mode: .global, tunEnabled: true, globalNode: "Node B"))
        XCTAssertNil(ClientAPI.state(configs: Data(#"{"mode": "global"}"#.utf8), proxies: nil)?.globalNode ?? nil, "no table: no node")
        XCTAssertNil(ClientAPI.decodeProxies(Data(#"{"providers": {}}"#.utf8)))
        // Global mode whose GLOBAL group is left on DIRECT sends nothing through a node.
        let direct = Data(#"{"proxies":{"GLOBAL":{"type":"Selector","now":"DIRECT","all":["DIRECT","Node A"]},"DIRECT":{"type":"Direct"},"Node A":{"type":"Trojan"}}}"#.utf8)
        XCTAssertEqual(ClientAPI.state(configs: Data(#"{"mode":"global"}"#.utf8), proxies: direct),
                       ClientState(mode: .global, tunEnabled: nil, globalNode: nil, globalEndsDirect: true))
        XCTAssertEqual(ClientAPI.state(configs: Data(#"{"mode":"global"}"#.utf8), proxies: direct, core: .mihomo)?.globalEndsDirect, true)
        // sing-box: its GLOBAL is its default outbound, not where its global mode sends traffic.
        let singbox = try XCTUnwrap(ClientAPI.state(configs: Data(#"{"mode":"Global","mode-list":["Rule","Global","Direct"]}"#.utf8),
                                                    proxies: direct, core: .singbox))
        XCTAssertFalse(singbox.globalEndsDirect)
        XCTAssertNil(singbox.globalNode)
        XCTAssertEqual(singbox.mode, .global)
    }

    func testWhetherAConnectionWentThroughANodeIsReadFromItsChain() throws {
        let table = try XCTUnwrap(ClientAPI.decodeProxies(proxies))
        let connections = try XCTUnwrap(ClientAPI.decodeConnections(Data("""
        {"downloadTotal": 1, "uploadTotal": 2, "connections": [
          {"id": "1", "metadata": {"network": "tcp", "host": "checkip.example", "destinationIP": "", "process": "zonecloak"},
           "chains": ["Node B", "Auto", "Proxy"], "rule": "Match", "rulePayload": ""},
          {"id": "2", "metadata": {"network": "tcp", "host": "direct.example"}, "chains": ["DIRECT"], "rule": "GeoIP", "rulePayload": "CN"},
          {"id": "3", "metadata": {"network": "tcp", "host": "selected-direct.example"}, "chains": ["Proxy", "DIRECT"], "rule": "Match"},
          {"id": "4", "metadata": {"network": "tcp", "host": "blocked.example"}, "chains": ["REJECT"], "rule": "Domain"}
        ]}
        """.utf8)))
        XCTAssertEqual(connections.count, 4)
        XCTAssertEqual(connections[0].process, "zonecloak")
        XCTAssertNil(connections[0].destinationIP, "an empty field is not an address")
        XCTAssertEqual(ClientAPI.wentThroughNode(host: "CHECKIP.example", in: connections, proxies: table), true)
        XCTAssertEqual(ClientAPI.wentThroughNode(host: "direct.example", in: connections, proxies: table), false)
        // Whichever end the client lists first, DIRECT anywhere in the chain is not a node.
        XCTAssertEqual(ClientAPI.wentThroughNode(host: "selected-direct.example", in: connections, proxies: table), false)
        XCTAssertEqual(ClientAPI.wentThroughNode(host: "blocked.example", in: connections, proxies: table), false)
        XCTAssertNil(ClientAPI.wentThroughNode(host: "gone.example", in: connections, proxies: table), "not listed: cannot tell")
        XCTAssertEqual(ClientAPI.decodeConnections(Data(#"{"connections": null}"#.utf8)), [])
        XCTAssertEqual(ClientAPI.decodeConnections(Data(#"{"memory": 1}"#.utf8)), [])
        XCTAssertNil(ClientAPI.decodeConnections(Data(#"{"connections": "x"}"#.utf8)))
    }
}
