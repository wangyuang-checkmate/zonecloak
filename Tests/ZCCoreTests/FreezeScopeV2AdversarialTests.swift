import XCTest
@testable import ZCCore

/// FreezeScope v2 (spec v2 §2.6), read adversarially: Safari from the cryptex with pids reused
/// under it, WebKit processes of a VPN client and of other apps in every arrangement of coalitions
/// and exclusions, the /System rule (lifted only through a protected app's coalition or for an
/// Apple app the helper resolved), and coalition ids the kernel gives for "none".
final class FreezeScopeV2AdversarialTests: XCTestCase {
    private let user: UInt32 = 501

    private let cryptexSafari = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
    private var safariExe: String { cryptexSafari + "/Contents/MacOS/Safari" }
    private var safari: ProtectedApp {
        ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app", resolvedBundlePath: cryptexSafari,
                     resolvedExecutable: safariExe)
    }
    private let webKit = "/System/Volumes/Preboot/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/"
    private var webContent: String { webKit + "com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent" }
    private var networking: String { webKit + "com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking" }
    private let zoneCloak = "/Applications/ZoneCloak.app"
    private let helperProgram = "/Library/PrivilegedHelperTools/dev.lumen.helper"
    private let vpnClient = "/Applications/Clash Verge.app"

    private let safariCoalition: UInt64 = 4_101

    private func process(_ pid: Int32, _ path: String?, parent: Int32 = 1, uid: UInt32? = nil, start: Timestamp? = nil,
                         coalition: UInt64? = nil, name: String? = nil) -> ProcessEntry {
        let file = path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? "unknown"
        return ProcessEntry(pid: pid, ppid: parent, uid: uid ?? user, executablePath: path, name: name ?? String(file.prefix(16)),
                            startTime: start ?? 1_000 + Double(pid), coalition: coalition)
    }

    private var launchd: ProcessEntry { process(1, "/sbin/launchd", parent: 0, uid: 0, start: 10, coalition: 1) }

    private func freeze(_ table: [ProcessEntry], apps: [ProtectedApp]? = nil, excludedCoalitions: Set<UInt64> = []) -> FreezePlan {
        FreezeScope.plan(table, apps: apps ?? [safari], consoleUID: user, excludedPathPrefixes: [zoneCloak, helperProgram, vpnClient],
                         excludedNames: FreezeScope.clientCoreNames, excludedCoalitions: excludedCoalitions)
    }

    // MARK: - Safari and pids reused

    /// Safari is frozen with its web content; then a web content process exits and its pid goes to
    /// another app's web content (another coalition, another start time). The check after the
    /// freeze must not ask to stop it, and the thaw must not continue it.
    func testAPidOfSafarisWebContentReusedByAnotherAppIsNeitherStoppedNorContinued() {
        let table = [launchd, process(100, safariExe, coalition: safariCoalition), process(101, webContent, coalition: safariCoalition),
                     process(102, networking, coalition: safariCoalition)]
        let plan = freeze(table)
        XCTAssertEqual(plan.targets, [100, 101, 102])
        let later = [launchd, process(100, safariExe, coalition: safariCoalition), process(102, networking, coalition: safariCoalition),
                     process(300, "/Applications/Notes Plus.app/Contents/MacOS/Notes Plus", coalition: 9_000),
                     process(101, webContent, parent: 1, start: 9_999, coalition: 9_000)]
        XCTAssertEqual(FreezeScope.verify(plan, after: later, stopped: [100, 102]), [])
        XCTAssertEqual(FreezeScope.replan(plan, after: later).targets, [100, 102])
        XCTAssertEqual(FreezeScope.thawTargets(plan.records, in: later), [100, 102])
        // Reused by a process of Safari's coalition: it is Safari's (a new web content process).
        let reusedBySafari = [launchd, process(100, safariExe, coalition: safariCoalition),
                              process(101, webContent, start: 9_999, coalition: safariCoalition)]
        XCTAssertEqual(FreezeScope.verify(plan, after: reusedBySafari, stopped: [100]), [101])
        // ...but the thaw continues only what was stopped: the old 101 is gone.
        XCTAssertEqual(FreezeScope.thawTargets(plan.records, in: reusedBySafari), [100])
    }

    /// Safari's main process quit and its pid went to a root daemon: nothing of that pid is ours.
    func testAMainProcessPidReusedByRootGivesNoCoalition() {
        let table = [launchd, process(100, safariExe, uid: 0, start: 5_000, coalition: safariCoalition),
                     process(101, webContent, coalition: safariCoalition)]
        XCTAssertEqual(freeze(table).targets, [])
    }

    // MARK: - WebKit processes that are never the protected app's

    /// A VPN client whose window is a web view, with its coalition not named as excluded (the
    /// helper could not read it): its WebKit processes are still in its own coalition, never in a
    /// protected app's, and under /System: never stopped.
    func testAVPNClientsWebKitIsNeverFrozenEvenWithoutItsCoalitionExcluded() {
        let table = [launchd, process(100, safariExe, coalition: safariCoalition), process(101, webContent, coalition: safariCoalition),
                     process(300, vpnClient + "/Contents/MacOS/clash-verge", coalition: 4_200),
                     process(301, webContent, coalition: 4_200), process(302, networking, coalition: 4_200),
                     process(303, webContent, coalition: nil)]
        XCTAssertEqual(freeze(table).targets, [100, 101])
        XCTAssertEqual(freeze(table, excludedCoalitions: [4_200]).targets, [100, 101])
    }

    /// Another app on the protected list whose main process's coalition could not be read: its
    /// WebKit processes run under /System in a coalition nothing ties to it. They are left alone
    /// (the window says web content cannot be frozen on this Mac), and so is everyone else's.
    func testWithoutTheMainProcesssCoalitionItsWebKitIsLeftAlone() {
        let notes = ProtectedApp(bundleID: "com.example.notes", bundlePath: "/Applications/Notes Plus.app",
                                 resolvedBundlePath: "/Applications/Notes Plus.app",
                                 resolvedExecutable: "/Applications/Notes Plus.app/Contents/MacOS/Notes Plus")
        let table = [launchd, process(400, "/Applications/Notes Plus.app/Contents/MacOS/Notes Plus", coalition: nil),
                     process(401, webContent, parent: 1, coalition: 4_400), process(402, webContent, parent: 400, coalition: nil)]
        XCTAssertEqual(freeze(table, apps: [notes]).targets, [400])
    }

    // MARK: - The /System rule

    /// A process under /System is stopped only as a member of a protected app's coalition, or as
    /// an Apple app's main process as the helper resolved it; the user's other system programs
    /// never, whatever their tree; what lies under /usr, /bin, /sbin or /Library/Apple never, even
    /// in the coalition.
    func testUnderSystemOnlyThroughTheCoalitionOrTheResolvedAppleApp() {
        let table = [
            launchd,
            process(100, safariExe, coalition: safariCoalition),
            process(101, webContent, coalition: safariCoalition),
            // Started by Safari, under /System, in no coalition that could be read.
            process(110, "/System/Library/PrivateFrameworks/SafariShared.framework/Versions/A/XPCServices/x.xpc/Contents/MacOS/x",
                    parent: 100, coalition: nil),
            // In Safari's coalition, under the system directories the coalition does not lift.
            process(111, "/usr/libexec/xpcproxy", coalition: safariCoalition),
            process(112, "/bin/sh", parent: 100, coalition: safariCoalition),
            process(113, "/sbin/mount", coalition: safariCoalition),
            process(114, "/Library/Apple/System/Library/CoreServices/XProtect.app/Contents/MacOS/XProtect", coalition: safariCoalition),
            // The user's session, under /System, in coalitions of their own.
            process(120, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", coalition: 50),
            process(121, "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", coalition: 51),
            process(122, "/System/Library/CoreServices/SystemUIServer.app/Contents/MacOS/SystemUIServer", coalition: 52),
            process(123, "/System/Applications/Mail.app/Contents/MacOS/Mail", coalition: 53),
        ]
        XCTAssertEqual(freeze(table).targets, [100, 101])
        // With includeForeignChildren, the descendants under /System are still the system's.
        var withChildren = safari
        withChildren.includeForeignChildren = true
        XCTAssertEqual(freeze(table, apps: [withChildren]).targets, [100, 101])
    }

    /// An Apple app protected but not resolved by the helper: its declared path is no licence to
    /// stop anything under /System, and its coalition gives no members.
    func testAnAppleAppTheHelperDidNotResolveGivesNothing() {
        let declared = ProtectedApp(bundleID: "com.apple.mail", bundlePath: "/System/Applications/Mail.app")
        let table = [launchd, process(123, "/System/Applications/Mail.app/Contents/MacOS/Mail", coalition: 53),
                     process(124, webContent, coalition: 53)]
        XCTAssertEqual(freeze(table, apps: [declared]).targets, [])
    }

    /// Paths as the kernel may spell them: other case, doubled slashes, "." components. The
    /// resolved Safari is still recognised, and a system program still is one.
    func testPathSpellingsDoNotChangeWhatIsAnAppleAppOrASystemProgram() {
        let table = [launchd,
                     process(100, "/System/Volumes//Preboot/./Cryptexes/App/System/Applications/SAFARI.app/Contents/MacOS/Safari",
                             coalition: safariCoalition),
                     process(101, "/system/library/frameworks/WebKit.framework/XPCServices/x.xpc/Contents/MacOS/x", coalition: 7),
                     process(102, webKit + "../XPCServices/./com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU",
                             coalition: safariCoalition),
                     // Climbs out of Apple's app folder: Finder, a program of the system.
                     process(103, cryptexSafari + "/../../../../../../../../System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
                             coalition: 50)]
        XCTAssertEqual(freeze(table).targets, [100, 102])
    }

    // MARK: - Coalition ids that are no coalition

    /// The kernel answers 0 for a task in no resource coalition (task_coalition_ids), as for an
    /// exiting one. Zero is no coalition: a main process in "coalition 0" must not make every
    /// other process the kernel answers 0 for (the user's system programs among them) a member.
    func testCoalitionZeroIsNoCoalition() {
        let table = [launchd, process(100, safariExe, coalition: 0), process(101, webContent, coalition: 0),
                     process(120, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", coalition: 0),
                     process(121, "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", coalition: 0)]
        XCTAssertEqual(freeze(table).targets, [100])
        // Nor does an excluded "coalition 0" (a VPN client's that could not be read) exclude
        // everything the kernel answers 0 for: a process of the protected bundle is still its app's.
        let mixed = [launchd, process(100, safariExe, coalition: safariCoalition), process(101, webContent, coalition: safariCoalition),
                     process(102, cryptexSafari + "/Contents/XPCServices/x.xpc/Contents/MacOS/x", coalition: 0)]
        XCTAssertEqual(freeze(mixed, excludedCoalitions: [0]).targets, [100, 101, 102])
    }
}
