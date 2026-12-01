import XCTest
@testable import ZCCore

/// Which processes a freeze stops, how the check that it took finds what it missed, and which
/// processes a thaw continues.
final class FreezeScopeTests: XCTestCase {
    private let user: UInt32 = 501

    private let telegram = ProtectedApp(bundleID: "org.telegram.desktop", bundlePath: "/Applications/Telegram.app")
    private let chrome = ProtectedApp(bundleID: "com.google.Chrome", bundlePath: "/Applications/Google Chrome.app")
    private let iterm = ProtectedApp(bundleID: "com.googlecode.iterm2", bundlePath: "/Applications/iTerm.app",
                                     includeForeignChildren: true)

    private let telegramExe = "/Applications/Telegram.app/Contents/MacOS/Telegram"
    private let chromeExe = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    private let chromeHelperExe = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/"
        + "Versions/A/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
    private let itermExe = "/Applications/iTerm.app/Contents/MacOS/iTerm2"

    // What the helper excludes: ZoneCloak, its own program, and the VPN client.
    private let zoneCloak = "/Applications/ZoneCloak.app"
    private let helperProgram = "/Library/PrivilegedHelperTools/net.example.timekeeper"
    private let vpnClient = "/Applications/Clash Verge.app"

    /// One row of a made-up process table. The kernel name defaults to the executable's file
    /// name, the start time to one that grows with the pid.
    private func process(_ pid: Int32, _ path: String?, parent: Int32 = 1, uid: UInt32? = nil, name: String? = nil,
                         start: Timestamp? = nil) -> ProcessEntry {
        let file = path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? "unknown"
        return ProcessEntry(pid: pid, ppid: parent, uid: uid ?? user, executablePath: path,
                            name: name ?? String(file.prefix(16)), startTime: start ?? 1_000 + Double(pid))
    }

    private var launchd: ProcessEntry { process(1, "/sbin/launchd", parent: 0, uid: 0, start: 10) }

    private func freeze(_ table: [ProcessEntry], apps: [ProtectedApp]? = nil, console: UInt32? = nil,
                        excludedPaths: [String]? = nil, excludedNames: Set<String>? = nil) -> FreezePlan {
        FreezeScope.plan(table, apps: apps ?? [telegram, chrome, iterm], consoleUID: console ?? user,
                         excludedPathPrefixes: excludedPaths ?? [zoneCloak, helperProgram, vpnClient],
                         excludedNames: excludedNames ?? FreezeScope.clientCoreNames)
    }

    // MARK: - Membership

    func testTheProcessesInsideAProtectedBundleAreFrozen() {
        let table = [
            launchd,
            process(100, telegramExe),
            process(101, "/Applications/Telegram.app/Contents/Frameworks/Telegram Helper.app/Contents/MacOS/Telegram Helper",
                    parent: 100),
            process(102, "/Applications/Telegram.app/Contents/Library/LoginItems/Launcher.app/Contents/MacOS/Launcher"),
            process(200, chromeExe),
            process(201, chromeHelperExe, parent: 200),
            process(300, "/Applications/Other.app/Contents/MacOS/Other"),
        ]
        let plan = freeze(table)
        XCTAssertEqual(plan.targets, [100, 101, 102, 200, 201])
        XCTAssertEqual(plan.byApp, [telegram.bundleID: [100, 101, 102], chrome.bundleID: [200, 201]])
        XCTAssertEqual(plan.records.map(\.key), [100, 101, 102, 200, 201].map { ProcKey(pid: $0, start: 1_000 + Double($0)) },
                       "each process is recorded with its start time, which identifies it at the thaw")
    }

    func testABundleMatchesWholePathComponentsOnly() {
        let foo = ProtectedApp(bundleID: "com.example.foo", bundlePath: "/Applications/Foo.app")
        let table = [
            process(100, "/Applications/Foo.app/Contents/MacOS/Foo"),
            process(101, "/Applications/Foo.app2/Contents/MacOS/Foo"),
            process(102, "/Applications/Foo.application/Contents/MacOS/Foo"),
            process(103, "/Applications/Foo.app.old/Contents/MacOS/Foo"),
            process(104, "/Applications/Fo.app/Contents/MacOS/Foo"),
            process(105, "/Applications/Old/Applications/Foo.app/Contents/MacOS/Foo"),
        ]
        XCTAssertEqual(freeze(table, apps: [foo]).targets, [100])
    }

    func testOnlyWhatLiesUnderContentsBelongsToTheBundle() {
        let foo = ProtectedApp(bundleID: "com.example.foo", bundlePath: "/Applications/Foo.app")
        let table = [
            process(100, "/Applications/Foo.app"),
            process(101, "/Applications/Foo.app/Contents"),
            process(102, "/Applications/Foo.app/Foo"),
            process(103, "/Applications/Foo.app/Contents/MacOS/Foo"),
            process(104, "/Applications/Foo.app/ContentsOld/MacOS/Foo"),
        ]
        XCTAssertEqual(freeze(table, apps: [foo]).targets, [103])

        // A path that is no bundle holds nothing, so a bad entry in the list cannot freeze a
        // whole folder of apps; neither does a path that is not absolute.
        let noBundles = [ProtectedApp(bundleID: "a", bundlePath: "/Applications"), ProtectedApp(bundleID: "b", bundlePath: "/"),
                         ProtectedApp(bundleID: "c", bundlePath: "Applications/Foo.app"), ProtectedApp(bundleID: "d", bundlePath: "")]
        XCTAssertEqual(freeze(table, apps: noBundles).targets, [])
    }

    func testAChildWhoseExecutableCannotBeReadIsFrozenWithItsApp() {
        let table = [
            launchd,
            process(100, telegramExe),
            process(110, nil, parent: 100),
            process(111, nil, parent: 110),                         // at any depth
            process(112, "", parent: 100),                          // nothing was read
            process(113, "Telegram Helper", parent: 100),           // not an absolute path: nothing usable was read
            process(120, nil),                                      // launchd's child, not the app's
            process(130, "/Applications/Other.app/Contents/MacOS/Other"),
            process(131, nil, parent: 130),                         // another app's child
            process(140, "/opt/homebrew/bin/node", parent: 100),    // from elsewhere: Telegram did not ask for those
            process(141, nil, parent: 140),                         // still descends from Telegram, nothing read
        ]
        let plan = freeze(table)
        XCTAssertEqual(plan.targets, [100, 110, 111, 112, 113, 141])
        XCTAssertEqual(plan.byApp, [telegram.bundleID: [100, 110, 111, 112, 113, 141]])
    }

    func testAProgramFromElsewhereIsNotFrozenWithAnAppThatDidNotAskForIt() {
        let table = [
            process(100, telegramExe),
            process(101, "/opt/homebrew/bin/node", parent: 100),
            process(102, "/Applications/Other.app/Contents/MacOS/Other", parent: 100),
        ]
        XCTAssertFalse(telegram.includeForeignChildren, "off unless the user turns it on for the app")
        XCTAssertEqual(freeze(table).targets, [100])

        var asked = telegram
        asked.includeForeignChildren = true
        XCTAssertEqual(freeze(table, apps: [asked]).targets, [100, 101, 102])
    }

    func testATerminalsCommandsAreFrozenWhenTheUserAskedForThem() {
        let table = [
            launchd,
            process(300, itermExe),
            process(310, "/usr/bin/login", parent: 300, uid: 0),
            process(311, "/bin/zsh", parent: 310),
            process(312, "/opt/homebrew/bin/node", parent: 311),
            process(313, "/Users/u/.venv/bin/python3", parent: 312),
            process(314, nil, parent: 313),
        ]
        let plan = freeze(table)
        XCTAssertEqual(plan.targets, [300, 312, 313, 314], "the shell and login are the system's own programs")
        XCTAssertEqual(plan.byApp, [iterm.bundleID: [300, 312, 313, 314]])

        var plain = iterm
        plain.includeForeignChildren = false
        XCTAssertEqual(freeze(table, apps: [plain]).targets, [300, 314])
    }

    func testAParentLoopEndsTheSearch() {
        let table = [
            process(0, nil, parent: 0, uid: 0),
            process(500, nil, parent: 501),
            process(501, nil, parent: 500),
            process(502, nil, parent: 502),
            process(100, telegramExe, parent: 101),
            process(101, nil, parent: 100),
        ]
        XCTAssertEqual(freeze(table).targets, [100, 101])

        // In a loop, as anywhere else, the nearest app counts, programs from elsewhere go with an
        // app that takes them, and nothing passes an excluded process.
        let apps = [process(100, telegramExe, parent: 200), process(200, chromeExe, parent: 100), process(110, nil, parent: 100)]
        XCTAssertEqual(freeze(apps).byApp, [telegram.bundleID: [100, 110], chrome.bundleID: [200]])
        let terminal = [process(300, itermExe, parent: 100), process(100, telegramExe, parent: 300),
                        process(310, "/opt/homebrew/bin/node", parent: 100)]
        XCTAssertEqual(freeze(terminal).byApp, [iterm.bundleID: [300, 310], telegram.bundleID: [100]])
        let core = [process(100, telegramExe, parent: 200), process(200, "/opt/homebrew/bin/mihomo", parent: 100),
                    process(210, nil, parent: 200)]
        XCTAssertEqual(freeze(core).targets, [100])
    }

    func testThousandsOfNestedProcessesCostNoMoreThanAFlatTable() {
        // A runaway script in a protected terminal can nest processes thousands deep. The freeze
        // must not slow down for it: the lock is to stop the apps within a second.
        var table = [process(0, nil, parent: 0, uid: 0, start: 0), process(1, "/sbin/launchd", parent: 0, uid: 0, start: 10),
                     process(100, telegramExe)]
        for pid in Int32(1_000)..<Int32(21_000) {
            table.append(process(pid, nil, parent: pid == 1_000 ? 100 : pid - 1))
        }
        let started = Date()
        let plan = freeze(table)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "each process is looked at once, not once per ancestor")
        XCTAssertEqual(plan.targets.count, 20_001)
        XCTAssertEqual(plan.byApp[telegram.bundleID]?.last, 20_999)
    }

    func testEachProcessCountsOnceForTheAppItBelongsToMostClosely() {
        let xcode = ProtectedApp(bundleID: "com.apple.dt.Xcode", bundlePath: "/Applications/Xcode.app")
        let simulator = ProtectedApp(bundleID: "com.apple.iphonesimulator",
                                     bundlePath: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app")
        let table = [
            process(100, "/Applications/Xcode.app/Contents/MacOS/Xcode"),
            process(101, "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator", parent: 100),
            process(102, nil, parent: 101),
            process(103, nil, parent: 100),
            process(300, itermExe),
            process(301, "/bin/zsh", parent: 300),
            process(302, telegramExe, parent: 301),
            process(303, nil, parent: 302),
            process(304, "/opt/homebrew/bin/node", parent: 302),   // Telegram does not take it; the terminal does
        ]
        let plan = freeze(table, apps: [xcode, simulator, telegram, iterm])
        XCTAssertEqual(plan.byApp, [xcode.bundleID: [100, 103], simulator.bundleID: [101, 102],
                                    telegram.bundleID: [302, 303], iterm.bundleID: [300, 304]])
        XCTAssertEqual(plan.targets, [100, 101, 102, 103, 300, 302, 303, 304])
        XCTAssertEqual(plan.byApp.values.map(\.count).reduce(0, +), plan.targets.count)

        // Two copies of one app count as that app.
        let copies = [telegram, ProtectedApp(bundleID: telegram.bundleID, bundlePath: "/Users/u/Applications/Telegram.app")]
        let both = freeze([process(100, telegramExe), process(101, "/Users/u/Applications/Telegram.app/Contents/MacOS/Telegram")],
                          apps: copies)
        XCTAssertEqual(both.byApp, [telegram.bundleID: [100, 101]])

        // When one listing of the app asks for programs from elsewhere, the app takes them.
        let mixed = [telegram, ProtectedApp(bundleID: telegram.bundleID, bundlePath: "/Users/u/Applications/Telegram.app",
                                            includeForeignChildren: true)]
        XCTAssertEqual(freeze([process(100, telegramExe), process(101, "/opt/homebrew/bin/node", parent: 100)], apps: mixed).targets,
                       [100, 101])
    }

    // MARK: - What is never stopped

    func testOnlyTheConsoleUsersProcessesAreFrozen() {
        let table = [
            process(100, telegramExe),
            process(101, telegramExe, uid: 502),
            process(102, telegramExe, uid: 0),
        ]
        XCTAssertEqual(freeze(table).targets, [100])
    }

    func testNothingIsFrozenWhileRootHoldsTheConsole() {
        // At the login window the console belongs to root: there is no user whose apps to stop.
        let table = [process(100, telegramExe, uid: 0), process(101, telegramExe)]
        XCTAssertEqual(freeze(table, console: 0).targets, [])
    }

    func testLaunchdTheKernelAndProcessGroupsAreNeverTargets() {
        // kill() reads 0 as the caller's process group, -1 as every process, and other negative
        // numbers as process groups.
        let table = [
            process(1, telegramExe, parent: 0),
            process(0, telegramExe, parent: 0),
            process(-1, telegramExe),
            process(-500, telegramExe),
            process(2, telegramExe),
        ]
        let plan = freeze(table)
        XCTAssertEqual(plan.targets, [2])
        XCTAssertEqual(FreezeScope.verify(plan, after: table, stopped: []), [2])

        let records = table.map { FrozenRecord(pid: $0.pid, startTime: $0.startTime, bundleID: telegram.bundleID) }
        XCTAssertEqual(FreezeScope.thawTargets(records, in: table), [2])
        let forged = FreezePlan(records: records, rules: plan.rules)
        XCTAssertEqual(FreezeScope.verify(forged, after: table, stopped: []), [2])
    }

    func testNothingUnderTheSystemsOwnDirectoriesIsFrozen() {
        let terminal = ProtectedApp(bundleID: "com.apple.Terminal", bundlePath: "/System/Applications/Utilities/Terminal.app",
                                    includeForeignChildren: true)
        let table = [
            launchd,
            process(100, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            process(101, "/usr/bin/login", parent: 100, uid: 0),
            process(102, "/bin/zsh", parent: 101),
            process(103, "/usr/bin/curl", parent: 102),
            process(104, "/usr/local/bin/wget", parent: 102),
            process(105, "/sbin/ping", parent: 102),
            process(106, "/Library/Apple/usr/libexec/tool", parent: 102),
            process(107, "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/"
                    + "com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent", parent: 102),
            process(108, "/opt/homebrew/bin/node", parent: 102),
            process(109, "/usrlocal/bin/tool", parent: 102),           // not /usr: whole components
            process(110, "/Library/AppleScripts/tool", parent: 102),   // not /Library/Apple
            process(111, "/Users/u/bin/systemtool", parent: 102),
        ]
        XCTAssertEqual(freeze(table, apps: [terminal]).targets, [108, 109, 110, 111],
                       "the system's terminal itself is never stopped; what it runs from elsewhere is, when asked for")
    }

    func testAProcessWithoutAUsableStartTimeIsNeverStopped() {
        // Without its start time a process cannot be told from the next one with its pid, so a
        // thaw could not find it again.
        let table = [
            process(100, telegramExe, start: .nan),
            process(101, telegramExe, start: .infinity),
            process(102, telegramExe, start: -.infinity),
            process(103, telegramExe),
        ]
        XCTAssertEqual(freeze(table).targets, [103])
    }

    // MARK: - Exclusions

    func testExclusionsWinOverMembership() {
        // Even when the VPN client or ZoneCloak made it into the list.
        let apps = [telegram, iterm,
                    ProtectedApp(bundleID: "io.github.clash-verge-rev.clash-verge-rev", bundlePath: vpnClient),
                    ProtectedApp(bundleID: "net.example.zonecloak", bundlePath: zoneCloak)]
        let table = [
            launchd,
            process(100, telegramExe),
            process(101, "/Applications/Telegram.app/Contents/Resources/mihomo", parent: 100),    // a core shipped in an app
            process(200, vpnClient + "/Contents/MacOS/clash-verge"),
            process(201, vpnClient + "/Contents/MacOS/verge-mihomo", parent: 200),
            process(300, zoneCloak + "/Contents/MacOS/ZoneCloak"),
            process(500, itermExe),
            process(501, "/Applications/Clash Verge.app2/Contents/MacOS/tool", parent: 500),       // not the client
            process(502, helperProgram, parent: 500),   // an excluded path is the program itself as well as a folder
        ]
        XCTAssertEqual(freeze(table, apps: apps).targets, [100, 500, 501])
    }

    func testWhatAnExcludedProgramStartsIsNotFrozenThroughIt() {
        let table = [
            launchd,
            process(300, itermExe),
            process(301, "/bin/zsh", parent: 300),
            process(302, "/opt/homebrew/bin/mihomo", parent: 301),               // a core started from the terminal
            process(303, "/opt/homebrew/libexec/mihomo-plugin", parent: 302),
            process(304, nil, parent: 302),
            process(305, zoneCloak + "/Contents/MacOS/zonecloak", parent: 301),  // ZoneCloak's command line
            process(306, nil, parent: 305),
            process(307, "/opt/homebrew/bin/node", parent: 301),
            process(400, vpnClient + "/Contents/MacOS/clash-verge"),
            process(401, telegramExe, parent: 400),                             // a protected app is still frozen,
            process(402, nil, parent: 401),                                     // whoever started it
        ]
        XCTAssertEqual(freeze(table).targets, [300, 307, 401, 402])
    }

    func testExcludedNamesMatchTheKernelsSixteenBytes() {
        let table = [
            process(300, itermExe),
            process(301, "/opt/homebrew/bin/a", parent: 300, name: "verge-mihomo-alp"),    // as the kernel keeps it
            process(302, "/opt/homebrew/bin/b", parent: 300, name: "verge-mihomo-alpha"),  // as proc_name may give it
            process(303, "/opt/homebrew/bin/c", parent: 300, name: "mihomo-smarter"),
            process(304, "/opt/homebrew/bin/d", parent: 300, name: "mihomo"),
        ]
        XCTAssertEqual(freeze(table, excludedNames: ["verge-mihomo-alpha"]).targets, [300, 303, 304])
        XCTAssertEqual(freeze(table, excludedNames: ["verge-mihomo-alp"]).targets, [300, 303, 304])
        XCTAssertEqual(freeze(table, excludedNames: ["mihomo-smart", "mihomo"]).targets, [300, 301, 302, 303],
                       "names shorter than sixteen bytes match whole")
    }

    func testTheCatalogsCoreNamesAreOfferedAsExclusions() {
        let names = FreezeScope.clientCoreNames
        for name in ["verge-mihomo", "verge-mihomo-alp", "mihomo", "mihomo-smart", "FlClashCore", "clash", "sing-box"] {
            XCTAssertTrue(names.contains(name), name)
        }
        for client in ClientCatalog.all {
            XCTAssertTrue(Set(client.coreNames).isSubset(of: names), client.id)
        }
    }

    // MARK: - How paths are compared

    func testPathsAreComparedAfterTidyingSlashesAndDots() {
        let table = [
            launchd,
            process(100, "/Applications//Telegram.app/./Contents/MacOS/Telegram"),
            process(101, "/Applications/Telegram.app/Contents/../../ZoneCloak.app/Contents/MacOS/ZoneCloak", parent: 100),
            process(300, itermExe),
            process(301, "//usr/bin/curl", parent: 300),
            process(302, "/Applications/iTerm.app/Contents/../../../usr/bin/curl", parent: 300),
            process(303, "/../../System/Library/tool", parent: 300),
            process(304, "/opt/homebrew/bin/../lib/node", parent: 300),
        ]
        XCTAssertEqual(freeze(table).targets, [100, 300, 304])

        let trailing = ProtectedApp(bundleID: telegram.bundleID, bundlePath: "/Applications/Telegram.app/")
        XCTAssertEqual(freeze([process(100, telegramExe)], apps: [trailing]).targets, [100])
        let excludedWithSlash = freeze([process(300, itermExe), process(301, zoneCloak + "/Contents/MacOS/zc", parent: 300)],
                                       excludedPaths: [zoneCloak + "/"])
        XCTAssertEqual(excludedWithSlash.targets, [300])
    }

    func testPathsCompareWithoutRegardToCase() {
        // macOS volumes ignore case unless formatted otherwise: a capital letter must not carry a
        // system program or an excluded one past its rule.
        let table = [
            launchd,
            process(100, "/applications/TELEGRAM.APP/contents/MacOS/Telegram"),
            process(300, itermExe),
            process(301, "/applications/clash verge.app/Contents/MacOS/clash-verge", parent: 300),
            process(302, "/SYSTEM/Library/tool", parent: 300),
            process(303, "/Usr/Bin/curl", parent: 300),
            process(304, "/applications/zonecloak.APP/Contents/MacOS/zonecloak", parent: 300),
        ]
        XCTAssertEqual(freeze(table).targets, [100, 300])
    }

    func testATableThatListsAPidTwiceIsReadAsTheProcessThatHoldsItNow() {
        // An earlier process with the same pid has exited: stopping "it" would stop the newer one.
        let reused = [process(500, telegramExe, start: 100), process(500, "/opt/homebrew/bin/node", start: 200),
                      process(600, nil, parent: 500, start: 300)]
        XCTAssertEqual(freeze(reused).targets, [])
        let taken = [process(500, "/opt/homebrew/bin/node", start: 100), process(500, telegramExe, start: 200)]
        XCTAssertEqual(freeze(taken).records, [FrozenRecord(pid: 500, startTime: 200, bundleID: telegram.bundleID)])

        // A table that contradicts itself about one process is not trusted with it.
        let contradictory = [process(500, telegramExe, start: 100), process(500, "/usr/bin/curl", start: 100)]
        XCTAssertEqual(freeze(contradictory).targets, [])
        XCTAssertEqual(freeze(Array(contradictory.reversed())).targets, [])
        XCTAssertEqual(freeze(contradictory + [process(600, nil, parent: 500)]).targets, [])

        let twice = [process(500, telegramExe), process(500, telegramExe)]
        XCTAssertEqual(freeze(twice).records.count, 1)
    }

    // MARK: - The check that a freeze took

    func testVerifyReportsTargetsThatAreStillRunning() {
        let table = [launchd, process(100, telegramExe), process(101, nil, parent: 100), process(200, chromeExe)]
        let plan = freeze(table)
        XCTAssertEqual(FreezeScope.verify(plan, after: table, stopped: [100, 200]), [101])
        XCTAssertEqual(FreezeScope.verify(plan, after: table, stopped: [100, 101, 200]), [])
        XCTAssertEqual(FreezeScope.verify(plan, after: table, stopped: []), [100, 101, 200])
    }

    func testVerifyFindsProcessesOfAProtectedAppThatAppearedSinceThePlan() {
        let before = [launchd, process(100, telegramExe), process(300, itermExe)]
        let plan = freeze(before)
        let after = before + [
            process(110, nil, parent: 100),                                    // forked before its parent stopped
            process(111, "/Applications/Telegram.app/Contents/MacOS/Telegram Helper", parent: 100),
            process(201, chromeExe),                                           // an app that was not running
            process(310, "/opt/homebrew/bin/node", parent: 300),               // a terminal's command
            process(400, "/Applications/Other.app/Contents/MacOS/Other"),
        ]
        let missing = FreezeScope.verify(plan, after: after, stopped: [100, 300, 111])
        XCTAssertEqual(missing, [110, 201, 310])

        // The second pass saves a record for each of them before stopping it.
        let again = FreezeScope.replan(plan, after: after)
        for pid in missing {
            let now = after.first { $0.pid == pid }!
            XCTAssertTrue(again.records.contains { $0.pid == pid && $0.startTime == now.startTime }, "\(pid)")
        }
        XCTAssertEqual(again.byApp, [telegram.bundleID: [100, 110, 111], chrome.bundleID: [201], iterm.bundleID: [300, 310]])

        // A target that exited is not asked for again, nor is what hung from it alone.
        let gone = after.filter { $0.pid != 300 }
        XCTAssertEqual(FreezeScope.verify(plan, after: gone, stopped: [100]), [110, 111, 201])
    }

    func testVerifyDoesNotMistakeAReusedPidForATarget() {
        let before = [launchd, process(500, telegramExe, start: 100), process(501, telegramExe, start: 100)]
        let plan = freeze(before)
        let after = [
            launchd,
            process(500, "/opt/homebrew/bin/node", start: 300),   // 500 exited and its pid went to another program
            process(501, telegramExe, start: 300),                // a new instance of the app got 501
        ]
        XCTAssertEqual(FreezeScope.verify(plan, after: after, stopped: []), [501])
        XCTAssertEqual(FreezeScope.replan(plan, after: after).records,
                       [FrozenRecord(pid: 501, startTime: 300, bundleID: telegram.bundleID)])
    }

    func testVerifyNeverAsksToStopWhatMayNotBeStopped() {
        let before = [launchd, process(100, telegramExe), process(101, nil, parent: 100), process(102, nil, parent: 100),
                      process(103, nil, parent: 100)]
        let plan = freeze(before)
        XCTAssertEqual(plan.targets, [100, 101, 102, 103])
        let after = [
            launchd,
            process(100, telegramExe),
            process(101, "/usr/bin/curl", parent: 100),                              // runs a system program now
            process(102, nil, parent: 100, uid: 0),                                 // became root
            process(103, "/opt/homebrew/bin/mihomo", parent: 100),                  // became a VPN core
            process(104, zoneCloak + "/Contents/MacOS/zonecloak", parent: 100),     // new, and excluded
        ]
        XCTAssertEqual(FreezeScope.verify(plan, after: after, stopped: []), [100])
    }

    func testATargetStaysItsAppsWhenItsParentExitsOrItRunsAnotherProgram() {
        let before = [launchd, process(100, telegramExe), process(110, nil, parent: 100), process(120, nil, parent: 100)]
        let plan = freeze(before)
        XCTAssertEqual(plan.targets, [100, 110, 120])
        let after = [
            launchd,
            process(110, nil),                                    // its parent exited: launchd took it over
            process(111, nil, parent: 110),                       // and it started another one
            process(120, "/opt/homebrew/bin/node"),               // the same process now runs a program from elsewhere
        ]
        XCTAssertEqual(FreezeScope.verify(plan, after: after, stopped: []), [110, 111, 120])
        XCTAssertEqual(FreezeScope.replan(plan, after: after).byApp, [telegram.bundleID: [110, 111, 120]])
        XCTAssertEqual(freeze(after).targets, [], "without the plan nothing ties them to the app any more")
    }

    // MARK: - The thaw

    func testThawContinuesOnlyTheProcessesThatWereFrozen() {
        let table = [
            launchd,
            process(100, telegramExe, start: 100),
            process(300, "/usr/bin/curl", start: 300),              // ran another program since it was stopped
            process(400, nil, uid: 0, start: 400),                  // became root since
            process(500, "/opt/homebrew/bin/node", start: 999),     // took over the pid of one that exited
        ]
        let records = [
            FrozenRecord(pid: 100, startTime: 100, bundleID: telegram.bundleID),
            FrozenRecord(pid: 100, startTime: 100, bundleID: telegram.bundleID),   // saved twice
            FrozenRecord(pid: 200, startTime: 200, bundleID: telegram.bundleID),   // exited
            FrozenRecord(pid: 300, startTime: 300, bundleID: telegram.bundleID),
            FrozenRecord(pid: 400, startTime: 400, bundleID: telegram.bundleID),
            FrozenRecord(pid: 500, startTime: 500, bundleID: telegram.bundleID),
        ]
        XCTAssertEqual(FreezeScope.thawTargets(records, in: table), [100, 300, 400],
                       "what the helper stopped is continued whatever it runs now; a reused pid is not")

        // A pid listed twice belongs to the process that started last.
        let listedTwice = [process(600, telegramExe, start: 600), process(600, "/opt/homebrew/bin/node", start: 650)]
        XCTAssertEqual(FreezeScope.thawTargets([FrozenRecord(pid: 600, startTime: 600, bundleID: telegram.bundleID)],
                                               in: listedTwice), [])

        // A listing whose start time is no number does not hide the process that holds the pid:
        // that one would stay stopped for good.
        let garbled = [process(700, nil, start: .nan), process(700, telegramExe, start: 700)]
        XCTAssertEqual(FreezeScope.thawTargets([FrozenRecord(pid: 700, startTime: 700, bundleID: telegram.bundleID)],
                                               in: garbled), [700])
        XCTAssertEqual(freeze(garbled).targets, [700])
    }

    func testFrozenRecordsSurviveBeingSavedAndStillMatch() throws {
        let start = 1_764_590_400.123456
        let table = [launchd, process(100, telegramExe, start: start), process(101, nil, parent: 100, start: start + 0.000_001)]
        let plan = freeze(table)
        XCTAssertEqual(plan.targets, [100, 101])

        let saved = try JSONDecoder().decode([FrozenRecord].self, from: JSONEncoder().encode(plan.records))
        XCTAssertEqual(saved, plan.records)
        XCTAssertEqual(FreezeScope.thawTargets(saved, in: table), [100, 101])

        let restored = try JSONDecoder().decode(FreezePlan.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(restored, plan)
        XCTAssertEqual(FreezeScope.verify(restored, after: table, stopped: [100, 101]), [])
    }

    func testAProtectedAppSavedWithoutTheSettingKeepsProgramsFromElsewhereOut() throws {
        let old = Data(#"{"bundleID":"org.telegram.desktop","bundlePath":"/Applications/Telegram.app"}"#.utf8)
        let app = try JSONDecoder().decode(ProtectedApp.self, from: old)
        XCTAssertEqual(app, telegram)
        XCTAssertFalse(app.includeForeignChildren)
        XCTAssertEqual(try JSONDecoder().decode(ProtectedApp.self, from: JSONEncoder().encode(iterm)), iterm)
    }

    // MARK: - Privacy

    func testNothingThatCouldBeLoggedNamesAnAppAPathOrAProgram() {
        // Which apps are protected is kept in the helper's root-only record; a log line, an
        // assertion message or a dump must not give the list away.
        let table = [process(100, telegramExe), process(101, "/Users/alice/bin/tool", parent: 100)]
        var asked = telegram
        asked.includeForeignChildren = true
        let plan = freeze(table, apps: [asked])
        XCTAssertEqual(plan.targets, [100, 101])
        let values: [Any] = [table[0], table[1], asked, plan.rules, plan, plan.records[0]]
        let secrets = ["telegram", "org.", "applications", "alice", "contents", "tool", "verge", "zonecloak", "mihomo", "timekeeper"]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            for text in [String(describing: value), String(reflecting: value), dumped] {
                for secret in secrets {
                    XCTAssertFalse(text.lowercased().contains(secret), "\(type(of: value)) shows \(secret): \(text)")
                }
            }
        }
    }

    // MARK: - Random tables

    /// A program a made-up process can run, with what is known about it by hand.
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
            Program(path: "Telegram", name: "Telegram"),
            Program(path: telegramExe, app: telegram.bundleID, name: "Telegram"),
            Program(path: "/Applications/Telegram.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper",
                    app: telegram.bundleID, name: "Helper"),
            Program(path: chromeExe, app: chrome.bundleID, name: "Google Chrome"),
            Program(path: itermExe, app: iterm.bundleID, name: "iTerm2"),
            Program(path: "/Applications/Telegram.app2/Contents/MacOS/x", name: "x"),
            Program(path: "/opt/homebrew/bin/node", name: "node"),
            Program(path: "/Users/u/bin/tool", name: "tool"),
            Program(path: "/usr/bin/curl", system: true, name: "curl"),
            Program(path: "/bin/zsh", system: true, name: "zsh"),
            Program(path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", system: true, name: "Finder"),
            Program(path: "/Library/Apple/usr/libexec/tool", system: true, name: "tool"),
            Program(path: zoneCloak + "/Contents/MacOS/ZoneCloak", excluded: true, name: "ZoneCloak"),
            Program(path: vpnClient + "/Contents/MacOS/verge-mihomo", excluded: true, name: "verge-mihomo"),
            Program(path: "/opt/homebrew/bin/mihomo", excluded: true, name: "mihomo"),
        ]
    }

    /// The rules, worked out by hand from what each program is: the app each process of `table`
    /// is frozen for, or none. `chosen` holds what an earlier plan chose.
    private func owners(_ table: [ProcessEntry], running: [Int32: Program], foreign: Set<BundleID>,
                        chosen: [ProcKey: BundleID] = [:]) -> [Int32: BundleID] {
        let byPid = Dictionary(table.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var owners: [Int32: BundleID] = [:]
        for entry in table {
            let program = running[entry.pid]!
            guard entry.pid > 1, entry.uid == user, entry.startTime.isFinite, !program.system, !program.excluded else { continue }
            if let app = program.app ?? chosen[entry.key] {
                owners[entry.pid] = app
                continue
            }
            var visited: Set<Int32> = [entry.pid]
            var child = entry
            while child.ppid != child.pid, visited.insert(child.ppid).inserted, let parent = byPid[child.ppid] {
                let above = running[parent.pid]!
                if above.excluded { break }
                if let app = above.app ?? chosen[parent.key], !program.readable || foreign.contains(app) {
                    owners[entry.pid] = app
                    break
                }
                child = parent
            }
        }
        return owners
    }

    func testRandomTablesFreezeExactlyWhatTheRulesSayAndTheChecksAgree() {
        let programs = self.programs
        for seed in ChaosRandom.spaced(20_261_201, 400) {
            var random = ChaosRandom(seed: seed)
            var apps = [telegram, chrome, iterm]
            apps[0].includeForeignChildren = random.chance(0.5)
            apps[2].includeForeignChildren = random.chance(0.5)
            let foreign = Set(apps.filter(\.includeForeignChildren).map(\.bundleID))

            // A table with unique pids (a few of them 1, 0 and -1), random parents (some missing,
            // some loops), owners and programs, and now and then a start time that is no number.
            var pids: [Int32] = []
            var used: Set<Int32> = []
            let size = 2 + random.below(40)
            while pids.count < size {
                let pid: Int32 = random.chance(0.06) ? random.pick([1, 0, -1]) : Int32(2 + random.below(300))
                if used.insert(pid).inserted { pids.append(pid) }
            }
            var running: [Int32: Program] = [:]
            var table: [ProcessEntry] = []
            for (index, pid) in pids.enumerated() {
                let program = random.pick(programs)
                running[pid] = program
                let parent: Int32
                switch random.below(10) {
                case 0..<6 where index > 0: parent = pids[random.below(index)]
                case 6: parent = pid
                case 7: parent = Int32(random.below(400))
                default: parent = 1
                }
                let uid: UInt32 = random.chance(0.75) ? user : random.pick([0, 502])
                let start = random.chance(0.03) ? Double.nan : random.uniform(1_000, 2_000)
                table.append(ProcessEntry(pid: pid, ppid: parent, uid: uid, executablePath: program.path, name: program.name,
                                          startTime: start))
            }

            let plan = freeze(table, apps: apps)
            let context = "seed \(seed)"
            XCTAssertEqual(Dictionary(plan.records.map { ($0.pid, $0.bundleID) }, uniquingKeysWith: { first, _ in first }),
                           owners(table, running: running, foreign: foreign), context)
            XCTAssertEqual(plan.targets, Array(Set(plan.targets)).sorted(), context)
            XCTAssertEqual(plan.byApp.values.flatMap { $0 }.sorted(), plan.targets, context)
            XCTAssertTrue(plan.targets.allSatisfy { $0 > 1 }, context)

            var shuffled = table
            for index in shuffled.indices.reversed() { shuffled.swapAt(index, random.below(index + 1)) }
            XCTAssertEqual(freeze(shuffled, apps: apps), plan, "the order of the table changes nothing: \(context)")

            XCTAssertEqual(FreezeScope.verify(plan, after: table, stopped: Set(plan.targets)), [], context)
            XCTAssertEqual(FreezeScope.verify(plan, after: table, stopped: []), plan.targets, context)
            XCTAssertEqual(FreezeScope.thawTargets(plan.records, in: table), plan.targets, context)
            XCTAssertEqual(FreezeScope.replan(plan, after: table), plan, context)

            // A later table: processes exit, lose their parent, run another program, or give their
            // pid to a new process; new ones appear.
            var later: [ProcessEntry] = []
            var runningLater = running
            for entry in table {
                var next = entry
                switch random.below(10) {
                case 0: runningLater[entry.pid] = nil; continue
                case 1: next.ppid = 1
                case 2:
                    let program = random.pick(programs)
                    runningLater[entry.pid] = program
                    next.executablePath = program.path
                    next.name = program.name
                case 3:
                    let program = random.pick(programs)
                    runningLater[entry.pid] = program
                    next = ProcessEntry(pid: entry.pid, ppid: random.pick(pids), uid: random.chance(0.75) ? user : 502,
                                        executablePath: program.path, name: program.name, startTime: 5_000 + random.uniform(0, 100))
                default: break
                }
                later.append(next)
            }
            for offset in 0..<random.below(8) {
                let pid = Int32(400 + offset)
                let program = random.pick(programs)
                runningLater[pid] = program
                let parent = later.isEmpty ? 1 : random.pick(later).pid
                later.append(ProcessEntry(pid: pid, ppid: parent, uid: random.chance(0.8) ? user : 0, executablePath: program.path,
                                          name: program.name, startTime: 6_000 + Double(offset)))
            }
            let stopped = Set(plan.targets.filter { _ in random.chance(0.6) })
            let chosen = Dictionary(plan.records.map { ($0.key, $0.bundleID) }, uniquingKeysWith: { first, _ in first })
            let expected = owners(later, running: runningLater, foreign: foreign, chosen: chosen)
            let again = FreezeScope.replan(plan, after: later)
            XCTAssertEqual(Dictionary(again.records.map { ($0.pid, $0.bundleID) }, uniquingKeysWith: { first, _ in first }),
                           expected, "later: \(context)")
            let missing = FreezeScope.verify(plan, after: later, stopped: stopped)
            XCTAssertEqual(missing, expected.keys.filter { !stopped.contains($0) }.sorted(), "later: \(context)")
            let laterByPid = Dictionary(later.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
            for pid in missing {
                XCTAssertTrue(again.records.contains { $0.pid == pid && $0.startTime == laterByPid[pid]?.startTime },
                              "every pid the second pass stops has a record first: \(context)")
            }
            let everything = plan.records + again.records
            XCTAssertEqual(FreezeScope.thawTargets(everything, in: later),
                           Array(Set(everything.filter { $0.pid > 1 && laterByPid[$0.pid]?.startTime == $0.startTime }.map(\.pid))).sorted(),
                           "later: \(context)")
        }
    }
}
