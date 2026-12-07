import XCTest
@testable import ZCCore

/// A VPN with its own daemon: the catalogue entry, what its tool's output parses to, the closed
/// list of command lines, and who may be taken for its daemon.
final class DaemonVPNTests: XCTestCase {
    static let bundle = "/Applications/Mullvad VPN.app"
    static let daemonPath = bundle + "/Contents/Resources/mullvad-daemon"
    static let toolPath = bundle + "/Contents/Resources/mullvad"

    /// A file system where root installed the bundle: / and the bundle's tree root's and closed,
    /// /Applications writable by its group as on every Mac. `changes` replaces single entries.
    static func stat(_ changes: [String: FileOwnership?] = [:]) -> (String) -> FileOwnership? {
        var table: [String: FileOwnership] = [
            "/": FileOwnership(uid: 0, mode: 0o40755, isSymbolicLink: false),
            "/Applications": FileOwnership(uid: 0, mode: 0o40775, isSymbolicLink: false),
        ]
        var current = bundle
        table[current] = FileOwnership(uid: 0, mode: 0o40755, isSymbolicLink: false)
        for part in ["Contents", "Resources"] {
            current += "/" + part
            table[current] = FileOwnership(uid: 0, mode: 0o40755, isSymbolicLink: false)
        }
        table[daemonPath] = FileOwnership(uid: 0, mode: 0o100755, isSymbolicLink: false)
        table[toolPath] = FileOwnership(uid: 0, mode: 0o100755, isSymbolicLink: false)
        for (path, value) in changes { table[path] = value }
        return { table[$0] }
    }

    static func json(_ text: String) -> Data { Data(text.utf8) }

    // 203.0.113.0/24 and 198.51.100.0/24 are documentation ranges: no real exit has such an address.
    static let connected = """
    {"state":"connected","details":{"endpoint":{"endpoint":{"address":"198.51.100.7:51820","protocol":"udp"},\
    "tunnel_type":"wireguard","quantum_resistant":false,"proxy":null,"obfuscation":null,"entry_endpoint":null,\
    "tunnel_interface":"utun4","daita":false},"location":{"ipv4":"203.0.113.9","ipv6":null,"country":"A","city":"B",\
    "latitude":1.5,"longitude":2.5,"mullvad_exit_ip":true,"hostname":"xx-yyy-wg-001","bridge_hostname":null,\
    "entry_hostname":null,"obfuscator_hostname":null},"feature_indicators":[]}}
    """

    // MARK: The catalogue

    func testTheCatalogueKnowsMullvadAsAKindOfItsOwn() throws {
        let client = try XCTUnwrap(ClientCatalog.all.first { $0.id == "mullvad" })
        XCTAssertEqual(client.name, "Mullvad VPN")
        XCTAssertEqual(client.bundleIDs, ["net.mullvad.vpn"])
        XCTAssertEqual(client.daemon?.daemonName, "mullvad-daemon")
        XCTAssertEqual(client.daemon?.daemonPath, Self.daemonPath)
        XCTAssertEqual(client.daemon?.toolPath, Self.toolPath)
        // Not a Clash-type client: no controller to find, no core whose command line is read.
        XCTAssertTrue(client.locators.isEmpty)
        XCTAssertTrue(client.coreNames.isEmpty)
        XCTAssertFalse(client.noInterface)
        XCTAssertFalse(ClientCatalog.wantsCommandLine(processName: "mullvad-daemon"))
        XCTAssertEqual(ClientCatalog.daemonVPNs.map(\.id), ["mullvad"], "the kind has one member")
        XCTAssertEqual(ClientCatalog.daemonVPN(id: "mullvad")?.id, "mullvad")
        XCTAssertNil(ClientCatalog.daemonVPN(id: "stash"))
        XCTAssertNil(ClientCatalog.daemonVPN(id: nil))
        for other in ClientCatalog.all where other.id != "mullvad" { XCTAssertNil(other.daemon, other.id) }
        // The app is the client's by its bundle identifier: never frozen, never a protected app.
        XCTAssertTrue(ClientIdentity.isClientBundleID("net.mullvad.vpn"))
        XCTAssertTrue(ClientIdentity.isClientBundleID("NET.Mullvad.VPN"))
        XCTAssertLessThanOrEqual("mullvad-daemon".utf8.count, FreezeScope.kernelNameLength)
    }

    func testTheClientIsRecognisedByItsWindowOrByRootsDaemon() {
        func facts(bundles: Set<String>, processes: [DiscoveryFacts.Process]) -> DiscoveryFacts {
            DiscoveryFacts(uid: 501, home: "/Users/u", tempDirectory: "/tmp/u", runningBundleIDs: bundles, processes: processes,
                           list: { _ in [] }, socketOwner: { _ in nil }, read: { _ in nil })
        }
        let daemon = DiscoveryFacts.Process(pid: 90, uid: 0, name: "mullvad-daemon", argv: nil)
        XCTAssertEqual(ClientDiscovery.recognised(facts(bundles: ["net.mullvad.vpn"], processes: [])).map(\.id), ["mullvad"])
        XCTAssertEqual(ClientDiscovery.recognised(facts(bundles: [], processes: [daemon])).map(\.id), ["mullvad"],
                       "the daemon runs while the window is closed")
        // A program of that name which the user runs is nobody's daemon.
        let own = DiscoveryFacts.Process(pid: 91, uid: 501, name: "mullvad-daemon", argv: ["mullvad-daemon"])
        XCTAssertEqual(ClientDiscovery.recognised(facts(bundles: [], processes: [own])).map(\.id), [])
        XCTAssertEqual(ClientDiscovery.recognised(facts(bundles: [], processes: [])).map(\.id), [])
        // Nothing to ask over a socket: discovery offers no candidate, with or without the daemon.
        XCTAssertEqual(ClientDiscovery.candidates(facts(bundles: ["net.mullvad.vpn"], processes: [daemon, own])), [])
    }

    // MARK: The status

    func testAConnectedStatusIsReadInFull() {
        XCTAssertEqual(DaemonVPNStatus.parse(Self.json(Self.connected)),
                       .read(DaemonVPNStatus(state: .connected, tunnelInterface: "utun4", exitIPv4: IPAddress("203.0.113.9"),
                                             isOwnExit: true, relay: "xx-yyy-wg-001", lockedDown: nil)))
    }

    func testEveryStateOfTheClosedSetAndNoOther() {
        for state in DaemonVPNState.allCases {
            XCTAssertEqual(DaemonVPNStatus.parse(Self.json(#"{"state":"\#(state.rawValue)"}"#)), .read(DaemonVPNStatus(state: state)))
        }
        XCTAssertEqual(DaemonVPNStatus.parse(Self.json(#"{"state":"Connected"}"#)), .read(DaemonVPNStatus(state: .connected)),
                       "the case of the word is not what counts")
        for word in ["", "online", "connected ", "connected\\u0000", "blocked", "true"] {
            XCTAssertEqual(DaemonVPNStatus.parse(Self.json(#"{"state":"\#(word)"}"#)), .unreadable, word)
        }
        XCTAssertTrue(DaemonVPNState.connecting.isTransition)
        XCTAssertTrue(DaemonVPNState.disconnecting.isTransition)
        XCTAssertEqual(DaemonVPNState.allCases.filter(\.isTransition).count, 2)
    }

    func testTheShapesOfOtherVersions() {
        let table: [(String, DaemonVPNStatus, String)] = [
            // Disconnecting carries a word, not an object.
            (#"{"state":"disconnecting","details":"nothing"}"#, DaemonVPNStatus(state: .disconnecting), "details is a word"),
            (#"{"state":"disconnected","details":{"location":null,"locked_down":true}}"#,
             DaemonVPNStatus(state: .disconnected, lockedDown: true), "disconnected and locked down"),
            (#"{"state":"disconnected","locked_down":false}"#, DaemonVPNStatus(state: .disconnected, lockedDown: false), "flat"),
            (#"{"state":"connected","details":{"tunnel_interface":"utun12","location":{"ipv4":"203.0.113.9"}}}"#,
             DaemonVPNStatus(state: .connected, tunnelInterface: "utun12", exitIPv4: IPAddress("203.0.113.9")), "interface in details"),
            (#"{"state":"connected","tunnel_interface":"utun0","ipv4":"203.0.113.9","mullvad_exit_ip":false}"#,
             DaemonVPNStatus(state: .connected, tunnelInterface: "utun0", exitIPv4: IPAddress("203.0.113.9"), isOwnExit: false), "all flat"),
            (#"{"state":"connected","endpoint":{"tunnel_interface":"utun3"},"location":{"mullvad_exit_ip":true}}"#,
             DaemonVPNStatus(state: .connected, tunnelInterface: "utun3", isOwnExit: true), "beside the state"),
            (#"{"state":"connected","details":{"endpoint":{},"location":{}},"more":[1,2,{"a":null}]}"#,
             DaemonVPNStatus(state: .connected), "nothing but the state, and keys nobody asked about"),
            (#"{"state":"error","details":{"cause":{"reason":"x"},"block_failure":null}}"#, DaemonVPNStatus(state: .error), "error"),
        ]
        for (text, expected, name) in table {
            XCTAssertEqual(DaemonVPNStatus.parse(Self.json(text)), .read(expected), name)
        }
    }

    func testValuesThatAreNotWhatTheyShouldBeAreNotKnown() {
        func status(_ fields: String) -> DaemonVPNStatus? {
            guard case .read(let status) = DaemonVPNStatus.parse(Self.json(#"{"state":"connected","details":{\#(fields)}}"#)) else { return nil }
            return status
        }
        let interfaces = ["en0", "utun", "utun1234", "utun-1", "utun1 ", " utun1", "utun１", "UTUN1", "utun1;id", "utun1\\n", "lo0", "ipsec0", ""]
        for name in interfaces {
            XCTAssertEqual(status(#""endpoint":{"tunnel_interface":"\#(name)"}"#), DaemonVPNStatus(state: .connected), "interface \(name)")
        }
        for name in ["utun0", "utun7", "utun42", "utun999"] {
            XCTAssertEqual(status(#""endpoint":{"tunnel_interface":"\#(name)"}"#)?.tunnelInterface, name)
        }
        XCTAssertEqual(status(#""endpoint":{"tunnel_interface":7}"#), DaemonVPNStatus(state: .connected))
        XCTAssertEqual(status(#""endpoint":{"tunnel_interface":["utun1"]}"#), DaemonVPNStatus(state: .connected))
        // An address: IPv4, and one a service on the internet can see.
        for text in ["", "203.0.113", "203.0.113.9.1", "203.0.113.9 ", "2001:db8::1", "10.0.0.1", "127.0.0.1", "192.168.1.1", "0.0.0.0",
                     "100.64.0.1", "169.254.1.1", "255.255.255.255", "203.0.113.9/32", "localhost", "0x7f.1"] {
            XCTAssertEqual(status(#""location":{"ipv4":"\#(text)"}"#), DaemonVPNStatus(state: .connected), "address \(text)")
        }
        XCTAssertEqual(status(#""location":{"ipv4":3405803785}"#), DaemonVPNStatus(state: .connected))
        // A switch is a JSON boolean: not a number, not a word.
        for value in ["1", "0", "\"true\"", "\"yes\"", "null", "[true]"] {
            XCTAssertNil(status(#""location":{"mullvad_exit_ip":\#(value)},"locked_down":\#(value)"#)?.isOwnExit, value)
            XCTAssertNil(status(#""location":{"mullvad_exit_ip":\#(value)},"locked_down":\#(value)"#)?.lockedDown, value)
        }
        for name in ["a b", "x.y", "名字", "a/b", String(repeating: "a", count: 64), ""] {
            XCTAssertNil(status(#""location":{"hostname":"\#(name)"}"#)?.relay, name)
        }
        // The place a current version puts a field goes before a stray one further out.
        XCTAssertEqual(DaemonVPNStatus.parse(Self.json(
            #"{"state":"connected","tunnel_interface":"utun9","details":{"endpoint":{"tunnel_interface":"en0"}}}"#)),
            .read(DaemonVPNStatus(state: .connected)), "the innermost place decides, also when its value is no interface")
    }

    func testGarbageIsUnreadable() {
        let garbage: [Data] = [
            Data(), Self.json(" "), Self.json("connected"), Self.json("null"), Self.json("true"), Self.json("7"), Self.json("[]"),
            Self.json(#"["connected"]"#), Self.json("{}"), Self.json(#"{"state":null}"#), Self.json(#"{"state":7}"#),
            Self.json(#"{"state":true}"#), Self.json(#"{"state":["connected"]}"#), Self.json(#"{"state":{"state":"connected"}}"#),
            Self.json(#"{"State":"connected"}"#), Self.json(#"{"state":"connected""#), Self.json(#"{"state":"connected"} trailing"#),
            Self.json("Connected to xx-yyy-wg-001 in B, A"), Data([0xFF, 0xFE, 0x00]), Data(repeating: 0, count: 64),
            Self.json(String(repeating: "[", count: 5000)), Self.json(String(repeating: #"{"state":"#, count: 2000)),
        ]
        for (index, data) in garbage.enumerated() {
            XCTAssertEqual(DaemonVPNStatus.parse(data), .unreadable, "case \(index)")
        }
    }

    func testOutputOverTheCapIsUnreadable() {
        func padded(to count: Int) -> Data {
            let head = #"{"state":"connected","pad":""#, tail = #""}"#
            return Self.json(head + String(repeating: "a", count: count - head.utf8.count - tail.utf8.count) + tail)
        }
        XCTAssertEqual(DaemonVPNStatus.maxBytes, 64 * 1024)
        XCTAssertEqual(padded(to: DaemonVPNStatus.maxBytes).count, DaemonVPNStatus.maxBytes)
        XCTAssertEqual(DaemonVPNStatus.parse(padded(to: DaemonVPNStatus.maxBytes)), .read(DaemonVPNStatus(state: .connected)))
        XCTAssertEqual(DaemonVPNStatus.parse(padded(to: DaemonVPNStatus.maxBytes + 1)), .unreadable)
    }

    func testTheStatusPrintsNoAddressAndNoName() {
        guard case .read(let status) = DaemonVPNStatus.parse(Self.json(Self.connected)) else { return XCTFail("not read") }
        for text in ["\(status)", String(describing: status), String(reflecting: status), "\(DaemonVPNReading.read(status))"] {
            XCTAssertFalse(text.contains("203.0.113"), text)
            XCTAssertFalse(text.contains("xx-yyy"), text)
            XCTAssertFalse(text.contains("utun4"), text)
        }
    }

    // MARK: Lockdown

    func testTheLockdownWord() {
        let table: [(String, Bool?)] = [
            ("Block traffic when the VPN is disconnected: on\n", true),
            ("Block traffic when the VPN is disconnected: off\n", false),
            ("Lockdown mode: enabled", true), ("lockdown mode: DISABLED\r\n", false), ("on", true), ("off", false),
            ("", nil), ("\n\n", nil), ("maybe", nil), ("on\noff", nil), ("Lockdown mode: on\nAnother line: off", nil),
            ("turned on by the user", nil), ("{\"lockdown\":true}", nil),
        ]
        for (text, expected) in table {
            XCTAssertEqual(DaemonVPNStatus.parseLockdown(Self.json(text)), expected, text)
        }
        XCTAssertEqual(DaemonVPNStatus.parseLockdown(Self.json(String(repeating: "a", count: 4092) + ": on")), true, "at the cap")
        XCTAssertNil(DaemonVPNStatus.parseLockdown(Self.json(String(repeating: "a", count: 4093) + ": on")), "over the cap")
        XCTAssertNil(DaemonVPNStatus.parseLockdown(Data([0xFF, 0x6F, 0x6E])))
    }

    // MARK: Split tunnelling

    func testTheExcludedPaths() {
        let table: [(String, [String]?, String)] = [
            ("Excluded applications:\n/Applications/A.app\n/Applications/B.app/Contents/MacOS/B\n",
             ["/Applications/A.app", "/Applications/B.app/Contents/MacOS/B"], "a heading and two paths"),
            ("Split tunneling state: on\nExcluded applications:\n    /Applications/A.app\n", ["/Applications/A.app"], "indented"),
            ("Split tunneling state: off\nExcluded applications:\n/Applications/A.app\n", [], "switched off: nothing is excluded"),
            ("Split tunneling state: disabled\n", [], "switched off, no list"),
            ("Excluded applications:\n", [], "a heading and nothing under it"),
            ("/Applications/A.app\r\n/Applications/A.app\r\n", ["/Applications/A.app"], "no heading, the same path twice"),
            ("/Applications/My App.app\n", ["/Applications/My App.app"], "a space in a name"),
            ("", nil, "nothing at all"), ("\n\n", nil, "empty lines"), ("no such command\n", nil, "words that say nothing"),
            ("error: unrecognized subcommand 'list'\n", nil, "the tool's own error"),
            ("Excluded applications:\n/Applications/../etc/A.app\n", nil, "a path that climbs"),
            ("Excluded applications:\n/Applications/A.app\u{0}\n", nil, "a control character"),
            ("Excluded applications:\n/Applications/\u{1B}[2JA.app\n", nil, "an escape sequence"),
        ]
        for (text, expected, name) in table {
            XCTAssertEqual(DaemonVPNStatus.parseSplitTunnel(Self.json(text)), expected, name)
        }
        XCTAssertNil(DaemonVPNStatus.parseSplitTunnel(Data([0x2F, 0xFF, 0xFE])), "not text")
        XCTAssertNil(DaemonVPNStatus.parseSplitTunnel(Self.json("/" + String(repeating: "a", count: 1024) + "\n")), "a path too long")
        let many = (0...DaemonVPNStatus.maxExcluded).map { "/Applications/A\($0).app" }.joined(separator: "\n")
        XCTAssertNil(DaemonVPNStatus.parseSplitTunnel(Self.json(many)), "more paths than are kept")
        XCTAssertNil(DaemonVPNStatus.parseSplitTunnel(Self.json("/a\n" + String(repeating: " ", count: DaemonVPNStatus.maxBytes))), "over the cap")
    }

    func testWhichProtectedAppsTheExcludedPathsCover() {
        let browser = ProtectedApp(bundleID: "org.example.browser", bundlePath: "/Applications/Browser.app")
        let chat = ProtectedApp(bundleID: "org.example.chat", bundlePath: "/Users/u/Applications/Chat.app")
        let linked = ProtectedApp(bundleID: "org.example.linked", bundlePath: "/Applications/Linked.app",
                                  resolvedBundlePath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Linked.app")
        let apps = [browser, chat, linked]
        let table: [([String], [BundleID], String)] = [
            ([], [], "nothing excluded"),
            (["/Applications/Other.app"], [], "another app"),
            (["/Applications/Browser.app"], ["org.example.browser"], "the bundle itself"),
            (["/Applications/Browser.app/"], ["org.example.browser"], "with a slash at the end"),
            (["/applications/browser.APP"], ["org.example.browser"], "in another case"),
            (["/Applications/Browser.app/Contents/MacOS/browser"], ["org.example.browser"], "a program inside it"),
            (["/Applications/Browser.app2"], [], "a name that only begins the same"),
            (["/Applications/Browser"], [], "a name that is only its beginning"),
            (["/Users/u/Applications"], ["org.example.chat"], "the folder it lies in"),
            (["/System/Volumes/Preboot/Cryptexes/App/System/Applications/Linked.app/Contents/MacOS/Linked"], ["org.example.linked"],
             "by the path the helper resolved"),
            (["/Applications/Linked.app", "/Applications/Browser.app"], ["org.example.browser", "org.example.linked"], "in the apps' order"),
            (["/"], [], "the root alone names nothing"),
        ]
        for (excluded, expected, name) in table {
            XCTAssertEqual(DaemonVPNStatus.excludedApps(excluded, among: apps), expected, name)
        }
    }

    // MARK: The command lines

    func testTheCommandLinesAreAClosedListOfFixedWords() throws {
        let client = DaemonVPNClient.mullvad
        XCTAssertEqual(client.commands.map(\.kind), DaemonVPNCommand.Kind.allCases, "one command of each kind, and no other")
        let expected: [DaemonVPNCommand.Kind: [String]] = [
            .status: ["status", "-j"], .splitTunnel: ["split-tunnel", "list"], .lockdown: ["lockdown-mode", "get"], .connect: ["connect"],
        ]
        for kind in DaemonVPNCommand.Kind.allCases {
            let command = try XCTUnwrap(client.command(kind))
            XCTAssertEqual(command.arguments, expected[kind], kind.rawValue)
            XCTAssertEqual(command.changes, kind == .connect, "only connecting changes anything")
            XCTAssertTrue((1...15).contains(command.timeout), kind.rawValue)
            XCTAssertTrue((1...DaemonVPNStatus.maxBytes).contains(command.outputCap), kind.rawValue)
            let run = try XCTUnwrap(DaemonVPNCommand.invocation(kind, client: client, stat: Self.stat()))
            XCTAssertEqual(run, DaemonVPNInvocation(executable: Self.toolPath, arguments: command.arguments, timeout: command.timeout,
                                                    outputCap: command.outputCap))
        }
        XCTAssertFalse(Self.toolPath.hasPrefix("/usr/local"), "never the link in /usr/local/bin")
    }

    func testAToolTheUserCouldHaveReplacedIsNotRun() {
        let mine = FileOwnership(uid: 501, mode: 0o100755, isSymbolicLink: false)
        let table: [([String: FileOwnership?], String)] = [
            ([Self.toolPath: mine], "the tool is the user's"),
            ([Self.toolPath: FileOwnership(uid: 0, mode: 0o100775, isSymbolicLink: false)], "writable by its group"),
            ([Self.toolPath: FileOwnership(uid: 0, mode: 0o100757, isSymbolicLink: false)], "writable by everyone"),
            ([Self.toolPath: FileOwnership(uid: 0, mode: 0o120755, isSymbolicLink: true)], "a link"),
            ([Self.toolPath: FileOwnership?.none], "not there"),
            ([Self.bundle: FileOwnership(uid: 501, mode: 0o40755, isSymbolicLink: false)], "the bundle is the user's"),
            ([Self.bundle: FileOwnership(uid: 0, mode: 0o40775, isSymbolicLink: false)], "the bundle is writable by its group"),
            ([Self.bundle: FileOwnership(uid: 0, mode: 0o120755, isSymbolicLink: true)], "the bundle is a link"),
            ([Self.bundle + "/Contents/Resources": FileOwnership(uid: 501, mode: 0o40755, isSymbolicLink: false)], "a folder inside is the user's"),
            (["/Applications": FileOwnership(uid: 0, mode: 0o40777, isSymbolicLink: false)], "/Applications writable by everyone"),
            (["/Applications": FileOwnership(uid: 501, mode: 0o40755, isSymbolicLink: false)], "/Applications is the user's"),
            (["/Applications": FileOwnership(uid: 0, mode: 0o120755, isSymbolicLink: true)], "/Applications is a link"),
            (["/": FileOwnership(uid: 0, mode: 0o40757, isSymbolicLink: false)], "the root is writable by everyone"),
            (["/": FileOwnership?.none], "the root cannot be read"),
        ]
        for (changes, name) in table {
            for kind in DaemonVPNCommand.Kind.allCases {
                XCTAssertNil(DaemonVPNCommand.invocation(kind, client: .mullvad, stat: Self.stat(changes)), "\(name): \(kind.rawValue)")
            }
            XCTAssertFalse(ClientIdentity.isRootInstalled(Self.toolPath, inBundle: Self.bundle, stat: Self.stat(changes)), name)
        }
        // A client without such a command has nothing to run.
        var bare = DaemonVPNClient.mullvad
        bare.commands = bare.commands.filter { $0.kind != .connect }
        XCTAssertNil(DaemonVPNCommand.invocation(.connect, client: bare, stat: Self.stat()))
        XCTAssertNotNil(DaemonVPNCommand.invocation(.status, client: bare, stat: Self.stat()))
    }

    func testRootInstalledNeedsAPlainPathInsideTheBundle() {
        let stat = Self.stat()
        XCTAssertTrue(ClientIdentity.isRootInstalled(Self.daemonPath, inBundle: Self.bundle, stat: stat))
        for (path, bundle) in [(Self.bundle, Self.bundle), ("/Applications/Other.app/Contents/x", Self.bundle),
                               (Self.bundle + "/Contents/../Contents/Resources/mullvad", Self.bundle),
                               (Self.bundle + "//Contents/Resources/mullvad", Self.bundle), (Self.bundle + "/Contents/./Resources/mullvad", Self.bundle),
                               ("Applications/Mullvad VPN.app/Contents/Resources/mullvad", "Applications/Mullvad VPN.app"),
                               ("/Applications/Mullvad VPN/Contents/Resources/mullvad", "/Applications/Mullvad VPN")] {
            XCTAssertFalse(ClientIdentity.isRootInstalled(path, inBundle: bundle, stat: { _ in FileOwnership(uid: 0, mode: 0o40755, isSymbolicLink: false) }),
                           path)
        }
    }

    // MARK: Whose daemon

    func testOnlyTheCataloguedDaemonWhereRootInstalledItIsTheDaemon() {
        XCTAssertTrue(ClientIdentity.isDaemonVPNCode(executable: Self.daemonPath, stat: Self.stat()))
        XCTAssertFalse(ClientIdentity.isDaemonVPNCode(executable: nil, stat: Self.stat()))
        // The tool, the app's own program, a daemon of that name elsewhere: none of them.
        let all: (String) -> FileOwnership? = { _ in FileOwnership(uid: 0, mode: 0o40755, isSymbolicLink: false) }
        for path in [Self.toolPath, Self.bundle + "/Contents/MacOS/Mullvad VPN", "/usr/local/bin/mullvad-daemon", "/tmp/mullvad-daemon",
                     "/Users/u/Applications/Mullvad VPN.app/Contents/Resources/mullvad-daemon",
                     "/Applications/Mullvad VPN.app/Contents/Resources/mullvad-daemon/x", "/applications/mullvad vpn.app/contents/resources/mullvad-daemon"] {
            XCTAssertFalse(ClientIdentity.isDaemonVPNCode(executable: path, stat: all), path)
        }
        // From a place the user can write, it is whatever the user put there.
        let mine = FileOwnership(uid: 501, mode: 0o100755, isSymbolicLink: false)
        XCTAssertFalse(ClientIdentity.isDaemonVPNCode(executable: Self.daemonPath, stat: Self.stat([Self.daemonPath: mine])))
        XCTAssertFalse(ClientIdentity.isDaemonVPNCode(executable: Self.daemonPath,
                                                      stat: Self.stat([Self.bundle: FileOwnership(uid: 501, mode: 0o40755, isSymbolicLink: false)])))
        XCTAssertFalse(ClientIdentity.isDaemonVPNCode(executable: Self.daemonPath,
                                                      stat: Self.stat([Self.bundle + "/Contents": FileOwnership(uid: 0, mode: 0o40777, isSymbolicLink: false)])))
        // And the Clash-type rule does not take it for a core: that rule is not widened.
        XCTAssertFalse(ClientIdentity.isCoreName("mullvad-daemon"))
        XCTAssertFalse(FreezeScope.clientCoreNames.contains("mullvad-daemon"))
    }
}
