import XCTest
@testable import ZCCore

/// The window and the menu for a VPN with its own daemon (0.4.0), in both languages: what each
/// state reads as, on the simulated Mac of `DaemonVPNSim`.
final class DaemonVPNWindowTests: XCTestCase {
    private func sim(_ seconds: Double = 60, _ configure: @escaping (DaemonVPNSim) -> Void = { _ in }) -> DaemonVPNSim {
        let sim = DaemonVPNSim(configure: configure)
        sim.advance(seconds)
        return sim
    }

    private func build(_ sim: DaemonVPNSim, _ language: Language, page: WindowPage = .overview) -> WindowContent {
        var ui = WindowUIState()
        ui.page = page
        return WindowModel.build(sim.window(language), ui: ui)
    }

    /// The lines of one section of the page, under its heading.
    private func section(_ content: WindowContent, _ id: String) -> [String] {
        guard let found = content.sections.first(where: { $0.id == id }) else { return [] }
        return Array(WindowContent(page: content.page, navigation: [], heading: "", sections: [found]).render().dropFirst(4))
    }

    private let excludedList = "Excluded applications:\n/Applications/Safari.app\n"

    // MARK: The client's section

    func testTheClientSectionForEachState() {
        typealias Row = (name: String, configure: (DaemonVPNSim) -> Void, zh: [String], en: [String])
        let suggestionZh = ["建议打开 Mullvad VPN 的“锁定模式”（Lockdown mode）：VPN 断开时，它会拦住这台 Mac 的全部流量，相当于断网保护。"
            + "这只是建议，受保护的应用不依赖它。", "  [打开 Mullvad VPN]"]
        let suggestionEn = ["Consider turning on Lockdown mode in Mullvad VPN: while the VPN is disconnected it blocks all of this Mac's "
            + "traffic, as a kill switch does. This is a suggestion only; the protected apps do not depend on it.", "  [Open Mullvad VPN]"]
        let rows: [Row] = [
            ("connected", { _ in },
             ["客户端: Mullvad VPN", "状态: 已连接，这台 Mac 的流量走它的隧道", "DNS: 由 Mullvad VPN 转发进隧道", "分流: 没有受保护的应用被排除",
              "锁定模式: 未打开"] + suggestionZh,
             ["Client: Mullvad VPN", "State: Connected, and its tunnel carries this Mac's traffic",
              "DNS: Forwarded into the tunnel by Mullvad VPN", "Split tunnelling: No protected app is excluded", "Lockdown mode: Off"]
                + suggestionEn),
            ("connected with lockdown mode on", { $0.lockdown = "Block traffic when the VPN is disconnected: on\n" },
             ["客户端: Mullvad VPN", "状态: 已连接，这台 Mac 的流量走它的隧道", "DNS: 由 Mullvad VPN 转发进隧道", "分流: 没有受保护的应用被排除",
              "锁定模式: 已打开"],
             ["Client: Mullvad VPN", "State: Connected, and its tunnel carries this Mac's traffic",
              "DNS: Forwarded into the tunnel by Mullvad VPN", "Split tunnelling: No protected app is excluded", "Lockdown mode: On"]),
            ("connected, the route elsewhere", { $0.routeInterface = "en0"; $0.lockdown = nil },
             ["客户端: Mullvad VPN", "状态: 已连接，但这台 Mac 的流量走的不是它的隧道", "分流: 没有受保护的应用被排除", "锁定模式: 未知"],
             ["Client: Mullvad VPN", "State: Connected, but this Mac's traffic does not leave by its tunnel",
              "Split tunnelling: No protected app is excluded", "Lockdown mode: Not known"]),
            ("connected, no interface named", { $0.tunnel = nil; $0.lockdown = nil },
             ["客户端: Mullvad VPN", "状态: 已连接（没有读到隧道网卡）", "分流: 没有受保护的应用被排除", "锁定模式: 未知"],
             ["Client: Mullvad VPN", "State: Connected (the tunnel's interface was not read)",
              "Split tunnelling: No protected app is excluded", "Lockdown mode: Not known"]),
            ("connecting", { $0.disconnect(to: "connecting") },
             ["客户端: Mullvad VPN", "状态: 正在连接", "分流: 没有受保护的应用被排除", "锁定模式: 未打开"],
             ["Client: Mullvad VPN", "State: Connecting", "Split tunnelling: No protected app is excluded", "Lockdown mode: Off"]),
            ("disconnecting", { $0.disconnect(to: "disconnecting") },
             ["客户端: Mullvad VPN", "状态: 正在断开", "分流: 没有受保护的应用被排除", "锁定模式: 未打开"],
             ["Client: Mullvad VPN", "State: Disconnecting", "Split tunnelling: No protected app is excluded", "Lockdown mode: Off"]),
            ("disconnected", { $0.disconnect() },
             ["客户端: Mullvad VPN", "状态: 未连接", "分流: 没有受保护的应用被排除", "锁定模式: 未打开"],
             ["Client: Mullvad VPN", "State: Not connected", "Split tunnelling: No protected app is excluded", "Lockdown mode: Off"]),
            ("error", { $0.disconnect(to: "error") },
             ["客户端: Mullvad VPN", "状态: 出错：隧道没能建立", "分流: 没有受保护的应用被排除", "锁定模式: 未打开"],
             ["Client: Mullvad VPN", "State: Error: the tunnel could not be set up", "Split tunnelling: No protected app is excluded",
              "Lockdown mode: Off"]),
            ("nothing readable", { $0.state = nil; $0.splitTunnel = nil; $0.lockdown = nil },
             ["客户端: Mullvad VPN", "状态: 读不到状态", "分流: 未验证：读不到排除名单", "锁定模式: 未知"],
             ["Client: Mullvad VPN", "State: The state could not be read", "Split tunnelling: Not verified: the excluded apps could not be read",
              "Lockdown mode: Not known"]),
            ("a protected app excluded", { [excludedList] in $0.splitTunnel = excludedList; $0.lockdown = nil },
             ["客户端: Mullvad VPN", "状态: 已连接，这台 Mac 的流量走它的隧道", "DNS: 由 Mullvad VPN 转发进隧道", "分流: Safari 被排除，不经过 VPN",
              "锁定模式: 未知"],
             ["Client: Mullvad VPN", "State: Connected, and its tunnel carries this Mac's traffic",
              "DNS: Forwarded into the tunnel by Mullvad VPN", "Split tunnelling: Safari excluded: not through the VPN",
              "Lockdown mode: Not known"]),
            ("another program answers DNS", {
                $0.listeners.append(ResolverListener(pid: 77, uid: 501, address: "0.0.0.0", udp: true, isClientCode: false))
                $0.lockdown = nil
            },
             ["客户端: Mullvad VPN", "状态: 已连接，这台 Mac 的流量走它的隧道", "DNS: 尚未确认经过 VPN", "分流: 没有受保护的应用被排除", "锁定模式: 未知"],
             ["Client: Mullvad VPN", "State: Connected, and its tunnel carries this Mac's traffic", "DNS: Not confirmed to go through the VPN",
              "Split tunnelling: No protected app is excluded", "Lockdown mode: Not known"]),
        ]
        for row in rows {
            let mac = sim(60, row.configure)
            XCTAssertEqual(section(build(mac, .zhHans), "overview.client"), row.zh, row.name)
            XCTAssertEqual(section(build(mac, .en), "overview.client"), row.en, row.name)
        }
    }

    // MARK: Reasons and what to do

    func testNotConnectedTheWindowSaysSoAndOffersToConnect() {
        let mac = sim { $0.disconnect() }
        XCTAssertEqual(section(build(mac, .zhHans), "overview.todo"), [
            "! 连接 Mullvad VPN",
            "  Mullvad VPN 没有连接，或者这台 Mac 的流量没有走它的隧道。请点“连接”；如果它已经显示为已连接，请在 Mullvad VPN 里断开后再连接一次。",
            "  [连接] [打开 Mullvad VPN]",
        ])
        XCTAssertEqual(section(build(mac, .en), "overview.todo"), [
            "! Connect Mullvad VPN",
            "  Mullvad VPN is not connected, or this Mac's traffic does not go through its tunnel. Press Connect; if it already shows as "
                + "connected, disconnect and connect again in Mullvad VPN.",
            "  [Connect] [Open Mullvad VPN]",
        ])
        XCTAssertTrue(build(mac, .zhHans).render().contains("  Mullvad VPN 没有连接。"))
        XCTAssertTrue(build(mac, .en).render().contains("  Mullvad VPN is not connected."))
        // The menu says the same, and marks that something wants doing.
        XCTAssertTrue(MenuModel.build(mac.window(.zhHans)).contains { $0.title == "⚠ 连接 Mullvad VPN" })
        XCTAssertTrue(MenuModel.build(mac.window(.en)).contains { $0.title == "⚠ Connect Mullvad VPN" })
    }

    func testOnItsWayTheWindowAsksForAMomentAndNothingElse() {
        let mac = sim { $0.disconnect(to: "connecting") }
        XCTAssertEqual(section(build(mac, .zhHans), "overview.todo"), [])
        XCTAssertTrue(build(mac, .zhHans).render().contains("  Mullvad VPN 正在连接或断开，请稍等。"))
        XCTAssertTrue(build(mac, .en).render().contains("  Mullvad VPN is connecting or disconnecting: one moment."))
    }

    func testAnExcludedAppIsNamedWithTheStepThatIncludesIt() {
        let mac = sim { [excludedList] in $0.splitTunnel = excludedList }
        XCTAssertEqual(section(build(mac, .zhHans), "overview.todo"), [
            "! 把 Safari 从 Mullvad VPN 的分流里移出",
            "  Safari 在 Mullvad VPN 的分流里被排除了，它的流量不经过 VPN。请在 Mullvad VPN 的“分流”设置里把它移出排除名单；在那之前，受保护的应用保持冻结。",
            "  [打开 Mullvad VPN]",
        ])
        XCTAssertEqual(section(build(mac, .en), "overview.todo"), [
            "! Take Safari out of split tunnelling in Mullvad VPN",
            "  Safari is excluded by split tunnelling in Mullvad VPN: its traffic does not go through the VPN. Remove it from the excluded "
                + "apps in Mullvad VPN's split tunnelling settings; until then the protected apps stay frozen.",
            "  [Open Mullvad VPN]",
        ])
        XCTAssertTrue(build(mac, .zhHans).render().contains("  有受保护的应用在 Mullvad VPN 的分流里被排除了，它的流量不经过 VPN。"))
        XCTAssertTrue(build(mac, .en).render().contains(
            "  A protected app is excluded by split tunnelling in Mullvad VPN: its traffic does not go through the VPN."))
        // The Apps page marks the app.
        XCTAssertTrue(build(mac, .zhHans, page: .apps).render().contains("Safari: 在 Mullvad VPN 的分流里被排除：流量不经过 VPN"))
        XCTAssertTrue(build(mac, .en, page: .apps).render().contains("Safari: Excluded by split tunnelling in Mullvad VPN: not through the VPN"))
    }

    func testAnUnreadableSplitTunnelListIsSaidToBeUnverifiedOnTheAppsPage() {
        let mac = sim { $0.splitTunnel = nil }
        XCTAssertFalse(mac.lock.frozen)
        XCTAssertTrue(build(mac, .zhHans, page: .apps).render().contains("! 未验证：读不到 Mullvad VPN 的分流排除名单，无法确认这些应用的流量都经过 VPN。"))
        XCTAssertTrue(build(mac, .en, page: .apps).render().contains(
            "! Not verified: the apps Mullvad VPN excludes by split tunnelling could not be read, so it is not known that all of these "
                + "apps go through the VPN."))
        // Readable, and nothing excluded: nothing is said.
        let fine = sim()
        XCTAssertFalse(build(fine, .zhHans, page: .apps).render().contains { $0.contains("未验证") || $0.contains("分流") })
    }

    func testDNSThatIsNotTheDaemonsGetsAdviceThisClientCanFollow() {
        let mac = sim { $0.listeners.append(ResolverListener(pid: 77, uid: 501, address: "0.0.0.0", udp: true, isClientCode: false)) }
        XCTAssertEqual(section(build(mac, .zhHans), "overview.todo"), [
            "! 让 Mullvad VPN 自己处理 DNS",
            "  DNS 查询没有确定经过 VPN。请在 Mullvad VPN 的设置里关掉“使用自定义 DNS 服务器”，并退出这台 Mac 上其他接管 DNS 的程序（广告过滤、本地 DNS 工具等）。"
                + "不用在系统设置里手动填 DNS：Mullvad VPN 会把它改回去。",
            "  [打开 Mullvad VPN]",
        ])
        XCTAssertEqual(section(build(mac, .en), "overview.todo").first, "! Let Mullvad VPN handle DNS")
    }

    func testARefusedExitInTheMacsOwnZoneSaysWhatToDoInThisClient() {
        let mac = sim(120) {
            $0.zone = DaemonVPNSim.ownZone
            $0.reportedExit = "203.0.113.50"
        }
        XCTAssertEqual(section(build(mac, .zhHans), "overview.todo").first, "! 重新连接 Mullvad VPN，或换一个其他地区的服务器")
        XCTAssertEqual(section(build(mac, .en), "overview.todo").first, "! Reconnect Mullvad VPN, or choose a server in another region")
        XCTAssertTrue(section(build(mac, .en), "overview.todo").last?.contains("[Check Now]") ?? false)
    }

    func testTheExitsEvidenceIsNamed() {
        let mac = sim()
        XCTAssertTrue(build(mac, .zhHans).render().contains("证据: VPN 自己报告的出口地址与测到的一致"))
        XCTAssertTrue(build(mac, .en).render().contains("Evidence: The VPN's own reported exit address is the one measured"))
    }

    func testTheLockdownSuggestionIsNoItemOfWhatToDo() {
        let mac = sim()
        XCTAssertTrue(mac.daemon.suggestsLockdown)
        XCTAssertEqual(mac.snapshot.whatToDo, [])
        XCTAssertEqual(MenuModel.statusMark(mac.window(.en)), "", "a suggestion puts no mark in the menu bar")
        XCTAssertEqual(build(mac, .en).navigation.first?.badge, nil)
        XCTAssertFalse(MenuModel.build(mac.window(.en)).contains { $0.title.hasPrefix("⚠") })
        // It is on the page, in the plain tone.
        let note = build(mac, .en).sections.flatMap(\.rows).compactMap { row -> NoteItem? in
            if case .note(let item) = row, item.id == "overview.client.lockdown.suggestion" { return item }
            return nil
        }.first
        XCTAssertEqual(note?.tone, .neutral)
    }

    /// No state of this client has the window speak of a TUN switch, a global mode or fake-IP.
    func testNoStateSpeaksOfWhatThisClientDoesNotHave() {
        let states: [(DaemonVPNSim) -> Void] = [
            { _ in }, { $0.disconnect() }, { $0.disconnect(to: "connecting") }, { $0.disconnect(to: "error") }, { $0.state = nil },
            { $0.routeInterface = "en0" }, { $0.tunnel = nil }, { $0.helperKnowsDaemonVPNs = false },
            { [excludedList] in $0.splitTunnel = excludedList },
            { $0.zone = DaemonVPNSim.ownZone; $0.reportedExit = nil },
        ]
        let foreign = ["TUN", "fake-IP", "fake-ip", "Fake-IP", "全局", "global mode", "Global mode", "节点", " node"]
        for (index, configure) in states.enumerated() {
            let mac = sim(120, configure)
            for language in [Language.zhHans, .en] {
                let lines = build(mac, language).render() + MenuModel.build(mac.window(language)).map(\.title)
                for word in foreign {
                    XCTAssertFalse(lines.contains { $0.contains(word) }, "state \(index), \(language): \(word)")
                }
                // And nothing that was read of the VPN beyond words.
                for secret in ["203.0.113", "198.51.100", "xx-yyy", "utun"] {
                    XCTAssertFalse(lines.contains { $0.contains(secret) }, "state \(index), \(language): \(secret)")
                }
            }
        }
    }

    // MARK: The Connect button

    func testTheConnectButtonAsksForTheOneFixedCommand() {
        let mac = sim { $0.disconnect() }
        let content = build(mac, .zhHans)
        let control = content.control("overview.todo.daemonconnect.connect")
        XCTAssertEqual(control?.title, "连接")
        XCTAssertEqual(control?.action, .connectClient("mullvad"))
        XCTAssertEqual(content.control("overview.todo.daemonconnect.client")?.action, .openApp(path: "/Applications/Mullvad VPN.app"))

        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .connectClient("mullvad"), input: mac.window(.zhHans)), [.connectClient(clientID: "mullvad")])
        XCTAssertNil(ui.pending, "nothing is asked first")
        // Nothing of the click reaches the command line: the effect names a catalogue id, and
        // the words run are the catalogue's.
        let command = ClientCatalog.daemonVPN(id: "mullvad")?.daemon?.command(.connect)
        XCTAssertEqual(command?.arguments, ["connect"])
        XCTAssertEqual(command?.changes, true)
        // Any other id has no such command, and nothing is run for it.
        for other in ["clash-verge-rev", "", "mullvad; reboot", "../mullvad", "MULLVAD"] {
            XCTAssertEqual(WindowModel.reduce(&ui, .connectClient(other), input: mac.window(.en)), [], other)
        }
        // A click only: the macOS layer goes by this for `debug press`.
        XCTAssertTrue(WindowAction.connectClient("mullvad").runsClientCommand)
        for other in [WindowAction.checkExitNow, .openApp(path: "/Applications/Mullvad VPN.app"), .go(.apps), .copy("x")] {
            XCTAssertFalse(other.runsClientCommand)
        }
        XCTAssertFalse(WindowModel.needsAdministrator(.connectClient("mullvad")))
    }

    func testTheAnswerToConnectIsSaidInTheWindow() {
        let effect = WindowEffect.connectClient(clientID: "mullvad")
        var ui = WindowUIState()
        WindowModel.received(&ui, .done, for: effect, language: .zhHans)
        XCTAssertEqual(ui.message, WindowUIState.Message(text: "已请 VPN 连接。", tone: .good))
        WindowModel.received(&ui, .done, for: effect, language: .en)
        XCTAssertEqual(ui.message, WindowUIState.Message(text: "Asked the VPN to connect.", tone: .good))
        for answer in [WindowAnswer.refused, .unreachable, .notAuthorized] {
            WindowModel.received(&ui, answer, for: effect, language: .zhHans)
            XCTAssertEqual(ui.message, WindowUIState.Message(text: "没能让 VPN 连接，请打开它手动连接。", tone: .attention))
            WindowModel.received(&ui, answer, for: effect, language: .en)
            XCTAssertEqual(ui.message, WindowUIState.Message(text: "The VPN could not be asked to connect. Open it and connect there.",
                                                             tone: .attention))
        }
    }

    // MARK: Diagnostics

    func testTheDiagnosticsBlockIsWordsOnly() {
        let mac = sim()
        let block = DaemonVPNDiagnostics(mac.daemon, dnsOwnedByDaemon: mac.helperFacts?.resolverOwnerIsDaemon,
                                         exitEvidence: mac.agent.exitEvidence)
        XCTAssertEqual(block.lines(language: .zhHans), [
            "自带守护进程的 VPN：Mullvad VPN", "守护进程在运行：是", "状态可读：是", "状态：connected", "隧道网卡就是默认路由的网卡：是",
            "DNS 由守护进程回答：是", "出口地址一致：是", "分流名单可读：是",
        ])
        XCTAssertEqual(block.lines(language: .en), [
            "VPN with its own daemon: Mullvad VPN", "Daemon running: yes", "Status readable: yes", "State: connected",
            "Tunnel interface is the default route's: yes", "DNS answered by the daemon: yes", "Exit address matches: yes",
            "Split-tunnel list readable: yes",
        ])
        // Nothing readable, nothing measured, and the helper silent on DNS.
        let dark = sim { $0.state = nil; $0.splitTunnel = nil; $0.daemonRuns = false; $0.zone = DaemonVPNSim.ownZone }
        XCTAssertEqual(DaemonVPNDiagnostics(dark.daemon, dnsOwnedByDaemon: nil, exitEvidence: nil).lines(language: .en), [
            "VPN with its own daemon: Mullvad VPN", "Daemon running: no", "Status readable: no", "State: unknown",
            "Tunnel interface is the default route's: unknown", "DNS answered by the daemon: unknown", "Exit address matches: unknown",
            "Split-tunnel list readable: no",
        ])
        XCTAssertEqual(DaemonVPNDiagnostics(dark.daemon, dnsOwnedByDaemon: false, exitEvidence: .unverified).lines(language: .zhHans)
            .suffix(3), ["DNS 由守护进程回答：否", "出口地址一致：否", "分流名单可读：否"])
        // Whatever was read: no address, no interface, no server, no app, no path.
        for state in ["connected", "disconnected", "error"] {
            let any = sim { $0.state = state; $0.splitTunnel = "Excluded applications:\n/Applications/Safari.app\n" }
            for language in [Language.zhHans, .en] {
                let text = DaemonVPNDiagnostics(any.daemon, dnsOwnedByDaemon: true, exitEvidence: any.agent.exitEvidence)
                    .lines(language: language).joined(separator: "\n")
                for secret in ["203.0.113", "192.0.2", "198.51.100", "utun", "xx-yyy", "Safari", "/"] {
                    XCTAssertFalse(text.contains(secret), "\(state): \(secret)")
                }
                XCTAssertFalse(text.unicodeScalars.contains { (48...57).contains($0.value) }, "\(state): a digit")
            }
        }
    }
}
