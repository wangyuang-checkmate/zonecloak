import XCTest
@testable import ZCCore

/// The read-only interface of the VPN client. The answers below are shaped after mihomo's API
/// documentation (field names and meanings); answers recorded from a real client come with
/// experiment K1.
final class ClientAPITests: XCTestCase {
    func testOnlyAnAddressOnThisMacIsAccepted() {
        for address in ["127.0.0.1:9090", "http://127.0.0.1:9090", "http://127.0.0.1:9090/", " localhost:9097 ", "[::1]:9090"] {
            XCTAssertNotNil(ClientEndpoint(kind: .mihomo, address: address), address)
        }
        XCTAssertEqual(ClientEndpoint(kind: .mihomo, address: "localhost:9097")?.host, "127.0.0.1")
        XCTAssertEqual(ClientEndpoint(kind: .mihomo, address: "[::1]:9090")?.url(.configs), "http://[::1]:9090/configs")
        // The secret goes with every request: never to another machine, never over another scheme.
        for address in ["192.168.1.2:9090", "example.com:9090", "https://127.0.0.1:9090", "127.0.0.1", "127.0.0.1:0",
                        "127.0.0.1:70000", "127.0.0.1:9090/ui", "user@127.0.0.1:9090", "127.0.0.1:09090", "127.0.0.1:9090?x",
                        "::1:9090", "", "http://"] {
            XCTAssertNil(ClientEndpoint(kind: .mihomo, address: address), address)
        }
    }

    func testRequestsAreThreeReadsAndTheSecretIsOnlyAHeader() throws {
        let endpoint = try XCTUnwrap(ClientEndpoint(kind: .mihomo, address: "127.0.0.1:9090"))
        XCTAssertEqual(ClientAPI.Path.allCases.map { endpoint.url($0) },
                       ["http://127.0.0.1:9090/configs", "http://127.0.0.1:9090/proxies", "http://127.0.0.1:9090/connections"])
        XCTAssertEqual(ClientAPI.headers(secret: "s3cret")["Authorization"], "Bearer s3cret")
        XCTAssertNil(ClientAPI.headers(secret: "")["Authorization"], "no secret configured: no header")
        for path in ClientAPI.Path.allCases { XCTAssertFalse(endpoint.url(path).contains("s3cret")) }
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
        XCTAssertNil(ClientAPI.decodeProxies(Data(#"{"providers": {}}"#.utf8)))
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
