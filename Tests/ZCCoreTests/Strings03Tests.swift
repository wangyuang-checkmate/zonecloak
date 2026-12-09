import XCTest
@testable import ZCCore

/// The texts of the 0.3.0 window and menu, beyond what every key has to have (`StringsTests`).
final class Strings03Tests: XCTestCase {
    /// The keys 0.3.0 added: those after the last key of 0.2.1.
    private let added = Array(StringKey.allCases.drop { $0 != .hlConnectingTitle })

    func testThe03KeysAreThere() {
        XCTAssertEqual(added.first, .hlConnectingTitle)
        XCTAssertGreaterThan(added.count, 200)
        XCTAssertTrue(added.contains(.menuMoreIssues_other))
    }

    /// None of them names a zone, a city or an address: the window fills in only app names, a count
    /// and the zone the helper set, and only where a placeholder asks for it.
    func testNoTextNamesAZoneACityOrAnAddress() {
        let places = ["Asia/", "Europe/", "America/", "Pacific/", "Africa/", "Australia/", "Tokyo", "Shanghai", "Berlin", "东京", "上海", "柏林"]
        for key in added {
            for language in Language.allCases {
                let text = Strings.template(key, language)
                for place in places { XCTAssertFalse(text.contains(place), "\(key.rawValue): \(text)") }
                XCTAssertNil(text.range(of: #"\d+\.\d+\.\d+\.\d+"#, options: .regularExpression), key.rawValue)
            }
        }
    }

    /// The placeholders the window and the menu fill in, and nothing else.
    func testOnlyTheseTextsTakeSomethingFilledIn() {
        let expected: [StringKey: Set<String>] = [
            .adTUNText: ["client"], .adTUNBesideText: ["client"], .adGlobalText: ["client"], .adFakeIPText: ["client"], .adNodeText: ["client"], .adAnotherText: ["client"],
            .adConnectText: ["client"], .adDNSText: ["client"], .adIPv6Text: ["client"], .adNotTakenText: ["client"],
            .appsAlreadyProtected: ["app"], .appsOtherCopyProtected: ["app", "path"],
            // 0.4.5: counts and a place in a list, never a name.
            .envSavedWiFiNames_one: ["count"], .envSavedWiFiNames_other: ["count"], .ltSavedWiFiNames_one: ["count"],
            .ltSavedWiFiNames_other: ["count"], .wfConfirmTitle_one: ["count"], .wfConfirmTitle_other: ["count"],
            .msgForgotten: ["count"], .msgForgottenSome: ["count", "failed"], .wfNetwork: ["number"],
            .adRestartTitle: ["apps"], .btnOpenApp: ["app"], .appsFull: ["count"], .appsCannotProtect: ["app"],
            .confirmManualTitle: ["zone"], .clRead: ["mode", "tun"], .migOwnZone: ["app"], .migRealZone: ["app"],
            .migNotInstalled: ["app"], .migOutside: ["app"], .migVPNClient: ["app"], .migListFull: ["app"], .migUnusable: ["count"],
            // Updates (0.4.0): a version, or how long ago.
            .updUpToDate: ["when"], .updAvailable: ["version"], .updNeedsNewerSystem: ["version"],
            .updDownloading: ["version"], .updDownloadFailed: ["version"], .updWaitingQuiet: ["version"], .updInstalling: ["version"],
            .updInstalled: ["version"], .updFailedSwap: ["version"], .updCardAvailableTitle: ["version"], .updNoticeAvailable: ["version"],
            .updNoticeFailedSwap: ["version"], .updAgoMinutes_one: ["count"], .updAgoMinutes_other: ["count"], .updAgoHours_one: ["count"],
            .updAgoHours_other: ["count"], .updAgoDays_one: ["count"], .updAgoDays_other: ["count"],
            .updFailedIncomplete: ["version"], .updFailedAppManagement: ["version"], .updFailedNotBack: ["version"],
            .updNoticeFailedAppManagement: ["version"], .updNoticeFailedIncomplete: ["version"], .updNoticeFailedNotBack: ["version"],
            .updCheckFailedNoRetry: ["when"], .updDownloadFailedManual: ["version"],
            // 0.4.0, less to do by hand: a reason and a step of the window's own texts, app names, a count, a release version.
            .ntfFrozenStep: ["reason", "step"], .ntfFrozenNoStep: ["reason"], .ntfRestartedTitle: ["apps"], .ntfAwaitRestartTitle: ["apps"],
            .ntfUpdatedTitle: ["version"], .ntfAndMore: ["names", "more"], .appsPickTooMany: ["count"],
            // About ZoneCloak (0.4.2): the app's version and build number.
            .abVersion: ["version", "build"], .abVersionOnly: ["version"],
            // 0.4.3: the client a fix is about, counts, the city of a zone set by hand.
            .adConnectTitle: ["client"], .issueCount_one: ["count"], .issueCount_other: ["count"], .menuMoreIssues_one: ["count"],
            .menuMoreIssues_other: ["count"], .ovZoneManual: ["city"], .fixesSummary: ["done", "total"], .whyDaemonConnect: ["client"],
            // 0.4.3 pages: counts, how long ago a check ran, the counts a check found.
            .btnAddApps_one: ["count"], .btnAddApps_other: ["count"], .btnProtectApps_one: ["count"], .btnProtectApps_other: ["count"],
            .checksPassed_one: ["count"], .checksPassed_other: ["count"], .checkIssues_one: ["count"], .checkIssues_other: ["count"],
            .checkWarnings_one: ["count"], .checkWarnings_other: ["count"], .chCount_one: ["count"], .chCount_other: ["count"],
            .checkLastRun: ["when"], .checkFound: ["list"],
            // Check Now (0.4.4): why a check cannot start, or why the VPN location is not verified.
            .msgCannotCheckNow: ["reason"], .ntfManualNotVerified: ["reason"],
        ]
        for key in added {
            XCTAssertEqual(Strings.parameters(of: Strings.template(key, .en)), expected[key] ?? DaemonVPNWindowTests.placeholders[key] ?? [],
                           key.rawValue)
        }
        // The titles of the advice stand alone in the menu, where nothing names the client.
        for key in [StringKey.adHelperTitle, .adAgentTitle, .adReinstallTitle, .adTUNTitle, .adGlobalTitle, .adFakeIPTitle, .adNodeTitle,
                    .adFollowTitle, .adLocationTitle] {
            XCTAssertTrue(Strings.parameters(of: Strings.template(key, .en)).isEmpty, key.rawValue)
        }
    }

    /// Chinese texts use Chinese punctuation next to Chinese characters.
    func testChineseTextsUseChinesePunctuation() {
        for key in added {
            let text = Strings.template(key, .zhHans)
            let mixed = text.range(of: #"[\x{4E00}-\x{9FFF}][,;:()!?]|[,;:()!?][\x{4E00}-\x{9FFF}]"#, options: .regularExpression)
            XCTAssertNil(mixed, "\(key.rawValue): \(text)")
        }
    }

    /// The questions the window asks before what loses something say what is lost.
    func testTheQuestionsSayWhatIsLost() {
        for key in [StringKey.confirmRestartDetail_one, .confirmRestartDetail_other] {
            XCTAssertTrue(Strings.text(key, .en).contains("may be lost"), key.rawValue)
            XCTAssertTrue(Strings.text(key, .zhHans).contains("可能中断"), key.rawValue)
        }
        // One app is "it", never "they".
        XCTAssertTrue(Strings.text(.confirmRestartDetail_one, .en).hasPrefix("The app quits"))
        XCTAssertTrue(Strings.text(.confirmRestartDetail_one, .zhHans).hasPrefix("这个 App"))
        XCTAssertTrue(Strings.text(.confirmRestartDetail_other, .zhHans).hasPrefix("这些 App"))
        XCTAssertTrue(Strings.text(.confirmOffText, .en).contains("real IP address"))
        XCTAssertTrue(Strings.text(.confirmManualText, .en).contains("stop following"))
        XCTAssertTrue(Strings.text(.confirmQuitText3, .zhHans).contains("重新打开 ZoneCloak"))
    }

    /// Switching protection off leaves the time zone as it is (the switch says so); nothing else
    /// promises that it puts the real zone back. Only uninstalling does.
    func testWhatSwitchingOffDoesIsSaidTheSameEverywhere() {
        for language in Language.allCases {
            let off = Strings.text(.confirmOffText, language)
            XCTAssertFalse(off.contains("time zone") || off.contains("时区"), off)
        }
        for language in Language.allCases {
            let log = Strings.text(.chUnifiedLog, language)
            XCTAssertFalse(log.contains("switching protection off") || log.contains("关闭保护"), log)
        }
        XCTAssertTrue(Strings.text(.chUnifiedLog, .en).contains("after uninstalling"))
    }

    /// The environment check of 0.2.1 spoke of 0.3.0 as of something to come; in 0.3.0 it does not.
    func testTheEnvironmentCheckNoLongerWaitsFor03() {
        for key in StringKey.allCases where key.rawValue.hasPrefix("env") || key == .wEnvAbout {
            for language in Language.allCases {
                XCTAssertFalse(Strings.template(key, language).contains("0.3.0"), "\(key.rawValue)")
            }
        }
    }
}
