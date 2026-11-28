import XCTest
@testable import ZCCore

final class DoctorModelTests: XCTestCase {

    // The usual setting: a Mac that is really in Shanghai, checked by injecting Tokyo.
    private let target = "Asia/Tokyo"
    private let targetOffset = 32400
    private let real = "Asia/Shanghai"
    private let realOffset = 28800
    private let other = "America/New_York"
    private let otherOffset = -18000

    // MARK: Building what the checks look at

    private func web(_ zone: String?, _ offsetMinutes: Int?) -> CanaryReport.WebZone {
        CanaryReport.WebZone(zone: zone, offsetMinutes: offsetMinutes, error: nil)
    }

    private func webError(_ text: String) -> CanaryReport.WebZone {
        CanaryReport.WebZone(zone: nil, offsetMinutes: nil, error: text)
    }

    /// What a canary says about itself. libc has the same offset as Foundation unless another one is given.
    private func canary(tz: String?, xpc: String? = nil, tzfile: String? = nil, zone: String, offset: Int,
                        libcOffset: Int? = nil, web: CanaryReport.WebZone? = nil) -> CanaryReport {
        CanaryReport(environment: ["TZ": tz, "__XPC_TZ": xpc, "TZFILE": tzfile],
                     foundation: CanaryReport.FoundationZone(zone: zone, offsetSeconds: offset),
                     libc: CanaryReport.LibcZone(abbreviation: "", gmtoffSeconds: libcOffset ?? offset),
                     webkit: web, pid: 4242, parentPid: 1)
    }

    /// Started with both variables set to the target zone, and everything follows them.
    private var zoned: CanaryReport {
        canary(tz: target, xpc: target, zone: target, offset: targetOffset, web: web(target, -540))
    }

    /// Started with no zone: the real one is read everywhere.
    private var plain: CanaryReport {
        canary(tz: nil, zone: real, offset: realOffset, web: web(real, -480))
    }

    /// Started with the session test's second zone given explicitly.
    private var explicitOther: CanaryReport {
        canary(tz: other, xpc: other, zone: other, offset: otherOffset)
    }

    private func launchCheck(_ report: CanaryReport?, control: CanaryReport? = nil) -> DoctorCheck {
        DoctorEvaluator.launchZone(report, control: control, target: target, targetOffset: targetOffset, real: real)
    }

    private func controlCheck(_ report: CanaryReport?) -> DoctorCheck {
        DoctorEvaluator.launchControl(report, target: target, real: real)
    }

    private func webCheck(_ report: CanaryReport?, control: CanaryReport? = nil) -> DoctorCheck {
        DoctorEvaluator.webZone(report, control: control, target: target, targetOffset: targetOffset, real: real)
    }

    private func readBackCheck(_ env: EnvRead?, expectTarget: Bool = true, id: DoctorCheckID = .readBack) -> DoctorCheck {
        DoctorEvaluator.readBack(id, env, target: target, real: real, expectTarget: expectTarget)
    }

    private func sessionCheck(set: Bool = true, inherited: CanaryReport?, explicit: CanaryReport?, after: CanaryReport?) -> DoctorCheck {
        DoctorEvaluator.session(setSucceeded: set, inherited: inherited, explicit: explicit, after: after,
                                target: target, other: other, real: real)
    }

    /// What the verify page posts when every channel shows one zone.
    private func pageResult(zone: String, offsetMinutes: Int) -> Data {
        let channel: [String: Any] = ["zone": zone, "offsetMinutes": offsetMinutes]
        let object: [String: Any] = ["early": channel, "main": channel, "workers": ["dedicated": channel],
                                     "native": ["lastModifiedOffsetMinutes": offsetMinutes]]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private func report(_ checks: [DoctorCheck], sip: SIPState = .disabled, aboveTested: Bool = false, owned: [String] = []) -> DoctorReport {
        DoctorReport(toolVersion: "0.1.0", osVersion: "26.7.2", osBuild: "25G332", architecture: "arm64", sip: sip,
                     aboveTested: aboveTested, checks: checks, owned: owned)
    }

    // MARK: What the canary writes

    // The three documents below are what continuous integration recorded on macOS 27.0.1: a canary
    // started with both variables, one started with none, and one that stays alive (no web view).
    // Only the path of the result file is replaced; the real one lies in a home directory.

    private let recordedZoned = #"""
        {
          "arguments" : [
            "report",
            "--out",
            "\/tmp\/zc-state\/canary\/result.json"
          ],
          "bundleIdentifier" : "app.zonecloak.ZCProbe",
          "environment" : {
            "__XPC_TZ" : "Asia\/Tokyo",
            "TZ" : "Asia\/Tokyo",
            "TZFILE" : null
          },
          "environmentCount" : 122,
          "foundation" : {
            "autoupdatingZone" : "Asia\/Tokyo",
            "offsetSeconds" : 32400,
            "zone" : "Asia\/Tokyo"
          },
          "libc" : {
            "abbreviation" : "JST",
            "gmtoffSeconds" : 32400
          },
          "os" : "Version 27.0.1 (Build 26A434)",
          "parentPid" : 1,
          "pid" : 5879,
          "sandboxed" : false,
          "startTime" : 1795857227.7567329,
          "webkit" : {
            "date" : "Sat Nov 28 2026 18:13:48 GMT+0900 (Japan Standard Time)",
            "offsetMinutes" : -540,
            "zone" : "Asia\/Tokyo"
          }
        }
        """#

    private let recordedPlain = #"""
        {
          "arguments" : [
            "report",
            "--out",
            "\/tmp\/zc-state\/canary\/result.json"
          ],
          "bundleIdentifier" : "app.zonecloak.ZCProbe",
          "environment" : {
            "__XPC_TZ" : null,
            "TZ" : null,
            "TZFILE" : null
          },
          "environmentCount" : 120,
          "foundation" : {
            "autoupdatingZone" : "GMT",
            "offsetSeconds" : 0,
            "zone" : "GMT"
          },
          "libc" : {
            "abbreviation" : "UTC",
            "gmtoffSeconds" : 0
          },
          "os" : "Version 27.0.1 (Build 26A434)",
          "parentPid" : 1,
          "pid" : 5806,
          "sandboxed" : false,
          "startTime" : 1795857224.6661739,
          "webkit" : {
            "date" : "Sat Nov 28 2026 09:13:45 GMT+0000 (Coordinated Universal Time)",
            "offsetMinutes" : 0,
            "zone" : "UTC"
          }
        }
        """#

    private let recordedStaying = #"""
        {
          "arguments" : [
            "stay",
            "--seconds",
            "25",
            "--out",
            "\/tmp\/zc-state\/canary\/result.json"
          ],
          "bundleIdentifier" : "app.zonecloak.ZCProbe",
          "environment" : {
            "__XPC_TZ" : "Asia\/Tokyo",
            "TZ" : "Asia\/Tokyo",
            "TZFILE" : null
          },
          "environmentCount" : 122,
          "foundation" : {
            "autoupdatingZone" : "Asia\/Tokyo",
            "offsetSeconds" : 32400,
            "zone" : "Asia\/Tokyo"
          },
          "libc" : {
            "abbreviation" : "JST",
            "gmtoffSeconds" : 32400
          },
          "os" : "Version 27.0.1 (Build 26A434)",
          "parentPid" : 1,
          "pid" : 13366,
          "sandboxed" : false,
          "startTime" : 1795856868.978368,
          "staying" : true
        }
        """#

    /// A report with only what the checks read, for varying one part at a time. `nil` leaves a part out.
    private func compact(environment: String? = #"{"TZ":"Asia\/Tokyo","__XPC_TZ":"Asia\/Tokyo","TZFILE":null}"#,
                         foundation: String? = #"{"zone":"Asia\/Tokyo","offsetSeconds":32400}"#,
                         libc: String? = #"{"abbreviation":"JST","gmtoffSeconds":32400}"#,
                         pid: String? = "77", more: [String] = []) -> Data {
        var members = more
        if let environment = environment { members.append("\"environment\":" + environment) }
        if let foundation = foundation { members.append("\"foundation\":" + foundation) }
        if let libc = libc { members.append("\"libc\":" + libc) }
        if let pid = pid { members.append("\"pid\":" + pid) }
        return Data(("{" + members.joined(separator: ",") + "}").utf8)
    }

    func testDecodesAReportAsTheCanaryWritesIt() throws {
        let report = try XCTUnwrap(CanaryReport.decode(Data(recordedZoned.utf8)))
        XCTAssertEqual(report.tz, "Asia/Tokyo")
        XCTAssertEqual(report.xpcTZ, "Asia/Tokyo")
        XCTAssertFalse(report.hasTZFILE)
        XCTAssertEqual(report.foundation, CanaryReport.FoundationZone(zone: "Asia/Tokyo", offsetSeconds: 32400))
        XCTAssertEqual(report.libc, CanaryReport.LibcZone(abbreviation: "JST", gmtoffSeconds: 32400))
        XCTAssertEqual(report.webkit, web("Asia/Tokyo", -540))
        XCTAssertEqual(report.pid, 5879)
        XCTAssertEqual(report.parentPid, 1)
    }

    func testNullInTheEnvironmentMeansTheVariableIsNotSet() throws {
        let report = try XCTUnwrap(CanaryReport.decode(Data(recordedPlain.utf8)))
        XCTAssertEqual(report.environment.count, 3, "the three names are there, without a value")
        XCTAssertNil(report.tz)
        XCTAssertNil(report.xpcTZ)
        XCTAssertFalse(report.hasTZFILE)
        // A Mac set to universal time: Foundation calls it GMT, the web view UTC.
        XCTAssertEqual(report.foundation, CanaryReport.FoundationZone(zone: "GMT", offsetSeconds: 0))
        XCTAssertEqual(report.webkit, web("UTC", 0))
    }

    func testAReportMayComeWithoutTheWebViewPart() throws {
        let staying = try XCTUnwrap(CanaryReport.decode(Data(recordedStaying.utf8)))
        XCTAssertNil(staying.webkit)
        XCTAssertEqual(staying.tz, "Asia/Tokyo")
        XCTAssertEqual(staying.pid, 13366)
        // Written out as null it is the same as left out.
        XCTAssertNil(try XCTUnwrap(CanaryReport.decode(compact(more: [#""webkit":null"#]))).webkit)
    }

    func testAWebViewThatFailedSendsAnErrorInsteadOfAZone() throws {
        let failed = try XCTUnwrap(CanaryReport.decode(compact(more: [#""webkit":{"error":"timeout"}"#])))
        XCTAssertEqual(failed.webkit, webError("timeout"))
        let empty = try XCTUnwrap(CanaryReport.decode(compact(more: [#""webkit":{}"#])))
        XCTAssertEqual(empty.webkit, web(nil, nil))
    }

    func testEnvironmentValuesAreTakenAsTheyAre() throws {
        // As recorded with TZFILE set next to the two variables (experiment S1b).
        let withFile = #"{"__XPC_TZ":"Asia\/Tokyo","TZ":"Asia\/Tokyo","TZFILE":"\/usr\/share\/zoneinfo\/America\/New_York"}"#
        let report = try XCTUnwrap(CanaryReport.decode(compact(environment: withFile)))
        XCTAssertTrue(report.hasTZFILE)
        XCTAssertEqual(report.tz, "Asia/Tokyo")

        // A variable that is set but empty is still set.
        let empty = try XCTUnwrap(CanaryReport.decode(compact(environment: #"{"TZ":"","__XPC_TZ":null,"TZFILE":""}"#)))
        XCTAssertEqual(empty.tz, "")
        XCTAssertNil(empty.xpcTZ)
        XCTAssertTrue(empty.hasTZFILE)

        // Names the canary left out count as not set; names it added are not looked at.
        let bare = try XCTUnwrap(CanaryReport.decode(compact(environment: #"{"LANG":"C"}"#)))
        XCTAssertNil(bare.tz)
        XCTAssertNil(bare.xpcTZ)
        XCTAssertFalse(bare.hasTZFILE)
    }

    func testOnlyTheFieldsTheChecksUseAreNeeded() throws {
        let report = try XCTUnwrap(CanaryReport.decode(compact()))
        XCTAssertNil(report.parentPid)
        XCTAssertNil(report.webkit)
        XCTAssertEqual(report.pid, 77)
        // Whatever else a newer canary adds, anywhere, is ignored.
        let extended = compact(foundation: #"{"zone":"Asia\/Tokyo","offsetSeconds":32400,"calendar":{"first":1}}"#,
                               more: [#""schema":2"#, #""notes":["a",{"b":null}]"#, #""webkit":{"zone":"Asia\/Tokyo","offsetMinutes":-540,"locale":"ja"}"#])
        XCTAssertEqual(try XCTUnwrap(CanaryReport.decode(extended)).webkit, web("Asia/Tokyo", -540))
    }

    func testDamagedInputIsNoReport() {
        let whole = String(decoding: compact(), as: UTF8.self)
        let damaged: [(String, Data)] = [
            ("nothing", Data()),
            ("cut off", Data(whole.dropLast(12).utf8)),
            ("not JSON", Data("zcprobe: unknown command 'report'".utf8)),
            ("not UTF-8", Data([0xFF, 0xFE, 0x00, 0x7B])),
            ("a list", Data("[1, 2]".utf8)),
            ("null", Data("null".utf8)),
            ("no environment", compact(environment: nil)),
            ("no foundation", compact(foundation: nil)),
            ("no libc", compact(libc: nil)),
            ("no pid", compact(pid: nil)),
            ("an environment that is a list", compact(environment: "[]")),
            ("a variable that is a number", compact(environment: #"{"TZ":8}"#)),
            ("an offset in quotes", compact(foundation: #"{"zone":"Asia\/Tokyo","offsetSeconds":"32400"}"#)),
            ("a zone that is a number", compact(foundation: #"{"zone":9,"offsetSeconds":32400}"#)),
            ("no zone name", compact(foundation: #"{"offsetSeconds":32400}"#)),
            ("no libc offset", compact(libc: #"{"abbreviation":"JST"}"#)),
            ("half a process", compact(pid: "77.5")),
            ("a pid in quotes", compact(pid: "\"77\"")),
            ("a web part that is text", compact(more: [#""webkit":"Asia\/Tokyo""#])),
            ("a web zone that is a number", compact(more: [#""webkit":{"zone":9}"#])),
        ]
        XCTAssertNotNil(CanaryReport.decode(compact()), "the starting point is a good report")
        for (what, data) in damaged {
            XCTAssertNil(CanaryReport.decode(data), what)
        }
    }

    // MARK: System Integrity Protection

    func testThePlainAnswersOfCsrutil() {
        XCTAssertEqual(SIPState.parse("System Integrity Protection status: enabled."), .enabled)
        XCTAssertEqual(SIPState.parse("System Integrity Protection status: disabled."), .disabled)
        // As continuous integration recorded it on macOS 15.8.2, 26.7.2 and 27.0.1 (its scripts lowercase the answer).
        XCTAssertEqual(SIPState.parse("system integrity protection status: disabled."), .disabled)
        // The line may come with its line ending, or between other lines.
        XCTAssertEqual(SIPState.parse("System Integrity Protection status: enabled.\n"), .enabled)
        XCTAssertEqual(SIPState.parse("\r\nSystem Integrity Protection status: disabled.\r\n"), .disabled)
        XCTAssertEqual(SIPState.parse("a note printed first\nSystem Integrity Protection status: enabled.\nand one after"), .enabled)
        // The word decides, not the full stop after it.
        XCTAssertEqual(SIPState.parse("System Integrity Protection status: enabled"), .enabled)
        XCTAssertEqual(SIPState.parse("System Integrity Protection status:   disabled  "), .disabled)
    }

    func testAnAnswerThatSaysMoreThanOnOrOffIsUnknown() {
        // A configuration that is only partly on. The two wordings are the ones people have posted
        // from their own Macs; neither could be checked against a Mac here, and the rule does not
        // rest on them: whatever is added to the plain word makes the state unknown, and the lines
        // that list the single protections do not count.
        let partlyOn = """
            System Integrity Protection status: enabled (Custom Configuration).

            \tKext Signing: disabled
            \tFilesystem Protections: enabled
            """
        XCTAssertEqual(SIPState.parse(partlyOn), .unknown)
        XCTAssertEqual(SIPState.parse(partlyOn.replacingOccurrences(of: "status: enabled", with: "status: unknown")), .unknown)
        XCTAssertEqual(SIPState.parse("System Integrity Protection status: disabled (Custom Configuration)."), .unknown)
        XCTAssertEqual(SIPState.parse("System Integrity Protection status: enabled, mostly."), .unknown)
    }

    func testUnknownTextGivesUnknown() {
        let texts = ["", "   ", "\n\n", "csrutil: command not found", "System Integrity Protection status:",
                     "System Integrity Protection status: .", "System Integrity Protection status: enabledx.",
                     "System Integrity Protection is enabled.", "status: enabled.", "Kext Signing: disabled",
                     "Filesystem Protections status: enabled.", "enabled", "disabled."]
        for text in texts {
            XCTAssertEqual(SIPState.parse(text), .unknown, text.debugDescription)
        }
    }

    // MARK: How a zone is written

    func testAZoneIsOnlyEverOneOfFourWords() {
        XCTAssertEqual(DoctorEvaluator.label(nil, target: target, real: real), "none")
        XCTAssertEqual(DoctorEvaluator.label("", target: target, real: real), "none")
        XCTAssertEqual(DoctorEvaluator.label("Asia/Tokyo", target: target, real: real), "target")
        XCTAssertEqual(DoctorEvaluator.label("Japan", target: target, real: real), "target")
        XCTAssertEqual(DoctorEvaluator.label("Asia/Shanghai", target: target, real: real), "real")
        XCTAssertEqual(DoctorEvaluator.label("Asia/Seoul", target: target, real: real), "other")
        XCTAssertEqual(DoctorEvaluator.label(":Asia/Tokyo", target: target, real: real), "other")
        XCTAssertEqual(DoctorEvaluator.label("JST-9", target: target, real: real), "other")
        // The spelling an engine prefers is the same zone, in both directions.
        XCTAssertEqual(DoctorEvaluator.label("Europe/Kiev", target: "Europe/Kyiv", real: real), "target")
        XCTAssertEqual(DoctorEvaluator.label("Europe/Kyiv", target: "Europe/Kiev", real: real), "target")
        XCTAssertEqual(DoctorEvaluator.label("Asia/Kolkata", target: target, real: "Asia/Calcutta"), "real")
    }

    // MARK: The zone to inject

    /// Offsets on one winter day, so that nothing here depends on the date the tests run on.
    private let winter: [ZoneID: Int] = [
        "Asia/Tokyo": 32400, "Japan": 32400, "Asia/Seoul": 32400,
        "America/New_York": -18000, "US/Eastern": -18000, "America/Toronto": -18000,
        "Europe/Berlin": 3600, "Europe/Stockholm": 3600,
        "Asia/Shanghai": 28800, "UTC": 0,
    ]

    private func pick(real: ZoneID, candidates: [ZoneID]? = nil) -> ZoneID? {
        let offset: (ZoneID) -> Int? = { self.winter[$0] }
        guard let candidates = candidates else { return DoctorEvaluator.pickTestZone(real: real, offsetSeconds: offset) }
        return DoctorEvaluator.pickTestZone(real: real, offsetSeconds: offset, candidates: candidates)
    }

    func testTheFirstCandidateThatDiffersInNameAndOffsetIsTaken() {
        XCTAssertEqual(pick(real: "Asia/Shanghai"), "Asia/Tokyo")
        XCTAssertEqual(pick(real: "UTC"), "Asia/Tokyo")
        XCTAssertEqual(pick(real: "Asia/Shanghai", candidates: ["Europe/Berlin", "Asia/Tokyo"]), "Europe/Berlin")
    }

    func testTheRealZoneIsNeverTheTestZoneUnderAnyOfItsNames() {
        XCTAssertEqual(pick(real: "Asia/Tokyo"), "America/New_York")
        XCTAssertEqual(pick(real: "Japan"), "America/New_York")
        XCTAssertEqual(pick(real: "US/Eastern", candidates: ["America/New_York", "Europe/Berlin"]), "Europe/Berlin")
        // Not even when the offsets given for its two names disagree: the name alone rules it out.
        let confused: (ZoneID) -> Int? = { ["Japan": 0, "Asia/Tokyo": 32400, "America/New_York": -18000][$0] }
        XCTAssertEqual(DoctorEvaluator.pickTestZone(real: "Japan", offsetSeconds: confused), "America/New_York")
    }

    func testAZoneWithTheSameOffsetAsTheRealOneIsPassedOver() {
        // libc is judged by its offset alone: with such a zone it would look right without following anything.
        XCTAssertEqual(pick(real: "Asia/Seoul"), "America/New_York")
        XCTAssertEqual(pick(real: "America/Toronto"), "Asia/Tokyo")
        XCTAssertEqual(pick(real: "Europe/Stockholm", candidates: ["Europe/Berlin", "America/New_York"]), "America/New_York")
    }

    func testThereIsNoTestZoneWhenNoCandidateFits() {
        XCTAssertNil(pick(real: "Asia/Shanghai", candidates: []))
        XCTAssertNil(pick(real: "Asia/Tokyo", candidates: ["Asia/Tokyo", "Japan", "Asia/Seoul"]), "itself, its other name, its offset")
        XCTAssertNil(pick(real: "Asia/Shanghai", candidates: ["Antarctica/Nowhere"]), "a candidate whose offset is not known")
        XCTAssertEqual(pick(real: "Asia/Shanghai", candidates: ["Antarctica/Nowhere", "Europe/Berlin"]), "Europe/Berlin")
    }

    func testThereIsNoTestZoneWhenTheRealOffsetIsNotKnown() {
        // Nothing could then tell a candidate's offset from the real one.
        XCTAssertNil(pick(real: "Antarctica/Nowhere"))
        // The real zone under a name nothing here recognises: Tokyo, of all zones, must not be injected to test it.
        XCTAssertNil(pick(real: "posix/Asia/Tokyo"))
    }

    func testWhateverTheRealZoneTheTestZonesCannotBeMistakenForIt() {
        // Every zone this system knows, at one instant in each half of the year.
        for instant in [Date(timeIntervalSince1970: 1_795_858_629), Date(timeIntervalSince1970: 1_782_000_000)] {
            let offset: (ZoneID) -> Int? = { TimeZone(identifier: $0)?.secondsFromGMT(for: instant) }
            for real in TimeZone.knownTimeZoneIdentifiers + ["UTC", "GMT"] where offset(real) != nil {
                guard let first = DoctorEvaluator.pickTestZone(real: real, offsetSeconds: offset) else {
                    XCTFail("no test zone for \(real)")
                    continue
                }
                XCTAssertFalse(ZoneCatalog.equivalent(first, real), real)
                XCTAssertNotEqual(offset(first), offset(real), real)
                // The session check asks for a second one among the rest.
                let rest = ["America/New_York", "Europe/Berlin", "Asia/Tokyo"].filter { $0 != first }
                guard let second = DoctorEvaluator.pickTestZone(real: real, offsetSeconds: offset, candidates: rest) else {
                    XCTFail("no second test zone for \(real)")
                    continue
                }
                XCTAssertFalse(ZoneCatalog.equivalent(second, real), real)
                XCTAssertNotEqual(offset(second), offset(real), real)
                XCTAssertNotEqual(offset(second), offset(first), real)
            }
        }
    }

    // MARK: Started with a zone

    func testACanaryThatFollowsTheZoneItWasGivenPasses() {
        XCTAssertEqual(launchCheck(zoned), DoctorCheck(.launchZone, .pass, facts: ["env=target", "foundation=target", "libc=target"]))
        XCTAssertEqual(launchCheck(zoned, control: plain), launchCheck(zoned), "a clean control adds nothing")
    }

    func testAnotherSpellingOfTheTargetZoneIsTheTargetZone() {
        let asKiev = canary(tz: "Europe/Kyiv", zone: "Europe/Kiev", offset: 7200)
        let check = DoctorEvaluator.launchZone(asKiev, target: "Europe/Kyiv", targetOffset: 7200, real: real)
        XCTAssertEqual(check, DoctorCheck(.launchZone, .pass, facts: ["env=target", "foundation=target", "libc=target"]))
        let asKyiv = canary(tz: "Europe/Kiev", zone: "Europe/Kyiv", offset: 7200)
        XCTAssertEqual(DoctorEvaluator.launchZone(asKyiv, target: "Europe/Kiev", targetOffset: 7200, real: real).verdict, .pass)
    }

    func testNoReportFromTheCanaryIsInconclusive() {
        XCTAssertEqual(launchCheck(nil), DoctorCheck(.launchZone, .inconclusive, facts: ["canary=no-report"]))
        XCTAssertEqual(launchCheck(nil, control: plain).verdict, .inconclusive)
    }

    func testAVariableThatNeverArrivedFails() {
        // The canary reads what it reads without any zone given.
        XCTAssertEqual(launchCheck(plain), DoctorCheck(.launchZone, .fail, facts: ["env=none", "foundation=real", "libc=not-target"]))
        // The pattern of experiment S1b with only the variable for web content given: pages follow, the app does not.
        let onlyForWebContent = canary(tz: nil, xpc: target, zone: real, offset: realOffset, web: web(target, -540))
        XCTAssertEqual(launchCheck(onlyForWebContent).verdict, .fail)
    }

    func testEitherReaderNotFollowingFails() {
        let libcStays = canary(tz: target, zone: target, offset: targetOffset, libcOffset: realOffset)
        XCTAssertEqual(launchCheck(libcStays), DoctorCheck(.launchZone, .fail, facts: ["env=target", "foundation=target", "libc=not-target"]))
        let foundationStays = canary(tz: target, zone: real, offset: realOffset, libcOffset: targetOffset)
        XCTAssertEqual(launchCheck(foundationStays), DoctorCheck(.launchZone, .fail, facts: ["env=target", "foundation=real", "libc=target"]))
        let somewhereElse = canary(tz: "Europe/London", zone: "Europe/London", offset: 0)
        XCTAssertEqual(launchCheck(somewhereElse), DoctorCheck(.launchZone, .fail, facts: ["env=other", "foundation=other", "libc=not-target"]))
        // Another zone with the target's clock is still another zone: Foundation is judged by the name as well.
        let sameClock = canary(tz: target, zone: "Asia/Seoul", offset: targetOffset)
        XCTAssertEqual(launchCheck(sameClock), DoctorCheck(.launchZone, .fail, facts: ["env=target", "foundation=other", "libc=target"]))
    }

    func testTheRightNameWithTheWrongOffsetFailsAndSaysSo() {
        let wrongOffset = canary(tz: target, zone: target, offset: realOffset, libcOffset: targetOffset)
        XCTAssertEqual(launchCheck(wrongOffset),
                       DoctorCheck(.launchZone, .fail, facts: ["env=target", "foundation=target-name-wrong-offset", "libc=target"]))
        // Both off: nothing in the line may read as if the zone had been taken.
        let bothOff = canary(tz: target, zone: target, offset: realOffset)
        XCTAssertEqual(launchCheck(bothOff),
                       DoctorCheck(.launchZone, .fail, facts: ["env=target", "foundation=target-name-wrong-offset", "libc=not-target"]))
    }

    func testTZFILENextToTheVariablesIsNotedAndJudgedByWhatWasRead() {
        // Measured (experiment S1b): with TZFILE and TZ both set, the system's Foundation still follows TZ.
        let withFile = canary(tz: target, xpc: target, tzfile: "/usr/share/zoneinfo/America/New_York", zone: target, offset: targetOffset)
        XCTAssertEqual(launchCheck(withFile), DoctorCheck(.launchZone, .pass, facts: ["env=target", "foundation=target", "libc=target", "TZFILE=set"]))
        let fileWins = canary(tz: target, tzfile: "/usr/share/zoneinfo/America/New_York", zone: other, offset: otherOffset)
        XCTAssertEqual(launchCheck(fileWins), DoctorCheck(.launchZone, .fail, facts: ["env=target", "foundation=other", "libc=not-target", "TZFILE=set"]))
    }

    func testAControlThatAlreadyShowsTheTargetZoneMakesThePassWorthless() {
        // Something else puts the same zone into every process: the canary would read it anyway.
        let ambient = canary(tz: target, zone: target, offset: targetOffset)
        XCTAssertEqual(launchCheck(zoned, control: ambient),
                       DoctorCheck(.launchZone, .inconclusive, facts: ["env=target", "foundation=target", "libc=target", "control=also-target"]))
        // Another zone with the target's offset: libc, judged by its offset, would look right without following.
        let sameClock = canary(tz: "Asia/Seoul", zone: "Asia/Seoul", offset: targetOffset)
        XCTAssertEqual(launchCheck(zoned, control: sameClock).verdict, .inconclusive)
        // The target zone read without any variable in sight.
        let unexplained = canary(tz: nil, zone: "Japan", offset: targetOffset)
        XCTAssertEqual(launchCheck(zoned, control: unexplained).verdict, .inconclusive)
        // One reader showing it is enough: nothing can then be said about that reader.
        let foundationOnly = canary(tz: nil, zone: target, offset: targetOffset, libcOffset: realOffset)
        XCTAssertEqual(launchCheck(zoned, control: foundationOnly).verdict, .inconclusive)
    }

    func testAFailureStaysAFailureWhateverTheControlShows() {
        let ambient = canary(tz: target, zone: target, offset: targetOffset)
        let libcStays = canary(tz: target, zone: target, offset: targetOffset, libcOffset: realOffset)
        XCTAssertEqual(launchCheck(libcStays, control: ambient),
                       DoctorCheck(.launchZone, .fail, facts: ["env=target", "foundation=target", "libc=not-target"]))
        XCTAssertEqual(launchCheck(plain, control: plain).verdict, .fail)
    }

    // MARK: Started without a zone

    func testAControlThatReadsTheRealZonePasses() {
        XCTAssertEqual(controlCheck(plain), DoctorCheck(.launchControl, .pass, facts: ["env=none", "foundation=real"]))
        let otherName = canary(tz: nil, zone: "Asia/Kolkata", offset: 19800)
        XCTAssertEqual(DoctorEvaluator.launchControl(otherName, target: target, real: "Asia/Calcutta").verdict, .pass)
        // A system set to universal time: its link says UTC, Foundation says GMT.
        let universal = canary(tz: nil, zone: "GMT", offset: 0)
        XCTAssertEqual(DoctorEvaluator.launchControl(universal, target: target, real: "UTC").verdict, .pass)
    }

    func testAControlThatAlreadyHasAZoneInItsEnvironmentIsInconclusive() {
        let sameAsTarget = canary(tz: target, zone: target, offset: targetOffset)
        XCTAssertEqual(controlCheck(sameAsTarget),
                       DoctorCheck(.launchControl, .inconclusive, facts: ["env=target", "foundation=target", "environment-already-has-TZ"]))
        // Even when the zone it has is the real one: the start was not one without a zone.
        let sameAsReal = canary(tz: real, zone: real, offset: realOffset)
        XCTAssertEqual(controlCheck(sameAsReal),
                       DoctorCheck(.launchControl, .inconclusive, facts: ["env=real", "foundation=real", "environment-already-has-TZ"]))
        let third = canary(tz: "Europe/London", zone: "Europe/London", offset: 0)
        XCTAssertEqual(controlCheck(third),
                       DoctorCheck(.launchControl, .inconclusive, facts: ["env=other", "foundation=other", "environment-already-has-TZ"]))
        let empty = canary(tz: "", zone: real, offset: realOffset)
        XCTAssertEqual(controlCheck(empty),
                       DoctorCheck(.launchControl, .inconclusive, facts: ["env=none", "foundation=real", "environment-already-has-TZ"]))
    }

    func testAControlThatReadsSomethingElseIsInconclusiveNeverAFailure() {
        XCTAssertEqual(controlCheck(nil), DoctorCheck(.launchControl, .inconclusive, facts: ["canary=no-report"]))
        let elsewhere = canary(tz: nil, zone: "Europe/London", offset: 0)
        XCTAssertEqual(controlCheck(elsewhere), DoctorCheck(.launchControl, .inconclusive, facts: ["env=none", "foundation=other"]))
        let unexplained = canary(tz: nil, zone: target, offset: targetOffset)
        XCTAssertEqual(controlCheck(unexplained), DoctorCheck(.launchControl, .inconclusive, facts: ["env=none", "foundation=target"]))
    }

    func testTZFILEInTheControlIsNoted() {
        let withFile = canary(tz: nil, tzfile: "/usr/share/zoneinfo/America/New_York", zone: real, offset: realOffset)
        XCTAssertEqual(controlCheck(withFile), DoctorCheck(.launchControl, .pass, facts: ["env=none", "foundation=real", "TZFILE=set"]))
        let fileWins = canary(tz: nil, tzfile: "/usr/share/zoneinfo/America/New_York", zone: other, offset: otherOffset)
        XCTAssertEqual(controlCheck(fileWins), DoctorCheck(.launchControl, .inconclusive, facts: ["env=none", "foundation=other", "TZFILE=set"]))
    }

    // MARK: Web content

    func testWebContentThatFollowsPasses() {
        XCTAssertEqual(webCheck(zoned, control: plain), DoctorCheck(.webZone, .pass, facts: ["web=target", "control=real"]))
        XCTAssertEqual(webCheck(zoned), DoctorCheck(.webZone, .pass, facts: ["web=target"]))
    }

    func testWebContentIsJudgedByNameAndOffset() {
        // The older name of Kyiv, which some engines report, and a zone that is not on a full hour.
        let kiev = canary(tz: "Europe/Kyiv", zone: "Europe/Kyiv", offset: 7200, web: web("Europe/Kiev", -120))
        XCTAssertEqual(DoctorEvaluator.webZone(kiev, control: nil, target: "Europe/Kyiv", targetOffset: 7200, real: real).verdict, .pass)
        let india = canary(tz: "Asia/Calcutta", zone: "Asia/Calcutta", offset: 19800, web: web("Asia/Kolkata", -330))
        XCTAssertEqual(DoctorEvaluator.webZone(india, control: nil, target: "Asia/Calcutta", targetOffset: 19800, real: real).verdict, .pass)

        let wrongOffset = canary(tz: target, zone: target, offset: targetOffset, web: web(target, -480))
        XCTAssertEqual(webCheck(wrongOffset), DoctorCheck(.webZone, .fail, facts: ["web=target-name-wrong-offset", "xpc-variable=none"]))
        let noOffset = canary(tz: target, zone: target, offset: targetOffset, web: web(target, nil))
        XCTAssertEqual(webCheck(noOffset), DoctorCheck(.webZone, .fail, facts: ["web=target-name-wrong-offset", "xpc-variable=none"]))
        // The sign is the page's: minutes to add to local time to get universal time.
        let wrongSign = canary(tz: target, zone: target, offset: targetOffset, web: web(target, 540))
        XCTAssertEqual(webCheck(wrongSign).verdict, .fail)
    }

    func testWebContentThatDoesNotFollowFails() {
        // The pattern of experiment S1b with only TZ given: the app follows, its web content does not.
        let appOnly = canary(tz: target, zone: target, offset: targetOffset, web: web(real, -480))
        // A failure also says whether the variable for web content had arrived at all.
        XCTAssertEqual(webCheck(appOnly, control: plain), DoctorCheck(.webZone, .fail, facts: ["web=real", "control=real", "xpc-variable=none"]))
        let delivered = canary(tz: target, xpc: target, zone: target, offset: targetOffset, web: web(real, -480))
        XCTAssertEqual(webCheck(delivered, control: plain),
                       DoctorCheck(.webZone, .fail, facts: ["web=real", "control=real", "xpc-variable=target"]),
                       "it arrived, and the page did not go by it")
        let elsewhere = canary(tz: target, zone: target, offset: targetOffset, web: web("Europe/London", 0))
        XCTAssertEqual(webCheck(elsewhere), DoctorCheck(.webZone, .fail, facts: ["web=other", "xpc-variable=none"]))
        let nameless = canary(tz: target, zone: target, offset: targetOffset, web: web("", -540))
        XCTAssertEqual(webCheck(nameless), DoctorCheck(.webZone, .fail, facts: ["web=none", "xpc-variable=none"]))
    }

    func testAWebViewThatReportsAnErrorIsInconclusiveAndItsTextStaysOut() {
        let failed = canary(tz: target, zone: target, offset: targetOffset,
                            web: webError("navigation failed: The file /private/var/somewhere/page.html could not be opened"))
        XCTAssertEqual(webCheck(failed, control: plain), DoctorCheck(.webZone, .inconclusive, facts: ["webview=error"]))
    }

    func testNoWebResultIsInconclusive() {
        XCTAssertEqual(webCheck(nil, control: plain), DoctorCheck(.webZone, .inconclusive, facts: ["webview=no-report"]))
        let noWebView = canary(tz: target, zone: target, offset: targetOffset)
        XCTAssertEqual(webCheck(noWebView), DoctorCheck(.webZone, .inconclusive, facts: ["webview=no-report"]))
        let nothingInIt = canary(tz: target, zone: target, offset: targetOffset, web: web(nil, nil))
        XCTAssertEqual(webCheck(nothingInIt), DoctorCheck(.webZone, .inconclusive, facts: ["webview=no-report"]))
    }

    func testAControlPageThatAlreadyShowsTheTargetZoneMakesThePassWorthless() {
        let ambient = canary(tz: nil, xpc: target, zone: real, offset: realOffset, web: web("Japan", -540))
        XCTAssertEqual(webCheck(zoned, control: ambient), DoctorCheck(.webZone, .inconclusive, facts: ["web=target", "control=target"]))
        // A failure is still a failure.
        let appOnly = canary(tz: target, zone: target, offset: targetOffset, web: web(real, -480))
        XCTAssertEqual(webCheck(appOnly, control: ambient), DoctorCheck(.webZone, .fail, facts: ["web=real", "control=target", "xpc-variable=none"]))
    }

    func testAControlWithoutAWebResultLeavesTheVerdictToTheMeasurement() {
        let controlFailed = canary(tz: nil, zone: real, offset: realOffset, web: webError("timeout"))
        XCTAssertEqual(webCheck(zoned, control: controlFailed), DoctorCheck(.webZone, .pass, facts: ["web=target"]))
        let thirdZone = canary(tz: nil, zone: real, offset: realOffset, web: web("Europe/London", 0))
        XCTAssertEqual(webCheck(zoned, control: thirdZone), DoctorCheck(.webZone, .pass, facts: ["web=target", "control=other"]))
    }

    // MARK: Reading an environment back

    func testAProcessThatIsGoneIsInconclusive() {
        XCTAssertEqual(readBackCheck(nil), DoctorCheck(.readBack, .inconclusive, facts: ["process=gone"]))
        XCTAssertEqual(readBackCheck(nil, expectTarget: false, id: .readBackOther),
                       DoctorCheck(.readBackOther, .inconclusive, facts: ["process=gone"]))
    }

    func testAnUnreadableEnvironmentIsAFactNotAFailure() {
        XCTAssertEqual(readBackCheck(.unreadable), DoctorCheck(.readBack, .info, facts: ["environment=unreadable"]))
        XCTAssertEqual(readBackCheck(.unreadable, expectTarget: false, id: .readBackOther),
                       DoctorCheck(.readBackOther, .info, facts: ["environment=unreadable"]))
    }

    func testTheToolsOwnProcessMustShowTheZoneItWasGiven() {
        XCTAssertEqual(readBackCheck(.readable(tz: target, hasTZFILE: false)),
                       DoctorCheck(.readBack, .pass, facts: ["environment=readable", "TZ=target"]))
        let kiev = DoctorEvaluator.readBack(.readBack, .readable(tz: "Europe/Kiev", hasTZFILE: false), target: "Europe/Kyiv", real: real,
                                            expectTarget: true)
        XCTAssertEqual(kiev.verdict, .pass)

        XCTAssertEqual(readBackCheck(.readable(tz: nil, hasTZFILE: false)),
                       DoctorCheck(.readBack, .fail, facts: ["environment=readable", "TZ=none"]))
        XCTAssertEqual(readBackCheck(.readable(tz: real, hasTZFILE: false)),
                       DoctorCheck(.readBack, .fail, facts: ["environment=readable", "TZ=real"]))
        XCTAssertEqual(readBackCheck(.readable(tz: "Europe/London", hasTZFILE: false)),
                       DoctorCheck(.readBack, .fail, facts: ["environment=readable", "TZ=other"]))
        XCTAssertEqual(readBackCheck(.readable(tz: "", hasTZFILE: false)).verdict, .fail)
    }

    func testAnotherAppsEnvironmentIsOnlyReported() {
        for tz in [nil, target, real, "Europe/London"] as [String?] {
            let check = readBackCheck(.readable(tz: tz, hasTZFILE: false), expectTarget: false, id: .readBackOther)
            XCTAssertEqual(check.id, .readBackOther)
            XCTAssertEqual(check.verdict, .info, tz ?? "nil")
        }
        XCTAssertEqual(readBackCheck(.readable(tz: nil, hasTZFILE: false), expectTarget: false, id: .readBackOther).facts,
                       ["environment=readable", "TZ=none"])
    }

    func testTZFILEInAnEnvironmentReadBackIsNoted() {
        XCTAssertEqual(readBackCheck(.readable(tz: target, hasTZFILE: true)),
                       DoctorCheck(.readBack, .pass, facts: ["environment=readable", "TZ=target", "TZFILE=set"]))
        XCTAssertEqual(readBackCheck(.readable(tz: nil, hasTZFILE: true), expectTarget: false, id: .readBackOther),
                       DoctorCheck(.readBackOther, .info, facts: ["environment=readable", "TZ=none", "TZFILE=set"]))
    }

    // MARK: Quitting

    func testAQuitThatIsAcceptedAndFollowedByAnExitPasses() {
        // 0.14 s is what the hosted Macs measured for the canary.
        XCTAssertEqual(DoctorEvaluator.quit(accepted: true, exitedAfter: 0.1449589729309082, limit: 10),
                       DoctorCheck(.quit, .pass, facts: ["request=accepted", "exit=0.1s"]))
        XCTAssertEqual(DoctorEvaluator.quit(accepted: true, exitedAfter: 2.66, limit: 10).facts, ["request=accepted", "exit=2.7s"])
        XCTAssertEqual(DoctorEvaluator.quit(accepted: true, exitedAfter: 0, limit: 10).facts, ["request=accepted", "exit=0.0s"])
    }

    func testAQuitThatIsRefusedOrNotFollowedByAnExitFails() {
        XCTAssertEqual(DoctorEvaluator.quit(accepted: false, exitedAfter: nil, limit: 10), DoctorCheck(.quit, .fail, facts: ["request=refused"]))
        XCTAssertEqual(DoctorEvaluator.quit(accepted: false, exitedAfter: 0.5, limit: 10).verdict, .fail, "a refusal is not undone by an exit")
        XCTAssertEqual(DoctorEvaluator.quit(accepted: true, exitedAfter: nil, limit: 10),
                       DoctorCheck(.quit, .fail, facts: ["request=accepted", "exit=none-within-10s"]))
        XCTAssertEqual(DoctorEvaluator.quit(accepted: true, exitedAfter: nil, limit: 20.9).facts, ["request=accepted", "exit=none-within-20s"])
    }

    func testAQuitThatCouldNotBeTriedIsInconclusive() {
        XCTAssertEqual(DoctorEvaluator.quit(accepted: nil, exitedAfter: nil, limit: 10), DoctorCheck(.quit, .inconclusive, facts: ["target=not-started"]))
        XCTAssertEqual(DoctorEvaluator.quit(accepted: nil, exitedAfter: 1, limit: 10).verdict, .inconclusive)
    }

    // MARK: Session variables

    func testASessionVariableThatIsInheritedOverriddenAndRevokedPasses() {
        XCTAssertEqual(sessionCheck(inherited: zoned, explicit: explicitOther, after: plain),
                       DoctorCheck(.session, .pass, facts: ["inherited=yes", "explicit-wins=yes", "clean-after=yes", "web-inherited=yes"]))
    }

    func testTheSessionCheckComparesZonesNotSpellings() {
        let inherited = canary(tz: "Europe/Kyiv", xpc: "Europe/Kyiv", zone: "Europe/Kiev", offset: 7200, web: web("Europe/Kiev", -120))
        let explicit = canary(tz: "Asia/Calcutta", zone: "Asia/Kolkata", offset: 19800)
        let after = canary(tz: nil, zone: "GMT", offset: 0)
        let check = DoctorEvaluator.session(setSucceeded: true, inherited: inherited, explicit: explicit, after: after,
                                            target: "Europe/Kyiv", other: "Asia/Calcutta", real: "UTC")
        XCTAssertEqual(check.verdict, .pass)
    }

    func testAVariableThatCouldNotBeSetFails() {
        XCTAssertEqual(sessionCheck(set: false, inherited: nil, explicit: nil, after: nil), DoctorCheck(.session, .fail, facts: ["setenv=failed"]))
        XCTAssertEqual(sessionCheck(set: false, inherited: zoned, explicit: explicitOther, after: plain).verdict, .fail)
    }

    func testAMissingCanaryMakesTheSessionCheckInconclusive() {
        let missing = DoctorCheck(.session, .inconclusive, facts: ["canary=no-report"])
        XCTAssertEqual(sessionCheck(inherited: nil, explicit: explicitOther, after: plain), missing)
        XCTAssertEqual(sessionCheck(inherited: zoned, explicit: nil, after: plain), missing)
        XCTAssertEqual(sessionCheck(inherited: zoned, explicit: explicitOther, after: nil), missing)
    }

    func testAVariableThatIsNotInheritedFails() {
        XCTAssertEqual(sessionCheck(inherited: plain, explicit: explicitOther, after: plain),
                       DoctorCheck(.session, .fail, facts: ["inherited=no", "explicit-wins=yes", "clean-after=yes", "web-inherited=no"]))
        let appOnly = canary(tz: target, zone: target, offset: targetOffset, web: web(real, -480))
        XCTAssertEqual(sessionCheck(inherited: appOnly, explicit: explicitOther, after: plain),
                       DoctorCheck(.session, .fail, facts: ["inherited=yes", "explicit-wins=yes", "clean-after=yes", "web-inherited=no"]))
        // The other way round: only the variable for web content arrives.
        let pagesOnly = canary(tz: nil, xpc: target, zone: real, offset: realOffset, web: web(target, -540))
        XCTAssertEqual(sessionCheck(inherited: pagesOnly, explicit: explicitOther, after: plain),
                       DoctorCheck(.session, .fail, facts: ["inherited=no", "explicit-wins=yes", "clean-after=yes", "web-inherited=yes"]))
    }

    func testAnExplicitZoneThatDoesNotWinFails() {
        let sessionWon = canary(tz: other, zone: target, offset: targetOffset)
        XCTAssertEqual(sessionCheck(inherited: zoned, explicit: sessionWon, after: plain),
                       DoctorCheck(.session, .fail, facts: ["inherited=yes", "explicit-wins=no", "clean-after=yes", "web-inherited=yes"]))
    }

    func testAnythingLeftAfterRevokingFails() {
        let leftOver = DoctorCheck(.session, .fail, facts: ["inherited=yes", "explicit-wins=yes", "clean-after=no", "web-inherited=yes"])
        let variableStays = canary(tz: target, xpc: target, zone: target, offset: targetOffset)
        XCTAssertEqual(sessionCheck(inherited: zoned, explicit: explicitOther, after: variableStays), leftOver)
        // The variable for web content alone: the app itself reads the real zone again, its pages would not.
        let webVariableStays = canary(tz: nil, xpc: target, zone: real, offset: realOffset)
        XCTAssertEqual(sessionCheck(inherited: zoned, explicit: explicitOther, after: webVariableStays), leftOver)
        let zoneStays = canary(tz: nil, zone: target, offset: targetOffset)
        XCTAssertEqual(sessionCheck(inherited: zoned, explicit: explicitOther, after: zoneStays), leftOver)
        let elsewhere = canary(tz: nil, zone: "Europe/London", offset: 0)
        XCTAssertEqual(sessionCheck(inherited: zoned, explicit: explicitOther, after: elsewhere), leftOver)
        // A variable that is still there is a leftover even when it happens to name the real zone.
        let harmlessLooking = canary(tz: real, zone: real, offset: realOffset)
        XCTAssertEqual(sessionCheck(inherited: zoned, explicit: explicitOther, after: harmlessLooking), leftOver)
    }

    func testTZFILEInTheSessionFails() {
        let withFile = canary(tz: target, xpc: target, tzfile: "/usr/share/zoneinfo/America/New_York", zone: target, offset: targetOffset,
                              web: web(target, -540))
        XCTAssertEqual(sessionCheck(inherited: withFile, explicit: explicitOther, after: plain),
                       DoctorCheck(.session, .fail, facts: ["inherited=yes", "explicit-wins=yes", "clean-after=yes", "web-inherited=yes", "TZFILE=set"]))
    }

    func testWebContentThatWasNotSeenLeavesTheSessionCheckOpen() {
        let unseen = DoctorCheck(.session, .inconclusive, facts: ["inherited=yes", "explicit-wins=yes", "clean-after=yes", "web-inherited=unknown"])
        let noWebView = canary(tz: target, xpc: target, zone: target, offset: targetOffset)
        XCTAssertEqual(sessionCheck(inherited: noWebView, explicit: explicitOther, after: plain), unseen)
        let failed = canary(tz: target, xpc: target, zone: target, offset: targetOffset, web: webError("timeout"))
        XCTAssertEqual(sessionCheck(inherited: failed, explicit: explicitOther, after: plain), unseen)
        // Something that did go wrong is a failure all the same.
        let sessionWon = canary(tz: other, zone: target, offset: targetOffset)
        XCTAssertEqual(sessionCheck(inherited: noWebView, explicit: sessionWon, after: plain),
                       DoctorCheck(.session, .fail, facts: ["inherited=yes", "explicit-wins=no", "clean-after=yes", "web-inherited=unknown"]))
    }

    // MARK: What the hosted Macs recorded

    func testTheReadingsRecordedOnMacOS27MakeAPassingReport() throws {
        // Those Macs are set to universal time: the link names UTC, Foundation says GMT, pages say UTC.
        let systemZone = "UTC"
        let withZone = try XCTUnwrap(CanaryReport.decode(Data(recordedZoned.utf8)))
        let without = try XCTUnwrap(CanaryReport.decode(Data(recordedPlain.utf8)))
        let offset: (ZoneID) -> Int? = { ["UTC": 0, "Asia/Tokyo": 32400, "America/New_York": -18000, "Europe/Berlin": 3600][$0] }
        let zone = try XCTUnwrap(DoctorEvaluator.pickTestZone(real: systemZone, offsetSeconds: offset))
        XCTAssertEqual(zone, "Asia/Tokyo")
        let second = try XCTUnwrap(DoctorEvaluator.pickTestZone(real: systemZone, offsetSeconds: offset,
                                                                candidates: ["America/New_York", "Europe/Berlin", "Asia/Tokyo"].filter { $0 != zone }))
        XCTAssertEqual(second, "America/New_York")

        // The session experiment (S4) recorded the same readings for the canary that inherits and for
        // the one started after the variables were removed, and these for the explicit one. Both
        // environments read back (S3) were readable there, the canary's with the zone and Finder's without.
        let explicit = canary(tz: "America/New_York", xpc: "America/New_York", zone: "America/New_York", offset: -18000,
                              web: web("America/New_York", 300))
        let checks = [
            DoctorEvaluator.launchZone(withZone, control: without, target: zone, targetOffset: 32400, real: systemZone),
            DoctorEvaluator.launchControl(without, target: zone, real: systemZone),
            DoctorEvaluator.webZone(withZone, control: without, target: zone, targetOffset: 32400, real: systemZone),
            DoctorEvaluator.readBack(.readBack, .readable(tz: "Asia/Tokyo", hasTZFILE: false), target: zone, real: systemZone, expectTarget: true),
            DoctorEvaluator.readBack(.readBackOther, .readable(tz: nil, hasTZFILE: false), target: zone, real: systemZone, expectTarget: false),
            DoctorEvaluator.quit(accepted: true, exitedAfter: 0.1449589729309082, limit: 10),
            DoctorEvaluator.session(setSucceeded: true, inherited: withZone, explicit: explicit, after: without,
                                    target: zone, other: second, real: systemZone),
        ]
        XCTAssertEqual(checks.map(\.verdict), [.pass, .pass, .pass, .pass, .info, .pass, .pass])
        XCTAssertEqual(checks[0].facts, ["env=target", "foundation=target", "libc=target"])
        XCTAssertEqual(checks[1].facts, ["env=none", "foundation=real"])
        XCTAssertEqual(checks[2].facts, ["web=target", "control=real"])
        XCTAssertEqual(checks[6].facts, ["inherited=yes", "explicit-wins=yes", "clean-after=yes", "web-inherited=yes"])
        XCTAssertTrue(report(checks, sip: SIPState.parse("System Integrity Protection status: disabled.")).passed)
    }

    // MARK: The overall result

    func testAReportPassesWhenTheLaunchCheckPassesAndNothingFails() {
        let launch = DoctorCheck(.launchZone, .pass)
        XCTAssertTrue(report([launch]).passed)
        XCTAssertTrue(report([launch, DoctorCheck(.webZone, .pass), DoctorCheck(.quit, .pass)]).passed)
        // What could not be judged, was left out or is only a fact does not count against it.
        XCTAssertTrue(report([launch, DoctorCheck(.launchControl, .inconclusive), DoctorCheck(.readBackOther, .info),
                              DoctorCheck(.browser, .skipped, subject: "Safari"), DoctorCheck(.session, .inconclusive)]).passed)
    }

    func testOneFailureFailsTheReport() {
        let launch = DoctorCheck(.launchZone, .pass)
        for id in DoctorCheckID.allCases where id != .launchZone {
            XCTAssertFalse(report([launch, DoctorCheck(id, .fail)]).passed, id.rawValue)
        }
        XCTAssertFalse(report([DoctorCheck(.launchZone, .fail)]).passed)
        XCTAssertFalse(report([launch, DoctorCheck(.launchZone, .fail)]).passed)
    }

    func testWithoutAPassingLaunchCheckNothingElseMakesAReportPass() {
        XCTAssertFalse(report([]).passed)
        XCTAssertFalse(report([DoctorCheck(.launchZone, .inconclusive, facts: ["canary=missing"])]).passed)
        XCTAssertFalse(report([DoctorCheck(.launchZone, .skipped)]).passed)
        XCTAssertFalse(report([DoctorCheck(.launchZone, .info)]).passed)
        let others = DoctorCheckID.allCases.filter { $0 != .launchZone }.map { DoctorCheck($0, .pass) }
        XCTAssertFalse(report(others).passed)
        XCTAssertFalse(report([DoctorCheck(.launchZone, .inconclusive)] + others).passed)
    }

    // MARK: The text people paste back

    /// A report with every kind of line in it.
    private func sample() -> DoctorReport {
        let checks = [
            launchCheck(zoned, control: plain),
            controlCheck(plain),
            webCheck(zoned, control: plain),
            readBackCheck(.readable(tz: target, hasTZFILE: false)),
            readBackCheck(.unreadable, expectTarget: false, id: .readBackOther),
            DoctorEvaluator.quit(accepted: true, exitedAfter: nil, limit: 10),
            sessionCheck(inherited: nil, explicit: nil, after: nil),
            VerifyEvaluator.browserCheck(name: "Chrome", result: pageResult(zone: target, offsetMinutes: -540), target: target,
                                         targetOffsetSeconds: targetOffset, real: real),
            DoctorCheck(.browser, .skipped, facts: ["running"], subject: "Safari"),
            DoctorCheck(.loginItem, .info, facts: ["status=requires-approval"]),
            DoctorCheck(.location, .info, facts: ["in-applications-folder=yes"]),
        ]
        return DoctorReport(toolVersion: "0.1.0", osVersion: "27.3", osBuild: "26Z999", architecture: "arm64", sip: .enabled,
                            aboveTested: true, checks: checks, owned: ["login item", "session variable TZ"])
    }

    private var highestTested: String { Compatibility.highestTestedOS.map(String.init).joined(separator: ".") }

    func testEnglishReport() {
        XCTAssertEqual(sample().render(.en).components(separatedBy: "\n"), [
            "ZoneCloak 0.1.0 self-check",
            "macOS 27.3 (26Z999) · arm64 · SIP on",
            "This OS version is above \(highestTested), the highest one CI has tested: the results below are the only measurements for it.",
            "",
            "[PASS] zone given at launch reaches libc and Foundation  (env=target, foundation=target, libc=target)",
            "[PASS] control: without a zone the real zone is read  (env=none, foundation=real)",
            "[PASS] web content process (WKWebView) follows the zone given at launch  (web=target, control=real)",
            "[PASS] the environment of a process the tool started can be read back  (environment=readable, TZ=target)",
            "[INFO] the environment of another app (Finder) can be read back  (environment=unreadable)",
            "[FAIL] graceful quit: accepted, and the process exits  (request=accepted, exit=none-within-10s)",
            "[INCONCLUSIVE] session variables: inherited, an explicit value wins, revocable  (canary=no-report)",
            "[PASS] Chrome: every channel of the verify page shows the target zone  (first-script=target, main=target, worker=target, native=target)",
            "[SKIPPED] Safari: every channel of the verify page shows the target zone  (running)",
            "[INFO] login item  (status=requires-approval)",
            "[INFO] install location  (in-applications-folder=yes)",
            "",
            "External settings currently written by this tool: login item, session variable TZ",
            "Result: some checks did not pass, see above.",
            "This report contains no IP address, user name or path; zones appear only as target / real / other.",
        ])
    }

    func testChineseReport() {
        XCTAssertEqual(sample().render(.zhHans).components(separatedBy: "\n"), [
            "ZoneCloak 0.1.0 自检报告",
            "macOS 27.3 (26Z999) · arm64 · SIP 开启",
            "此系统版本高于 CI 实测过的最高版本 \(highestTested)：下面是这个版本上仅有的实测结果。",
            "",
            "[通过] 带时区启动：libc 与 Foundation 读到目标时区  (env=target, foundation=target, libc=target)",
            "[通过] 对照：不带时区启动时读到真实时区  (env=none, foundation=real)",
            "[通过] 网页进程（WKWebView）跟随启动时区  (web=target, control=real)",
            "[通过] 能读回本工具所启动进程的环境  (environment=readable, TZ=target)",
            "[信息] 能读回其他应用（访达）的环境  (environment=unreadable)",
            "[失败] 优雅退出：请求被接受，进程随后退出  (request=accepted, exit=none-within-10s)",
            "[无法判定] 会话变量：被继承、显式值优先、可撤销  (canary=no-report)",
            "[通过] Chrome：验证页的每个通道都是目标时区  (first-script=target, main=target, worker=target, native=target)",
            "[跳过] Safari：验证页的每个通道都是目标时区  (running)",
            "[信息] 登录项  (status=requires-approval)",
            "[信息] 安装位置  (in-applications-folder=yes)",
            "",
            "本工具当前写入的外部设置：login item, session variable TZ",
            "结论：有检查没有通过，见上。",
            "本报告不含 IP、用户名和路径；时区只写成 target（目标）/ real（真实）/ other（其他）。",
        ])
    }

    func testAShortPassingReportLeavesOutWhatDoesNotApply() {
        // Not above the tested versions, nothing owned, a check without facts.
        let short = report([DoctorCheck(.launchZone, .pass)])
        XCTAssertEqual(short.render(.en).components(separatedBy: "\n"), [
            "ZoneCloak 0.1.0 self-check",
            "macOS 26.7.2 (25G332) · arm64 · SIP off",
            "",
            "[PASS] zone given at launch reaches libc and Foundation",
            "",
            "Result: the core mechanism works on this Mac.",
            "This report contains no IP address, user name or path; zones appear only as target / real / other.",
        ])
        XCTAssertEqual(short.render(.zhHans).components(separatedBy: "\n"), [
            "ZoneCloak 0.1.0 自检报告",
            "macOS 26.7.2 (25G332) · arm64 · SIP 关闭",
            "",
            "[通过] 带时区启动：libc 与 Foundation 读到目标时区",
            "",
            "结论：核心机制在这台 Mac 上有效。",
            "本报告不含 IP、用户名和路径；时区只写成 target（目标）/ real（真实）/ other（其他）。",
        ])
    }

    func testTheHostLineSaysWhenTheProtectionStateIsNotKnown() {
        let unknown = report([], sip: .unknown)
        XCTAssertEqual(unknown.render(.en).components(separatedBy: "\n")[1], "macOS 26.7.2 (25G332) · arm64 · SIP unknown")
        XCTAssertEqual(unknown.render(.zhHans).components(separatedBy: "\n")[1], "macOS 26.7.2 (25G332) · arm64 · SIP 未知")
    }

    func testEveryCheckAndEveryVerdictHasItsOwnWordsInBothLanguages() {
        let verdicts: [Verdict] = [.pass, .fail, .inconclusive, .skipped, .info]
        for language in Language.allCases {
            var titles: Set<String> = []
            for id in DoctorCheckID.allCases {
                let line = report([DoctorCheck(id, .pass, subject: "Firefox")]).render(language).components(separatedBy: "\n")[3]
                XCTAssertFalse(line.contains("{"), "\(id.rawValue): \(line)")
                XCTAssertEqual(line.contains("Firefox"), id == .browser, "\(id.rawValue): \(line)")
                titles.insert(line)
            }
            XCTAssertEqual(titles.count, DoctorCheckID.allCases.count, "two checks share a title in \(language.rawValue)")

            var words: Set<String> = []
            for verdict in verdicts {
                let line = report([DoctorCheck(.quit, verdict)]).render(language).components(separatedBy: "\n")[3]
                words.insert(String(line.prefix { $0 != "]" }))
            }
            XCTAssertEqual(words.count, verdicts.count, "two verdicts share a word in \(language.rawValue)")
        }
    }

    // MARK: Nothing private reaches the report

    // Stand-ins for what must never be in a report. The addresses are from the ranges set aside
    // for documentation; everything else is made up and carries a mark that is easy to search for.
    private let privateTexts = [
        "/zq-volume/zq-account/Library/ZoneCloak/canary/zq-result.json",
        "zq-account",
        "203.0.113.77",
        "2001:db8::77",
        "Europe/London",
    ]

    /// What to look for in a report: the marks of the stand-ins, and every zone name used here with its city.
    private let traces = ["zq-", "203.0.113", "2001:db8", "Asia/Tokyo", "Tokyo", "Asia/Shanghai", "Shanghai",
                          "America/New_York", "New_York", "Europe/London", "London"]

    /// Every form in which a report leaves the app: the text in both languages, and its JSON.
    private func everyForm(of report: DoctorReport) throws -> String {
        let json = String(decoding: try StateCoding.encode(report), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        return (Language.allCases.map(report.render) + [json]).joined(separator: "\n")
    }

    private func tracesFound(in report: DoctorReport) throws -> [String] {
        let text = try everyForm(of: report)
        return traces.filter { text.contains($0) }
    }

    /// The places of a canary's report that hold free text.
    private enum Place: CaseIterable {
        case tz, xpc, tzfile, strayName, strayValue, zone, abbreviation, webZone, webError
    }

    private func canary(carrying text: String, in place: Place, from base: CanaryReport) -> CanaryReport {
        var report = base
        switch place {
        case .tz: report.environment["TZ"] = text
        case .xpc: report.environment["__XPC_TZ"] = text
        case .tzfile: report.environment["TZFILE"] = text
        case .strayName: report.environment[text] = "1"
        case .strayValue: report.environment["HOME"] = text
        case .zone: report.foundation.zone = text
        case .abbreviation: report.libc.abbreviation = text
        case .webZone: report.webkit = web(text, -540)
        case .webError: report.webkit = webError(text)
        }
        return report
    }

    /// Every evaluator, with `odd` in every role a canary's report can have.
    private func everyCheck(with odd: CanaryReport, target: ZoneID, real: ZoneID, other: ZoneID) -> [DoctorCheck] {
        var checks: [DoctorCheck] = []
        for (report, control) in [(odd, plain), (zoned, odd), (odd, odd)] {
            checks.append(DoctorEvaluator.launchZone(report, control: control, target: target, targetOffset: targetOffset, real: real))
            checks.append(DoctorEvaluator.webZone(report, control: control, target: target, targetOffset: targetOffset, real: real))
        }
        checks.append(DoctorEvaluator.launchZone(odd, target: target, targetOffset: targetOffset, real: real))
        checks.append(DoctorEvaluator.launchControl(odd, target: target, real: real))
        for (inherited, explicit, after) in [(odd, explicitOther, plain), (zoned, odd, plain), (zoned, explicitOther, odd), (odd, odd, odd)] {
            checks.append(DoctorEvaluator.session(setSucceeded: true, inherited: inherited, explicit: explicit, after: after,
                                                  target: target, other: other, real: real))
        }
        return checks
    }

    func testNothingACanaryReportsReachesTheReport() throws {
        // The zones of the check itself are tried in every place too: a zone is written as a word, wherever it turns up.
        for text in privateTexts + [target, real, other] {
            for place in Place.allCases {
                for base in [zoned, plain] {
                    let odd = canary(carrying: text, in: place, from: base)
                    let checks = everyCheck(with: odd, target: target, real: real, other: other)
                    XCTAssertEqual(try tracesFound(in: report(checks)), [], "\(text) as \(place)")
                }
            }
        }
    }

    func testNothingReadBackFromAnEnvironmentReachesTheReport() throws {
        for text in privateTexts + [target, real, other] {
            var checks: [DoctorCheck] = []
            for hasTZFILE in [false, true] {
                checks.append(readBackCheck(.readable(tz: text, hasTZFILE: hasTZFILE)))
                checks.append(readBackCheck(.readable(tz: text, hasTZFILE: hasTZFILE), expectTarget: false, id: .readBackOther))
            }
            XCTAssertEqual(try tracesFound(in: report(checks)), [], text)
        }
    }

    func testNoZoneTheCheckWorksWithReachesTheReport() throws {
        // The injected zone must stay out as well: which one was picked says something about the real one.
        var checks = everyCheck(with: zoned, target: target, real: real, other: other)
        checks += everyCheck(with: plain, target: target, real: real, other: other)
        checks += everyCheck(with: explicitOther, target: target, real: real, other: other)
        XCTAssertEqual(try tracesFound(in: report(checks)), [])

        // Whatever arrives where a zone is expected, in every one of the three roles.
        for text in privateTexts {
            let named = canary(tz: text, xpc: text, zone: text, offset: targetOffset, web: web(text, -540))
            for (target, real, other) in [(text, self.real, self.other), (self.target, text, self.other), (self.target, self.real, text)] {
                var odd = everyCheck(with: named, target: target, real: real, other: other)
                odd.append(DoctorEvaluator.readBack(.readBack, .readable(tz: text, hasTZFILE: false), target: target, real: real, expectTarget: true))
                XCTAssertEqual(try tracesFound(in: report(odd)), [], text)
            }
        }
    }

    func testNothingTheCanaryWritesBesidesItsReadingsReachesTheReport() throws {
        // The file the canary writes names its result file (in a home directory), spells the zone
        // out in a date, and may one day carry more. None of that is even read.
        let file = compact(environment: #"{"TZ":"zq-account","__XPC_TZ":null,"TZFILE":"\/zq-volume\/zq-account\/zoneinfo"}"#,
                           foundation: #"{"zone":"Europe\/London","offsetSeconds":0,"autoupdatingZone":"Europe\/London"}"#,
                           libc: #"{"abbreviation":"zq-abbreviation","gmtoffSeconds":0}"#,
                           more: [#""arguments":["report","--out","\/zq-volume\/zq-account\/canary\/zq-result.json"]"#,
                                  #""os":"Version 27.3 (Build zq-build)""#, #""address":"203.0.113.77""#, #""peer":"2001:db8::77""#,
                                  #""webkit":{"zone":"Europe\/London","offsetMinutes":0,"date":"Sat Nov 28 2026 09:13:45 GMT+0000 (zq-zone-name)"}"#])
        let odd = try XCTUnwrap(CanaryReport.decode(file))
        XCTAssertEqual(try tracesFound(in: report(everyCheck(with: odd, target: target, real: real, other: other))), [])
    }

    func testNothingAVerifyPagePostsReachesTheReport() throws {
        for text in privateTexts + [real] {
            let channel: [String: Any] = ["zone": text, "offsetMinutes": -480]
            let posted: [String: Any] = ["early": channel, "main": channel, "frame": channel,
                                         "workers": ["dedicated": channel, "blob": channel, "shared": channel, "service": channel],
                                         "native": ["lastModifiedOffsetMinutes": -480], "userAgent": text, "note": text]
            let data = try JSONSerialization.data(withJSONObject: posted)
            let check = VerifyEvaluator.browserCheck(name: "Chrome", result: data, target: target, targetOffsetSeconds: targetOffset, real: real)
            XCTAssertEqual(try tracesFound(in: report([check])), [], text)
        }
    }

    func testTheSearchForTracesWouldFindOne() throws {
        // What the tests above rely on: a report that did carry such a text is caught, in each of its forms.
        for text in privateTexts + [target, real, other] {
            let leaking = report([DoctorCheck(.launchZone, .fail, facts: ["foundation=" + text])])
            XCTAssertFalse(try tracesFound(in: leaking).isEmpty, text)
            for language in Language.allCases {
                XCTAssertTrue(leaking.render(language).contains(text), text)
            }
        }
    }

    // MARK: The settings the tool owns

    private let ownTargets: [OwnedTarget] = [.loginItem, .sessionEnv(name: "TZ"), .sessionEnv(name: "__XPC_TZ")]

    // What a manifest can hold once another process has written into it: a path where a
    // preference domain belongs, an address or an account where a variable's name belongs.
    private let foreignTargets: [OwnedTarget] = [
        .preference(domain: "/zq-volume/zq-account/Library/Preferences/zq-domain", key: "zq-key", subkey: nil),
        .preference(domain: "com.google.Chrome", key: "zq-key", subkey: "Europe/London"),
        .sessionEnv(name: "203.0.113.77"),
        .sessionEnv(name: "2001:db8::77"),
        .sessionEnv(name: "zq-account"),
    ]

    func testTheToolsOwnSettingsAreListedByName() {
        let names = (ownTargets + Adapters.everWritten.map(\.target)).map(\.displayName)
        XCTAssertTrue(names.contains("org.mozilla.firefox Preferences.media.peerconnection.ice.no_host"))
        let text = report([DoctorCheck(.launchZone, .pass)], owned: names).render(.en)
        XCTAssertTrue(text.contains("\nExternal settings currently written by this tool: " + names.joined(separator: ", ") + "\n"), text)
        // The names listed without asking the adapters are the ones the service lets itself write.
        for target in ownTargets {
            XCTAssertTrue(Service.isAllowed(target), target.displayName)
        }
    }

    func testWhatIsNotOneOfTheToolsOwnNamesIsCountedNotShown() {
        let foreign = foreignTargets.map(\.displayName)
        let mixed = report([DoctorCheck(.launchZone, .pass)], owned: ["login item"] + foreign + ["session variable TZ"])
        let nothingElse = report([DoctorCheck(.launchZone, .pass)], owned: foreign)
        for language in Language.allCases {
            let text = mixed.render(language)
            XCTAssertTrue(text.contains("login item, session variable TZ, 5 not recognised\n"), text)
            XCTAssertEqual(traces.filter { text.contains($0) }, [], text)
            let rest = nothingElse.render(language)
            XCTAssertTrue(rest.contains("5 not recognised\n"), rest)
            XCTAssertEqual(traces.filter { rest.contains($0) }, [], rest)
        }
        // Close to one of the tool's own names is not one of them.
        for name in ["", "login item ", "Login Item", "session variable", "session variable TZFILE", "session variable TZ=Asia/Tokyo",
                     "com.google.Chrome", "com.google.Chrome WebRtcIPHandling.zq-entry"] {
            let lines = report([], owned: [name]).render(.en).components(separatedBy: "\n")
            XCTAssertTrue(lines.contains("External settings currently written by this tool: 1 not recognised"), name.debugDescription)
        }
    }

    func testAManifestSomebodyElseWroteIntoDoesNotComeOutWithTheReport() throws {
        // The whole way: a manifest file with entries of somebody else's making, the service
        // started on it, and the answer it gives to the self-check command.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-doctor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = Store(home: home)
        try store.prepare()
        var manifest = Manifest()
        // Neither the value before nor the tool's own is what is found outside, so the entries stay as conflicts.
        manifest.record(foreignTargets.map { ManifestEntry(target: $0, prior: .string("before"), ours: .string("ours"), writtenAt: 1) })
        try store.saveManifest(manifest)

        let platform = FakePlatform()
        let host = FakeHost()
        host.platform = platform
        let service = Service(store: store, platform: platform, host: host, catalog: ZoneCatalog(names: ["Asia/Tokyo"]),
                              version: "0.1.0", language: .en)
        platform.driver = service.driver
        service.start()
        var answer: CLIResponse?
        service.handle(CLIRequest(id: "doctor", createdAt: platform.clock, command: .doctor(session: false, browsers: false))) { answer = $0 }

        let text = try XCTUnwrap(answer).output
        XCTAssertEqual(service.manifest.entries.count, foreignTargets.count, "the entries are still there to be reported")
        // The service hands on only what this code can have written, so none of them is even counted.
        XCTAssertEqual(service.ownedNames(), [])
        XCTAssertFalse(text.contains("External settings currently written by this tool"), text)
        XCTAssertEqual(traces.filter { text.contains($0) }, [], text)
    }

    // MARK: The report as data

    func testAReportSurvivesItsJSONForm() throws {
        let original = sample()
        XCTAssertEqual(try StateCoding.decode(DoctorReport.self, from: try StateCoding.encode(original)), original)

        // Every kind of check with every verdict, with and without a subject and facts.
        let verdicts: [Verdict] = [.pass, .fail, .inconclusive, .skipped, .info]
        var checks: [DoctorCheck] = []
        for id in DoctorCheckID.allCases {
            for verdict in verdicts {
                checks.append(DoctorCheck(id, verdict, facts: verdict == .skipped ? [] : ["a=b", "c"], subject: id == .browser ? "Edge" : nil))
            }
        }
        for sip in [SIPState.enabled, .disabled, .unknown] {
            let all = report(checks, sip: sip, aboveTested: sip == .enabled, owned: sip == .unknown ? [] : ["login item"])
            let back = try StateCoding.decode(DoctorReport.self, from: try StateCoding.encode(all))
            XCTAssertEqual(back, all)
            XCTAssertEqual(back.render(.en), all.render(.en))
        }
    }

    func testAReportIsReadFromTheNamesItIsWrittenWith() throws {
        // The names in the file are part of what a later version has to read.
        let json = #"""
            {"toolVersion": "0.1.0", "osVersion": "27.0.1", "osBuild": "26A434", "architecture": "arm64", "sip": "disabled",
             "aboveTested": false, "owned": ["login item"],
             "checks": [{"id": "launchZone", "verdict": "pass", "facts": ["env=target"]},
                        {"id": "browser", "subject": "Chrome", "verdict": "skipped", "facts": []},
                        {"id": "readBackOther", "verdict": "info", "facts": ["environment=unreadable"]},
                        {"id": "session", "verdict": "inconclusive", "facts": []},
                        {"id": "quit", "verdict": "fail", "facts": ["request=refused"]}]}
            """#
        let decoded = try StateCoding.decode(DoctorReport.self, from: Data(json.utf8))
        XCTAssertEqual(decoded, DoctorReport(toolVersion: "0.1.0", osVersion: "27.0.1", osBuild: "26A434", architecture: "arm64", sip: .disabled,
                                             aboveTested: false, checks: [
                                                DoctorCheck(.launchZone, .pass, facts: ["env=target"]),
                                                DoctorCheck(.browser, .skipped, subject: "Chrome"),
                                                DoctorCheck(.readBackOther, .info, facts: ["environment=unreadable"]),
                                                DoctorCheck(.session, .inconclusive),
                                                DoctorCheck(.quit, .fail, facts: ["request=refused"]),
                                             ], owned: ["login item"]))
        XCTAssertFalse(decoded.passed)
    }
}
