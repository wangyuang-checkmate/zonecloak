import XCTest
@testable import ZCCore

/// The edges of FreezeScope's rules: loops of parents under load, tables that list a process
/// more than once or without a start time, plans that were saved and read back, and the
/// boundaries of each never-stop rule.
final class FreezeScopeAdversarialTests: XCTestCase {
    private let user: UInt32 = 501

    private let telegram = ProtectedApp(bundleID: "org.telegram.desktop", bundlePath: "/Applications/Telegram.app")
    private let chrome = ProtectedApp(bundleID: "com.google.Chrome", bundlePath: "/Applications/Google Chrome.app")
    private let iterm = ProtectedApp(bundleID: "com.googlecode.iterm2", bundlePath: "/Applications/iTerm.app",
                                     includeForeignChildren: true)

    private let telegramExe = "/Applications/Telegram.app/Contents/MacOS/Telegram"
    private let telegramHelperExe = "/Applications/Telegram.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
    private let chromeExe = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    private let itermExe = "/Applications/iTerm.app/Contents/MacOS/iTerm2"

    private let zoneCloak = "/Applications/ZoneCloak.app"
    private let vpnClient = "/Applications/Clash Verge.app"

    /// One row of a made-up process table. The kernel name defaults to the executable's file
    /// name, the start time to one that grows with the pid.
    private func process(_ pid: Int32, _ path: String?, parent: Int32 = 1, uid: UInt32? = nil, name: String? = nil,
                         start: Timestamp? = nil) -> ProcessEntry {
        let file = path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? "unknown"
        return ProcessEntry(pid: pid, ppid: parent, uid: uid ?? user, executablePath: path,
                            name: name ?? String(file.prefix(16)), startTime: start ?? 1_000 + Double(pid))
    }

    private var rules: FreezeRules {
        FreezeRules(apps: [telegram, chrome, iterm], consoleUID: user, excludedPathPrefixes: [zoneCloak, vpnClient],
                    excludedNames: FreezeScope.clientCoreNames)
    }

    private func freeze(_ table: [ProcessEntry], apps: [ProtectedApp]? = nil) -> FreezePlan {
        var rules = self.rules
        if let apps { rules.apps = apps }
        return FreezeScope.plan(table, rules: rules)
    }

    // MARK: - Loops of parents

    func testALoopOfParentsAboveThousandsOfNestedProcessesCostsNoMoreThanAFlatTable() {
        // A table read process by process while pids are reused can hold a loop of parents, and a
        // runaway script in a protected app can nest thousands of processes. Below a loop, as
        // anywhere else, each process must be looked at a bounded number of times: the lock is to
        // stop the apps within a second.
        var belowALoop = [process(100, telegramExe, parent: 101), process(101, nil, parent: 100)]
        for pid in Int32(1_000)..<Int32(21_000) {
            belowALoop.append(process(pid, nil, parent: pid == 1_000 ? 100 : pid - 1))
        }
        var started = Date()
        var plan = freeze(belowALoop)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "a chain below a loop of two")
        XCTAssertEqual(plan.targets.count, 20_002)
        XCTAssertEqual(Array(plan.byApp.keys), [telegram.bundleID])

        // One stale parent at the top is enough to close a loop through the whole chain.
        var oneLoop = [process(100, telegramExe, parent: 20_999)]
        for pid in Int32(1_000)..<Int32(21_000) {
            oneLoop.append(process(pid, nil, parent: pid == 1_000 ? 100 : pid - 1))
        }
        started = Date()
        plan = freeze(oneLoop)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "a loop through twenty thousand processes")
        XCTAssertEqual(plan.targets.count, 20_001)
        XCTAssertEqual(Array(plan.byApp.keys), [telegram.bundleID])

        // The check after the freeze walks the same table.
        started = Date()
        XCTAssertEqual(FreezeScope.verify(plan, after: oneLoop, stopped: Set(plan.targets)), [])
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "verify on the loop")
    }

    func testInsideALoopTheNearestAppAboveCountsAsAnywhereElse() {
        // Around a loop each process gets what the processes above it pass, up to where the loop
        // comes back to it; what hangs below the loop gets what the whole loop passes down.
        let table = [
            process(100, telegramExe, parent: 102),
            process(101, nil, parent: 100),
            process(102, "/opt/homebrew/bin/node", parent: 101),   // foreign, and Telegram does not take it
            process(110, nil, parent: 102),                        // below the loop
            process(111, "/opt/homebrew/bin/node", parent: 110),
        ]
        XCTAssertEqual(freeze(table).byApp, [telegram.bundleID: [100, 101, 110]])

        var asked = telegram
        asked.includeForeignChildren = true
        XCTAssertEqual(freeze(table, apps: [asked]).byApp, [telegram.bundleID: [100, 101, 102, 110, 111]])

        // An excluded process on the loop stops what passes round it.
        let cut = [
            process(100, telegramExe, parent: 103),
            process(101, nil, parent: 100),
            process(102, nil, parent: 101, name: "mihomo"),
            process(103, nil, parent: 102),
            process(110, nil, parent: 103),
        ]
        XCTAssertEqual(freeze(cut).targets, [100, 101], "nothing passes the core: 103 and 110 hang from it")

        // So does a process the table contradicts itself about, unless it has an app of its own:
        // who its parent is cannot be told.
        let unsure = [
            process(100, telegramExe, parent: 101),
            process(101, nil, parent: 102),
            process(102, nil, parent: 100),
            process(102, nil, parent: 100, uid: 0),
        ]
        XCTAssertEqual(freeze(unsure).targets, [100], "101 is tied to the app only through 102")
        let unsureOwnApp = [
            process(100, telegramExe, parent: 101),
            process(101, nil, parent: 102),
            process(102, telegramHelperExe, parent: 100),
            process(102, telegramHelperExe, parent: 100, uid: 0),
        ]
        XCTAssertEqual(freeze(unsureOwnApp).targets, [100, 101], "102 passes its own app on")
        // ... and only to what that app takes: Telegram does not take programs from elsewhere.
        let unsureForeign = [
            process(102, telegramHelperExe, parent: 103),
            process(102, telegramHelperExe, parent: 103, uid: 0),
            process(103, "/opt/homebrew/bin/node", parent: 102),
            process(104, nil, parent: 103),
        ]
        XCTAssertEqual(freeze(unsureForeign).byApp, [telegram.bundleID: [104]])
    }

    /// A program a made-up process can run, with what the rules say about it, worked out by hand.
    private struct Program {
        var path: String?
        var app: BundleID?
        var system = false
        var excluded = false
        var name: String

        var readable: Bool { path?.hasPrefix("/") == true }
    }

    private var programs: [Program] {
        [
            Program(path: nil, name: "worker"),
            Program(path: nil, excluded: true, name: "mihomo"),
            Program(path: telegramExe, app: telegram.bundleID, name: "Telegram"),
            Program(path: telegramHelperExe, app: telegram.bundleID, name: "Helper"),
            Program(path: chromeExe, app: chrome.bundleID, name: "Google Chrome"),
            Program(path: itermExe, app: iterm.bundleID, name: "iTerm2"),
            Program(path: "/opt/homebrew/bin/node", name: "node"),
            Program(path: "/bin/zsh", system: true, name: "zsh"),
            Program(path: zoneCloak + "/Contents/MacOS/ZoneCloak", excluded: true, name: "ZoneCloak"),
        ]
    }

    /// The app each process of a table with unique pids is frozen for, by walking up from each
    /// process on its own, one parent at a time.
    private func owners(_ table: [ProcessEntry], running: [Int32: Program], foreign: Set<BundleID>) -> [Int32: BundleID] {
        let byPid = Dictionary(table.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var owners: [Int32: BundleID] = [:]
        for entry in table {
            let program = running[entry.pid]!
            guard entry.pid > 1, entry.uid == user, entry.startTime.isFinite, !program.system, !program.excluded else { continue }
            if let app = program.app {
                owners[entry.pid] = app
                continue
            }
            var visited: Set<Int32> = [entry.pid]
            var child = entry
            while child.ppid != child.pid, visited.insert(child.ppid).inserted, let parent = byPid[child.ppid] {
                let above = running[parent.pid]!
                if above.excluded { break }
                if let app = above.app, !program.readable || foreign.contains(app) {
                    owners[entry.pid] = app
                    break
                }
                child = parent
            }
        }
        return owners
    }

    func testLoopsOfParentsFollowTheSameRulesAsAnyOtherAncestry() {
        // Tables in which most parents are other processes of the table, so that most processes
        // sit on a loop or below one: the plan must still say what a walk up from each process says.
        let programs = self.programs
        for seed in ChaosRandom.spaced(4_242, 300) {
            var random = ChaosRandom(seed: seed)
            var apps = [telegram, chrome, iterm]
            apps[0].includeForeignChildren = random.chance(0.5)
            apps[2].includeForeignChildren = random.chance(0.5)
            let foreign = Set(apps.filter(\.includeForeignChildren).map(\.bundleID))

            var pids: [Int32] = []
            var used: Set<Int32> = []
            let size = 2 + random.below(60)
            while pids.count < size {
                let pid = Int32(2 + random.below(150))
                if used.insert(pid).inserted { pids.append(pid) }
            }
            var running: [Int32: Program] = [:]
            var table: [ProcessEntry] = []
            for pid in pids {
                let program = random.pick(programs)
                running[pid] = program
                let parent: Int32
                switch random.below(10) {
                case 0..<8: parent = random.pick(pids)
                case 8: parent = Int32(200 + random.below(50))
                default: parent = 1
                }
                table.append(ProcessEntry(pid: pid, ppid: parent, uid: random.chance(0.9) ? user : 502,
                                          executablePath: program.path, name: program.name,
                                          startTime: random.uniform(1_000, 2_000)))
            }
            let plan = freeze(table, apps: apps)
            XCTAssertEqual(Dictionary(plan.records.map { ($0.pid, $0.bundleID) }, uniquingKeysWith: { first, _ in first }),
                           owners(table, running: running, foreign: foreign), "seed \(seed)")
            XCTAssertEqual(FreezeScope.replan(plan, after: table), plan, "seed \(seed)")
        }
    }

    // MARK: - Plans that were saved, read back or made by hand

    func testAPlanNeverHoldsAProcessThatMayNotBeStopped() throws {
        // The helper sends SIGSTOP to a plan's targets. kill() reads 0 and negative pids as process
        // groups, and -1 as every process there is; a start time that is no number could never be
        // recognised at the thaw. Neither may reach the targets of a plan, however it was made.
        let records = [
            FrozenRecord(pid: -1, startTime: 1_001, bundleID: telegram.bundleID),
            FrozenRecord(pid: 0, startTime: 1_002, bundleID: telegram.bundleID),
            FrozenRecord(pid: 1, startTime: 1_003, bundleID: telegram.bundleID),
            FrozenRecord(pid: Int32.min, startTime: 1_004, bundleID: telegram.bundleID),
            FrozenRecord(pid: 7, startTime: .nan, bundleID: telegram.bundleID),
            FrozenRecord(pid: 8, startTime: .infinity, bundleID: telegram.bundleID),
            FrozenRecord(pid: 9, startTime: 1_009, bundleID: chrome.bundleID),
            FrozenRecord(pid: 2, startTime: 1_010, bundleID: telegram.bundleID),
        ]
        let made = FreezePlan(records: records, rules: rules)
        XCTAssertEqual(made.targets, [2, 9])
        XCTAssertEqual(made.byApp, [telegram.bundleID: [2], chrome.bundleID: [9]])
        XCTAssertEqual(made.records.map(\.pid), [2, 9])

        // A plan read back from a file, its records out of order and one of them every process.
        let saved = """
            {"records":[{"pid":9,"startTime":1009,"bundleID":"com.google.Chrome"},
                        {"pid":-1,"startTime":1001,"bundleID":"org.telegram.desktop"},
                        {"pid":0,"startTime":1002,"bundleID":"org.telegram.desktop"},
                        {"pid":2,"startTime":1010,"bundleID":"org.telegram.desktop"}],
             "rules":{"apps":[],"consoleUID":501,"excludedPathPrefixes":[],"excludedNames":[]}}
            """
        let read = try JSONDecoder().decode(FreezePlan.self, from: Data(saved.utf8))
        XCTAssertEqual(read.targets, [2, 9])
        XCTAssertEqual(read.records.map(\.pid), [2, 9], "sorted by pid, as a plan made here is")
        XCTAssertEqual(read, FreezePlan(records: read.records, rules: read.rules),
                       "reading a plan back gives the plan that was saved, whatever order the file lists it in")
        XCTAssertEqual(try JSONDecoder().decode(FreezePlan.self, from: JSONEncoder().encode(made)), made)
    }

    func testACheckOnAPlanMadeByHandStillAppliesTheRules() {
        // A record names a process by pid and start time; the rules still decide whether it may be
        // stopped now.
        let table = [process(100, telegramExe), process(200, "/usr/bin/curl"), process(300, telegramExe, uid: 0)]
        let forged = FreezePlan(records: table.map { FrozenRecord(pid: $0.pid, startTime: $0.startTime, bundleID: "x") },
                                rules: rules)
        XCTAssertEqual(FreezeScope.verify(forged, after: table, stopped: []), [100])
        XCTAssertEqual(FreezeScope.replan(forged, after: table).byApp, [telegram.bundleID: [100]],
                       "its own bundle names the app before any record does")
    }

    // MARK: - Tables that list a process more than once

    func testAProcessListedTwiceAlikeCountsAsListedOnce() {
        // A start time that is no number is not equal to itself, so two identical listings of such
        // a process must not read as a table that contradicts itself.
        for start in [Timestamp.nan, 1_500] {
            let once = [process(500, telegramExe, start: start), process(600, nil, parent: 500)]
            let twice = [process(500, telegramExe, start: start), process(500, telegramExe, start: start),
                         process(600, nil, parent: 500)]
            XCTAssertEqual(freeze(twice), freeze(once), "start \(start)")
            XCTAssertEqual(freeze(Array(twice.reversed())), freeze(once), "start \(start)")
        }
        XCTAssertEqual(freeze([process(500, telegramExe, start: .nan), process(600, nil, parent: 500)]).targets, [600],
                       "a process without a usable start time is not stopped, but its app is still its children's")
        // Between the app and a child: listed twice alike, it still passes on what it got.
        let between = [process(100, telegramExe), process(500, nil, parent: 100, start: .nan),
                       process(500, nil, parent: 100, start: .nan), process(600, nil, parent: 500)]
        XCTAssertEqual(freeze(between).targets, [100, 600])
    }

    func testATargetTheTableListsTwiceIsStillFoundByTheCheck() {
        // A table read in two goes can list a process before and after its parent exited: same pid,
        // same start time, two parents. Every listing says the process may be stopped, so the check
        // must not report a target that is still running as taken.
        let before = [process(100, telegramExe), process(110, nil, parent: 100)]
        let plan = freeze(before)
        XCTAssertEqual(plan.targets, [100, 110])
        let after = [process(100, telegramExe), process(110, nil, parent: 100), process(110, nil, parent: 1),
                     process(111, nil, parent: 110)]
        XCTAssertEqual(FreezeScope.verify(plan, after: after, stopped: [100]), [110, 111],
                       "the target, and what it started since, which is the app's through it")
        XCTAssertEqual(FreezeScope.replan(plan, after: after).byApp, [telegram.bundleID: [100, 110, 111]])
        XCTAssertEqual(FreezeScope.thawTargets(plan.records, in: after), [100, 110])

        // A process every listing puts in the same protected bundle is that app's, whichever
        // listing is current, and so is what it starts.
        let helper = [process(100, telegramExe), process(101, telegramHelperExe, parent: 100),
                      process(101, telegramHelperExe, parent: 1), process(102, nil, parent: 101)]
        XCTAssertEqual(freeze(helper).byApp, [telegram.bundleID: [100, 101, 102]])
        XCTAssertEqual(freeze(Array(helper.reversed())).byApp, [telegram.bundleID: [100, 101, 102]])

        // When any listing says it may never be stopped, it is left alone; like a root login, it
        // still passes its own app on. What it inherited is not passed on: its parent is unknown.
        let rootNow = [process(100, telegramExe), process(101, telegramHelperExe, parent: 100),
                       process(101, telegramHelperExe, parent: 100, uid: 0), process(102, nil, parent: 101)]
        XCTAssertEqual(freeze(rootNow).targets, [100, 102])
        let unknownParent = [process(100, telegramExe), process(120, nil, parent: 100), process(120, nil, parent: 1, uid: 0),
                             process(121, nil, parent: 120)]
        XCTAssertEqual(freeze(unknownParent).targets, [100], "120 may be launchd's child; nothing ties 121 to the app")
        // An excluded listing wins, and nothing passes through it.
        let core = [process(100, telegramExe), process(110, nil, parent: 100),
                    process(110, nil, parent: 100, name: "mihomo"), process(111, nil, parent: 110)]
        XCTAssertEqual(FreezeScope.verify(plan, after: core, stopped: []), [100])
        // Listings that disagree on the app give it none.
        let twoApps = [process(101, telegramHelperExe), process(101, chromeExe), process(102, nil, parent: 101)]
        XCTAssertEqual(freeze(twoApps).targets, [])
    }

    func testAListingWithoutAStartTimeStillHasItsSayOnWhatMayNeverBeStopped() {
        // A listing whose start time is no number cannot be placed before or after the other one:
        // it may be the process that holds the pid now. When it says the pid is root's, another
        // user's, a system program or an excluded one, a SIGSTOP to the pid could reach exactly that.
        let unplaced = [
            process(700, "/usr/libexec/thing", uid: 0, start: .nan),
            process(701, telegramExe, uid: 502, start: .nan),
            process(702, nil, name: "mihomo", start: .nan),
            process(703, vpnClient + "/Contents/MacOS/clash-verge", start: .nan),
        ]
        for listing in unplaced {
            let table = [listing, process(listing.pid, telegramExe, start: 1_700)]
            XCTAssertEqual(freeze(table).targets, [], "\(listing.pid)")
            XCTAssertEqual(freeze(Array(table.reversed())).targets, [], "\(listing.pid)")
        }
        // A listing without a start time that says nothing against stopping does not hide the
        // process that holds the pid.
        XCTAssertEqual(freeze([process(704, nil, start: .nan), process(704, telegramExe, start: 1_704)]).targets, [704])
    }

    /// The app each pid of a table that may list a pid more than once is frozen for, worked out
    /// listing by listing and walking up one parent at a time: the process that started last holds
    /// a pid; every listing that may be it (the same start time, or none that is a number) must
    /// allow the stop; listings that disagree at one start time leave the process only the app they
    /// all put it in, and its children only that app.
    private func owners(_ listings: [(entry: ProcessEntry, program: Program)], foreign: Set<BundleID>) -> [Int32: BundleID] {
        func alike(_ a: ProcessEntry, _ b: ProcessEntry) -> Bool {
            a.ppid == b.ppid && a.uid == b.uid && a.executablePath == b.executablePath && a.name == b.name
                && (a.startTime == b.startTime || a.startTime.isNaN && b.startTime.isNaN)
        }
        struct Holder {
            var entry: ProcessEntry
            var program: Program
            var excluded: Bool
            var mayStop: Bool
            var contradictory: Bool
            var app: BundleID?
        }
        var holders: [Int32: Holder] = [:]
        for (pid, listed) in Dictionary(grouping: listings, by: { $0.entry.pid }) {
            let latest = listed.map(\.entry.startTime).filter { !$0.isNaN }.max()
            let current = latest.map { latest in listed.filter { $0.entry.startTime == latest } } ?? listed
            let mayBeCurrent = current + (latest == nil ? [] : listed.filter { $0.entry.startTime.isNaN })
            let first = current[0]
            let contradictory = current.contains { !alike($0.entry, first.entry) }
            let excluded = mayBeCurrent.contains { $0.program.excluded }
            let allowed = first.entry.startTime.isFinite
                && mayBeCurrent.allSatisfy { $0.entry.uid == user && $0.entry.pid > 1 && !$0.program.system }
            let apps = Set(current.map(\.program.app))
            holders[pid] = Holder(entry: first.entry, program: first.program, excluded: excluded, mayStop: !excluded && allowed,
                                  contradictory: contradictory, app: apps.count == 1 ? apps.first! : nil)
        }
        var owners: [Int32: BundleID] = [:]
        for (pid, holder) in holders where holder.mayStop {
            if let app = holder.app {
                owners[pid] = app
                continue
            }
            if holder.contradictory { continue }
            var visited: Set<Int32> = [pid]
            var child = holder.entry
            while child.ppid != child.pid, visited.insert(child.ppid).inserted, let above = holders[child.ppid], !above.excluded {
                if let app = above.app, !holder.program.readable || foreign.contains(app) {
                    owners[pid] = app
                    break
                }
                if above.contradictory { break }
                child = above.entry
            }
        }
        return owners
    }

    func testTablesThatListAPidMoreThanOnceAreReadByTheRulesWhateverTheirOrder() {
        // Random tables in which pids are listed again: alike, with another start time, with a
        // start time that is no number, or with other facts at the same start time; most parents
        // are in the table, so loops are common.
        let programs = self.programs
        for seed in ChaosRandom.spaced(9_001, 400) {
            var random = ChaosRandom(seed: seed)
            var apps = [telegram, chrome, iterm]
            apps[0].includeForeignChildren = random.chance(0.5)
            apps[2].includeForeignChildren = random.chance(0.5)
            let foreign = Set(apps.filter(\.includeForeignChildren).map(\.bundleID))
            var listings: [(entry: ProcessEntry, program: Program)] = []
            for _ in 0..<(1 + random.below(30)) {
                let program = random.pick(programs)
                listings.append((ProcessEntry(pid: Int32(2 + random.below(40)), ppid: Int32(random.below(42)),
                                              uid: random.chance(0.85) ? user : 0, executablePath: program.path, name: program.name,
                                              startTime: random.chance(0.1) ? .nan : Double(1_000 + random.below(5))), program))
            }
            let table = listings.map(\.entry)
            let plan = freeze(table, apps: apps)
            XCTAssertEqual(Dictionary(plan.records.map { ($0.pid, $0.bundleID) }, uniquingKeysWith: { first, _ in first }),
                           owners(listings, foreign: foreign), "seed \(seed)")

            var again = table
            for entry in table where random.chance(0.3) { again.append(entry) }
            for index in again.indices.reversed() { again.swapAt(index, random.below(index + 1)) }
            XCTAssertEqual(freeze(again, apps: apps), plan, "seed \(seed)")
            XCTAssertEqual(FreezeScope.verify(plan, after: again, stopped: []), FreezeScope.verify(plan, after: table, stopped: []),
                           "seed \(seed)")
            XCTAssertEqual(FreezeScope.verify(plan, after: table, stopped: []), plan.targets, "seed \(seed)")
            XCTAssertEqual(FreezeScope.thawTargets(plan.records, in: again), plan.targets, "seed \(seed)")
            // Whatever the table says about a pid, no listing of it that may be current forbids the stop.
            let byPid = Dictionary(grouping: table, by: \.pid)
            for pid in plan.targets {
                let listings = byPid[pid]!
                let latest = listings.map(\.startTime).filter { !$0.isNaN }.max()!
                for listing in listings where listing.startTime.isNaN || listing.startTime == latest {
                    XCTAssertTrue(listing.uid == user, "seed \(seed) pid \(pid)")
                    XCTAssertFalse(listing.executablePath?.hasPrefix("/bin/") == true, "seed \(seed) pid \(pid)")
                    XCTAssertFalse(["mihomo", "ZoneCloak"].contains(listing.name), "seed \(seed) pid \(pid)")
                }
            }
        }
    }

    // MARK: - Boundaries of the never-stop rules

    func testTheConsoleUserIsWhoeverTheHelperSaysItIs() {
        let table = [process(100, telegramExe, uid: 501), process(101, telegramExe, uid: 502), process(102, telegramExe, uid: 0),
                     process(103, telegramExe, uid: UInt32.max)]
        var rules = self.rules
        rules.consoleUID = 502
        XCTAssertEqual(FreezeScope.plan(table, rules: rules).targets, [101])
        rules.consoleUID = UInt32.max
        XCTAssertEqual(FreezeScope.plan(table, rules: rules).targets, [103])
    }

    func testPidTwoIsTheFirstThatMayBeStopped() {
        let table = [process(2, telegramExe), process(1, telegramExe, parent: 0), process(Int32.min, telegramExe),
                     process(Int32.max, telegramExe)]
        let plan = freeze(table)
        XCTAssertEqual(plan.targets, [2, Int32.max])
        let records = table.map { FrozenRecord(pid: $0.pid, startTime: $0.startTime, bundleID: telegram.bundleID) }
        XCTAssertEqual(FreezeScope.thawTargets(records, in: table), [2, Int32.max])
    }

    func testTheSystemsDirectoriesAreComparedAsWholeComponentsWhateverTheSpelling() {
        let table = [
            process(300, itermExe),
            process(301, "/System", parent: 300),                          // the directory's own name
            process(302, "/Library/Apple", parent: 300),
            process(303, "/library/APPLE/usr/bin/tool", parent: 300),
            process(304, "/sbin/./../sbin/mount", parent: 300),
            process(305, "/usr/../Users/u/bin/tool", parent: 300),         // leaves /usr again
            process(306, "/Library/Application Support/tool", parent: 300),
            process(307, "/Systems/tool", parent: 300),
            process(308, "/binary/tool", parent: 300),
        ]
        XCTAssertEqual(freeze(table).targets, [300, 305, 306, 307, 308])
    }

    func testABundleHoldsOnlyWhatLiesBelowItsContentsWhateverTheSpelling() {
        let table = [
            process(100, "/Applications/Telegram.app/Contents/../Contents/MacOS/Telegram"),
            process(101, "/Applications/Telegram.app/Contents/../../Telegram.app2/Contents/MacOS/x"),
            process(102, "/Applications/./Telegram.app//Contents///MacOS/Telegram"),
            process(103, "/Applications/Telegram.app/Contents/"),
            process(104, "/Applications/Telegram.app/Contents/."),
            process(105, "/Applications/Telegram.app/Contents/MacOS/.."),
        ]
        XCTAssertEqual(freeze(table).targets, [100, 102])
    }

    func testAnExcludedPrefixHoldsWholeComponentsOnly() {
        let table = [
            process(300, itermExe),
            process(301, vpnClient + ".bak/Contents/MacOS/clash-verge", parent: 300),
            process(302, "/Applications/Clash Verge.application/x", parent: 300),
            process(303, vpnClient + "/Contents/Resources/sidecar", parent: 300),
            process(304, vpnClient, parent: 300),
            process(305, zoneCloak.uppercased() + "/CONTENTS/MACOS/ZONECLOAK", parent: 300),
        ]
        XCTAssertEqual(freeze(table).targets, [300, 301, 302])
    }

    func testExcludedNamesAreCutAtSixteenBytesOnBothSidesAndNoFurther() {
        let names = ["abcdefghijklmnop", "abcdefghijklmnopq", "abcdefghijklmno", "x"]
        let table = [process(300, itermExe)] + names.enumerated().map { index, name in
            process(Int32(301 + index), "/opt/homebrew/bin/t\(index)", parent: 300, name: name)
        }
        var rules = self.rules
        rules.excludedNames = ["abcdefghijklmnopXYZ"]
        XCTAssertEqual(FreezeScope.plan(table, rules: rules).targets, [300, 303, 304],
                       "sixteen bytes are kept; the fifteen-byte name is another program")
        rules.excludedNames = [""]
        XCTAssertEqual(FreezeScope.plan(table, rules: rules).targets, [300, 301, 302, 303, 304])
    }

    // MARK: - The check and the thaw

    func testTheCheckIgnoresStoppedPidsItDidNotAskForAndListsEachPidOnce() {
        let table = [process(100, telegramExe), process(101, nil, parent: 100), process(102, nil, parent: 100)]
        let plan = freeze(table)
        XCTAssertEqual(FreezeScope.verify(plan, after: table, stopped: [101, 999, -1, 0]), [100, 102])
        XCTAssertEqual(FreezeScope.verify(plan, after: [], stopped: []), [], "everything exited")
        XCTAssertEqual(FreezeScope.verify(plan, after: table + table, stopped: []), [100, 101, 102])
    }

    func testAProcessStoppedInALaterPassStaysItsAppsWhileThePlanCarriesItsRecord() {
        // The terminal is stopped; its shell, a system program, is not, and starts a command after
        // the plan. The second pass stops that command, but a child it forked just before is still
        // running when the shell exits and the command is handed to launchd.
        let before = [process(300, itermExe), process(310, "/usr/bin/login", parent: 300, uid: 0),
                      process(311, "/bin/zsh", parent: 310)]
        let plan = freeze(before)
        XCTAssertEqual(plan.targets, [300])
        let second = before + [process(320, "/opt/homebrew/bin/node", parent: 311)]
        XCTAssertEqual(FreezeScope.verify(plan, after: second, stopped: [300]), [320])
        let saved = FreezeScope.replan(plan, after: second).records

        let third = before.filter { $0.pid != 311 } + [process(320, "/opt/homebrew/bin/node"), process(321, nil, parent: 320)]
        let carried = FreezePlan(records: plan.records + saved, rules: plan.rules)
        XCTAssertEqual(FreezeScope.verify(carried, after: third, stopped: [300, 320]), [321])
        XCTAssertEqual(FreezeScope.thawTargets(carried.records, in: third), [300, 320])
    }

    func testTheThawNeverContinuesAProcessThatOnlyTookOverAPid() {
        // The same app at the same pid, started again: another process, not the one that was stopped.
        let records = [FrozenRecord(pid: 500, startTime: 1_500, bundleID: telegram.bundleID)]
        XCTAssertEqual(FreezeScope.thawTargets(records, in: [process(500, telegramExe, start: 1_500.000_001)]), [])
        XCTAssertEqual(FreezeScope.thawTargets(records, in: [process(500, telegramExe, start: 1_499.999_999)]), [])
        XCTAssertEqual(FreezeScope.thawTargets(records, in: [process(500, telegramExe, start: .nan)]), [])
        XCTAssertEqual(FreezeScope.thawTargets(records, in: [process(500, telegramExe, start: 1_500)]), [500])
        XCTAssertEqual(FreezeScope.thawTargets(records, in: []), [])
        XCTAssertEqual(FreezeScope.thawTargets([FrozenRecord(pid: 500, startTime: .nan, bundleID: telegram.bundleID)],
                                               in: [process(500, telegramExe, start: .nan)]), [],
                       "a record without a usable start time recognises nothing")
    }

    // MARK: - Saved settings and what can be logged

    func testAProtectedAppReadFromAFileTakesProgramsFromElsewhereOnlyWhenItSaysSo() throws {
        func read(_ json: String) throws -> ProtectedApp {
            try JSONDecoder().decode(ProtectedApp.self, from: Data(json.utf8))
        }
        XCTAssertFalse(try read(#"{"bundleID":"a","bundlePath":"/Applications/A.app","includeForeignChildren":null}"#)
            .includeForeignChildren)
        XCTAssertTrue(try read(#"{"bundleID":"a","bundlePath":"/Applications/A.app","includeForeignChildren":true}"#)
            .includeForeignChildren)
        XCTAssertThrowsError(try read(#"{"bundleID":"a","bundlePath":"/Applications/A.app","includeForeignChildren":"yes"}"#))
        XCTAssertThrowsError(try read(#"{"bundleID":"a"}"#))
        XCTAssertThrowsError(try read(#"{"bundlePath":"/Applications/A.app"}"#))
    }

    func testNothingThatHoldsTheseValuesPrintsAnAppAPathOrAProgram() throws {
        let table = [process(100, telegramExe), process(101, "/Users/alice/bin/tool", parent: 100)]
        var asked = telegram
        asked.includeForeignChildren = true
        let plan = freeze(table, apps: [asked])
        let read = try JSONDecoder().decode(FreezePlan.self, from: JSONEncoder().encode(plan))
        let values: [Any] = [Optional(table[0]) as Any, [asked], Set(plan.records), [1: plan.rules], read, read.rules,
                             (plan, table[1]), FreezeScope.replan(plan, after: table)]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            for text in [String(describing: value), String(reflecting: value), dumped] {
                for secret in ["telegram", "applications", "alice", "contents", "tool", "verge", "zonecloak", "mihomo"] {
                    XCTAssertFalse(text.lowercased().contains(secret), "\(type(of: value)) shows \(secret): \(text)")
                }
            }
        }
    }
}
