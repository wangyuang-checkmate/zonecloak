import XCTest
@testable import ZCCore

/// FreezeScope v2 (spec v2 §2.6): the paths the helper resolved when an app was protected, Apple's
/// own app folders, and the resource coalition of each protected app's main process (W1), which
/// holds the processes that work for the app outside its process tree.
final class FreezeScopeCoalitionTests: XCTestCase {
    private let user: UInt32 = 501

    private let cryptexSafari = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
    private var safariExe: String { cryptexSafari + "/Contents/MacOS/Safari" }
    private var safari: ProtectedApp {
        ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app", resolvedBundlePath: cryptexSafari,
                     resolvedExecutable: safariExe)
    }
    private let mail = ProtectedApp(bundleID: "com.apple.mail", bundlePath: "/System/Applications/Mail.app",
                                    resolvedBundlePath: "/System/Applications/Mail.app",
                                    resolvedExecutable: "/System/Applications/Mail.app/Contents/MacOS/Mail")
    private let telegram = ProtectedApp(bundleID: "org.telegram.desktop", bundlePath: "/Applications/Telegram.app",
                                        resolvedBundlePath: "/Applications/Telegram.app",
                                        resolvedExecutable: "/Applications/Telegram.app/Contents/MacOS/Telegram")
    private let iterm = ProtectedApp(bundleID: "com.googlecode.iterm2", bundlePath: "/Applications/iTerm.app")

    // WebKit's services, as the cryptex on macOS 26 and 27 holds them, and an AppKit service.
    private let webKit = "/System/Volumes/Preboot/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/"
    private var webContent: String { webKit + "com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent" }
    private var networking: String { webKit + "com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking" }
    private let openSavePanel = "/System/Library/Frameworks/AppKit.framework/Versions/C/XPCServices/"
        + "com.apple.appkit.xpc.openAndSavePanelService.xpc/Contents/MacOS/com.apple.appkit.xpc.openAndSavePanelService"

    private let zoneCloak = "/Applications/ZoneCloak.app"
    private let helperProgram = "/Library/PrivilegedHelperTools/dev.lumen.helper"
    private let vpnClient = "/Applications/Clash Verge.app"

    private let safariCoalition: UInt64 = 4_101
    private let vpnCoalition: UInt64 = 4_200

    private func process(_ pid: Int32, _ path: String?, parent: Int32 = 1, uid: UInt32? = nil, name: String? = nil,
                         start: Timestamp? = nil, coalition: UInt64? = nil) -> ProcessEntry {
        let file = path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? "unknown"
        return ProcessEntry(pid: pid, ppid: parent, uid: uid ?? user, executablePath: path, name: name ?? String(file.prefix(16)),
                            startTime: start ?? 1_000 + Double(pid), coalition: coalition)
    }

    private var launchd: ProcessEntry { process(1, "/sbin/launchd", parent: 0, uid: 0, start: 10, coalition: 1) }

    private func freeze(_ table: [ProcessEntry], apps: [ProtectedApp]? = nil, excludedCoalitions: Set<UInt64> = []) -> FreezePlan {
        FreezeScope.plan(table, apps: apps ?? [safari, telegram, iterm], consoleUID: user,
                         excludedPathPrefixes: [zoneCloak, helperProgram, vpnClient], excludedNames: FreezeScope.clientCoreNames,
                         excludedCoalitions: excludedCoalitions)
    }

    /// Safari as round 2 found it on 15, 26 and 27: the main process runs from the cryptex, and
    /// its web content, networking and the panels it opens run from /System, started by launchd,
    /// in Safari's coalition.
    private func safariTable() -> [ProcessEntry] {
        [
            launchd,
            process(100, safariExe, coalition: safariCoalition),
            process(101, webContent, coalition: safariCoalition),
            process(102, webContent, coalition: safariCoalition),
            process(103, networking, coalition: safariCoalition),
            process(104, openSavePanel, coalition: safariCoalition),
        ]
    }

    // MARK: - Safari and its coalition

    func testSafariFromTheCryptexIsFrozenWithItsWebContentAndNetworking() {
        let plan = freeze(safariTable())
        XCTAssertEqual(plan.targets, [100, 101, 102, 103, 104])
        XCTAssertEqual(plan.byApp, ["com.apple.Safari": [100, 101, 102, 103, 104]])
        // The check after the freeze and the thaw know them too.
        XCTAssertEqual(FreezeScope.verify(plan, after: safariTable(), stopped: []), [100, 101, 102, 103, 104])
        XCTAssertEqual(FreezeScope.thawTargets(plan.records, in: safariTable()), [100, 101, 102, 103, 104])
    }

    /// The protected list as the agent sends it, before the helper resolved anything: the bundle
    /// in /Applications does not hold the cryptex path, and nothing under /System is stopped by
    /// the old rules. Hence the helper resolves when an app is protected.
    func testWithoutItsResolvedPathsSafariIsNotFrozen() {
        let unresolved = ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app")
        XCTAssertEqual(freeze(safariTable(), apps: [unresolved]).targets, [])
    }

    func testAnAppInSystemApplicationsIsFrozenOnceTheHelperResolvedItThere() {
        let mailExe = "/System/Applications/Mail.app/Contents/MacOS/Mail"
        let table = [launchd, process(200, mailExe, coalition: 77), process(201, webContent, coalition: 77)]
        XCTAssertEqual(freeze(table, apps: [mail]).targets, [200, 201])
        // Declared there but not resolved: the old rules, which stop nothing under /System.
        XCTAssertEqual(freeze(table, apps: [ProtectedApp(bundleID: "com.apple.mail", bundlePath: "/System/Applications/Mail.app")]).targets, [])
    }

    // MARK: - What a coalition does not reach

    func testAVPNClientsWebKitProcessesAreNeverFrozen() {
        let table = safariTable() + [
            process(300, vpnClient + "/Contents/MacOS/clash-verge", coalition: vpnCoalition),
            process(301, webContent, coalition: vpnCoalition),
            process(302, networking, coalition: vpnCoalition),
            process(303, vpnClient + "/Contents/MacOS/verge-mihomo", parent: 300, coalition: vpnCoalition),
        ]
        XCTAssertEqual(freeze(table, excludedCoalitions: [vpnCoalition]).targets, [100, 101, 102, 103, 104])
        // Even with the client on the protected list, resolved, nothing of it is stopped: the
        // exclusions win.
        let client = ProtectedApp(bundleID: "io.github.clash-verge-rev.clash-verge-rev", bundlePath: vpnClient, resolvedBundlePath: vpnClient,
                                  resolvedExecutable: vpnClient + "/Contents/MacOS/clash-verge")
        XCTAssertEqual(freeze(table, apps: [safari, client], excludedCoalitions: [vpnCoalition]).targets, [100, 101, 102, 103, 104])
        // The client's web views are never the protected app's, whatever coalition is excluded or not.
        XCTAssertEqual(freeze(table).targets, [100, 101, 102, 103, 104])
    }

    func testAnotherAppsWebKitProcessesAreNeverFrozen() {
        let table = safariTable() + [
            process(400, "/Applications/Notes Plus.app/Contents/MacOS/Notes Plus", coalition: 4_400),
            process(401, webContent, coalition: 4_400),
            process(402, networking, coalition: 4_400),
            process(403, webContent, coalition: nil),
        ]
        XCTAssertEqual(freeze(table).targets, [100, 101, 102, 103, 104])
    }

    func testExclusionsWinOverACoalition() {
        // A coalition named as a VPN client's: nothing in it is stopped, the main process included.
        XCTAssertEqual(freeze(safariTable(), excludedCoalitions: [safariCoalition]).targets, [])
        // ZoneCloak and the helper in a protected app's coalition (they never are, but the rule holds).
        let table = safariTable() + [process(105, zoneCloak + "/Contents/MacOS/zonecloak", coalition: safariCoalition),
                                     process(106, helperProgram, uid: user, coalition: safariCoalition),
                                     process(107, "/opt/homebrew/bin/mihomo", coalition: safariCoalition)]
        XCTAssertEqual(freeze(table).targets, [100, 101, 102, 103, 104])
    }

    func testOnlyTheUsersOwnProcessesAboveLaunchdAreMembers() {
        let table = safariTable() + [
            process(110, webContent, uid: 0, coalition: safariCoalition),
            process(111, webContent, uid: 502, coalition: safariCoalition),
            process(112, webContent, start: .nan, coalition: safariCoalition),
            process(0, webContent, parent: 0, coalition: safariCoalition),
            process(-1, webContent, coalition: safariCoalition),
        ]
        XCTAssertEqual(freeze(table).targets, [100, 101, 102, 103, 104])
        // launchd in a protected coalition (it never is): never.
        var odd = safariTable()
        odd[0] = process(1, "/sbin/launchd", parent: 0, uid: 0, start: 10, coalition: safariCoalition)
        XCTAssertEqual(freeze(odd).targets, [100, 101, 102, 103, 104])
    }

    /// Only /System is opened by a coalition: what lies under /usr, /bin, /sbin or /Library/Apple
    /// is never stopped, member or not.
    func testMembershipLiftsTheSystemRuleUnderSystemOnly() {
        let table = safariTable() + [
            process(120, "/usr/libexec/xpcproxy", coalition: safariCoalition),
            process(121, "/bin/zsh", coalition: safariCoalition),
            process(122, "/sbin/mount", coalition: safariCoalition),
            process(123, "/Library/Apple/System/Library/PrivateFrameworks/X.framework/x", coalition: safariCoalition),
            process(124, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", coalition: 9_999),
            process(125, "/System/Library/PrivateFrameworks/Y.framework/XPCServices/y.xpc/Contents/MacOS/y", coalition: safariCoalition),
        ]
        XCTAssertEqual(freeze(table).targets, [100, 101, 102, 103, 104, 125])
    }

    func testABundleResolvedUnderSystemOutsideApplesAppFoldersIsNeverFrozenNorGivesMembers() {
        let finder = ProtectedApp(bundleID: "com.apple.finder", bundlePath: "/System/Library/CoreServices/Finder.app",
                                  resolvedBundlePath: "/System/Library/CoreServices/Finder.app",
                                  resolvedExecutable: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder")
        let table = [launchd, process(130, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", coalition: 130),
                     process(131, openSavePanel, coalition: 130), process(132, nil, parent: 130, coalition: 130)]
        XCTAssertEqual(freeze(table, apps: [finder]).targets, [132], "only what it started whose program cannot be read")
        // A resolved path that only begins like an Apple folder is none.
        let lookalike = ProtectedApp(bundleID: "com.example.x", bundlePath: "/Applications/X.app",
                                     resolvedBundlePath: "/System/Applications2/X.app")
        XCTAssertEqual(freeze([process(140, "/System/Applications2/X.app/Contents/MacOS/X", coalition: 140),
                               process(141, webContent, coalition: 140)], apps: [lookalike]).targets, [])
    }

    func testTheResolvedExecutableIsAMainProcessByItsWholePath() {
        // Spelled with another case and a doubled slash: the same file on a Mac.
        let table = [launchd, process(150, "/system/volumes/preboot/cryptexes/app/system/applications//safari.app/Contents/MacOS/Safari",
                                      coalition: 150),
                     process(151, webContent, coalition: 150),
                     // Another program inside the resolved bundle is Safari's too.
                     process(152, safariExe + "2", coalition: 9_998),
                     // A bundle whose name only begins like it is not.
                     process(153, cryptexSafari + "2/Contents/MacOS/Safari", coalition: 9_997),
                     process(154, webContent, coalition: 9_997)]
        XCTAssertEqual(freeze(table, apps: [safari]).targets, [150, 151, 152])
    }

    // MARK: - Without a coalition

    func testAProcessWithoutACoalitionIsJudgedByTheOtherRulesOnly() {
        let table = [
            launchd,
            process(100, safariExe, coalition: nil),
            process(101, webContent, coalition: safariCoalition),
            process(102, webContent, coalition: nil),
            process(103, nil, parent: 100, coalition: nil),
        ]
        // Safari itself by its resolved path, what it started whose program cannot be read; no
        // members, since no main process gives a coalition.
        XCTAssertEqual(freeze(table).targets, [100, 103])
    }

    func testAProgramFromElsewhereInAnAppsCoalitionIsFrozenWithIt() {
        let telegramExe = "/Applications/Telegram.app/Contents/MacOS/Telegram"
        let table = [launchd, process(160, telegramExe, coalition: 160),
                     process(161, "/opt/homebrew/bin/node", parent: 160, coalition: 160),
                     process(162, "/opt/homebrew/bin/node", parent: 160, coalition: nil)]
        XCTAssertFalse(telegram.includeForeignChildren)
        // The kernel counts the first as working for Telegram; the second, whose coalition is not
        // known, is judged by the old rule: a program from elsewhere stays out unless asked for.
        XCTAssertEqual(freeze(table).targets, [160, 161])
    }

    // MARK: - Exclusions in the tree

    /// A VPN core started from a protected terminal shares the terminal's coalition, and so does
    /// everything it starts: nothing counts as the terminal's through the core.
    func testNothingIsAMemberThroughAnExcludedProcess() {
        let itermExe = "/Applications/iTerm.app/Contents/MacOS/iTerm2"
        let table = [
            launchd,
            process(300, itermExe, coalition: 300),
            process(301, "/bin/zsh", parent: 300, coalition: 300),
            process(302, "/opt/homebrew/bin/mihomo", parent: 301, coalition: 300),
            process(303, "/opt/homebrew/libexec/mihomo-plugin", parent: 302, coalition: 300),
            process(304, nil, parent: 303, coalition: 300),
            process(305, zoneCloak + "/Contents/MacOS/zonecloak", parent: 301, coalition: 300),
            process(306, nil, parent: 305, coalition: 300),
            process(307, "/opt/homebrew/bin/node", parent: 301, coalition: 300),
            process(308, nil, parent: 307, coalition: 300),
        ]
        XCTAssertEqual(freeze(table).targets, [300, 307, 308])
    }

    func testALoopOfParentsThroughAnExcludedProcessBlocksItsMembersToo() {
        // A table read while pids were reused: 500 → 501 → 502 → 500, with 501 a VPN core. Each
        // other process on the loop has the core above it.
        let table = [
            launchd,
            process(100, safariExe, coalition: safariCoalition),
            process(500, webContent, parent: 502, coalition: safariCoalition),
            process(501, "/opt/homebrew/bin/mihomo", parent: 500, coalition: safariCoalition),
            process(502, webContent, parent: 501, coalition: safariCoalition),
            process(503, webContent, parent: 500, coalition: safariCoalition),
        ]
        XCTAssertEqual(freeze(table).targets, [100])
        // Without the core on the loop, they are members.
        var plain = table
        plain[3] = process(501, webContent, parent: 500, coalition: safariCoalition)
        XCTAssertEqual(freeze(plain).targets, [100, 500, 501, 502, 503])
    }

    // MARK: - Tables that contradict themselves

    func testAProcessListedTwiceIsAMemberOnlyWhenEveryListingSaysSo() {
        let twice = [process(170, webContent, coalition: safariCoalition), process(170, webContent, coalition: 9_000)]
        XCTAssertEqual(freeze(safariTable() + twice).targets, [100, 101, 102, 103, 104])
        // A listing in an excluded coalition keeps the pid from being stopped, whatever the others say.
        let excluded = [process(171, webContent, coalition: safariCoalition), process(171, webContent, coalition: vpnCoalition)]
        XCTAssertEqual(freeze(safariTable() + excluded, excludedCoalitions: [vpnCoalition]).targets, [100, 101, 102, 103, 104])
        // Listed twice alike: once.
        let alike = [process(172, webContent, coalition: safariCoalition), process(172, webContent, coalition: safariCoalition)]
        XCTAssertEqual(freeze(safariTable() + alike).targets, [100, 101, 102, 103, 104, 172])
    }

    func testTwoAppsInOneCoalitionGiveItToOneOfThemWhateverTheOrder() {
        let telegramExe = "/Applications/Telegram.app/Contents/MacOS/Telegram"
        let table = [launchd, process(100, safariExe, coalition: 7), process(180, telegramExe, coalition: 7),
                     process(181, webContent, coalition: 7)]
        let plan = freeze(table)
        XCTAssertEqual(plan.byApp, ["com.apple.Safari": [100, 181], "org.telegram.desktop": [180]])
        XCTAssertEqual(freeze(table.reversed()), plan)
    }

    // MARK: - Later passes

    func testTheCheckFindsWebContentThatAppearedSinceThePlan() {
        let plan = freeze(safariTable())
        // A new tab: a new web content process in Safari's coalition, and one in another app's.
        let later = safariTable() + [process(190, webContent, coalition: safariCoalition), process(191, webContent, coalition: 5_000)]
        XCTAssertEqual(FreezeScope.verify(plan, after: later, stopped: [100, 101, 102, 103, 104]), [190])
        let again = FreezeScope.replan(plan, after: later)
        XCTAssertTrue(again.records.contains(FrozenRecord(pid: 190, startTime: 1_190, bundleID: "com.apple.Safari")))
        // Safari has quit meanwhile: its coalition has no main process, and what is left of it
        // under /System is not stopped any more.
        let quit = Array(later.dropFirst(2))
        XCTAssertEqual(FreezeScope.verify(plan, after: quit, stopped: []), [])
        // The thaw still continues exactly what was stopped.
        XCTAssertEqual(FreezeScope.thawTargets(plan.records + again.records, in: quit), [101, 102, 103, 104, 190])
    }

    // MARK: - Files and printing

    func testWhatIsSavedReadsBackAndOlderFilesStillRead() throws {
        let plan = freeze(safariTable(), excludedCoalitions: [vpnCoalition])
        XCTAssertEqual(try JSONDecoder().decode(FreezePlan.self, from: JSONEncoder().encode(plan)), plan)
        XCTAssertEqual(try JSONDecoder().decode(ProtectedApp.self, from: JSONEncoder().encode(safari)), safari)
        XCTAssertEqual(try JSONDecoder().decode(ProcessEntry.self, from: JSONEncoder().encode(safariTable()[1])), safariTable()[1])
        // Written before these fields existed.
        let rules = try JSONDecoder().decode(FreezeRules.self, from: Data(#"""
            {"apps":[{"bundleID":"org.telegram.desktop","bundlePath":"/Applications/Telegram.app"}],"consoleUID":501,
             "excludedPathPrefixes":[],"excludedNames":[]}
            """#.utf8))
        XCTAssertEqual(rules.excludedCoalitions, [])
        XCTAssertNil(rules.apps[0].resolvedBundlePath)
        XCTAssertNil(rules.apps[0].resolvedExecutable)
        let entry = try JSONDecoder().decode(ProcessEntry.self, from: Data(#"""
            {"pid":5,"ppid":1,"uid":501,"executablePath":"/x","name":"x","startTime":7}
            """#.utf8))
        XCTAssertNil(entry.coalition)
    }

    func testNothingPrintedNamesTheResolvedPaths() {
        for value in [safari as Any, safariTable()[1], freeze(safariTable(), excludedCoalitions: [vpnCoalition]).rules] {
            var dumped = ""
            dump(value, to: &dumped)
            for text in [String(describing: value), String(reflecting: value), dumped] {
                for secret in ["safari", "cryptex", "webkit", "4101", "4200"] {
                    XCTAssertFalse(text.lowercased().contains(secret), "\(secret) in \(text)")
                }
            }
        }
    }

    // MARK: - Random tables

    private struct Program {
        var path: String?
        var name: String
    }

    /// The rules of v2, worked out by hand for one table: which app each process is frozen for.
    private func expectedOwners(_ table: [ProcessEntry], apps: [ProtectedApp], excludedCoalitions: Set<UInt64>) -> [Int32: BundleID] {
        func lower(_ path: String) -> [String] {
            var parts: [String] = []
            for part in path.split(separator: "/") {
                switch part {
                case ".": continue
                case "..": if !parts.isEmpty { parts.removeLast() }
                default: parts.append(part.lowercased())
                }
            }
            return parts
        }
        func holds(_ prefix: String, _ path: [String]) -> Bool { path.starts(with: lower(prefix)) }
        func inContents(_ bundle: String, _ path: [String]) -> Bool {
            let b = lower(bundle)
            return path.count >= b.count + 2 && path.starts(with: b + ["contents"])
        }
        let excludedPaths = [zoneCloak, helperProgram, vpnClient]
        let coreNames = Set(FreezeScope.clientCoreNames.map { String(decoding: Array($0.utf8.prefix(16)), as: UTF8.self) })
        func excluded(_ e: ProcessEntry) -> Bool {
            if coreNames.contains(String(decoding: Array(e.name.utf8.prefix(16)), as: UTF8.self)) { return true }
            if let p = e.executablePath, p.hasPrefix("/"), excludedPaths.contains(where: { holds($0, lower(p)) }) { return true }
            return e.coalition.map(excludedCoalitions.contains) ?? false
        }
        // The app whose program it is, and whether that lifts the system rule.
        func own(_ e: ProcessEntry) -> (app: BundleID, apple: Bool)? {
            guard let p = e.executablePath, p.hasPrefix("/") else { return nil }
            let path = lower(p)
            let appleDirs = FreezeScope.appleAppDirectories
            for app in apps where app.resolvedExecutable.map(lower) == path {
                return (app.bundleID, appleDirs.contains { holds($0, path) })
            }
            var best: (depth: Int, app: BundleID, apple: Bool)?
            for app in apps {
                for (bundle, resolved) in [(app.bundlePath, false), (app.resolvedBundlePath, true)] {
                    guard let bundle = bundle, bundle.hasPrefix("/"), inContents(bundle, path) else { continue }
                    let depth = lower(bundle).count
                    let apple = resolved && appleDirs.contains { holds($0, lower(bundle)) }
                    if best == nil || depth > best!.depth || (depth == best!.depth && app.bundleID < best!.app)
                        || (depth == best!.depth && app.bundleID == best!.app && apple && !best!.apple) {
                        best = (depth, app.bundleID, apple)
                    }
                }
            }
            return best.map { ($0.app, $0.apple) }
        }
        func underSystem(_ e: ProcessEntry) -> Bool {
            guard let p = e.executablePath, p.hasPrefix("/") else { return false }
            return FreezeScope.systemDirectories.contains { holds($0, lower(p)) } && own(e)?.apple != true
        }
        func liftable(_ e: ProcessEntry) -> Bool {
            guard let p = e.executablePath, p.hasPrefix("/") else { return true }
            return holds("/System", lower(p))
        }
        func owned(_ e: ProcessEntry) -> Bool { e.pid > 1 && e.uid == user }
        let byPid = Dictionary(table.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var coalitionApp: [UInt64: BundleID] = [:]
        for e in table where !excluded(e) && owned(e) && !underSystem(e) {
            guard let app = own(e)?.app, let c = e.coalition else { continue }
            if let have = coalitionApp[c], have <= app { continue }
            coalitionApp[c] = app
        }
        let foreign = Set(apps.filter(\.includeForeignChildren).map(\.bundleID))
        func ancestors(_ e: ProcessEntry) -> [ProcessEntry] {
            var out: [ProcessEntry] = []
            var visited: Set<Int32> = [e.pid]
            var child = e
            while child.ppid != child.pid, visited.insert(child.ppid).inserted, let parent = byPid[child.ppid] {
                out.append(parent)
                child = parent
            }
            return out
        }
        func blocked(_ e: ProcessEntry) -> Bool { ancestors(e).contains(where: excluded) }
        func appOf(_ e: ProcessEntry) -> BundleID? {
            guard !excluded(e) else { return nil }
            return own(e)?.app ?? (blocked(e) ? nil : e.coalition.flatMap { coalitionApp[$0] })
        }
        var owners: [Int32: BundleID] = [:]
        for e in table {
            guard !excluded(e), owned(e), e.startTime.isFinite else { continue }
            let member = blocked(e) ? nil : e.coalition.flatMap { coalitionApp[$0] }
            if underSystem(e) && !(liftable(e) && member != nil) { continue }
            if let app = own(e)?.app ?? member {
                owners[e.pid] = app
                continue
            }
            let readable = e.executablePath?.hasPrefix("/") == true
            for parent in ancestors(e) {
                if excluded(parent) { break }
                if let app = appOf(parent), !readable || foreign.contains(app) {
                    owners[e.pid] = app
                    break
                }
            }
        }
        return owners
    }

    func testRandomTablesWithCoalitionsFreezeExactlyWhatTheRulesSay() {
        let programs = [
            Program(path: nil, name: "worker"),
            Program(path: safariExe, name: "Safari"),
            Program(path: webContent, name: "com.apple.WebKi"),
            Program(path: networking, name: "com.apple.WebKi"),
            Program(path: openSavePanel, name: "com.apple.appki"),
            Program(path: "/Applications/Telegram.app/Contents/MacOS/Telegram", name: "Telegram"),
            Program(path: "/Applications/Telegram.app/Contents/Frameworks/H.app/Contents/MacOS/H", name: "H"),
            Program(path: "/Applications/iTerm.app/Contents/MacOS/iTerm2", name: "iTerm2"),
            Program(path: "/System/Applications/Mail.app/Contents/MacOS/Mail", name: "Mail"),
            Program(path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", name: "Finder"),
            Program(path: "/usr/libexec/xpcproxy", name: "xpcproxy"),
            Program(path: "/bin/zsh", name: "zsh"),
            Program(path: "/opt/homebrew/bin/node", name: "node"),
            Program(path: "/opt/homebrew/bin/mihomo", name: "mihomo"),
            Program(path: vpnClient + "/Contents/MacOS/clash-verge", name: "clash-verge"),
            Program(path: zoneCloak + "/Contents/MacOS/ZoneCloak", name: "ZoneCloak"),
        ]
        let coalitions: [UInt64?] = [nil, 1, 2, 3, 4]
        for seed in ChaosRandom.spaced(20_261_206, 400) {
            var random = ChaosRandom(seed: seed)
            var apps = [safari, telegram, iterm, mail]
            apps[1].includeForeignChildren = random.chance(0.5)
            apps[2].includeForeignChildren = random.chance(0.5)
            if random.chance(0.3) { apps[0] = ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app") }
            let excludedCoalitions: Set<UInt64> = random.chance(0.4) ? [random.pick([1, 2, 3, 4])] : []

            var pids: [Int32] = []
            var used: Set<Int32> = []
            let size = 2 + random.below(30)
            while pids.count < size {
                let pid: Int32 = random.chance(0.04) ? random.pick([1, 0, -1]) : Int32(2 + random.below(200))
                if used.insert(pid).inserted { pids.append(pid) }
            }
            var table: [ProcessEntry] = []
            for (index, pid) in pids.enumerated() {
                let program = random.pick(programs)
                let parent: Int32
                switch random.below(10) {
                case 0..<6 where index > 0: parent = pids[random.below(index)]
                case 6: parent = pid
                case 7: parent = Int32(random.below(250))
                default: parent = 1
                }
                let uid: UInt32 = random.chance(0.8) ? user : random.pick([0, 502])
                let start = random.chance(0.03) ? Double.nan : random.uniform(1_000, 2_000)
                table.append(ProcessEntry(pid: pid, ppid: parent, uid: uid, executablePath: program.path, name: program.name,
                                          startTime: start, coalition: random.pick(coalitions)))
            }
            let plan = freeze(table, apps: apps, excludedCoalitions: excludedCoalitions)
            let context = "seed \(seed)"
            XCTAssertEqual(Dictionary(plan.records.map { ($0.pid, $0.bundleID) }, uniquingKeysWith: { first, _ in first }),
                           expectedOwners(table, apps: apps, excludedCoalitions: excludedCoalitions), context)
            var shuffled = table
            for index in shuffled.indices.reversed() { shuffled.swapAt(index, random.below(index + 1)) }
            XCTAssertEqual(freeze(shuffled, apps: apps, excludedCoalitions: excludedCoalitions), plan, "order: \(context)")
            XCTAssertEqual(FreezeScope.replan(plan, after: table), plan, context)
            XCTAssertEqual(FreezeScope.verify(plan, after: table, stopped: Set(plan.targets)), [], context)
        }
    }
}
