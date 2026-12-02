import XCTest
@testable import ZCCore

/// The agent's small judgements: the DNS probe, the runtimes that keep their zone, the restart
/// advice, the own freeze's passes, and the agent's own fixes.
final class AgentPartsTests: XCTestCase {

    // MARK: - The DNS probe

    func testTheProbeNameIsRandomAndUnderNoSpecialUseName() {
        let name = DNSProbe.name(random: Array(0..<22))
        XCTAssertEqual(name, "0001020304050607.08090a0b.mnopqrstuv")
        XCTAssertNil(DNSProbe.name(random: Array(repeating: 1, count: 21)), "too few random bytes is no name")
        XCTAssertFalse(name?.lowercased().contains("zone") ?? true)
        XCTAssertFalse(name?.lowercased().contains("cloak") ?? true)
        // Not under a name the "private" lists of the clients keep out of fake-IP (field review VC-5):
        // the special-use names of RFC 2606 and 6761, and the local ones.
        let reserved = ["example", "invalid", "test", "localhost", "local", "lan", "internal", "home.arpa", "arpa", "onion"]
        for seed in 0..<200 {
            let random = (0..<22).map { UInt8(truncatingIfNeeded: ($0 * 37 + seed * 101) & 0xFF) }
            guard let probe = DNSProbe.name(random: random) else { return XCTFail("no name") }
            let top = probe.split(separator: ".").last.map(String.init) ?? ""
            XCTAssertEqual(top.count, 10, probe)
            XCTAssertTrue(top.unicodeScalars.allSatisfy { $0.value >= 97 && $0.value <= 122 }, probe)
            XCTAssertFalse(reserved.contains { probe.hasSuffix("." + $0) }, probe)
        }
    }

    func testOnlyAnAnswerInTheFakeRangeIsFakeIP() {
        XCTAssertEqual(DNSProbe.fakeIP(.addresses(["198.18.0.7"])), true)
        XCTAssertEqual(DNSProbe.fakeIP(.addresses(["198.19.255.254"])), true)
        XCTAssertEqual(DNSProbe.fakeIP(.addresses(["203.0.113.7", "198.18.3.4"])), true)
        // Real answers, and none: the name went to a server that resolves for real.
        XCTAssertEqual(DNSProbe.fakeIP(.addresses(["198.20.0.1"])), false)
        XCTAssertEqual(DNSProbe.fakeIP(.addresses(["198.17.255.255"])), false)
        XCTAssertEqual(DNSProbe.fakeIP(.addresses([])), false)
        XCTAssertEqual(DNSProbe.fakeIP(.notFound), false)
        // The lookup did not complete: not known.
        XCTAssertNil(DNSProbe.fakeIP(.failed))
        XCTAssertFalse(DNSProbe.isFakeIP("not an address"))
        XCTAssertFalse(DNSProbe.isFakeIP("2001:db8::1"))
    }

    // MARK: - Runtimes that keep the zone they started with

    func testTheRuntimeIsReadFromTheBundle() {
        XCTAssertEqual(ZonePinningRuntime.detect(frameworks: ["Electron Framework.framework", "Squirrel.framework"], contents: [],
                                                 plugIns: [], executableHead: nil), .electron)
        XCTAssertEqual(ZonePinningRuntime.detect(frameworks: [], contents: ["Info.plist", "Java"], plugIns: [], executableHead: nil), .java)
        XCTAssertEqual(ZonePinningRuntime.detect(frameworks: [], contents: [], plugIns: ["jbr.jdk"], executableHead: nil), .java)
        let go = Data([0x00, 0x01]) + Data([0xFF]) + Data(" Go buildinf:".utf8) + Data([0x08, 0x02])
        XCTAssertEqual(ZonePinningRuntime.detect(frameworks: [], contents: [], plugIns: [], executableHead: go), .go)
        // The section name in the Mach-O header, which the first kilobytes of the file hold.
        let header = Data(repeating: 0, count: 64) + Data("__DATA\0\0__go_buildinfo\0\0".utf8)
        XCTAssertEqual(ZonePinningRuntime.detect(frameworks: [], contents: [], plugIns: [], executableHead: header), .go)
        XCTAssertNil(ZonePinningRuntime.detect(frameworks: ["Sparkle.framework"], contents: ["Resources"], plugIns: [],
                                               executableHead: Data("Go buildinf:".utf8)), "the magic starts with 0xFF")
    }

    // MARK: - Restart advice

    private let chrome = ProtectedApp(bundleID: "com.google.Chrome", bundlePath: "/Applications/Google Chrome.app")
    private let slack = ProtectedApp(bundleID: "com.tinyspeck.slackmacgap", bundlePath: "/Applications/Slack.app")

    func testAnAppZeroTwoStartedWithAZoneVariableIsToBeRestarted() {
        let running = [RunningInstance(bundleID: "com.google.Chrome", pid: 400, startTime: 100, hasZoneVariable: true, runtime: nil)]
        XCTAssertEqual(RestartNeeds.apps(running, protected: [chrome], zoneChangedAt: nil, firstSwitchAt: nil), ["com.google.Chrome"])
        XCTAssertTrue(RestartNeeds.holdsZoneVariable(["TZ": "x"]))
        XCTAssertTrue(RestartNeeds.holdsZoneVariable(["__XPC_TZ": "x"]))
        XCTAssertFalse(RestartNeeds.holdsZoneVariable(["TZDIR": "x"]))
    }

    func testAppsRunningAtTheFirstSwitchAreToBeRestartedAndNewOnesAreNot() {
        let old = RunningInstance(bundleID: "com.google.Chrome", pid: 400, startTime: 100, hasZoneVariable: false, runtime: nil)
        let new = RunningInstance(bundleID: "com.google.Chrome", pid: 500, startTime: 300, hasZoneVariable: false, runtime: nil)
        XCTAssertEqual(RestartNeeds.apps([old], protected: [chrome], zoneChangedAt: 200, firstSwitchAt: 200), ["com.google.Chrome"])
        XCTAssertEqual(RestartNeeds.apps([new], protected: [chrome], zoneChangedAt: 200, firstSwitchAt: 200), [])
    }

    func testOnlyRuntimesThatKeepTheirZoneAreToBeRestartedAfterALaterChange() {
        let electron = RunningInstance(bundleID: "com.tinyspeck.slackmacgap", pid: 600, startTime: 300, hasZoneVariable: false, runtime: .electron)
        let native = RunningInstance(bundleID: "com.google.Chrome", pid: 400, startTime: 300, hasZoneVariable: false, runtime: nil)
        XCTAssertEqual(RestartNeeds.apps([electron, native], protected: [chrome, slack], zoneChangedAt: 500, firstSwitchAt: 200),
                       ["com.tinyspeck.slackmacgap"])
        // Started after the change: it has the zone.
        var fresh = electron
        fresh.startTime = 600
        XCTAssertEqual(RestartNeeds.apps([fresh], protected: [slack], zoneChangedAt: 500, firstSwitchAt: 200), [])
        // An app nobody protects is not the agent's to advise about.
        XCTAssertEqual(RestartNeeds.apps([electron], protected: [chrome], zoneChangedAt: 500, firstSwitchAt: 200), [])
    }

    // MARK: - The own freeze

    private let ownUID: UInt32 = 501

    private func process(_ pid: Int32, _ path: String?, uid: UInt32 = 501, ppid: Int32 = 1, start: Double = 10,
                         coalition: UInt64? = nil) -> ProcessEntry {
        ProcessEntry(pid: pid, ppid: ppid, uid: uid, executablePath: path, name: (path as NSString?)?.lastPathComponent ?? "x",
                     startTime: start, coalition: coalition)
    }

    func testTheOwnFreezeStopsTheAppsOfItsOwnUserOnlyAndNeverAClient() {
        let rules = AgentFreezer.rules(apps: [chrome], ownUID: ownUID, ownBundle: "/Applications/ZoneCloak.app",
                                       helperBinary: AgentService.helperBinary, clientBundles: ["/Applications/Clash Verge.app"],
                                       clientCoalitions: [77])
        let table = [
            process(400, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", coalition: 9),
            process(401, "/Applications/Google Chrome.app/Contents/Frameworks/Helper", ppid: 400, coalition: 9),
            process(402, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", uid: 502),
            process(403, "/Applications/ZoneCloak.app/Contents/MacOS/zonecloak", coalition: 9),
            process(404, "/System/Library/Frameworks/WebKit.framework/XPCServices/WebContent", coalition: 77),
        ]
        var freezer = AgentFreezer()
        let stop = freezer.pass(table, stopped: [], rules: rules)
        XCTAssertEqual(stop, [400, 401])
        XCTAssertEqual(freezer.records.map(\.pid), [400, 401])
        // A second pass stops only what is not stopped, and a newcomer.
        let later = table + [process(410, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", start: 20, coalition: 12)]
        XCTAssertEqual(freezer.pass(later, stopped: [400, 401], rules: rules), [410])
        // The thaw continues exactly what was stopped, by pid and start time, as the kernel tells
        // them at the moment of each signal.
        let reused = later.map { $0.pid == 401 ? process(401, "/usr/bin/other", start: 99) : $0 }
        var sent: [Int32] = []
        let done = freezer.thaw { record in
            AgentFreezer.continueRecord(record, ownUID: ownUID, look: { self.look($0, in: reused) }, send: { sent.append($0); return nil })
        }
        XCTAssertEqual(sent, [400, 410])
        XCTAssertEqual(done.continued, 2)
        XCTAssertEqual(done.kept, 0)
        XCTAssertTrue(freezer.records.isEmpty)
    }

    func testReleasingLeavesEverythingStoppedAndForgetsIt() {
        var freezer = AgentFreezer(records: [FrozenRecord(pid: 400, startTime: 10, bundleID: "com.google.Chrome")])
        freezer.release()
        XCTAssertTrue(freezer.records.isEmpty)
    }

    // MARK: - The own freeze without a process table (review RT-1)

    /// What the kernel tells the agent's user about a pid: the process holding it (the one that
    /// started last), and nothing about another user's.
    private func look(_ pid: Int32, in table: [ProcessEntry]) -> AgentFreezer.Look {
        guard let entry = table.filter({ $0.pid == pid }).max(by: { $0.startTime < $1.startTime }) else { return .gone }
        return entry.uid == ownUID ? .running(start: entry.startTime, uid: entry.uid) : .unreadable
    }

    private var chromeRules: FreezeRules {
        AgentFreezer.rules(apps: [chrome], ownUID: ownUID, ownBundle: "/Applications/ZoneCloak.app", helperBinary: AgentService.helperBinary,
                           clientBundles: [], clientCoalitions: [])
    }

    /// The kernel's list always holds launchd and the agent itself: a pass handed an empty one plans
    /// nothing and forgets nothing, where a replan would have dropped every record.
    func testAPassOnAnEmptyTableStopsNothingAndForgetsNothing() {
        let records = [FrozenRecord(pid: 400, startTime: 10, bundleID: "com.google.Chrome"),
                       FrozenRecord(pid: 401, startTime: 10, bundleID: "com.google.Chrome")]
        var freezer = AgentFreezer(records: records)
        XCTAssertNil(freezer.pass([], stopped: [], rules: chromeRules))
        XCTAssertNil(freezer.pass([], stopped: [400, 401], rules: chromeRules))
        XCTAssertEqual(freezer.records, records)
        // A table that lists other processes but not these: they exited, and their records go.
        let launchd = process(1, "/sbin/launchd", uid: 0, ppid: 0)
        XCTAssertEqual(freezer.pass([launchd], stopped: [], rules: chromeRules), [])
        XCTAssertTrue(freezer.records.isEmpty)
    }

    /// The thaw needs no table: a record goes on while its pid holds the recorded start time and
    /// runs as the agent's user, as the kernel says at the moment of the signal.
    func testARecordGoesOnOnlyWhileItsPidHoldsTheProcessStoppedAndRunsAsTheUser() {
        let record = FrozenRecord(pid: 400, startTime: 1_800_000_000.25, bundleID: "com.google.Chrome")
        var sent: [Int32] = []
        func thaw(_ look: AgentFreezer.Look, refused: Int32? = nil) -> AgentFreezer.ThawResult {
            AgentFreezer.continueRecord(record, ownUID: ownUID, look: { _ in look }, send: { sent.append($0); return refused })
        }
        XCTAssertEqual(thaw(.running(start: 1_800_000_000.25, uid: 501)), .continued)
        XCTAssertEqual(sent, [400])
        sent = []
        // Another process took the pid over, or the one stopped runs as another user now: nothing
        // is sent, and nothing of the record is left to continue.
        XCTAssertEqual(thaw(.running(start: 1_800_000_000.250001, uid: 501)), .notThere)
        XCTAssertEqual(thaw(.running(start: .nan, uid: 501)), .notThere)
        XCTAssertEqual(thaw(.running(start: 1_800_000_000.25, uid: 502)), .notThere)
        XCTAssertEqual(thaw(.running(start: 1_800_000_000.25, uid: 0)), .notThere)
        XCTAssertEqual(thaw(.gone), .notThere)
        // Nothing known: nothing is sent, and the record is kept.
        XCTAssertEqual(thaw(.unreadable), .unreadable)
        XCTAssertEqual(sent, [])
        // The signal itself: the process exited in between, or the kernel refused for another reason.
        XCTAssertEqual(thaw(.running(start: 1_800_000_000.25, uid: 501), refused: ESRCH), .notThere)
        XCTAssertEqual(thaw(.running(start: 1_800_000_000.25, uid: 501), refused: EPERM), .unreadable)
    }

    /// A record no signal may reach is never asked about, never signalled, and not kept: kill reads
    /// 0 and negative pids as groups and -1 as every process, pid 1 is launchd, and a start time that
    /// is no number cannot be matched.
    func testARecordNoSignalMayReachIsNeitherAskedAboutNorKept() {
        var asked: [Int32] = []
        var sent: [Int32] = []
        let records = [FrozenRecord(pid: 1, startTime: 10, bundleID: "x"), FrozenRecord(pid: 0, startTime: 10, bundleID: "x"),
                       FrozenRecord(pid: -1, startTime: 10, bundleID: "x"), FrozenRecord(pid: -400, startTime: 10, bundleID: "x"),
                       FrozenRecord(pid: 400, startTime: .nan, bundleID: "x"), FrozenRecord(pid: 400, startTime: .infinity, bundleID: "x")]
        for record in records {
            let result = AgentFreezer.continueRecord(record, ownUID: ownUID, look: { asked.append($0); return .running(start: record.startTime, uid: 501) },
                                                     send: { sent.append($0); return nil })
            XCTAssertEqual(result, .notThere, "pid \(record.pid)")
        }
        // Root as the agent's user: nothing, as for the helper's signals (`FreezeSignal`).
        let root = AgentFreezer.continueRecord(FrozenRecord(pid: 400, startTime: 10, bundleID: "x"), ownUID: 0,
                                               look: { asked.append($0); return .running(start: 10, uid: 0) }, send: { sent.append($0); return nil })
        XCTAssertEqual(root, .notThere)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(sent, [])
        var freezer = AgentFreezer(records: records)
        XCTAssertEqual(freezer.thaw { AgentFreezer.continueRecord($0, ownUID: self.ownUID, look: { _ in .unreadable }, send: { _ in nil }) }.kept, 0)
        XCTAssertTrue(freezer.records.isEmpty)
    }

    /// "No such process" tells that nothing of the process stopped is left, and so does the
    /// kernel's refusal (EPERM), which it gives only about another user's process: one the agent
    /// stopped runs as the agent's user and cannot change it while stopped. Anything else is not
    /// known, and the record stays.
    func testALookThatFailedIsGoneWhenNoProcessOfTheUserHoldsThePid() {
        XCTAssertEqual(AgentFreezer.Look.failed(errno: ESRCH), .gone)
        XCTAssertEqual(AgentFreezer.Look.failed(errno: EPERM), .gone)
        XCTAssertEqual(AgentFreezer.Look.failed(errno: EINVAL), .unreadable)
        XCTAssertEqual(AgentFreezer.Look.failed(errno: 0), .unreadable)
    }

    /// A record is forgotten once handled; one that could not be looked at stays for the next thaw.
    func testTheThawForgetsWhatItHandledAndKeepsWhatItCouldNotLookAt() {
        let records = [400, 401, 402, 403].map { FrozenRecord(pid: $0, startTime: 10, bundleID: "com.google.Chrome") }
        var freezer = AgentFreezer(records: records)
        let results: [Int32: AgentFreezer.ThawResult] = [400: .continued, 401: .notThere, 402: .unreadable, 403: .continued]
        let done = freezer.thaw { results[$0.pid] ?? .unreadable }
        XCTAssertEqual(done.continued, 2)
        XCTAssertEqual(done.kept, 1)
        XCTAssertEqual(freezer.records, [records[2]])
        // The next thaw can look at it.
        XCTAssertEqual(freezer.thaw { _ in .continued }.continued, 1)
        XCTAssertTrue(freezer.records.isEmpty)
        // Nothing could be looked at: every record stays as it was.
        var blind = AgentFreezer(records: records)
        XCTAssertEqual(blind.thaw { _ in .unreadable }.kept, 4)
        XCTAssertEqual(blind.records, records)
    }

    func testAPidListedTwiceGoesOnOnce() {
        var freezer = AgentFreezer(records: [FrozenRecord(pid: 400, startTime: 10, bundleID: "com.google.Chrome"),
                                             FrozenRecord(pid: 400, startTime: 10, bundleID: "com.google.Chrome.canary")])
        var calls = 0
        let done = freezer.thaw { _ in
            calls += 1
            return .continued
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(done.continued, 1)
        XCTAssertTrue(freezer.records.isEmpty)
    }

    /// The process list as the helper reads it: another try with more room when the list grew
    /// past the room (ENOMEM), a few times; never an empty or a cut-short list.
    func testTheProcessListIsAskedForAgainWithMoreRoomWhenItGrewAndIsNeverEmpty() {
        var rooms: [Int] = []
        let listed: [Int]? = AgentFreezer.list { attempt in
            rooms.append(AgentFreezer.listRoom(estimate: 500, attempt: attempt))
            return attempt < 2 ? .grew : .listed([1, 2, 3])
        }
        XCTAssertEqual(listed, [1, 2, 3])
        XCTAssertEqual(rooms, [756, 1_012, 1_524], "more room at each try")
        // Grew at every try: no list.
        var tries = 0
        XCTAssertNil(AgentFreezer.list { (_: Int) -> AgentFreezer.ListAttempt<Int> in
            tries += 1
            return .grew
        })
        XCTAssertEqual(tries, AgentFreezer.listAttempts)
        // Any other failure: no list, and no other try.
        tries = 0
        XCTAssertNil(AgentFreezer.list { (_: Int) -> AgentFreezer.ListAttempt<Int> in
            tries += 1
            return .failed
        })
        XCTAssertEqual(tries, 1)
        // A list without a single process is no list.
        XCTAssertNil(AgentFreezer.list { (_: Int) -> AgentFreezer.ListAttempt<Int> in .listed([]) })
        // The room never shrinks below the estimate, however odd the numbers.
        XCTAssertEqual(AgentFreezer.listRoom(estimate: -5, attempt: -1), 256)
        XCTAssertGreaterThan(AgentFreezer.listRoom(estimate: 500, attempt: 1_000), 500)
    }

    /// The macOS layer reads the list in this shape (`AgentProcesses.table`), with Darwin's sysctl:
    /// here against a stand-in with the same signature, whose list grows by a burst of forks between
    /// the size and the list, and answers ENOMEM with a cut-short list when it does not fit.
    func testTheListAsTheMacOSLayerReadsIt() {
        struct Info { var pid: Int32 = 0 }
        var processes = (1...300).map { Info(pid: Int32($0)) }
        var forks = 2
        var burst = 1_000
        var calls = 0
        func sysctl(_ name: UnsafeMutablePointer<Int32>!, _ count: UInt32, _ old: UnsafeMutableRawPointer!, _ oldSize: UnsafeMutablePointer<Int>!,
                    _ new: UnsafeMutableRawPointer!, _ newSize: Int) -> Int32 {
            calls += 1
            XCTAssertEqual(count, 3)
            XCTAssertEqual(name[2], 0)
            let entrySize = MemoryLayout<Info>.stride
            guard let old = old else {
                oldSize.pointee = (processes.count + 5) * entrySize
                // A burst of forks before the list is asked for.
                if forks > 0 {
                    forks -= 1
                    processes += (0..<burst).map { Info(pid: Int32(10_000 + processes.count + $0)) }
                }
                return 0
            }
            let fits = min(processes.count, oldSize.pointee / entrySize)
            let buffer = old.bindMemory(to: Info.self, capacity: fits)
            for index in 0..<fits { buffer[index] = processes[index] }
            oldSize.pointee = fits * entrySize
            guard fits == processes.count else {
                errno = ENOMEM
                return -1
            }
            return 0
        }
        var mib: [Int32] = [1, 14, 0]
        let entrySize = MemoryLayout<Info>.stride
        let listed = AgentFreezer.list { (attempt: Int) -> AgentFreezer.ListAttempt<Info> in
            var size = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return .failed }
            let room = AgentFreezer.listRoom(estimate: size / entrySize, attempt: attempt)
            var list = [Info](repeating: Info(), count: room)
            size = room * entrySize
            guard sysctl(&mib, UInt32(mib.count), &list, &size, nil, 0) == 0 else { return errno == ENOMEM ? .grew : .failed }
            return .listed(Array(list.prefix(min(room, size / entrySize))))
        }
        XCTAssertEqual(calls, 6, "two tries cut short by forks, then the whole list")
        XCTAssertEqual(listed?.count, processes.count)
        XCTAssertEqual(listed?.map(\.pid), processes.map(\.pid))
        // Bursts larger than the room at every try: no list at all, never the part that fit.
        forks = 10
        burst = 5_000
        calls = 0
        let none = AgentFreezer.list { (attempt: Int) -> AgentFreezer.ListAttempt<Info> in
            var size = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return .failed }
            let room = AgentFreezer.listRoom(estimate: size / entrySize, attempt: attempt)
            var list = [Info](repeating: Info(), count: room)
            size = room * entrySize
            guard sysctl(&mib, UInt32(mib.count), &list, &size, nil, 0) == 0 else { return errno == ENOMEM ? .grew : .failed }
            return .listed(Array(list.prefix(min(room, size / entrySize))))
        }
        XCTAssertNil(none)
        XCTAssertEqual(calls, 2 * AgentFreezer.listAttempts)
    }

    // MARK: - The agent's fixes

    private func facts(region: String? = "zh-Hans_CN", user: [String: Data]? = [:], anyUser: [String: Data] = [:]) -> FixFacts {
        var keys: [FixFacts.CityKey: Data]?
        if let user = user {
            var all: [FixFacts.CityKey: Data] = [:]
            for (name, value) in user { all[FixFacts.CityKey(scope: .currentUser, name: name)] = value }
            for (name, value) in anyUser { all[FixFacts.CityKey(scope: .anyUser, name: name)] = value }
            keys = all
        }
        return FixFacts(cityKeys: keys, uplinkHasIPv4: true, regionFormat: region)
    }

    private let city = "com.apple.preferences.timezone.selected_city"

    func testTheRegionFollowsTheExitsCountryKeepingTheLanguage() {
        let steps = AgentFixes.plan(facts: facts(), state: AgentFixState(), exitCountry: "JP")
        XCTAssertEqual(steps, [FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh-Hans_CN"), value: .text("zh-Hans_JP"))])
    }

    func testTheRegionIsSetOnlyWhenTheCountryChanges() {
        var state = AgentFixState()
        let first = AgentFixes.plan(facts: facts(), state: state, exitCountry: "JP")
        state.record.record(first, at: 100)
        state = AgentFixes.settle(state, steps: first, applied: first, facts: facts(), exitCountry: "JP")
        XCTAssertEqual(state.regionCountry, "JP")
        XCTAssertEqual(state.status[.regionFollowsExit], .applied)
        // The user picks another format by hand: it stays until the country changes.
        XCTAssertEqual(AgentFixes.plan(facts: facts(region: "en_GB"), state: state, exitCountry: "JP"), [])
        XCTAssertEqual(AgentFixes.plan(facts: facts(region: "en_GB"), state: state, exitCountry: "US").map(\.value), [.text("en_US")])
        // No country (no confirmed exit): nothing about the region.
        XCTAssertEqual(AgentFixes.plan(facts: facts(), state: AgentFixState(), exitCountry: nil), [])
        XCTAssertEqual(AgentFixes.settle(AgentFixState(), steps: [], applied: [], facts: facts(), exitCountry: nil).status[.regionFollowsExit],
                       .pending)
    }

    func testOnlyTheUsersOwnStoredCitiesAreTheAgents() {
        let steps = AgentFixes.plan(facts: facts(user: [city: Data([1])], anyUser: [city: Data([2])]), state: AgentFixState(), exitCountry: nil)
        XCTAssertEqual(steps, [FixStep(fix: .cityKeysRemoved, target: .cityKey(FixFacts.CityKey(scope: .currentUser, name: city)),
                                       original: .blob(Data([1])), value: .absent)])
        // Unreadable: cannot on this Mac, and nothing planned.
        XCTAssertEqual(AgentFixes.plan(facts: facts(user: nil), state: AgentFixState(), exitCountry: nil), [])
        XCTAssertEqual(AgentFixes.settle(AgentFixState(), steps: [], applied: [], facts: facts(user: nil), exitCountry: nil)
                        .status[.cityKeysRemoved], .cannotOnThisMac)
    }

    func testAStoredCitysOriginalIsNeverKept() throws {
        // It names the home, and the agent's state directory is readable by every unsandboxed app
        // of the user (review agent-json-keeps-real-city).
        let target = FixTarget.cityKey(FixFacts.CityKey(scope: .currentUser, name: city))
        let steps = AgentFixes.plan(facts: facts(user: [city: Data([1])]), state: AgentFixState(), exitCountry: "JP")
        XCTAssertEqual(steps.filter(AgentFixes.keepsOriginal).map(\.target), [.regionFormat])
        // One an earlier build wrote is dropped when the state is read.
        var old = AgentFixState()
        old.record.record(steps, at: 100)
        XCTAssertNotNil(old.record.entry(for: target))
        let read = try JSONDecoder().decode(AgentFixState.self, from: try JSONEncoder().encode(old))
        XCTAssertNil(read.record.entry(for: target))
        XCTAssertNotNil(read.record.entry(for: .regionFormat))
    }

    func testAWriteThatDidNotTakeIsCannotOnThisMac() {
        let steps = AgentFixes.plan(facts: facts(), state: AgentFixState(), exitCountry: "JP")
        let state = AgentFixes.settle(AgentFixState(), steps: steps, applied: [], facts: facts(), exitCountry: "JP")
        XCTAssertEqual(state.status[.regionFollowsExit], .cannotOnThisMac)
        XCTAssertNil(state.regionCountry, "tried again at the next country")
    }

    func testTheFixesComeBackThreeWay() {
        var state = AgentFixState()
        let steps = AgentFixes.plan(facts: facts(user: [city: Data([1])]), state: state, exitCountry: "JP")
        state.record.record(steps, at: 100)
        // As the agent left it.
        let back = AgentFixes.restore(state, facts: facts(region: "zh-Hans_JP", user: [:]))
        XCTAssertEqual(back.steps.count, 2)
        XCTAssertTrue(back.steps.contains { $0.value == .text("zh-Hans_CN") })
        XCTAssertTrue(back.steps.contains { $0.value == .blob(Data([1])) })
        XCTAssertTrue(back.conflicts.isEmpty)
        // The user changed the region since: theirs stays.
        let theirs = AgentFixes.restore(state, facts: facts(region: "en_GB", user: [:]))
        XCTAssertEqual(theirs.steps.map(\.value), [.blob(Data([1]))])
        XCTAssertEqual(theirs.conflicts.map(\.target), [.regionFormat])
    }

    func testTheFixStateReadsWhatItCanAndPrintsNoValue() throws {
        var state = AgentFixState()
        state.regionCountry = "JP"
        state.status[.regionFollowsExit] = .applied
        let data = try StateCoding.encode(state)
        XCTAssertEqual(try StateCoding.decode(AgentFixState.self, from: data), state)
        let odd = Data(#"{"regionCountry": "Japan", "status": {"regionFollowsExit": "applied", "ipv6OffOnPhysical": "applied", "x": "y"}}"#.utf8)
        let read = try StateCoding.decode(AgentFixState.self, from: odd)
        XCTAssertNil(read.regionCountry)
        XCTAssertEqual(read.status, [.regionFollowsExit: .applied], "only the agent's fixes")
        XCTAssertFalse("\(state)".contains("JP"))
    }
}
