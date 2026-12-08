import XCTest
@testable import ZCCore

/// The client's tool as it really prints, measured with Mullvad 2026.6 on macOS 26 and 27 (no
/// account): the shapes of its output, with documentation addresses and made-up places in place
/// of the measured ones. Each rule here was written from memory first and was wrong.
final class DaemonVPNRealOutputTests: XCTestCase {
    private typealias T = DaemonVPNTests

    /// The address and the place a disconnected daemon reports: THIS Mac's own ("visible location").
    static let ownAddress = "198.51.100.23"
    static let ownCity = "Sampleton"
    static let ownCountry = "Nowhereland"

    /// `status -j` while disconnected: one line, the location this Mac's own.
    static let disconnected = #"{"state":"disconnected","details":{"location":{"latitude":12.25,"longitude":-45.5,"#
        + #""ipv4":"198.51.100.23","ipv6":null,"mullvad_exit_ip":false,"hostname":null,"city":"Sampleton","country":"Nowhereland","#
        + #""entry_hostname":null,"entry_city":null,"entry_country":null},"locked_down":false}}"# + "\n"

    /// `status -j` after `connect` without an account: a warning line on standard output, then the
    /// JSON. The daemon blocks all traffic in this state.
    static let error = "Warning: You are not logged in to an account.\n"
        + #"{"state":"error","details":{"cause":{"reason":"tunnel_parameter_error","details":"no_matching_relay"},"block_failure":null}}"#
        + "\n"

    /// `split-tunnel get` with nothing excluded.
    static let splitTunnelOff = "Split tunneling state: off\nExcluded applications:\n"
    /// `lockdown-mode get`.
    static let lockdownOff = "Block traffic when the VPN is disconnected: off\n"

    private func data(_ text: String) -> Data { Data(text.utf8) }

    // MARK: The command lines

    func testTheSplitTunnelCommandIsGetBecauseListDoesNotExist() throws {
        let client = DaemonVPNClient.mullvad
        XCTAssertEqual(try XCTUnwrap(client.command(.splitTunnel)).arguments, ["split-tunnel", "get"])
        // `split-tunnel list` ends with exit status 2, "unrecognized subcommand".
        for command in client.commands { XCTAssertFalse(command.arguments.contains("list"), command.kind.rawValue) }
        XCTAssertEqual(try XCTUnwrap(DaemonVPNCommand.invocation(.splitTunnel, client: client, stat: T.stat())).arguments,
                       ["split-tunnel", "get"])
    }

    func testTheCatalogueNamesThePlacesAsInstalled() throws {
        let client = try XCTUnwrap(ClientCatalog.daemonVPN(id: "mullvad"))
        XCTAssertEqual(client.bundleIDs, ["net.mullvad.vpn"])
        let daemon = try XCTUnwrap(client.daemon)
        XCTAssertEqual(daemon.bundlePath, "/Applications/Mullvad VPN.app")
        XCTAssertEqual(daemon.daemonPath, "/Applications/Mullvad VPN.app/Contents/Resources/mullvad-daemon")
        XCTAssertEqual(daemon.toolPath, "/Applications/Mullvad VPN.app/Contents/Resources/mullvad")
        XCTAssertEqual(daemon.daemonName, "mullvad-daemon")
        // /usr/local/bin/mullvad is a link an administrator can replace: never the tool.
        for kind in DaemonVPNCommand.Kind.allCases {
            XCTAssertEqual(DaemonVPNCommand.invocation(kind, client: daemon, stat: T.stat())?.executable, daemon.toolPath)
        }
        XCTAssertFalse(ClientIdentity.isDaemonVPNCode(executable: "/usr/local/bin/mullvad-daemon", stat: T.stat()))
        XCTAssertTrue(ClientIdentity.isDaemonVPNCode(executable: "/Applications/Mullvad VPN.app/Contents/Resources/mullvad-daemon",
                                                     stat: T.stat()))
    }

    // MARK: The status

    func testAWarningLineBeforeTheJSONIsPassedOver() {
        XCTAssertEqual(DaemonVPNStatus.parse(data(Self.error)), .read(DaemonVPNStatus(state: .error)))
        let table: [(String, DaemonVPNReading, String)] = [
            ("Warning: one\nWarning: two\n{\"state\":\"connected\"}\n", .read(DaemonVPNStatus(state: .connected)), "two lines before"),
            ("\n\n{\"state\":\"disconnected\"}", .read(DaemonVPNStatus(state: .disconnected)), "empty lines before"),
            ("Warning: You are not logged in to an account.\r\n{\"state\":\"error\"}\r\n", .read(DaemonVPNStatus(state: .error)),
             "carriage returns"),
            ("Warning: You are not logged in to an account.\n", .unreadable, "the warning alone"),
            ("Warning: {\"state\":\"connected\"}\n", .unreadable, "JSON inside a line is not a line that begins with it"),
            ("Warning\n  {\"state\":\"connected\"}\n", .unreadable, "a line that begins with spaces"),
            ("Warning\n{\"state\":\"connected\"}\nmore words\n", .unreadable, "words after the JSON"),
            ("Warning\n{not json\n{\"state\":\"connected\"}\n", .unreadable, "the first line that begins with a brace is taken"),
        ]
        for (text, expected, name) in table {
            XCTAssertEqual(DaemonVPNStatus.parse(data(text)), expected, name)
        }
        // The cap is on all of the output, the lines before included.
        let json = #"{"state":"connected"}"#
        let fits = String(repeating: "w", count: DaemonVPNStatus.maxBytes - json.utf8.count - 1) + "\n" + json
        XCTAssertEqual(fits.utf8.count, DaemonVPNStatus.maxBytes)
        XCTAssertEqual(DaemonVPNStatus.parse(data(fits)), .read(DaemonVPNStatus(state: .connected)))
        XCTAssertEqual(DaemonVPNStatus.parse(data("w" + fits)), .unreadable)
    }

    func testADisconnectedDaemonsLocationIsNeverAnExit() {
        // Disconnected, "location" is this Mac's own address and place: nothing of it leaves the parser.
        XCTAssertEqual(DaemonVPNStatus.parse(data(Self.disconnected)),
                       .read(DaemonVPNStatus(state: .disconnected, isOwnExit: false, lockedDown: false)))
        // An address leaves the parser only connected, with the daemon calling it its own exit.
        func exit(_ state: String, own: String) -> IPAddress? {
            let text = #"{"state":"\#(state)","details":{"location":{"ipv4":"203.0.113.9","mullvad_exit_ip":\#(own),"hostname":"xx-yyy-wg-001"}}}"#
            guard case .read(let status) = DaemonVPNStatus.parse(data(text)) else { return nil }
            return status.exitIPv4
        }
        XCTAssertEqual(exit("connected", own: "true"), IPAddress("203.0.113.9"))
        for state in DaemonVPNState.allCases {
            XCTAssertNil(exit(state.rawValue, own: "false"), state.rawValue)
            XCTAssertNil(exit(state.rawValue, own: "null"), state.rawValue)
            if state != .connected { XCTAssertNil(exit(state.rawValue, own: "true"), "\(state.rawValue), whatever it calls the address") }
        }
        // Nor the relay's name of a daemon that is not connected.
        if case .read(let status) = DaemonVPNStatus.parse(data(#"{"state":"connecting","details":{"location":{"hostname":"xx-yyy-wg-001"}}}"#)) {
            XCTAssertNil(status.relay)
        } else {
            XCTFail("not read")
        }
    }

    func testTheRealDisconnectedAndErrorReadingsVouchForNoExit() {
        for text in [Self.disconnected, Self.error] {
            let observation = DaemonVPNProbe.observe(DaemonVPNInput(
                clientID: "mullvad", daemonRunning: true, status: data(text), splitTunnel: data(Self.splitTunnelOff),
                lockdown: data(Self.lockdownOff), routeInterface: "utun4", protectedApps: [AgentSim.safari]))
            XCTAssertNil(observation.vouchedExit, text)
            XCTAssertFalse(observation.carriesTraffic, text)
            XCTAssertEqual(observation.lockdown, false)
            XCTAssertEqual(observation.excludedApps, [])
            var dumped = ""
            dump(observation, to: &dumped)
            let printed = "\(observation) \(String(reflecting: observation)) \(observation.reading) \(dumped)"
            for secret in [Self.ownAddress, Self.ownCity, Self.ownCountry, "198.51.100", "12.25"] {
                XCTAssertFalse(printed.contains(secret), "\(secret) in \(printed)")
            }
        }
    }

    func testTheAddressNeverReachesTheWindowTheReportTheDiagnosticsOrTheAgentsWords() {
        for state in ["disconnected", "error"] {
            // The Mac as the field shows it: the resolver at the daemon's address in the blocking state too.
            let mac = DaemonVPNSim { sim in
                sim.disconnect(to: state)
                if state == "error" { sim.resolverOnDaemon() }
            }
            mac.advance(60)
            XCTAssertNil(mac.daemon.vouchedExit)
            var texts: [String] = ["\(mac.agent)", "\(mac.snapshot)", "\(mac.lock)", "\(mac.status)"]
            for language in [Language.zhHans, .en] {
                for page in WindowPage.allCases {
                    var ui = WindowUIState()
                    ui.page = page
                    texts.append(WindowModel.build(mac.window(language), ui: ui).render().joined(separator: "\n"))
                }
                var ui = WindowUIState()
                ui.page = .check
                for effect in WindowModel.reduce(&ui, .copyEnvironmentReport, input: mac.window(language)) {
                    if case .copyTransient(let report) = effect { texts.append(report) }
                }
                let diagnostics = DaemonVPNDiagnostics(mac.daemon, dnsOwnedByDaemon: mac.helperFacts?.resolverOwnerIsDaemon,
                                                       exitEvidence: mac.agent.exitEvidence)
                texts.append(diagnostics.lines(language: language).joined(separator: "\n"))
            }
            XCTAssertGreaterThan(texts.count, 10)
            for text in texts {
                for secret in [Self.ownAddress, Self.ownCity, Self.ownCountry] {
                    XCTAssertFalse(text.contains(secret), "\(state): \(secret)")
                }
            }
        }
    }

    // MARK: Split tunnelling

    func testTheSplitTunnelListingAsTheToolPrintsIt() {
        let on = "Split tunneling state: on\nExcluded applications:\n"
        let off = Self.splitTunnelOff
        let table: [(String, [String]?, String)] = [
            (off, [], "as measured: off, nothing listed"),
            (on, [], "on, nothing listed"),
            (on + "/Applications/Browser.app\n", ["/Applications/Browser.app"], "one app"),
            (on + "  /Applications/My App.app  \n\n/Applications/B.app/Contents/MacOS/B\n",
             ["/Applications/My App.app", "/Applications/B.app/Contents/MacOS/B"], "trimmed, empty lines passed over"),
            (on + "/Applications/A.app\n/Applications/A.app\n", ["/Applications/A.app"], "the same path twice"),
            (on.replacingOccurrences(of: "\n", with: "\r\n") + "/Applications/A.app\r\n", ["/Applications/A.app"], "carriage returns"),
            (off + "/Applications/Browser.app\n", [], "off: nothing is excluded, whatever is listed"),
            ("Split tunneling state: off\n", [], "off, without the heading"),
            (on + "Browser\n", nil, "an entry that is no path cannot be matched with an app"),
            (on + "/Applications/../etc/A.app\n", nil, "a path that climbs"),
            (on + "/Applications/A.app\u{0}\n", nil, "a control character"),
            (on + "/Applications/\u{1B}[2JA.app\n", nil, "an escape sequence"),
            ("Split tunneling state: on\n/Applications/A.app\n", nil, "no heading"),
            ("Excluded applications:\n/Applications/A.app\n", nil, "no state"),
            ("/Applications/A.app\n", nil, "a bare path"),
            ("Split tunneling state: maybe\nExcluded applications:\n", nil, "a state outside on and off"),
            ("Split tunnelling state: on\nExcluded applications:\n", nil, "another spelling is another program"),
            ("error: unrecognized subcommand 'list'\n\nUsage: mullvad split-tunnel <COMMAND>\n", nil, "the tool's own error"),
            ("", nil, "nothing"), ("\n\n", nil, "empty lines"),
        ]
        for (text, expected, name) in table {
            XCTAssertEqual(DaemonVPNStatus.parseSplitTunnel(data(text)), expected, name)
        }
        XCTAssertNil(DaemonVPNStatus.parseSplitTunnel(Data([0x2F, 0xFF, 0xFE])), "not text")
        XCTAssertNil(DaemonVPNStatus.parseSplitTunnel(data(on + "/" + String(repeating: "a", count: 1024) + "\n")), "a path too long")
        let many = (0...DaemonVPNStatus.maxExcluded).map { "/Applications/A\($0).app" }.joined(separator: "\n")
        XCTAssertNil(DaemonVPNStatus.parseSplitTunnel(data(on + many)), "more paths than are kept")
        XCTAssertNil(DaemonVPNStatus.parseSplitTunnel(data(on + "/a\n" + String(repeating: " ", count: DaemonVPNStatus.maxBytes))),
                     "over the cap")
    }

    // MARK: Lockdown

    func testTheLockdownLineAsTheToolPrintsIt() {
        XCTAssertEqual(DaemonVPNStatus.parseLockdown(data(Self.lockdownOff)), false)
        XCTAssertEqual(DaemonVPNStatus.parseLockdown(data("Block traffic when the VPN is disconnected: on\n")), true)
        XCTAssertNil(DaemonVPNStatus.parseLockdown(data("Block traffic when the VPN is disconnected: \n")))
    }

    // MARK: The error state, and a state on its way that does not arrive

    func testInTheErrorStateTheAdviceIsToOpenTheClientWhichBlocksTheNetwork() {
        let mac = DaemonVPNSim { $0.disconnect(to: "error"); $0.resolverOnDaemon() }
        mac.advance(30)
        XCTAssertTrue(mac.lock.frozen)
        XCTAssertEqual(mac.snapshot.whatToDo, [.openDaemonVPN])
        var ui = WindowUIState()
        ui.page = .overview
        let zh = WindowModel.build(mac.window(.zhHans), ui: ui).render()
        let en = WindowModel.build(mac.window(.en), ui: ui).render()
        XCTAssertTrue(zh.contains("! Mullvad VPN 正在拦截网络：请打开它查看"), zh.joined(separator: "\n"))
        XCTAssertTrue(zh.contains { $0.contains("没有登录") && $0.contains("服务器") && $0.contains("打开 Mullvad VPN") })
        XCTAssertTrue(en.contains("! Mullvad VPN is blocking the network: open it"), en.joined(separator: "\n"))
        XCTAssertTrue(en.contains { $0.contains("not logged in") && $0.contains("server") })
        XCTAssertTrue(zh.contains("  Mullvad VPN 出错了，正在拦截全部网络流量（例如没有登录账户，或找不到服务器）。"))
        XCTAssertTrue(en.contains("  Mullvad VPN ran into an error and is blocking all network traffic (for example: not logged in, "
            + "or no server found)."))
        // The step is to open it: connecting again is what put it there.
        XCTAssertTrue(en.contains("  [Open Mullvad VPN]"))
        XCTAssertFalse(en.contains { $0.contains("[Connect]") })
        XCTAssertEqual(NotificationPolicy.stepTitle(.openDaemonVPN, clientName: "Mullvad VPN", language: .en), "Open Mullvad VPN")
        XCTAssertEqual(NotificationPolicy.stepTitle(.openDaemonVPN, clientName: "Mullvad VPN", language: .zhHans), "打开 Mullvad VPN")
    }

    func testAStateOnItsWayThatDoesNotArriveGetsAStepAfterHalfAMinute() {
        for state in ["connecting", "disconnecting"] {
            let mac = DaemonVPNSim { $0.disconnect(to: state) }
            mac.advance(25)
            XCTAssertEqual(mac.snapshot.whatToDo, [], "\(state): one moment")
            mac.advance(10)
            XCTAssertEqual(mac.snapshot.whatToDo, [.openDaemonVPN], state)
            var ui = WindowUIState()
            ui.page = .overview
            let zh = WindowModel.build(mac.window(.zhHans), ui: ui).render()
            let en = WindowModel.build(mac.window(.en), ui: ui).render()
            XCTAssertTrue(zh.contains("! 打开 Mullvad VPN 看看"), zh.joined(separator: "\n"))
            XCTAssertTrue(en.contains("! Open Mullvad VPN and have a look"), en.joined(separator: "\n"))
            XCTAssertTrue(zh.contains("  Mullvad VPN 停在连接或断开的中途，已经超过半分钟。"))
            XCTAssertTrue(en.contains("  Mullvad VPN has been stuck connecting or disconnecting for more than half a minute."))
            // It arrives: the step goes, and the apps run.
            mac.connect()
            mac.advance(60)
            XCTAssertFalse(mac.lock.frozen, "\(state): \(mac.lock.reasons)")
            XCTAssertEqual(mac.snapshot.whatToDo, [])
        }
    }

    func testTheTimeInOneStateIsCarriedFromReadingToReading() {
        func reading(_ state: DaemonVPNState?, id: String = "mullvad") -> ClientObservation {
            let daemon = DaemonVPNObservation(clientID: id, daemonRunning: true,
                                              reading: state.map { .read(DaemonVPNStatus(state: $0)) } ?? .unreadable)
            return ClientObservation(running: [id], status: .noInterface, daemonVPN: daemon)
        }
        var now = reading(.connecting)
        now = DaemonVPNProbe.carried(now, from: nil, at: 100)
        XCTAssertEqual(now.daemonVPN?.stateSince, 100)
        XCTAssertEqual(now.daemonVPN?.stuck, false)
        now = DaemonVPNProbe.carried(reading(.connecting), from: now, at: 130)
        XCTAssertEqual(now.daemonVPN?.stateSince, 100)
        XCTAssertEqual(now.daemonVPN?.stuck, false, "half a minute is still a moment")
        now = DaemonVPNProbe.carried(reading(.connecting), from: now, at: 131)
        XCTAssertEqual(now.daemonVPN?.stuck, true)
        // Another state starts the clock again.
        let other = DaemonVPNProbe.carried(reading(.disconnecting), from: now, at: 140)
        XCTAssertEqual(other.daemonVPN?.stateSince, 140)
        XCTAssertEqual(other.daemonVPN?.stuck, false)
        // A state that is no transition is never stuck, however long it lasts.
        var connected = DaemonVPNProbe.carried(reading(.connected), from: nil, at: 0)
        connected = DaemonVPNProbe.carried(reading(.connected), from: connected, at: 1000)
        XCTAssertEqual(connected.daemonVPN?.stateSince, 0)
        XCTAssertEqual(connected.daemonVPN?.stuck, false)
        // A reading with no daemon in between starts it again; one of another kind passes as it is.
        let clash = ClientObservation(running: ["x"], status: .noInterface)
        XCTAssertEqual(DaemonVPNProbe.carried(clash, from: now, at: 200), clash)
        XCTAssertEqual(DaemonVPNProbe.carried(reading(.connecting), from: clash, at: 200).daemonVPN?.stateSince, 200)
        XCTAssertEqual(DaemonVPNProbe.carried(reading(.connecting, id: "other"), from: now, at: 200).daemonVPN?.stateSince, 200)
        // An unreadable status is no state to be stuck in.
        var dark = DaemonVPNProbe.carried(reading(nil), from: nil, at: 0)
        dark = DaemonVPNProbe.carried(reading(nil), from: dark, at: 100)
        XCTAssertEqual(dark.daemonVPN?.stuck, false)
    }

    // MARK: The DNS rule while not connected

    func testADisconnectedDaemonBehindTheResolverWithTheRouteOnThePhysicalInterfaceIsNoDNSThroughTheVPN() {
        // The field's Mac: the daemon answers on its loopback address also while disconnected.
        for state in ["disconnected", "error"] {
            let mac = DaemonVPNSim { $0.disconnect(to: state); $0.resolverOnDaemon() }
            mac.advance(30)
            XCTAssertEqual(mac.helperFacts?.resolverOwnerIsDaemon, true, state)
            XCTAssertNotEqual(mac.lockInputs?.localResolverIsClient, true, state)
            XCTAssertTrue(mac.lock.frozen, state)
        }
    }

    func testTheDaemonsResolverIsNoDNSThroughTheVPNWhileItSaysItIsNotConnected() {
        // Blocking (or on its way), with the route in a tunnel of something else: the agent read the
        // daemon's own state, and its word that the tunnel is not up keeps the rule from passing.
        for state in ["error", "connecting", "disconnected"] {
            let mac = DaemonVPNSim { sim in
                sim.disconnect(to: state)
                sim.resolverOnDaemon()
                sim.routeInterface = "utun9"
            }
            mac.advance(30)
            XCTAssertEqual(mac.helperFacts?.resolverOwnerIsDaemon, true, state)
            XCTAssertNotEqual(mac.lockInputs?.localResolverIsClient, true, state)
            XCTAssertTrue(mac.lock.frozen, state)
        }
        // The same Mac connected: the rule passes.
        let mac = DaemonVPNSim()
        mac.advance(30)
        XCTAssertEqual(mac.lockInputs?.localResolverIsClient, true)
    }
}
