import XCTest
@testable import ZCCore

final class MenuModelTests: XCTestCase {

    private let names: [BundleID: String] = [
        "com.google.Chrome": "Chrome", "com.apple.Safari": "Safari", "com.tinyspeck.slackmacgap": "Slack",
        "com.microsoft.Word": "Word", "org.mozilla.firefox": "Firefox",
    ]

    private func sample(enabled: Bool = true, attention: [AttentionKind] = []) -> MenuInput {
        MenuInput(enabled: enabled, activeZone: "Asia/Tokyo", utcOffsetSeconds: 32400, following: true, attention: attention, rows: [
            AppRow(bundleID: "com.google.Chrome", status: .active(.verified), target: "Asia/Tokyo"),
            AppRow(bundleID: "com.apple.Safari", status: .active(.injected), target: "Asia/Tokyo"),
            AppRow(bundleID: "com.tinyspeck.slackmacgap", status: .needsRelaunch, target: "Asia/Tokyo"),
            AppRow(bundleID: "com.microsoft.Word", status: .waitingQuit, target: "Asia/Tokyo"),
            AppRow(bundleID: "org.mozilla.firefox", status: .notRunning, target: "Asia/Tokyo"),
        ], appNames: names)
    }

    func testChineseMenuMatchesThePlanSketch() {
        let lines = MenuModel.render(MenuModel.build(sample(), language: .zhHans))
        XCTAssertEqual(lines, [
            "已启用    Asia/Tokyo UTC+9 · 跟随出口",
            "---",
            "Chrome    已生效 · 已验证",
            "Safari    已生效 · 已注入",
            "Slack    待重启    [重新打开]",
            "Word    等待退出，退出后自动重开    [取消]",
            "Firefox    未运行    [以该时区启动]",
            "重启全部待处理 (1)",
            "---",
            "时区", "范围", "浏览器加固", "自检…", "设置…", "全部还原", "退出",
        ])
    }

    func testEnglishMenu() {
        let lines = MenuModel.render(MenuModel.build(sample(), language: .en))
        XCTAssertEqual(lines, [
            "On    Asia/Tokyo UTC+9 · follows the exit",
            "---",
            "Chrome    active · verified",
            "Safari    active · injected",
            "Slack    needs restart    [Restart]",
            "Word    waiting for you to quit it; reopens by itself    [Cancel]",
            "Firefox    not running    [Start with this zone]",
            "Restart all that need it (1)",
            "---",
            "Time Zone", "Scope", "Browser Hardening", "Self-Check…", "Settings…", "Restore Everything", "Quit",
        ])
    }

    func testAttentionIsSpelledOutRightUnderTheHeader() {
        let items = MenuModel.build(sample(attention: [.zoneNotExit, .noLoginProtection]), language: .zhHans)
        XCTAssertEqual(items[0].title, "已启用    Asia/Tokyo UTC+9 · 跟随出口")
        XCTAssertEqual(items[0].command, .toggleEnabled)
        // A line of its own for each: a menu shortens a long title in the middle.
        XCTAssertEqual(items[1].title, "⚠ 时区 ≠ 出口")
        XCTAssertEqual(items[2].title, "⚠ 开机后不会自动保护")
        XCTAssertEqual(items[1].kind, .note)
        XCTAssertNil(items[1].command)
        XCTAssertEqual(items[3].kind, .separator)
    }

    func testMasterSwitchOffAndManualZone() {
        var input = sample(enabled: false)
        input.following = false
        let items = MenuModel.build(input, language: .zhHans)
        XCTAssertEqual(items[0].title, "已停用    Asia/Tokyo UTC+9 · 手动")
    }

    func testEveryStateHasTextAndTheRightAction() {
        let cases: [(AppStatus, String, MenuCommand?)] = [
            (.notRunning, "未运行", .launch("a.b")),
            (.active(.verified), "已生效 · 已验证", nil),
            (.active(.injected), "已生效 · 已注入", nil),
            (.active(.presumed), "已生效 · 推定", nil),
            (.active(.native), "已生效 · 无需注入", nil),
            (.ineffective, "未生效", nil),
            (.needsRelaunch, "待重启", .relaunch("a.b")),
            (.waitingQuit, "等待退出，退出后自动重开", .cancelRelaunch("a.b")),
            (.relaunching, "正在重启", nil),
            (.paused, "已暂停", .relaunch("a.b")),
            (.stale, "仍带旧时区", .relaunch("a.b")),
        ]
        for (status, text, command) in cases {
            let input = MenuInput(enabled: true, activeZone: "Asia/Tokyo", utcOffsetSeconds: 32400, following: false,
                                  rows: [AppRow(bundleID: "a.b", status: status, target: "Asia/Tokyo")])
            let row = MenuModel.build(input, language: .zhHans).first { $0.kind == .appRow }
            XCTAssertEqual(row?.title, "a.b    \(text)")
            XCTAssertEqual(row?.trailingCommand, command, text)
        }
    }

    func testAnAppWithoutARuleCannotBeStartedFromTheMenu() {
        let input = MenuInput(enabled: true, activeZone: "Asia/Tokyo", utcOffsetSeconds: 32400, following: false,
                              rows: [AppRow(bundleID: "a.b", status: .notRunning, target: nil)])
        XCTAssertNil(MenuModel.build(input, language: .en).first { $0.kind == .appRow }?.trailingCommand)
    }

    func testSeveralInstancesAreSpelledOut() {
        let input = MenuInput(enabled: true, activeZone: "Asia/Tokyo", utcOffsetSeconds: 32400, following: false, rows: [
            AppRow(bundleID: "com.google.Chrome", status: .active(.injected), pendingInstances: 2, externalInstances: 1,
                   target: "Asia/Tokyo", keepWarmPaused: true),
        ], appNames: names)
        let items = MenuModel.build(input, language: .zhHans)
        // The restart is about the instances that are not right; the one that is stays.
        XCTAssertEqual(MenuModel.render(items)[2], "Chrome    已生效 · 已注入 · 另有 2 个实例待处理 · 外部实例 1 个 · 保温已暂停    [重新打开]")
        XCTAssertEqual(items[2].trailingCommand, .relaunch("com.google.Chrome"))
        XCTAssertTrue(items.contains { $0.command == .relaunchAll })
    }

    func testAZoneThatWasNeverChosenIsShownAsSuch() {
        let input = MenuInput(enabled: true, activeZone: "Asia/Shanghai", utcOffsetSeconds: 28800, following: false, zoneChosen: false)
        XCTAssertEqual(MenuModel.build(input, language: .zhHans)[0].title, "已启用    Asia/Shanghai UTC+8 · 尚未选择时区（跟随系统）")
        XCTAssertEqual(MenuModel.build(input, language: .en)[0].title, "On    Asia/Shanghai UTC+8 · no zone chosen yet (the system's)")
    }

    func testRestartAllOnlyWhenSomethingNeedsIt() {
        var input = sample()
        input.rows = [AppRow(bundleID: "com.google.Chrome", status: .active(.verified), target: "Asia/Tokyo")]
        XCTAssertFalse(MenuModel.build(input, language: .en).contains { $0.command == .relaunchAll })
        input.rows = [AppRow(bundleID: "a.a", status: .needsRelaunch), AppRow(bundleID: "b.b", status: .paused)]
        let item = MenuModel.build(input, language: .en).first { $0.command == .relaunchAll }
        XCTAssertEqual(item?.title, "Restart all that need it (2)")
    }

    func testNoAppsConfigured() {
        let input = MenuInput(enabled: true, activeZone: "Europe/London", utcOffsetSeconds: 0, following: false)
        let lines = MenuModel.render(MenuModel.build(input, language: .zhHans))
        XCTAssertEqual(Array(lines.prefix(3)), ["已启用    Europe/London UTC · 手动", "---", "还没有选择应用"])
    }

    func testStatusSnapshotIsLanguageIndependentAndCodable() throws {
        let snapshot = StatusSnapshot(version: "0.1.0", input: sample(attention: [.homeNetwork]))
        XCTAssertEqual(snapshot.apps.map(\.state), ["active", "active", "needsRelaunch", "waitingQuit", "notRunning"])
        XCTAssertEqual(snapshot.apps[0].evidence, "verified")
        XCTAssertNil(snapshot.apps[2].evidence)
        let data = try StateCoding.encode(snapshot)
        XCTAssertEqual(try StateCoding.decode(StatusSnapshot.self, from: data), snapshot)
    }
}

final class MenuWithWindowTests: XCTestCase {
    private func input(_ rows: [AppRow], awaiting: Set<BundleID> = [], features: MenuFeatures = .standard) -> MenuInput {
        MenuInput(enabled: true, activeZone: "Asia/Tokyo", utcOffsetSeconds: 32400, following: false, rows: rows,
                  appNames: ["com.google.Chrome": "Chrome"], features: features, startAtLogin: true, awaiting: awaiting)
    }

    func testTheMenuOffersTheWindowFirstAmongItsCommands() {
        let items = MenuModel.build(input([]), language: .en)
        let commands = items.compactMap(\.command)
        XCTAssertEqual(commands.dropFirst().first, .openWindow, "right after the header line")
        XCTAssertEqual(items.first { $0.command == .openWindow }?.title, "Open ZoneCloak")
        XCTAssertEqual(MenuModel.build(input([]), language: .zhHans).first { $0.command == .openWindow }?.title, "打开 ZoneCloak")
        XCTAssertFalse(MenuModel.build(input([], features: .minimal), language: .en).contains { $0.command == .openWindow },
                       "a build without the window does not offer it")
        // Everything the menu had before is still there: it is what remains when the window cannot be opened.
        XCTAssertTrue(commands.contains(.openDoctor))
        XCTAssertTrue(commands.contains(.toggleStartAtLogin))
        XCTAssertTrue(commands.contains(.restoreAll))
        XCTAssertTrue(commands.contains(.quit))
    }

    func testAZoneThatIsItsOwnOffsetIsWrittenOnceInTheHeader() {
        // A Mac set to universal time with no zone chosen: "UTC UTC" says nothing twice.
        var universal = input([])
        universal.activeZone = "UTC"
        universal.utcOffsetSeconds = 0
        universal.zoneChosen = false
        XCTAssertEqual(MenuModel.build(universal, language: .en).first?.title, "On    UTC · no zone chosen yet (the system's)")
        XCTAssertEqual(MenuModel.build(input([]), language: .en).first?.title, "On    Asia/Tokyo UTC+9 · manual")
    }

    func testAnAppTheToolQuitAndNeverReopenedIsSaidToBeThatAndOneClickReopensIt() {
        let row = AppRow(bundleID: "com.google.Chrome", status: .needsRelaunch, target: "Asia/Tokyo")
        let plain = MenuModel.build(input([row]), language: .en).first { $0.kind == .appRow }
        XCTAssertEqual(plain?.title, "Chrome    needs restart")
        XCTAssertEqual(plain?.trailingTitle, "Restart")
        let asking = MenuModel.build(input([row], awaiting: ["com.google.Chrome"]), language: .en).first { $0.kind == .appRow }
        XCTAssertEqual(asking?.title, "Chrome    was quit; waiting for you to say whether to reopen it")
        XCTAssertEqual(asking?.trailingTitle, "Reopen")
        XCTAssertEqual(asking?.trailingCommand, .relaunch("com.google.Chrome"))
    }
}

final class StringsTests: XCTestCase {

    func testEveryKeyHasBothLanguagesWithTheSameParameters() {
        for key in StringKey.allCases {
            let zh = Strings.template(key, .zhHans)
            let en = Strings.template(key, .en)
            XCTAssertFalse(zh.isEmpty, key.rawValue)
            XCTAssertFalse(en.isEmpty, key.rawValue)
            XCTAssertEqual(Strings.parameters(of: zh), Strings.parameters(of: en), key.rawValue)
        }
    }

    func testNoKeyFallsBackToItsOwnName() {
        for key in StringKey.allCases {
            XCTAssertNotEqual(Strings.template(key, .en), key.rawValue, "no English text for \(key.rawValue)")
            XCTAssertNotEqual(Strings.template(key, .zhHans), key.rawValue, "no Chinese text for \(key.rawValue)")
        }
    }

    func testParametersAreFilledIn() {
        XCTAssertEqual(Strings.text(.morePending, .zhHans, ["count": "3"]), "另有 3 个实例待处理")
        XCTAssertEqual(Strings.text(.actionRestartAll, .en, ["count": "2"]), "Restart all that need it (2)")
    }

    func testLanguageChoice() {
        XCTAssertEqual(Language.preferred(["zh-Hans-CN", "en-US"]), .zhHans)
        XCTAssertEqual(Language.preferred(["zh-Hant-TW"]), .zhHans)
        XCTAssertEqual(Language.preferred(["zh"]), .zhHans)
        XCTAssertEqual(Language.preferred(["en-US", "zh-Hans-CN"]), .en)
        XCTAssertEqual(Language.preferred(["ja-JP"]), .en)
        XCTAssertEqual(Language.preferred([]), .en)
        XCTAssertEqual(Language.preferred(["zhx"]), .en)
    }
}
