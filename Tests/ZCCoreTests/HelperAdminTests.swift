import XCTest
@testable import ZCCore

/// The helper's maintenance commands, the root-only channel to a running helper, the resolution of
/// a protected app, the self-test's result and the log's text (WP2).
final class HelperAdminTests: XCTestCase {
    // MARK: Commands

    func testTheCommandsTheInstallerAndCIUseAreUnderstood() {
        XCTAssertEqual(HelperAdminCommand.parse(["status"]), .status(json: false))
        XCTAssertEqual(HelperAdminCommand.parse(["status", "--json"]), .status(json: true))
        XCTAssertEqual(HelperAdminCommand.parse(["self-test", "--json"]), .selfTest(json: true))
        XCTAssertEqual(HelperAdminCommand.parse(["set-protected", "/Applications/Safari.app/", "/Applications/Firefox.app"]),
                       .setProtected(["/Applications/Safari.app", "/Applications/Firefox.app"]))
        XCTAssertEqual(HelperAdminCommand.parse(["set-protected"]), .setProtected([]))
        XCTAssertEqual(HelperAdminCommand.parse(["set-enabled", "on"]), .setEnabled(true))
        XCTAssertEqual(HelperAdminCommand.parse(["set-enabled", "off"]), .setEnabled(false))
        XCTAssertEqual(HelperAdminCommand.parse(["restore-all"]), .restoreAll)
    }

    func testAnythingElseIsRefused() {
        for arguments in [[], ["status", "--yaml"], ["set-enabled"], ["set-enabled", "yes"], ["restore-all", "now"],
                          ["set-protected", "Safari.app"], ["set-protected", "--json"], ["rm", "-rf"], ["self-test", "--json", "x"]] {
            XCTAssertNil(HelperAdminCommand.parse(arguments), "\(arguments)")
        }
        let many = ["set-protected"] + (0...HelperChannel.maxProtectedApps).map { "/Applications/A\($0).app" }
        XCTAssertNil(HelperAdminCommand.parse(many))
        XCTAssertTrue(HelperAdminCommand.parse(["set-enabled", "on"])!.changes)
        XCTAssertFalse(HelperAdminCommand.parse(["status"])!.changes)
    }

    func testARequestTravelsAsAFileAndComesBackTheSame() throws {
        for command in [HelperAdminCommand.status(json: true), .selfTest(json: false), .setProtected(["/Applications/Safari.app"]),
                        .setEnabled(false), .restoreAll] {
            let message = HelperAdminMessage(id: "4F1A-22", command: command)
            XCTAssertEqual(try JSONDecoder().decode(HelperAdminMessage.self, from: JSONEncoder().encode(message)), message)
        }
        XCTAssertThrowsError(try JSONDecoder().decode(HelperAdminMessage.self,
                                                      from: Data(#"{"id":"a","command":{"command":"setProtected","paths":["Safari.app"]}}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(HelperAdminMessage.self, from: Data(#"{"id":"a","command":{"command":"format"}}"#.utf8)))
    }

    func testOnlyPlainIDsNameFiles() {
        XCTAssertEqual(HelperAdminMessage.requestID(fileName: "request-4F1A-22.json"), "4F1A-22")
        XCTAssertNil(HelperAdminMessage.requestID(fileName: "request-../../x.json"))
        XCTAssertNil(HelperAdminMessage.requestID(fileName: "request-.json"))
        XCTAssertNil(HelperAdminMessage.requestID(fileName: "reply-4F1A.json"))
        XCTAssertNil(HelperAdminMessage.requestID(fileName: "request-a b.json"))
        XCTAssertNil(HelperAdminMessage.requestID(fileName: "request-é.json"))
        XCTAssertEqual(HelperAdminMessage.replyFile("x1"), "reply-x1.json")
    }

    // MARK: Bundles

    private func plist(_ entries: [String: Any]) -> Data {
        // swiftlint:disable:next force_try
        try! PropertyListSerialization.data(fromPropertyList: entries, format: .xml, options: 0)
    }

    func testTheIdentifierAndTheExecutableAreReadAndChecked() {
        let info = BundleInfo.parse(plist(["CFBundleIdentifier": "com.apple.Safari", "CFBundleExecutable": "Safari"]))
        XCTAssertEqual(info.identifier, "com.apple.Safari")
        XCTAssertEqual(info.executable, "Safari")
        let bad = BundleInfo.parse(plist(["CFBundleIdentifier": "not an id", "CFBundleExecutable": "../../bin/sh"]))
        XCTAssertNil(bad.identifier)
        XCTAssertNil(bad.executable)
        XCTAssertNil(BundleInfo.parse(Data("garbage".utf8)).identifier)
        XCTAssertNil(BundleInfo.parse(Data(count: BundleInfo.maxInfoBytes + 1)).identifier)
        XCTAssertEqual(BundleInfo.executablePath(bundle: "/Applications/X.app", name: "X"), "/Applications/X.app/Contents/MacOS/X")
        XCTAssertFalse(BundleInfo.isFileName("."))
        XCTAssertFalse(BundleInfo.isFileName("a\nb"))
    }

    // MARK: Resolving a protected app

    private let safari = ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app")
    private let cryptex = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
    private let home = "/Users/anna"

    func testSafariResolvesIntoTheCryptexWhenItIsRoots() {
        let result = ProtectedAppResolution.resolve(safari, realBundle: cryptex, realExecutable: cryptex + "/Contents/MacOS/Safari",
                                                    resolvedIdentifier: "com.apple.Safari", rootOwned: true, userHome: home)
        XCTAssertEqual(try result.get().resolvedBundlePath, cryptex)
        XCTAssertEqual(try result.get().resolvedExecutable, cryptex + "/Contents/MacOS/Safari")
        XCTAssertEqual(try result.get().bundlePath, "/Applications/Safari.app", "the chosen path is kept")
        // A copy in Apple's folders that is not root's is refused.
        let planted = ProtectedAppResolution.resolve(safari, realBundle: cryptex, realExecutable: cryptex + "/Contents/MacOS/Safari",
                                                     resolvedIdentifier: "com.apple.Safari", rootOwned: false, userHome: home)
        XCTAssertEqual(planted, .failure(.notRootOwned))
    }

    func testABundleThatSaysAnotherIdentifierOrLiesElsewhereIsRefused() {
        let app = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app")
        let real = "/Applications/Firefox.app"
        XCTAssertEqual(ProtectedAppResolution.resolve(app, realBundle: real, realExecutable: real + "/Contents/MacOS/firefox",
                                                      resolvedIdentifier: "com.example.evil", rootOwned: false, userHome: home),
                       .failure(.identifier))
        // A link in /Applications to a bundle somewhere else.
        XCTAssertEqual(ProtectedAppResolution.resolve(app, realBundle: "/tmp/Firefox.app", realExecutable: "/tmp/Firefox.app/Contents/MacOS/firefox",
                                                      resolvedIdentifier: "org.mozilla.firefox", rootOwned: false, userHome: home),
                       .failure(.path))
        // An executable that resolves outside the bundle.
        XCTAssertEqual(ProtectedAppResolution.resolve(app, realBundle: real, realExecutable: "/usr/local/bin/firefox",
                                                      resolvedIdentifier: "org.mozilla.firefox", rootOwned: false, userHome: home),
                       .failure(.path))
        XCTAssertEqual(ProtectedAppResolution.resolve(app, realBundle: nil, realExecutable: nil, resolvedIdentifier: nil, rootOwned: false,
                                                      userHome: home), .failure(.unreadable))
        // The user's own ~/Applications is a place an app may lie; another user's is not.
        let mine = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: home + "/Applications/Firefox.app")
        XCTAssertNoThrow(try ProtectedAppResolution.resolve(mine, realBundle: mine.bundlePath, realExecutable: mine.bundlePath + "/Contents/MacOS/firefox",
                                                            resolvedIdentifier: "org.mozilla.firefox", rootOwned: false, userHome: home).get())
        let theirs = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Users/bob/Applications/Firefox.app")
        XCTAssertEqual(ProtectedAppResolution.resolve(theirs, realBundle: theirs.bundlePath, realExecutable: theirs.bundlePath + "/Contents/MacOS/firefox",
                                                      resolvedIdentifier: "org.mozilla.firefox", rootOwned: false, userHome: home), .failure(.path))
    }

    func testClientsZoneCloakAndTheSessionsAppsAreNeverProtected() {
        for id in ["io.github.clash-verge-rev.clash-verge-rev", "app.zonecloak.ZoneCloak", "com.apple.finder", "com.apple.systempreferences"] {
            let app = ProtectedApp(bundleID: id, bundlePath: "/Applications/X.app")
            XCTAssertEqual(ProtectedAppResolution.resolve(app, realBundle: "/Applications/X.app", realExecutable: "/Applications/X.app/Contents/MacOS/X",
                                                          resolvedIdentifier: id, rootOwned: true, userHome: home), .failure(.notProtectable), id)
        }
    }

    func testAListIsResolvedWholeOrNotAtAll() {
        let firefox = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app")
        var asked: [String] = []
        let ok = ProtectedAppResolution.resolveAll([safari, firefox]) { app in
            asked.append(app.bundleID)
            var resolved = app
            resolved.resolvedBundlePath = app.bundlePath
            return .success(resolved)
        }
        XCTAssertEqual(try ok.get().count, 2)
        let one = ProtectedAppResolution.resolveAll([safari, firefox]) { app in
            app.bundleID == "org.mozilla.firefox" ? .failure(.identifier) : .success(app)
        }
        XCTAssertEqual(one.map(\.count), .failure(.identifier))
        let twice = ProtectedAppResolution.resolveAll([safari, ProtectedApp(bundleID: "COM.APPLE.SAFARI", bundlePath: "/Applications/S2.app")]) { .success($0) }
        XCTAssertEqual(twice.map(\.count), .failure(.notProtectable))
        XCTAssertEqual(asked, ["com.apple.Safari", "org.mozilla.firefox"])
    }

    /// Field review W2: the window sends the whole list with every change; one protected app
    /// deleted since made every later change of the list fail.
    func testAnAppDeletedSinceKeepsWhatWasResolvedAndTheListStillChanges() throws {
        let gone = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app",
                                resolvedBundlePath: "/Applications/Firefox.app",
                                resolvedExecutable: "/Applications/Firefox.app/Contents/MacOS/firefox")
        let recordedSafari = ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app",
                                          resolvedBundlePath: cryptex, resolvedExecutable: cryptex + "/Contents/MacOS/Safari")
        let recorded = [recordedSafari, gone]
        let notes = ProtectedApp(bundleID: "com.example.Notes", bundlePath: "/Applications/Notes Plus.app")
        func resolve(_ app: ProtectedApp) -> Result<ProtectedApp, ProtectedAppResolution.Failure> {
            // Firefox is gone from the disk: realpath finds nothing.
            guard app.bundlePath != gone.bundlePath else { return .failure(.unreadable) }
            var resolved = app
            resolved.resolvedBundlePath = app.bundlePath == safari.bundlePath ? cryptex : app.bundlePath
            resolved.resolvedExecutable = (resolved.resolvedBundlePath ?? "") + "/Contents/MacOS/x"
            return .success(resolved)
        }
        // The window asks to add an app: the list as the agent sends it (no resolved paths).
        let request = [safari, ProtectedApp(bundleID: gone.bundleID, bundlePath: gone.bundlePath), notes]
        let added = try ProtectedAppResolution.resolveAll(request, recorded: recorded, resolve: resolve).get()
        XCTAssertEqual(added.map(\.bundleID), ["com.apple.Safari", "org.mozilla.firefox", "com.example.Notes"])
        XCTAssertEqual(added[1], gone, "what was resolved when it was protected")
        XCTAssertEqual(added[2].resolvedBundlePath, "/Applications/Notes Plus.app")
        XCTAssertEqual(added[0].resolvedBundlePath, cryptex, "what resolves now is resolved as now")

        // Removing another app, and switching what the gone one takes along, work as well.
        let removed = try ProtectedAppResolution.resolveAll([ProtectedApp(bundleID: gone.bundleID, bundlePath: gone.bundlePath)],
                                                            recorded: recorded, resolve: resolve).get()
        XCTAssertEqual(removed, [gone])
        var switched = ProtectedApp(bundleID: gone.bundleID, bundlePath: gone.bundlePath)
        switched.includeForeignChildren = true
        let kept = try ProtectedAppResolution.resolveAll([switched], recorded: recorded, resolve: resolve).get()
        XCTAssertEqual(kept.first?.includeForeignChildren, true, "the request's own choice applies")
        XCTAssertEqual(kept.first?.resolvedExecutable, gone.resolvedExecutable)
        // Removing the gone app itself needs no resolution of it at all.
        XCTAssertEqual(try ProtectedAppResolution.resolveAll([safari], recorded: recorded, resolve: resolve).get().count, 1)
    }

    func testANewOrChangedEntryThatCannotBeResolvedStillRefusesTheList() {
        let recorded = [ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app",
                                     resolvedBundlePath: "/Applications/Firefox.app",
                                     resolvedExecutable: "/Applications/Firefox.app/Contents/MacOS/firefox")]
        let failing: (ProtectedApp) -> Result<ProtectedApp, ProtectedAppResolution.Failure> = { app in
            app.bundleID == "com.apple.Safari" ? .success(app) : .failure(.unreadable)
        }
        // Never on record.
        let new = ProtectedApp(bundleID: "com.example.Evil", bundlePath: "/Applications/Evil.app")
        XCTAssertEqual(ProtectedAppResolution.resolveAll([safari, new], recorded: recorded, resolve: failing).map(\.count), .failure(.unreadable))
        // On record under another path, or another identifier: changed, so resolved as new.
        let moved = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox Old.app")
        XCTAssertEqual(ProtectedAppResolution.resolveAll([moved], recorded: recorded, resolve: failing).map(\.count), .failure(.unreadable))
        let renamed = ProtectedApp(bundleID: "org.mozilla.firefox.beta", bundlePath: "/Applications/Firefox.app")
        XCTAssertEqual(ProtectedAppResolution.resolveAll([renamed], recorded: recorded, resolve: failing).map(\.count), .failure(.unreadable))
        let otherCase = ProtectedApp(bundleID: "ORG.MOZILLA.FIREFOX", bundlePath: "/Applications/Firefox.app")
        XCTAssertEqual(ProtectedAppResolution.resolveAll([otherCase], recorded: recorded, resolve: failing).map(\.count), .failure(.unreadable))
        // Nothing on record: as before.
        let same = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app")
        XCTAssertEqual(ProtectedAppResolution.resolveAll([same], resolve: failing).map(\.count), .failure(.unreadable))
        XCTAssertEqual(ProtectedAppResolution.resolveAll([same], recorded: recorded, resolve: failing).map(\.count), .success(1))
        // The list's own rules hold whatever is on record: duplicates and too many are refused.
        XCTAssertEqual(ProtectedAppResolution.resolveAll([same, same], recorded: recorded, resolve: failing).map(\.count), .failure(.notProtectable))
        let many = (0...HelperChannel.maxProtectedApps).map { ProtectedApp(bundleID: "com.example.a\($0)", bundlePath: "/Applications/A\($0).app") }
        XCTAssertEqual(ProtectedAppResolution.resolveAll(many, recorded: many, resolve: failing).map(\.count), .failure(.notProtectable))
    }

    /// Review BRANCH-HELPER-4: an entry on record was kept whatever its resolution failed with, so
    /// another app put where a protected one was went on being frozen under the old one's name.
    /// Only a bundle that is gone keeps what was resolved; every other failure refuses the list.
    func testAnEntryOnRecordIsKeptOnlyWhenItsBundleIsGone() {
        let recorded = [ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app",
                                     resolvedBundlePath: "/Applications/Firefox.app",
                                     resolvedExecutable: "/Applications/Firefox.app/Contents/MacOS/firefox")]
        let same = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app")
        for failure in ProtectedAppResolution.Failure.allCases {
            let result = ProtectedAppResolution.resolveAll([safari, same], recorded: recorded) { app in
                app.bundleID == "com.apple.Safari" ? .success(app) : .failure(failure)
            }
            if failure == .unreadable {
                XCTAssertEqual(try? result.get(), [safari, recorded[0]], "gone: as it was protected")
            } else {
                XCTAssertEqual(result.map(\.count), .failure(failure), failure.rawValue)
            }
        }
        // As `resolve` itself says it for a bundle on record that is still there.
        let notes = ProtectedApp(bundleID: "com.apple.Notes", bundlePath: "/System/Applications/Notes.app",
                                 resolvedBundlePath: "/System/Applications/Notes.app",
                                 resolvedExecutable: "/System/Applications/Notes.app/Contents/MacOS/Notes")
        func resolved(_ app: ProtectedApp, identifier: String?, bundle: String?, executable: String?,
                      rootOwned: Bool = true) -> Result<[ProtectedApp], ProtectedAppResolution.Failure> {
            ProtectedAppResolution.resolveAll([app], recorded: recorded + [notes]) {
                ProtectedAppResolution.resolve($0, realBundle: bundle, realExecutable: executable, resolvedIdentifier: identifier,
                                               rootOwned: rootOwned, userHome: "/Users/anna")
            }
        }
        let firefox = "/Applications/Firefox.app"
        XCTAssertEqual(try? resolved(same, identifier: "org.mozilla.firefox", bundle: firefox, executable: firefox + "/Contents/MacOS/firefox").get(),
                       recorded, "still there: resolved as now")
        XCTAssertEqual(resolved(same, identifier: "com.example.Other", bundle: firefox, executable: firefox + "/Contents/MacOS/other").map(\.count),
                       .failure(.identifier), "another app lies at that path now")
        XCTAssertEqual(resolved(same, identifier: "org.mozilla.firefox", bundle: "/private/tmp/Firefox.app",
                                executable: "/private/tmp/Firefox.app/Contents/MacOS/firefox").map(\.count), .failure(.path),
                       "the path leads out of the folders an app may lie in now")
        let asked = ProtectedApp(bundleID: notes.bundleID, bundlePath: notes.bundlePath)
        XCTAssertEqual(resolved(asked, identifier: "com.apple.Notes", bundle: notes.bundlePath,
                                executable: notes.bundlePath + "/Contents/MacOS/Notes", rootOwned: false).map(\.count),
                       .failure(.notRootOwned), "a copy in Apple's folders that is no longer root's")
        XCTAssertEqual(try? resolved(same, identifier: nil, bundle: nil, executable: nil).get(), recorded, "deleted")
        XCTAssertEqual(try? resolved(same, identifier: "org.mozilla.firefox", bundle: firefox, executable: nil).get(), recorded,
                       "its executable is gone")
    }

    // MARK: The self-test and the log

    func testTheSelfTestSaysWhatCannotBeHiddenAndNamesNothing() throws {
        let test = HelperSelfTest(sip: .enabled, listedZones: 443, resolverIsClient: true, preboot: .stale, locationServices: true,
                                  automaticZone: nil, agentRuntime: true, agentForbiddenEntitlements: [], agentMatchesPin: true, at: 1)
        XCTAssertEqual(test.cannotHide, [.prebootStale, .locationServicesStillOn])
        XCTAssertEqual(test.agentSound, true)
        var unsound = test
        unsound.agentForbiddenEntitlements = ["com.apple.security.get-task-allow"]
        XCTAssertEqual(unsound.agentSound, false)
        unsound.agentRuntime = nil
        XCTAssertNil(unsound.agentSound)
        XCTAssertEqual(try JSONDecoder().decode(HelperSelfTest.self, from: Data(test.json().utf8)), test)
        XCTAssertTrue(test.json().contains("\"preboot\":\"stale\""))
    }

    /// The window shows the self-test from these words; a status without them made the window
    /// say, after every self-test, that the helper did not answer (review HR-7).
    func testTheSelfTestGivesTheWindowAVerdictForEveryCheck() throws {
        let sound = HelperSelfTest(sip: .enabled, listedZones: 443, resolverIsClient: true, preboot: .current, locationServices: false,
                                   automaticZone: false, agentRuntime: true, agentForbiddenEntitlements: [], agentMatchesPin: true, at: 1)
        XCTAssertEqual(Set(sound.verdicts.keys), Set(SelfTestCheck.allCases.map(\.rawValue)))
        XCTAssertTrue(sound.verdicts.values.allSatisfy { $0 == SelfTestVerdict.pass.rawValue })

        let worrying = HelperSelfTest(sip: .disabled, listedZones: nil, resolverIsClient: false, preboot: .stale, locationServices: nil,
                                      automaticZone: nil, agentRuntime: true, agentForbiddenEntitlements: ["com.apple.security.get-task-allow"],
                                      agentMatchesPin: true, at: 1)
        XCTAssertEqual(worrying.verdicts, ["systemIntegrity": "attention", "zoneList": "attention", "resolver": "attention", "preboot": "attention",
                                           "locationServices": "attention", "automaticZone": "attention", "agentSigning": "fail"])
        var partly = sound
        partly.sip = .unknown
        partly.resolverIsClient = nil     // nothing answers DNS on this Mac: nothing to look at
        partly.preboot = .unreadable
        partly.agentMatchesPin = nil
        XCTAssertEqual(partly.verdicts["systemIntegrity"], "attention")
        XCTAssertEqual(partly.verdicts["resolver"], "pass")
        XCTAssertEqual(partly.verdicts["preboot"], "attention")
        XCTAssertEqual(partly.verdicts["agentSigning"], "unknown")

        // They pass the status's own rule for self-test words, and travel with it.
        let status = HelperStatus(record: HelperRecord(), lock: LockState(frozen: false, reasons: [], since: 0), exit: .unconfirmed,
                                  fixes: [:], cannotHide: [], selfTest: worrying.verdicts)
        XCTAssertEqual(status.selfTest, worrying.verdicts)
        let decoded = try JSONDecoder().decode(HelperStatus.self, from: JSONEncoder().encode(status))
        XCTAssertEqual(decoded.selfTest, worrying.verdicts)
    }

    func testTheLogDropsZonesAndAddresses() {
        XCTAssertEqual(HelperLogText.line("zone is Asia/Tokyo now"), "zone is <redacted> now")
        XCTAssertEqual(HelperLogText.line("link=/var/db/timezone/zoneinfo/America/Los_Angeles."), "<redacted>")
        XCTAssertEqual(HelperLogText.line("exit 203.0.113.5 accepted"), "exit <redacted> accepted")
        XCTAssertEqual(HelperLogText.line("peer [2001:db8::1]:443 and fe80::1%en0"), "peer <redacted> and <redacted>")
        XCTAssertEqual(HelperLogText.line("(Etc/GMT+8)"), "<redacted>")
        // Counts, times and plain words stay.
        XCTAssertEqual(HelperLogText.line("froze 3 processes of 2 apps in 0.12 s at 12:30:45"), "froze 3 processes of 2 apps in 0.12 s at 12:30:45")
        XCTAssertEqual(HelperLogText.line("one\ntwo"), "one two")
        XCTAssertEqual(HelperLogText.line(String(repeating: "x", count: 600)).utf8.count, 512)
    }
}

// MARK: - set-fixes (0.4.4): what CI turns the opt-in fix on with, as root

extension HelperAdminTests {
    func testSetFixesTakesFixNamesAndRefusesAnUnknownOne() {
        XCTAssertEqual(HelperAdminCommand.parse(["set-fixes", "locationServicesOff", "systemDNSFollowsVPN"]),
                       .setFixes([.locationServicesOff, .systemDNSFollowsVPN]))
        XCTAssertEqual(HelperAdminCommand.parse(["set-fixes"]), .setFixes([]))
        for arguments in [["set-fixes", "dnsEverywhere"], ["set-fixes", "--json"], ["set-fixes", "ipconfigVerboseOff", "ipconfigVerboseOff"]] {
            XCTAssertNil(HelperAdminCommand.parse(arguments), "\(arguments)")
        }
        XCTAssertTrue(HelperAdminCommand.setFixes([]).changes)
        XCTAssertTrue(HelperAdminCommand.usage.contains("dev.lumen.helper admin set-fixes <fix>..."))
        XCTAssertEqual(HelperAdminCommand.setFixes([.systemDNSFollowsVPN, .locationServicesOff]).description, "set fixes (2)")
    }

    func testSetFixesRoundTrips() throws {
        let command = HelperAdminCommand.setFixes([.locationServicesOff, .systemDNSFollowsVPN])
        let message = HelperAdminMessage(id: "4F1A-23", command: command)
        XCTAssertEqual(try JSONDecoder().decode(HelperAdminMessage.self, from: try JSONEncoder().encode(message)), message)
        let text = String(decoding: try JSONEncoder().encode(command), as: UTF8.self)
        XCTAssertTrue(text.contains("\"setFixes\""), text)
        XCTAssertThrowsError(try JSONDecoder().decode(HelperAdminCommand.self,
                                                      from: Data(#"{"command":"setFixes","fixes":["noSuchFix"]}"#.utf8)))
    }
}
