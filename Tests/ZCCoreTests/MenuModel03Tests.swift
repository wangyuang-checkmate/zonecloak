import XCTest
@testable import ZCCore

/// The 0.3.0 status menu and the mark in the menu bar.
final class MenuModel03Tests: XCTestCase {
    private typealias S = WindowSamples

    private func menu(_ name: String, _ language: Language = .en) -> [MenuItem] {
        WindowSamples.menu(name, language: language) ?? []
    }

    private func input(_ name: String) -> WindowInput03 {
        S.sample(name)?.input ?? S.input(S.helper())
    }

    func testTheMenuSaysHowTheProtectionStandsAndOffersTheWindowAndQuit() {
        XCTAssertEqual(MenuModel.render(menu("configured")),
                       ["ZoneCloak: protected", "---", "Open ZoneCloak…", "About ZoneCloak…", "---", "Quit ZoneCloak…"])
        XCTAssertEqual(MenuModel.render(menu("configured", .zhHans)),
                       ["ZoneCloak：已受保护", "---", "打开 ZoneCloak…", "关于 ZoneCloak…", "---", "退出 ZoneCloak…"])
        let items = menu("configured")
        XCTAssertEqual(items.first?.kind, .header)
        XCTAssertEqual(items.first?.command, .openWindow, "the first line opens the window, where it is explained")
        XCTAssertEqual(items.compactMap(\.command), [.openWindow, .openWindow, .showAbout, .quit],
                       "nothing else is done from the menu (the About window since 0.4.2)")
    }

    func testEveryHeadlineHasItsOwnLine() {
        let lines = ProtectionHeadline.allCases.map { Strings.text(MenuModel.headlineKey($0), .en) }
        XCTAssertEqual(Set(lines).count, ProtectionHeadline.allCases.count)
        let expected: [String: String] = [
            "configured": "ZoneCloak: protected", "fresh": "ZoneCloak: no app protected yet", "frozen": "ZoneCloak: protected apps frozen",
            "thawing": "ZoneCloak: apps go on in a moment", "frozenByAgent": "ZoneCloak: apps frozen (the system helper is silent)",
            "connecting": "ZoneCloak: waiting for the system helper", "off": "ZoneCloak: protection is off",
        ]
        for (name, line) in expected { XCTAssertEqual(menu(name).first?.title, line, name) }
    }

    func testWhileFrozenTheMenuSaysWhyAndWhatToDo() {
        XCTAssertEqual(MenuModel.render(menu("frozen")), [
            "ZoneCloak: protected apps frozen", "Why: Network, VPN client, VPN exit", "⚠ Turn on TUN mode in the VPN client",
            "---", "Open ZoneCloak…", "About ZoneCloak…", "---", "Quit ZoneCloak…",
        ])
        XCTAssertEqual(menu("frozen", .zhHans)[1].title, "原因：网络、VPN 客户端、VPN 出口")
        XCTAssertEqual(menu("frozen")[1].kind, .note)
        // A helper that is silent has no current reasons: only what to do.
        XCTAssertFalse(MenuModel.render(menu("frozenByAgent")).contains { $0.hasPrefix("Why:") })
    }

    func testAtMostThreeThingsToDoAndTheRestInTheWindow() {
        // Login items for the agent, TUN, global, fake-IP and Location Services, all at once.
        let helper = S.helper(frozen: true, reasons: [.noTunnel, .dnsUnknown, .clientNotGlobal, .locationServicesOn])
        var many = S.input(helper, client: S.client(.rule, tun: false), dnsFakeIP: nil, job: .switchedOff)
        many.language = .en
        XCTAssertGreaterThan(many.protection.whatToDo.count, 3)
        let lines = MenuModel.render(MenuModel.build(many))
        XCTAssertEqual(lines.filter { $0.hasPrefix("⚠ ") }.count, 4)
        XCTAssertTrue(lines.contains("⚠ \(many.protection.whatToDo.count - 3) more in the window"))
        XCTAssertEqual(lines.filter { $0.hasPrefix("⚠ ") }.first, "⚠ Allow ZoneCloak in Login Items", "most pressing first")
    }

    func testTheMarkInTheMenuBar() {
        XCTAssertEqual(MenuModel.statusMark(input("configured")), "", "all well: the picture alone")
        XCTAssertEqual(MenuModel.statusMark(input("frozen")), " Frozen", "stopped apps are seen at a glance")
        XCTAssertEqual(MenuModel.statusMark(input("thawing")), " Frozen")
        XCTAssertEqual(MenuModel.statusMark(input("frozenByAgent")), " Frozen")
        XCTAssertEqual(MenuModel.statusMark(input("connecting")), " …")
        XCTAssertEqual(MenuModel.statusMark(input("needsRestart")), " !")
        XCTAssertEqual(MenuModel.statusMark(input("off")), "", "off is shown by a dimmed picture")
        var zh = input("frozen")
        zh.language = .zhHans
        XCTAssertEqual(MenuModel.statusMark(zh), " 已冻结")
    }

    func testTheMenuNeverNamesAZone() {
        for name in WindowSamples.names {
            for language in Language.allCases {
                let text = MenuModel.render(menu(name, language)).joined(separator: "\n")
                for word in ["Asia/", "Europe/", "America/", "Tokyo", "东京", "Berlin", "柏林", "UTC"] {
                    XCTAssertFalse(text.contains(word), "\(word) in the menu of \(name)")
                }
            }
        }
    }

    func testQuittingAsksTheWindowsQuestion() {
        let question = MenuModel.quitQuestion(language: .en)
        XCTAssertEqual(question.title, Strings.text(.wConfirmQuitTitle, .en))
        XCTAssertEqual(question.text, Strings.text(.confirmQuitText3, .en))
        XCTAssertEqual(question.quit, "Quit")
        XCTAssertEqual(question.cancel, "Cancel")
        XCTAssertEqual(MenuModel.quitQuestion(language: .zhHans).quit, "退出")
    }

    /// The 0.2 menu stays for the 0.2 service's `status` until the agent replaces it.
    func testThe02MenuIsStillThere() {
        let items = MenuModel.build(MenuInput(enabled: true, activeZone: "Asia/Tokyo", utcOffsetSeconds: 32400, following: true),
                                    language: .en)
        XCTAssertEqual(items.first?.command, .toggleEnabled)
    }
}
