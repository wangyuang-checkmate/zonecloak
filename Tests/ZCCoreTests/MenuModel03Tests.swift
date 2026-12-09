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
        XCTAssertEqual(MenuModel.render(menu("configured")), [
            "Protected", "---", "Check Now", "Turn Off Protection…", "---",
            "Open ZoneCloak", "Settings…    ⌘,", "About ZoneCloak", "---", "Quit ZoneCloak    ⌘Q",
        ])
        XCTAssertEqual(MenuModel.render(menu("configured", .zhHans)), [
            "已受保护", "---", "立即检查", "关闭保护…", "---", "打开 ZoneCloak", "设置…    ⌘,", "关于 ZoneCloak", "---", "退出 ZoneCloak    ⌘Q",
        ])
        let items = menu("configured")
        XCTAssertEqual(items.first?.kind, .header)
        XCTAssertNil(items.first?.command, "the header is a section header, not a button")
        XCTAssertEqual(items.compactMap(\.command), [.checkNow, .setProtection(false), .openWindow, .openSettings, .showAbout, .quit])
        XCTAssertEqual(items.compactMap(\.keyEquivalent), [",", "q"])
        // No "ZoneCloak:" in the header, no marks, an ellipsis only where more input follows.
        for name in WindowSamples.names {
            for language in Language.allCases {
                let lines = MenuModel.render(menu(name, language))
                XCTAssertFalse(lines.first?.hasPrefix("ZoneCloak") ?? true, "\(name) \(language)")
                XCTAssertFalse(lines.contains { $0.hasPrefix("⚠") || $0.hasSuffix(" !") || $0.hasSuffix(" …") }, "\(name) \(language)")
                XCTAssertFalse(lines.contains { $0.hasPrefix("Open ZoneCloak…") || $0.hasPrefix("About ZoneCloak…") }, "\(name)")
            }
        }
    }

    func testCheckNowAndTheSwitchOnlyWhenTheyCanBeUsed() {
        XCTAssertEqual(menu("off").compactMap(\.command).first, .setProtection(true))
        XCTAssertEqual(MenuModel.render(menu("off"))[2], "Turn On Protection", "no password is asked: no ellipsis")
        XCTAssertFalse(menu("off").contains { $0.command == .checkNow }, "no check while protection is off")
        XCTAssertFalse(menu("frozen").contains { $0.command == .checkNow }, "the agent would not send it")
        for name in ["notInstalled", "connecting"] {
            XCTAssertFalse(menu(name).contains { $0.command == .setProtection(false) || $0.command == .setProtection(true) }, name)
            XCTAssertFalse(menu(name).contains { $0.command == .checkNow }, name)
        }
    }

    func testEveryHeadlineHasItsOwnLine() {
        let lines = ProtectionHeadline.allCases.map { Strings.text(MenuModel.headlineKey($0), .en) }
        XCTAssertEqual(Set(lines).count, ProtectionHeadline.allCases.count)
        let expected: [String: String] = [
            "configured": "Protected", "fresh": "No Protected Apps", "frozen": "Paused", "thawing": "Resuming Apps",
            "frozenByAgent": "Paused · Helper Not Responding", "connecting": "Connecting to Helper…", "off": "Protection Is Off",
        ]
        for (name, line) in expected { XCTAssertEqual(menu(name).first?.title, line, name) }
        XCTAssertEqual(menu("frozenByAgent", .zhHans).first?.title, "已暂停 · 助手无响应")
    }

    func testWhilePausedTheMenuListsTheIssuesThatOpenTheWindow() {
        XCTAssertEqual(MenuModel.render(menu("frozen")), [
            "Paused", "---", "Turn On TUN Mode…", "---", "Turn Off Protection…", "---",
            "Open ZoneCloak", "Settings…    ⌘,", "About ZoneCloak", "---", "Quit ZoneCloak    ⌘Q",
        ])
        let issue = menu("frozen")[2]
        XCTAssertEqual(issue.kind, .action)
        XCTAssertEqual(issue.command, .openIssue("overview.todo.tun"), "it opens the window at that Issue")
        XCTAssertEqual(menu("frozen", .zhHans)[2].title, "打开 TUN 模式…")
    }

    func testAtMostThreeIssuesAndTheRestInTheWindow() {
        // Login items for the agent, TUN, global, fake-IP and Location Services, all at once.
        let helper = S.helper(frozen: true, reasons: [.noTunnel, .dnsUnknown, .clientNotGlobal, .locationServicesOn])
        var many = S.input(helper, client: S.client(.rule, tun: false), dnsFakeIP: nil, job: .switchedOff)
        many.language = .en
        XCTAssertGreaterThan(many.protection.whatToDo.count, 3)
        let items = MenuModel.build(many)
        let issues = items.filter { if case .openIssue? = $0.command { return true } else { return false } }
        XCTAssertEqual(issues.count, 3)
        XCTAssertEqual(issues.first?.title, "Allow ZoneCloak in Login Items…", "most pressing first")
        let more = many.protection.whatToDo.count - 3
        XCTAssertTrue(MenuModel.render(items).contains("\(more) More Issue\(more == 1 ? "" : "s")…"))
        many.language = .zhHans
        XCTAssertTrue(MenuModel.render(MenuModel.build(many)).contains("还有 \(more) 项待处理…"))
    }

    func testTheStateOfTheMenuBarItem() {
        let expected: [String: MenuStatusState] = [
            "configured": .normal, "frozen": .paused, "thawing": .paused, "frozenByAgent": .paused, "connecting": .connecting,
            "needsRestart": .attention, "off": .normal, "notInstalled": .attention,
        ]
        for (name, state) in expected { XCTAssertEqual(MenuModel.statusState(input(name)), state, name) }
        // Words next to the glyph only while paused: that must be seen at a glance.
        XCTAssertEqual(MenuModel.statusMark(input("configured")), "", "all well: the picture alone")
        XCTAssertEqual(MenuModel.statusMark(input("frozen")), " Paused")
        XCTAssertEqual(MenuModel.statusMark(input("thawing")), " Paused")
        XCTAssertEqual(MenuModel.statusMark(input("frozenByAgent")), " Paused")
        XCTAssertEqual(MenuModel.statusMark(input("connecting")), "", "a dimmed glyph, no \" …\"")
        XCTAssertEqual(MenuModel.statusMark(input("needsRestart")), "", "the glyph's dot, no \" !\"")
        XCTAssertEqual(MenuModel.statusMark(input("off")), "")
        var zh = input("frozen")
        zh.language = .zhHans
        XCTAssertEqual(MenuModel.statusMark(zh), " 已暂停")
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
