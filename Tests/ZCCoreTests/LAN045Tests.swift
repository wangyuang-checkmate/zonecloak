import Foundation
import XCTest
@testable import ZCCore

/// 0.4.5, workstream B: the local network's fixes (the router's address queries blocked, a
/// neutral time server, Wi‑Fi redaction with ipconfig's verbose mode, the lease kept by hand), the
/// gates that keep 0.4.4 agents and helpers reading what they are sent, the Leak Test's new lines
/// and the window's rows and offer.
final class LAN045Tests: XCTestCase {
    private typealias S = WindowSamples
    private let t0: Timestamp = 1_800_000_000
    private let newFixes: [FixID] = [.localNetworkDetailsHidden, .routerAddressQueriesBlocked, .neutralTimeServer]

    // MARK: Version gates

    func testFixesGoOnlyToHelpersThatKnowThem() {
        for fix in newFixes {
            XCTAssertFalse(FixVersions.helperKnows(fix, version: "0.4.4"))
            XCTAssertTrue(FixVersions.helperKnows(fix, version: "0.4.5-dev"))
            XCTAssertTrue(FixVersions.helperKnows(fix, version: "1.0.0"))
            XCTAssertTrue(FixVersions.helperKnows(fix, version: nil), "not known: a build of one's own")
            XCTAssertFalse(FixVersions.agentKnows(fix, agentVersion: nil), "an agent that said nothing gets 0.4.4's status")
            XCTAssertFalse(FixVersions.agentKnows(fix, agentVersion: "0.4.4"))
            XCTAssertTrue(FixVersions.agentKnows(fix, agentVersion: "0.4.5"))
        }
        XCTAssertTrue(FixVersions.agentKnows(.locationServicesOff, agentVersion: nil))
        XCTAssertFalse(FixVersions.agentReads(.routerAnswers, agentVersion: "0.4.4"))
        XCTAssertFalse(FixVersions.agentReads(.routerAnswers, agentVersion: "dev"))
        XCTAssertTrue(FixVersions.agentReads(.routerAnswers, agentVersion: "0.4.5"))
        XCTAssertEqual(DNSFollow.helperKnowsFix(version: "0.4.4"), true)
    }

    /// 0.4.4's agent decodes the status strictly: exactly its fields, and fixes and statuses it
    /// knows. What the helper sends an agent that is not known to be newer keeps to that.
    func testTheStatusForAnOlderAgentDecodesUnder044Rules() throws {
        var fixes = S.usualFixes
        fixes[.localNetworkDetailsHidden] = .applied
        let full = S.helper(fixes: fixes)
        let fields044: Set<String> = ["protocolVersion", "enabled", "following", "protectedApps", "homeKnown", "lock", "exit", "fixes",
                                      "cannotHide", "followingSince", "acceptedZone", "selfTest", "sessionEnding", "zoneGuardAlarm",
                                      "testTrust"]
        let fixes044 = Set(FixID.allCases.filter { FixVersions.firstVersion($0) <= (0, 4, 4) }.map(\.rawValue))
        for version in [nil, "0.4.4", "0.4.3", "nonsense"] as [String?] {
            let sent = FixVersions.status(full, routerAnswers: true, agentVersion: version, forAgent: true)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sent)) as? [String: Any])
            XCTAssertTrue(Set(object.keys).isSubset(of: fields044), "\(version ?? "none"): \(Set(object.keys).subtracting(fields044))")
            let names = Set((object["fixes"] as? [String: String] ?? [:]).keys)
            XCTAssertTrue(names.isSubset(of: fixes044), "\(names.subtracting(fixes044))")
        }
        // A 0.4.5 agent gets it all, and reads it back.
        let new = FixVersions.status(full, routerAnswers: false, agentVersion: "0.4.5", forAgent: true)
        let read = try JSONDecoder().decode(HelperStatus.self, from: JSONEncoder().encode(new))
        XCTAssertEqual(read.routerAnswers, false)
        XCTAssertEqual(read.fixes[.localNetworkDetailsHidden], .applied)
        // An administrator's status names everything, whatever the agent said.
        XCTAssertEqual(FixVersions.status(full, routerAnswers: true, agentVersion: nil, forAgent: false).routerAnswers, true)
        XCTAssertEqual(FixVersions.status(full, routerAnswers: nil, agentVersion: nil, forAgent: false).fixes, fixes)
        // And a field it does not know still makes the status unreadable to this version.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(new)) as? [String: Any])
        object["later"] = true
        XCTAssertThrowsError(try JSONDecoder().decode(HelperStatus.self, from: JSONSerialization.data(withJSONObject: object)))
        XCTAssertFalse("\(new)".contains("192."))
    }

    func testFreshInstallsGetTheSafeNewFixesAndUpdatedMacsNothing() throws {
        let fresh = HelperFixState.initial
        XCTAssertTrue(fresh.isWanted(.routerAddressQueriesBlocked))
        XCTAssertTrue(fresh.isWanted(.neutralTimeServer))
        XCTAssertFalse(fresh.isWanted(.localNetworkDetailsHidden), "the lease pin is opt-in")
        let updated = try JSONDecoder().decode(HelperFixState.self, from: Data("""
            {"wanted": ["locationServicesOff", "ipconfigVerboseOff"], "status": {}}
            """.utf8))
        for fix in newFixes { XCTAssertFalse(updated.isWanted(fix)) }
        // Not wanted: not on the wire, whatever reads it.
        XCTAssertTrue(Set(updated.report.keys).isDisjoint(with: newFixes))
        // 0.4.6 adds its three opt-in fixes (Guard046Tests).
        XCTAssertEqual(HelperFixes.turnOffable, Set(newFixes + [.systemDNSFollowsVPN, .deviceRegionFollowsExit, .tunnelOutsideBlocked,
                                                                .wifiOffWhileProtected, .browserWebRTCPolicy]))
        XCTAssertTrue(HelperFixes.liveFixes.isSuperset(of: [.localNetworkDetailsHidden, .routerAddressQueriesBlocked]))
    }

    // MARK: Time server

    func testOnlyARegionalTimeServerIsReplaced() {
        for regional in ["time.asia.apple.com", "time.euro.apple.com", "cn.pool.ntp.org", "1.asia.pool.ntp.org", "ntp.aliyun.com",
                         "ntp.ntsc.ac.cn", "ntp.nict.jp", "time.apple.com, cn.ntp.org.cn"] {
            XCTAssertTrue(TimeServer.isRegional(regional), regional)
        }
        for neutral in ["time.apple.com", "pool.ntp.org", "2.pool.ntp.org", "ntp.example.com", "time.google.com"] {
            XCTAssertFalse(TimeServer.isRegional(neutral), neutral)
        }
        XCTAssertEqual(TimeServer.parse("Network Time Server: time.asia.apple.com\n"), "time.asia.apple.com")
        XCTAssertNil(TimeServer.parse("You need administrator access to run this tool... exiting!"))
        XCTAssertEqual(TimeServer.arguments(setting: TimeServer.neutral), ["-setnetworktimeserver", "time.apple.com"])
        XCTAssertNil(TimeServer.arguments(setting: "-x"))
        XCTAssertNil(TimeServer.arguments(setting: "bad host!"))
    }

    func testTheTimeServerIsPlannedRecordedAndPutBack() throws {
        var facts = FixFacts(uplinkHasIPv4: true)
        facts.timeServer = TimeServer.reading(fileText: "server time.asia.apple.com\n")
        let steps = FixPlan.plan(current: facts, wanted: [.neutralTimeServer], exitCountry: nil)
        XCTAssertEqual(steps, [FixStep(fix: .neutralTimeServer, target: .timeServer, original: .text("server time.asia.apple.com\n"),
                                       value: .text(TimeServer.ours))])
        XCTAssertEqual(HelperFixes.command(for: steps[0]), .run(path: "/usr/sbin/systemsetup",
                                                                arguments: ["-setnetworktimeserver", "time.apple.com"]))
        var originals = HelperOriginals()
        XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: facts, in: &originals, at: t0))
        XCTAssertEqual(originals.timeServer?.value, "server time.asia.apple.com\n")
        // Applied, as systemsetup writes it: put back by systemsetup alone, the file being one line.
        var after = facts
        after.timeServer = TimeServer.reading(fileText: "server time.apple.com\n")
        let record = HelperFixes.fixRecord(originals: originals, current: after)
        let back = FixPlan.restore(record: record, current: after, fixes: [.neutralTimeServer]).steps
        XCTAssertEqual(back, [FixStep(fix: .neutralTimeServer, target: .timeServer, original: .text(TimeServer.ours),
                                      value: .text("server time.asia.apple.com\n"))])
        XCTAssertEqual(HelperFixes.command(for: back[0]), .run(path: "/usr/sbin/systemsetup",
                                                               arguments: ["-setnetworktimeserver", "time.asia.apple.com"]))
        // The user then chose another server: three-way, left alone.
        var theirs = facts
        theirs.timeServer = TimeServer.reading(fileText: "server ntp.example.com\n")
        XCTAssertEqual(FixPlan.restore(record: record, current: theirs, fixes: [.neutralTimeServer]).steps, [])
        // Unreadable: blocked, never written blind. Neutral already: nothing.
        XCTAssertEqual(FixPlan.blockers(current: FixFacts(uplinkHasIPv4: true), wanted: [.neutralTimeServer], exitCountry: nil),
                       [FixBlocker(fix: .neutralTimeServer, reason: .unreadable)])
        facts.timeServer = TimeServer.reading(fileText: "# set by hand\nserver time.apple.com\n")
        XCTAssertEqual(facts.timeServer, TimeServer.ours)
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.neutralTimeServer], exitCountry: nil), [])
        XCTAssertFalse("\(steps)".contains("asia"), "a server is a region: never printed")
    }

    /// 0.4.5 spike P4: systemsetup replaces the whole /etc/ntp.conf with one line, and any app reads
    /// every server of it. A file of several servers, one of them regional, is judged on all of
    /// them, and goes back as the file it was, not as its first server.
    func testATimeServerFileOfSeveralLinesIsJudgedWholeAndPutBackWhole() throws {
        let file = "server time.apple.com\nserver cn.pool.ntp.org iburst\n# kept by hand\nrestrict default nomodify\n"
        XCTAssertEqual(TimeServer.servers(inFile: file), ["time.apple.com", "cn.pool.ntp.org"])
        var facts = FixFacts(uplinkHasIPv4: true)
        facts.timeServer = TimeServer.reading(fileText: file)
        XCTAssertEqual(facts.timeServer, file)
        let steps = FixPlan.plan(current: facts, wanted: [.neutralTimeServer], exitCountry: nil)
        XCTAssertEqual(steps.map(\.value), [.text(TimeServer.ours)], "a regional server after the first one counts")
        var originals = HelperOriginals()
        XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: facts, in: &originals, at: t0))
        var after = facts
        after.timeServer = TimeServer.reading(fileText: "server time.apple.com\n")
        let record = HelperFixes.fixRecord(originals: originals, current: after)
        let back = FixPlan.restore(record: record, current: after, fixes: [.neutralTimeServer]).steps
        XCTAssertEqual(back.count, 1)
        XCTAssertEqual(HelperFixes.command(for: back[0]), .timeServerFile(text: file, first: "time.apple.com"))
        XCTAssertEqual("\(HelperFixes.command(for: back[0])!)", "write the network time servers' file back", "no server in words")
        // Not a file the fix would write back: never recorded, never changed.
        XCTAssertNil(TimeServer.reading(fileText: nil))
        XCTAssertNil(TimeServer.reading(fileText: String(repeating: "server a.example.com\n", count: 400)))
        XCTAssertNil(TimeServer.reading(fileText: "server a.example.com\u{0}\n"))
    }

    // MARK: ipconfig's Wi-Fi redaction

    func testIpconfigVerboseOffAlsoFixesTheWiFiRedactionAndPutsItBack() {
        var facts = FixFacts(uplinkHasIPv4: true)
        facts.ipconfigVerbose = true
        facts.ipconfigHideWiFiInfo = .absent
        let steps = FixPlan.plan(current: facts, wanted: [.ipconfigVerboseOff], exitCountry: nil)
        XCTAssertEqual(steps, [
            FixStep(fix: .ipconfigVerboseOff, target: .ipconfigVerbose, original: .flag(true), value: .flag(false)),
            FixStep(fix: .ipconfigVerboseOff, target: .ipconfigHideWiFiInfo, original: .absent, value: .flag(true)),
        ])
        XCTAssertEqual(HelperFixes.command(for: steps[1]), .ipconfigControl(key: "HideWiFiInfo", value: true))
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: facts, in: &originals, at: t0)
        XCTAssertNotNil(originals.ipconfigHideWiFiInfo)
        XCTAssertNil(originals.ipconfigHideWiFiInfo?.value, "the key was not set")
        var after = facts
        after.ipconfigVerbose = false
        after.ipconfigHideWiFiInfo = .flag(true)
        let restore = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: after), current: after,
                                      fixes: [.ipconfigVerboseOff]).steps
        XCTAssertTrue(restore.contains(FixStep(fix: .ipconfigVerboseOff, target: .ipconfigHideWiFiInfo, original: .flag(true),
                                               value: .absent)))
        let removal = restore.first { $0.target == .ipconfigHideWiFiInfo }
        XCTAssertEqual(removal.flatMap(HelperFixes.command(for:)), .ipconfigControl(key: "HideWiFiInfo", value: nil))
        // Not readable (a 0.4.4 reading): verbose mode goes off all the same, nothing blocked.
        facts.ipconfigHideWiFiInfo = nil
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.ipconfigVerboseOff], exitCountry: nil).count, 1)
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: [.ipconfigVerboseOff], exitCountry: nil), [])
    }

    // MARK: The record

    func testNewOriginalsAreWrittenOnlyWhenPresentAndKeptByOlderReaders() throws {
        let empty = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(HelperOriginals())) as? [String: Any])
        for key in ["ipconfigHideWiFiInfo", "timeServer", "routerBlock", "leasePin"] { XCTAssertNil(empty[key], key) }
        var originals = HelperOriginals()
        originals.timeServer = HelperOriginals.Entry(value: "time.asia.apple.com", at: t0)
        originals.routerBlock = RouterBlockEntry(token: "1234567890", interfaces: ["en0"], at: t0)
        originals.leasePin = LeasePinEntry(service: "Wi-Fi", device: "en0", location: "Automatic", phase: .pinned, address: "192.168.1.20",
                                           mask: "255.255.255.0", router: "192.168.1.1", clientID: nil, dnsOriginal: .automatic,
                                           dnsOurs: .manual(["192.168.1.1"]), routerKey: nil, pinnedAt: t0, renewAt: t0 + 1800)
        let data = try JSONEncoder().encode(originals)
        XCTAssertEqual(try JSONDecoder().decode(HelperOriginals.self, from: data), originals)
        XCTAssertEqual(Set(originals.recordedItems).intersection(["timeServer", "routerBlock", "leasePin"]).count, 3)
        // A later version's form of one of them: kept as read, never acted on, written back.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["leasePin"] = ["shape": "of a later version"]
        let later = try JSONDecoder().decode(HelperOriginals.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(later.leasePin)
        XCTAssertNotNil(later.unknownItems["leasePin"])
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(later)) as? [String: Any])
        XCTAssertEqual(again["leasePin"] as? [String: String], ["shape": "of a later version"])
        XCTAssertFalse("\(originals)".contains("192.168"))
        XCTAssertFalse("\(originals)".contains("asia"))
    }

    // MARK: Router block (pf)

    func testTheAnchorRulesNameOnlyValidInterfaces() throws {
        XCTAssertEqual(RouterBlock.rules(interfaces: ["en1", "en0", "en0", "en0; pass", "-en2"]),
                       "block drop out quick on en0 proto udp from any to any port { 1900, 5350, 5351 }\n"
                           + "block drop out quick on en1 proto udp from any to any port { 1900, 5350, 5351 }\n")
        XCTAssertNil(RouterBlock.rules(interfaces: ["utun3!"]))
        XCTAssertEqual(RouterBlock.token(enableOutput: "No ALTQ support in kernel\npf enabled\nToken : 18446744073709551615\n"),
                       "18446744073709551615")
        XCTAssertNil(RouterBlock.token(enableOutput: "pfctl: pf already enabled"))
        XCTAssertEqual(RouterBlock.enabled(info: "Status: Enabled for 0 days 00:00:01  Debug: Urgent"), true)
        XCTAssertEqual(RouterBlock.enabled(info: "Status: Disabled"), false)
        let listed = "block drop out quick on en0 proto udp from any to any port = 1900\n"
            + "block drop out quick on en0 proto udp from any to any port = 5350\n"
        XCTAssertEqual(RouterBlock.anchorInterfaces(rules: listed), ["en0"])
        XCTAssertEqual(RouterBlock.anchorInterfaces(rules: ""), [])
        XCTAssertNil(RouterBlock.anchorInterfaces(rules: "pass out all\n"), "a rule of another shape: loaded again")
        XCTAssertEqual(RouterBlock.tokens(references: "TOKENS\n1234567890 pfctl 12\n"), ["1234567890"])
        XCTAssertEqual(RouterBlock.anchor, "com.apple/250.ZoneCloak")
    }

    func testTheBlockIsAppliedKeptAndTakenBack() {
        let ready = RouterBlockReading(pfEnabled: false, anchorInterfaces: [], tokens: [])
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: ready, entry: nil, laterVersion: false, holding: false),
                       .apply(interfaces: ["en0"], enable: true))
        let entry = RouterBlockEntry(token: "1234567890", interfaces: ["en0"], at: t0)
        let loaded = RouterBlockReading(pfEnabled: true, anchorInterfaces: ["en0"], tokens: ["1234567890"])
        let effect = RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: loaded, entry: entry, laterVersion: false, holding: false)
        XCTAssertEqual(effect, .inEffect)
        XCTAssertEqual(RouterBlock.status(effect, wanted: true, failures: 0), .applied)
        // A new interface: loaded again, pf's reference kept.
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: ["en0", "en5"], reading: loaded, entry: entry, laterVersion: false,
                                          holding: false), .apply(interfaces: ["en0", "en5"], enable: false))
        // After a restart of the Mac the token is gone: enabled again, a new token recorded.
        let restarted = RouterBlockReading(pfEnabled: true, anchorInterfaces: [], tokens: [])
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: restarted, entry: entry, laterVersion: false,
                                          holding: false), .apply(interfaces: ["en0"], enable: true))
        XCTAssertNil(RouterBlock.entryBeforeApply(entry, interfaces: ["en0"], tokens: [], now: t0).token)
        XCTAssertEqual(RouterBlock.entryBeforeApply(entry, interfaces: ["en0"], tokens: ["1234567890"], now: t0).token, "1234567890")
        // Not wanted: taken back while anything of it stands; rules a dead helper left, too.
        XCTAssertEqual(RouterBlock.decide(wanted: false, interfaces: ["en0"], reading: loaded, entry: entry, laterVersion: false,
                                          holding: false), .restore)
        XCTAssertEqual(RouterBlock.decide(wanted: false, interfaces: nil, reading: loaded, entry: nil, laterVersion: false, holding: false),
                       .restore)
        XCTAssertEqual(RouterBlock.decide(wanted: false, interfaces: nil, reading: ready, entry: nil, laterVersion: false, holding: false),
                       .wait(.notWanted))
        XCTAssertNil(RouterBlock.status(.wait(.notWanted), wanted: false, failures: 0))
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: [], reading: ready, entry: nil, laterVersion: false, holding: false),
                       .wait(.noInterface))
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: ready, entry: nil, laterVersion: false, holding: true),
                       .wait(.holding))
        XCTAssertEqual(RouterBlock.status(.wait(.holding), wanted: true, failures: 0), .cannotOnThisMac)
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: loaded, entry: entry, laterVersion: true,
                                          holding: false), .wait(.laterVersion))
        XCTAssertFalse("\(entry)".contains("1234567890"))
    }

    func testNATPMPAnswersAreReadAsWordsOnly() {
        XCTAssertEqual(NATPMP.request, [0, 0])
        XCTAssertEqual(NATPMP.answer([0, 128, 0, 0, 0, 0, 1, 0, 203, 0, 113, 9]), .gaveAddress)
        XCTAssertEqual(NATPMP.answer([0, 128, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0]), .refused)
        XCTAssertEqual(NATPMP.answer([0, 128, 0, 2, 0, 0, 1, 0, 203, 0, 113, 9]), .refused)
        XCTAssertEqual(NATPMP.answer([0, 129, 0, 0]), .none)
        XCTAssertEqual(NATPMP.answer([]), .none)
    }

    // MARK: What the network hands out

    func testTheDHCPDetailsAreJudged() {
        XCTAssertEqual(LocalNetwork.exposure(option6: [192, 168, 1, 1], option15: Array("lan".utf8)), .routerOnly)
        XCTAssertEqual(LocalNetwork.exposure(option6: [10, 0, 0, 1, 100, 64, 0, 1], option15: Array("home.arpa.\u{0}".utf8)), .routerOnly)
        XCTAssertEqual(LocalNetwork.exposure(option6: nil, option15: nil), .routerOnly)
        XCTAssertEqual(LocalNetwork.exposure(option6: [192, 168, 1, 1, 202, 96, 128, 86], option15: nil), .details, "a provider's server")
        XCTAssertEqual(LocalNetwork.exposure(option6: [192, 168, 1, 1], option15: Array("isp-city.example.net".utf8)), .details)
        XCTAssertEqual(LocalNetwork.exposure(option6: [192, 168, 1], option15: nil), .details, "unreadable: not shown to be the router")
        XCTAssertEqual(LocalNetwork.worst([.routerOnly, .details]), .details)
        XCTAssertNil(LocalNetwork.worst([]))
        XCTAssertEqual(LocalNetwork.usesHardwareAddress(current: "a4:83:e7:01:02:03", hardware: "Ethernet Address: A4:83:E7:1:2:3 (Device: en0)"),
                       true)
        XCTAssertEqual(LocalNetwork.usesHardwareAddress(current: "aa:83:e7:01:02:03", hardware: "a4:83:e7:01:02:03"), false)
        XCTAssertNil(LocalNetwork.usesHardwareAddress(current: nil, hardware: "a4:83:e7:01:02:03"))
        XCTAssertNil(LocalNetwork.usesHardwareAddress(current: "N/A", hardware: "a4:83:e7:01:02:03"))
    }

    private func line(_ id: String, _ facts: EnvironmentFacts) -> EnvironmentLine? {
        EnvironmentCheck.assess(facts, target: "Asia/Tokyo", exitCountry: "JP", language: .en).first { $0.id == id }
    }

    func testTheLeakTestSaysWhatTheNetworkShows() throws {
        var facts = EnvironmentFacts()
        facts.dhcpNamesISP = true
        facts.dhcpExposure = .routerOnly
        XCTAssertEqual(line("dhcp", facts)?.verdict, .good)
        XCTAssertEqual(line("dhcp", facts)?.text, Strings.text(.envDHCPRouterOnly, .en))
        facts.dhcpExposure = .details
        XCTAssertEqual(line("dhcp", facts)?.verdict, .attention)
        XCTAssertEqual(line("dhcp", facts)?.advice, Strings.text(.envAdviceDHCPDetails, .en))
        facts.localDetailsHidden = true
        XCTAssertEqual(line("dhcp", facts)?.text, Strings.text(.envDHCPPinned, .en))
        facts.pinnedDNSFromNetwork = true
        XCTAssertEqual(line("dhcp", facts)?.verdict, .attention)
        XCTAssertEqual(line("dhcp", facts)?.advice, Strings.text(.envAdviceDNSFollowOn, .en))
        // 0.4.4's reading alone: its line as before.
        var old = EnvironmentFacts()
        old.dhcpNamesISP = false
        XCTAssertEqual(line("dhcp", old)?.text, Strings.text(.envDHCPClean, .en))

        XCTAssertNil(line("wifiAddress", EnvironmentFacts()), "no Wi‑Fi, no line")
        facts.wifiHardwareAddress = true
        XCTAssertEqual(line("wifiAddress", facts)?.verdict, .attention)
        XCTAssertEqual(line("wifiAddress", facts)?.advice, Strings.text(.envAdviceWiFiAddress, .en))
        facts.wifiHardwareAddress = false
        XCTAssertEqual(line("wifiAddress", facts)?.verdict, .good)

        XCTAssertNil(line("routerPublic", EnvironmentFacts()))
        facts.routerAnswersPublicAddress = true
        let answers = try XCTUnwrap(line("routerPublic", facts))
        XCTAssertEqual(answers.verdict, .attention)
        XCTAssertEqual(answers.title, Strings.text(.ltRouterPublicAnswers, .en))
        XCTAssertEqual(answers.title, "Apps can ask your router for your public address")
        facts.routerQueriesBlocked = true
        XCTAssertEqual(line("routerPublic", facts)?.text, Strings.text(.envRouterPublicBlocked, .en))
        facts.routerQueriesBlocked = false
        facts.routerAnswersPublicAddress = false
        XCTAssertEqual(line("routerPublic", facts)?.verdict, .good)
    }

    func testTheHelpersWordsGoIntoTheFacts() {
        var fixes = S.usualFixes
        fixes[.localNetworkDetailsHidden] = .applied
        var status = S.helper(fixes: fixes)
        status.routerAnswers = true
        var read = EnvironmentFacts()
        read.pinnedDNSFromNetwork = true
        let facts = EnvironmentCheck.addHelper(status, to: read)
        XCTAssertEqual(facts.localDetailsHidden, true)
        XCTAssertEqual(facts.routerQueriesBlocked, true)
        XCTAssertEqual(facts.routerAnswersPublicAddress, true)
        XCTAssertEqual(facts.pinnedDNSFromNetwork, true)
        let none = EnvironmentCheck.addHelper(S.helper(fixes: [:]), to: read)
        XCTAssertNil(none.pinnedDNSFromNetwork, "not kept by hand: nothing to say of it")
        XCTAssertEqual(EnvironmentCheck.addHelper(nil, to: read), read)
    }

    func testEveryNewTextHasBothLanguagesAndNamesNothing() {
        let keys: [StringKey] = [.fxRouterBlock, .fxTimeServer, .fxLeasePin, .fdRouterBlock, .fdTimeServer, .fdLeasePin, .fhRouterBlock,
                                 .fhTimeServer, .fhLeasePin, .fpRouterBlock, .fpLeasePin, .fnRouterBlockOff, .fnTimeServerOff, .fnLeasePinOff,
                                 .todoNewFixesTitle, .todoNewFixesText, .btnTurnOnNewFixes, .btnNotNow, .envDHCPRouterOnly, .envDHCPDetails,
                                 .envAdviceDHCPDetails, .envDHCPPinned, .envDHCPPinnedNetworkDNS, .envAdviceDNSFollowOn,
                                 .envWiFiHardwareAddress, .envWiFiPrivateAddress, .envAdviceWiFiAddress, .envRouterPublicAnswers,
                                 .envRouterPublicBlocked, .envRouterPublicQuiet, .envAdviceRouterPublic, .ltDHCPRouterOnly, .ltDHCPDetails,
                                 .ltDHCPPinned, .ltDHCPPinnedNetworkDNS, .ltWiFiHardwareAddress, .ltWiFiPrivateAddress,
                                 .ltRouterPublicAnswers, .ltRouterPublicBlocked, .ltRouterPublicQuiet]
        for key in keys {
            let pair = Strings.lan045(key)
            XCTAssertNotNil(pair, key.rawValue)
            XCTAssertNotEqual(pair?.zh, pair?.en)
            XCTAssertNotEqual(Strings.text(key, .en), key.rawValue)
        }
        XCTAssertNil(Strings.lan045(.enabled))
    }

    // MARK: The window

    private func summaryRows(_ input: WindowInput03) -> [CheckLine] {
        var ui = WindowUIState()
        ui.page = .overview
        let content = WindowModel.build(input, ui: ui)
        guard let section = content.sections.first(where: { $0.id == "overview.fixes" }),
              case .summary(let item)? = section.rows.first else { return [] }
        return item.rows.compactMap { row -> CheckLine? in
            if case .check(let line) = row { return line }
            return nil
        }
    }

    private func offer(_ input: WindowInput03) -> NoteItem? {
        var ui = WindowUIState()
        ui.page = .overview
        for section in WindowModel.build(input, ui: ui).sections {
            for case .note(let note) in section.rows where note.id == "overview.todo.newFixes" { return note }
        }
        return nil
    }

    private func input(_ fixes: [FixID: FixStatus], helperVersion: String? = nil) -> WindowInput03 {
        var made = S.input(S.helper(fixes: fixes))
        made.helperVersion = helperVersion
        return made
    }

    func testTheNewFixesHaveRowsThatTurnThemOnAndOff() throws {
        var fixes = S.usualFixes
        fixes[.routerAddressQueriesBlocked] = nil
        let rows = summaryRows(input(fixes))
        let lease = try XCTUnwrap(rows.first { $0.id == "overview.fixes.localNetworkDetailsHidden" })
        XCTAssertEqual(lease.mark, .skipped)
        XCTAssertEqual(lease.action?.action, .applyFix(.localNetworkDetailsHidden))
        let router = try XCTUnwrap(rows.first { $0.id == "overview.fixes.routerAddressQueriesBlocked" })
        XCTAssertEqual(router.detail, Strings.text(.fnRouterBlockOff, .en))
        let time = try XCTUnwrap(rows.first { $0.id == "overview.fixes.neutralTimeServer" })
        XCTAssertEqual(time.mark, .done)
        XCTAssertEqual(time.markText, Strings.text(.fsApplied, .en))
        XCTAssertEqual(time.action?.action, .unapplyFix(.neutralTimeServer))
        // A helper too old for them: no rows, nothing sent.
        let old = input([.locationServicesOff: .applied], helperVersion: "0.4.4")
        XCTAssertNil(summaryRows(old).first { $0.id == "overview.fixes.routerAddressQueriesBlocked" })
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .applyFix(.routerAddressQueriesBlocked), input: old), [])
        XCTAssertNil(offer(old))
        // Turning one on keeps the others; off sends the set without it.
        ui = WindowUIState()
        let made = input(fixes)
        guard case .adminRequest(.applyFixes(let on))? = WindowModel.reduce(&ui, .applyFix(.localNetworkDetailsHidden), input: made).first else {
            return XCTFail("a request")
        }
        XCTAssertTrue(on.contains(.localNetworkDetailsHidden) && on.contains(.neutralTimeServer) && on.contains(.locationServicesOff))
        ui = WindowUIState()
        guard case .adminRequest(.applyFixes(let off))? = WindowModel.reduce(&ui, .unapplyFix(.neutralTimeServer), input: made).first else {
            return XCTFail("a request")
        }
        XCTAssertFalse(off.contains(.neutralTimeServer))
        XCTAssertTrue(off.contains(.locationServicesOff))
        // A fix of before 0.4.4 is still not turned off from its row.
        ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .unapplyFix(.locationServicesOff), input: made), [])
    }

    func testTheOfferTurnsTheRecommendedFixesOnOrIsPutAway() throws {
        let updated = input([.locationServicesOff: .applied, .cityKeysRemoved: .applied, .ipconfigVerboseOff: .applied])
        let note = try XCTUnwrap(offer(updated))
        XCTAssertEqual(note.title, Strings.text(.todoNewFixesTitle, .en))
        XCTAssertEqual(note.actions.map(\.action), [.applyRecommendedFixes, .declineNewFixes])
        var ui = WindowUIState()
        guard case .adminRequest(.applyFixes(let fixes))? = WindowModel.reduce(&ui, .applyRecommendedFixes, input: updated).first else {
            return XCTFail("one request")
        }
        // The opt-in lease pin is never turned on by the offer (0.4.5 review WINDOW-1).
        XCTAssertEqual(Set(fixes), Set([.locationServicesOff, .cityKeysRemoved, .ipconfigVerboseOff, .routerAddressQueriesBlocked,
                                        .neutralTimeServer]))
        XCTAssertFalse(WindowModel.expectsNoPassword(.applyFixes(fixes), input: updated))
        ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .declineNewFixes, input: updated), [.declineNewFixes])
        var declined = updated
        declined.newFixesDeclined = true
        XCTAssertNil(offer(declined))
        // All on: no offer. Protection off: none either.
        var all = S.usualFixes
        all[.localNetworkDetailsHidden] = .pending
        XCTAssertNil(offer(input(all)))
        var off = updated
        off.protection = ProtectionSnapshot(helper: S.helper(enabled: false, fixes: [.locationServicesOff: .applied]), client: S.client(),
                                            exit: .confirmed("Asia/Tokyo"), dnsFakeIP: true, helperSilentFor: nil)
        XCTAssertNil(offer(off))
    }

    func testNotNowIsRememberedAndWrittenOnlyOnceSet() throws {
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(AgentState())) as? [String: Any])
        XCTAssertNil(plain["newFixesDeclined"])
        var state = AgentState()
        state.newFixesDeclined = true
        let read = try JSONDecoder().decode(AgentState.self, from: JSONEncoder().encode(state))
        XCTAssertTrue(read.newFixesDeclined)
    }

    func testCIRenewsTheLeaseWithAnAdminCommand() throws {
        XCTAssertEqual(HelperAdminCommand.parse(["renew-lease"]), .renewLease)
        XCTAssertNil(HelperAdminCommand.parse(["renew-lease", "now"]))
        XCTAssertTrue(HelperAdminCommand.renewLease.changes)
        let read = try JSONDecoder().decode(HelperAdminCommand.self, from: JSONEncoder().encode(HelperAdminCommand.renewLease))
        XCTAssertEqual(read, .renewLease)
        XCTAssertEqual(HelperAdminCommand.parse(["set-fixes", "localNetworkDetailsHidden", "routerAddressQueriesBlocked"]),
                       .setFixes([.localNetworkDetailsHidden, .routerAddressQueriesBlocked]))
    }
}
