import XCTest
@testable import ZCCore

/// Finding the VPN client's control interface with nothing from the user: which places are
/// tried, in which order, which are trusted, and how the answers are put together.
final class ClientDiscoveryTests: XCTestCase {
    private let uid: UInt32 = 501
    private let home = "/Users/u"
    private let tmp = "/var/folders/ab/cd/T"

    /// A made-up Mac: running bundle ids, processes, files, and sockets with their owners.
    private struct Mac {
        var bundles: Set<String> = []
        var processes: [DiscoveryFacts.Process] = []
        var files: [String: Data] = [:]
        var sockets: [String: UInt32] = [:]
        var reads: [String] = []
    }

    private func facts(_ mac: Mac, recordReads: ((String) -> Void)? = nil) -> DiscoveryFacts {
        let names = Set(mac.files.keys).union(mac.sockets.keys)
        return DiscoveryFacts(
            uid: uid, home: home, tempDirectory: tmp + "/", runningBundleIDs: mac.bundles, processes: mac.processes,
            list: { directory in
                names.filter { ClientDiscovery.directory(of: $0) == directory }.map { String($0.dropFirst(directory.count + 1)) }
            },
            socketOwner: { mac.sockets[$0] },
            read: { path in
                recordReads?(path)
                return mac.files[path]
            })
    }

    private func yaml(_ text: String) -> Data { Data(text.utf8) }

    func testNothingRunningFindsNothing() {
        let found = ClientDiscovery.candidates(facts(Mac()))
        XCTAssertEqual(found, [])
        XCTAssertEqual(ClientDiscovery.recognised(facts(Mac())), [])
    }

    func testAClientsSocketIsFoundWithoutASecret() {
        var mac = Mac()
        mac.bundles = ["io.github.clash-verge-rev.clash-verge-rev"]
        mac.sockets[tmp + "/verge-mihomo.sock"] = uid
        let found = ClientDiscovery.candidates(facts(mac))
        XCTAssertEqual(found.first, ClientCandidate(endpoint: ClientEndpoint(address: .unix(path: tmp + "/verge-mihomo.sock"), dialect: .clash),
                                                    clientID: "clash-verge-rev", source: .socket))
        XCTAssertEqual(found.first?.endpoint.headers["Authorization"], nil)
    }

    func testOnlySocketsOfThisUserOrRootAreTrusted() {
        var mac = Mac()
        mac.sockets["/tmp/clashx_meta_ab12c.sock"] = 0          // ClashX Meta's root core
        mac.sockets["/tmp/clashx_meta_evil1.sock"] = 502        // another user's planted socket
        mac.sockets["/var/run/clash-verge-service/users/501/verge-mihomo.sock"] = uid
        let paths = ClientDiscovery.candidates(facts(mac)).map(\.endpoint.address)
        XCTAssertEqual(paths, [.unix(path: "/var/run/clash-verge-service/users/501/verge-mihomo.sock"),
                               .unix(path: "/tmp/clashx_meta_ab12c.sock")],
                       "sockets count whichever client is running; a socket of another user never does")
    }

    func testSocketPatternsDoNotReachOtherPrograms() {
        var mac = Mac()
        mac.sockets["/tmp/mihomo-party-501-4242.sock"] = 0
        mac.sockets["/tmp/mihomo-party-helper.sock"] = 0         // the helper's own API, not mihomo's
        mac.sockets["/tmp/mihomo-party-502-1.sock"] = 0          // another user's core
        mac.sockets["/tmp/FlClashSocket_17.sock"] = uid          // FlClash's private channel
        let paths = ClientDiscovery.candidates(facts(mac)).map(\.endpoint.address)
        XCTAssertEqual(paths, [.unix(path: "/tmp/mihomo-party-501-4242.sock")])
    }

    func testACoresCommandLineNamesItsInterfaces() {
        var mac = Mac()
        let appHome = home + "/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev"
        mac.processes = [
            DiscoveryFacts.Process(pid: 10, uid: uid, name: "verge-mihomo",
                                   argv: ["verge-mihomo", "-d", appHome, "-f", appHome + "/clash-verge.yaml",
                                          "-ext-ctl-unix", tmp + "/verge-mihomo.sock"]),
            DiscoveryFacts.Process(pid: 11, uid: uid, name: "mihomo",
                                   argv: ["/opt/mihomo", "-d", "/opt/m", "--ext-ctl=127.0.0.1:9097", "-secret", "abc"]),
            // Another user's core: the kernel would not show its command line, and it is not ours.
            DiscoveryFacts.Process(pid: 12, uid: 502, name: "mihomo", argv: ["mihomo", "-ext-ctl", "127.0.0.1:9999"]),
            // Relative paths depend on a working directory that is not known.
            DiscoveryFacts.Process(pid: 13, uid: uid, name: "mihomo", argv: ["mihomo", "-f", "conf.yaml"]),
        ]
        mac.sockets[tmp + "/verge-mihomo.sock"] = uid
        mac.files["/opt/m/config.yaml"] = yaml("external-controller-unix: run/m.sock\n")
        mac.sockets["/opt/m/run/m.sock"] = uid
        mac.files[home + "/.config/mihomo/config.yaml"] = yaml("external-controller: :9191\n")
        let found = ClientDiscovery.candidates(facts(mac))
        XCTAssertEqual(found.map(\.endpoint.address), [
            .unix(path: tmp + "/verge-mihomo.sock"),           // found as a socket first
            .unix(path: "/opt/m/run/m.sock"),                  // relative to -d, from the default settings file
            .tcp(host: "127.0.0.1", port: 9097),
        ])
        XCTAssertEqual(found[0].source, .socket)
        XCTAssertEqual(found[2].endpoint.secret, "abc")
        XCTAssertEqual(found[2].source, .commandLine)
    }

    func testACoreWithoutFlagsIsReadFromItsDefaultHome() {
        var mac = Mac()
        mac.processes = [DiscoveryFacts.Process(pid: 9, uid: uid, name: "mihomo", argv: ["mihomo"])]
        mac.files[home + "/.config/mihomo/config.yaml"] = yaml("""
        mixed-port: 7890
        external-controller: '0.0.0.0:9090'   # dashboard
        secret: "p@ss\\"word"
        """)
        let found = ClientDiscovery.candidates(facts(mac))
        XCTAssertEqual(found, [ClientCandidate(endpoint: ClientEndpoint(address: .tcp(host: "127.0.0.1", port: 9090), dialect: .clash,
                                                                         secret: "p@ss\"word"),
                                               clientID: nil, source: .commandLine)])
    }

    func testSettingsFilesOfRunningClientsGiveAddressAndSecret() throws {
        var mac = Mac()
        mac.bundles = ["moe.elaina.clash.nyanpasu", "apple.hiddify.com", "com.follow.clash"]
        mac.files[home + "/Library/Application Support/Clash Nyanpasu/config/runtime/clash-config.yaml"] =
            yaml("mode: rule\nexternal-controller: 127.0.0.1:17651\nsecret: 9f6c-uuid\n")
        mac.files[home + "/Library/Application Support/apple.hiddify.com/data/current-config.json"] =
            Data(#"{"experimental":{"clash_api":{"external_controller":"127.0.0.1:16756","secret":"rnd16"}}}"#.utf8)
        let flutter = #"{"patchClashConfig":{"external-controller":"127.0.0.1:9090","secret":"flsecret","mode":"rule"}}"#
        mac.files[home + "/Library/Preferences/com.follow.clash.plist"] =
            try PropertyListSerialization.data(fromPropertyList: ["flutter.config": flutter], format: .binary, options: 0)
        let found = ClientDiscovery.candidates(facts(mac))
        let byClient = Dictionary(grouping: found, by: { $0.clientID ?? "" })
        XCTAssertEqual(byClient["clash-nyanpasu"]?.map(\.endpoint), [
            ClientEndpoint(address: .tcp(host: "127.0.0.1", port: 17651), dialect: .clash, secret: "9f6c-uuid"),
            ClientEndpoint(address: .tcp(host: "127.0.0.1", port: 17650), dialect: .clash),   // its default port, last
        ])
        XCTAssertEqual(byClient["hiddify"]?.map(\.endpoint),
                       [ClientEndpoint(address: .tcp(host: "127.0.0.1", port: 16756), dialect: .clash, secret: "rnd16")])
        XCTAssertEqual(byClient["flclash"]?.map(\.endpoint),
                       [ClientEndpoint(address: .tcp(host: "127.0.0.1", port: 9090), dialect: .clash, secret: "flsecret")])
        XCTAssertTrue(found.allSatisfy { $0.source == .settingsFile || $0.source == .defaultPort })
    }

    func testSettingsFilesOfClientsThatAreNotRunningAreNotRead() {
        var mac = Mac()
        mac.files[home + "/Library/Application Support/mihomo-party/work/config.yaml"] = yaml("external-controller: 127.0.0.1:9090\n")
        var reads: [String] = []
        XCTAssertEqual(ClientDiscovery.candidates(facts(mac, recordReads: { reads.append($0) })), [])
        XCTAssertEqual(reads, [], "nothing of another program's is read without a reason")
    }

    func testSurgesProfileNamesItsHTTPAPI() throws {
        var mac = Mac()
        mac.bundles = ["com.nssurge.surge-mac"]
        mac.files[home + "/Library/Application Support/com.nssurge.surge-mac/KDDefaults.plist"] =
            try PropertyListSerialization.data(fromPropertyList: ["ConfigDirectoryPath": home + "/Surge/", "SelectedConfigName": "Main"],
                                               format: .xml, options: 0)
        mac.files[home + "/Surge/Main.conf"] = yaml("""
        [General]
        loglevel = notify
        http-api = k3y@127.0.0.1:6170
        [Proxy]
        http-api = nope@127.0.0.1:1
        """)
        XCTAssertEqual(ClientDiscovery.candidates(facts(mac)),
                       [ClientCandidate(endpoint: ClientEndpoint(address: .tcp(host: "127.0.0.1", port: 6170), dialect: .surge, secret: "k3y"),
                                        clientID: "surge", source: .settingsFile)])
        XCTAssertNil(SurgeSettings.endpoint("[General]\nhttp-api = k@127.0.0.1:6170\nhttp-api-tls = true\n"), "HTTPS is not spoken")
        XCTAssertNil(SurgeSettings.endpoint("[General]\nhttp-api = k@0.0.0.1:6170\n"))
        XCTAssertNil(SurgeSettings.endpoint("[General]\nhttp-api = @127.0.0.1:6170\n"), "no key")
    }

    func testClientsWithoutAnInterfaceAreRecognisedButNotAsked() {
        var mac = Mac()
        mac.bundles = ["com.loon.Loon", "2dust.v2rayN", "ws.stash.app.mac"]
        XCTAssertEqual(ClientDiscovery.recognised(facts(mac)).map(\.id), ["stash", "v2rayn", "loon"])
        XCTAssertEqual(ClientDiscovery.candidates(facts(mac)),
                       [ClientCandidate(endpoint: ClientEndpoint(address: .tcp(host: "127.0.0.1", port: 9090), dialect: .clash),
                                        clientID: "stash", source: .defaultPort)])
    }

    func testOtherAppsProtectedFoldersAreNeverRead() {
        var mac = Mac()
        let inGroup = home + "/Library/Group Containers/group.io.nekohasekai.sfamt/configs/config_1.json"
        mac.processes = [DiscoveryFacts.Process(pid: 5, uid: uid, name: "sing-box", argv: ["sing-box", "run", "-c", inGroup])]
        mac.files[inGroup] = Data(#"{"experimental":{"clash_api":{"external_controller":"127.0.0.1:9090"}}}"#.utf8)
        var reads: [String] = []
        XCTAssertEqual(ClientDiscovery.candidates(facts(mac, recordReads: { reads.append($0) })), [])
        XCTAssertEqual(reads, [])
        for path in ["/Users/u/Library/Containers/x/a", "/Users/u/Library/Mobile Documents/iCloud~x/a", "relative/a", "/a/../b"] {
            XCTAssertFalse(ClientDiscovery.mayRead(path, home: home), path)
        }
        XCTAssertTrue(ClientDiscovery.mayRead("/Users/u/Library/Application Support/x/config.yaml", home: home))
    }

    func testSingBoxCommandLinesAreFollowed() {
        var mac = Mac()
        mac.processes = [DiscoveryFacts.Process(pid: 5, uid: uid, name: "sing-box",
                                                argv: ["sing-box", "run", "-D", "/opt/sb", "-C", "conf.d"])]
        mac.files["/opt/sb/conf.d/10-api.json"] = Data(#"{"experimental":{"clash_api":{"external_controller":"[::1]:9091","secret":""}}}"#.utf8)
        mac.files["/opt/sb/conf.d/00-in.json"] = Data(#"{"inbounds":[]}"#.utf8)
        XCTAssertEqual(ClientDiscovery.candidates(facts(mac)).map(\.endpoint.address), [.tcp(host: "::1", port: 9091)])
    }

    func testYAMLScalarsAreReadAsWritten() {
        XCTAssertEqual(MihomoSettings.scalar(" 127.0.0.1:9090"), "127.0.0.1:9090")
        XCTAssertEqual(MihomoSettings.scalar(" 127.0.0.1:9090 # comment"), "127.0.0.1:9090")
        XCTAssertEqual(MihomoSettings.scalar(#" "a \"b\" c""#), #"a "b" c"#)
        XCTAssertEqual(MihomoSettings.scalar(" 'it''s'"), "it's")
        XCTAssertEqual(MihomoSettings.scalar(" a#b"), "a#b", "a # without a space before it is part of the value")
        XCTAssertEqual(MihomoSettings.scalar(" ''"), "", "an empty secret is written so")
        XCTAssertNil(MihomoSettings.scalar(" "))
        XCTAssertNil(MihomoSettings.scalar(" ~"))
        XCTAssertNil(MihomoSettings.scalar(" \"unterminated"))
        let read = MihomoSettings.read("""
        # external-controller: 1.1.1.1:1
        dns:
          external-controller: 127.0.0.1:1
        external-controller: 127.0.0.1:9090
        secret: ""
        """)
        XCTAssertEqual(read, MihomoSettings.Read(controller: "127.0.0.1:9090", unixSocket: nil, secret: ""),
                       "only top-level keys count")
    }

    func testGoFlagsAreReadEitherWay() {
        XCTAssertEqual(ClientDiscovery.goFlags(["m", "-m", "--d=/x", "-f", "/y.yaml", "-secret=s", "-ext-ctl", ":9090", "-ext-ui", "ui"]),
                       ["d": "/x", "f": "/y.yaml", "secret": "s", "ext-ctl": ":9090"],
                       "a flag ZoneCloak does not use takes no value with it")
    }

    // MARK: Putting answers together

    private func answers(_ table: [LocalAddress: [String: LocalHTTP.Response]]) -> ClientProbe.Fetch {
        return { address, path, _ in
            guard let byPath = table[address] else { return .failure(.nobodyListens) }
            return byPath[path].map { .success($0) } ?? .success(LocalHTTP.Response(status: 404))
        }
    }

    private func ok(_ json: String) -> LocalHTTP.Response { LocalHTTP.Response(status: 200, body: Data(json.utf8)) }

    private let proxies = #"{"proxies":{"GLOBAL":{"type":"Selector","now":"Tokyo"},"Tokyo":{"type":"Trojan"}}}"#

    func testASocketThatAnswersTellsModeTUNAndNode() {
        let socket = LocalAddress.unix(path: "/tmp/clashx_meta_ab12c.sock")
        let fetch = answers([socket: ["/version": ok(#"{"meta":true,"version":"v1.19.34"}"#),
                                      "/configs": ok(#"{"mode":"global","tun":{"enable":true,"device":"utun9"}}"#),
                                      "/proxies": ok(proxies)]])
        let candidate = ClientCandidate(endpoint: ClientEndpoint(address: socket, dialect: .clash), clientID: "clashx-meta", source: .socket)
        let seen = ClientProbe.observe(running: [], candidates: [candidate], fetch: fetch)
        XCTAssertEqual(seen.status, .read(ClientState(mode: .global, tunEnabled: true, tunDevice: "utun9", globalNode: "Tokyo"),
                                          core: .mihomo, clientID: "clashx-meta", source: .socket))
    }

    func testAnInterfaceThatWantsASecretIsLockedNotAbsent() {
        let port = LocalAddress.tcp(host: "127.0.0.1", port: 9090)
        let fetch = answers([port: ["/version": LocalHTTP.Response(status: 401, body: Data(#"{"message":"Unauthorized"}"#.utf8))]])
        let candidate = ClientCandidate(endpoint: ClientEndpoint(address: port, dialect: .clash), clientID: "stash", source: .defaultPort)
        let stash = ClientCatalog.all.first { $0.id == "stash" }!
        XCTAssertEqual(ClientProbe.observe(running: [stash], candidates: [candidate], fetch: fetch),
                       ClientObservation(running: ["stash"], status: .locked))
        XCTAssertEqual(ClientProbe.observe(running: [stash], candidates: [], fetch: fetch),
                       ClientObservation(running: ["stash"], status: .noInterface))
    }

    func testAnswersThatDisagreeAreNotBelievedUnlessTheTUNSettlesIt() {
        let a = LocalAddress.unix(path: "/tmp/a.sock")
        let b = LocalAddress.tcp(host: "127.0.0.1", port: 9090)
        // b is a sing-box whose rules have a global mode: its mode is read (ClientProbeTests).
        let fetch = answers([
            a: ["/version": ok(#"{"meta":true,"version":"v1"}"#), "/configs": ok(#"{"mode":"global","tun":{"enable":true,"device":"utun4"}}"#)],
            b: ["/version": ok(#"{"version":"sing-box 1.14.6","meta":true}"#),
                "/configs": ok(#"{"mode":"Rule","mode-list":["Rule","Global","Direct"],"tun":null}"#)],
        ])
        let candidates = [ClientCandidate(endpoint: ClientEndpoint(address: a, dialect: .clash), clientID: nil, source: .socket),
                          ClientCandidate(endpoint: ClientEndpoint(address: b, dialect: .clash), clientID: "hiddify", source: .settingsFile)]
        XCTAssertEqual(ClientProbe.observe(running: [], candidates: candidates, fetch: fetch).status, .conflicting)
        XCTAssertEqual(ClientProbe.observe(running: [], candidates: candidates, tunInterface: "utun4", fetch: fetch).status,
                       .read(ClientState(mode: .global, tunEnabled: true, tunDevice: "utun4", globalNode: nil),
                             core: .mihomo, clientID: nil, source: .socket))
    }

    func testTheSameClientSeenTwiceIsOneAnswer() {
        let a = LocalAddress.unix(path: "/tmp/a.sock")
        let b = LocalAddress.tcp(host: "127.0.0.1", port: 9097)
        let same: [String: LocalHTTP.Response] = ["/version": ok(#"{"meta":true,"version":"v1"}"#),
                                                  "/configs": ok(#"{"mode":"rule","tun":{"enable":false}}"#), "/proxies": ok(proxies)]
        let fetch = answers([a: same, b: same])
        let candidates = [ClientCandidate(endpoint: ClientEndpoint(address: a, dialect: .clash), clientID: nil, source: .socket),
                          ClientCandidate(endpoint: ClientEndpoint(address: b, dialect: .clash), clientID: "clash-verge-rev", source: .commandLine)]
        XCTAssertEqual(ClientProbe.observe(running: [], candidates: candidates, fetch: fetch).status,
                       .read(ClientState(mode: .rule, tunEnabled: false, globalNode: "Tokyo"), core: .mihomo,
                             clientID: "clash-verge-rev", source: .socket))
    }

    func testSomethingElseOnThePortIsIgnored() {
        let port = LocalAddress.tcp(host: "127.0.0.1", port: 9090)
        let fetch = answers([port: ["/version": ok("<html>a dashboard</html>")]])
        XCTAssertEqual(ClientProbe.read(ClientEndpoint(address: port, dialect: .clash), fetch: fetch), .notUnderstood)
        XCTAssertEqual(ClientProbe.read(ClientEndpoint(address: .unix(path: "/x"), dialect: .clash), fetch: fetch), .unreachable)
    }

    func testSurgeIsAskedInItsOwnDialect() {
        let port = LocalAddress.tcp(host: "127.0.0.1", port: 6170)
        var headersSeen: [String: String] = [:]
        let fetch: ClientProbe.Fetch = { address, path, headers in
            headersSeen = headers
            return address == port && path == "/v1/outbound" ? .success(self.ok(#"{"mode":"proxy"}"#)) : .failure(.nobodyListens)
        }
        XCTAssertEqual(ClientProbe.read(ClientEndpoint(address: port, dialect: .surge, secret: "k"), fetch: fetch),
                       .answered(ClientState(mode: .global, tunEnabled: nil, globalNode: nil), core: .surge))
        XCTAssertEqual(headersSeen["X-Key"], "k")
    }
}
