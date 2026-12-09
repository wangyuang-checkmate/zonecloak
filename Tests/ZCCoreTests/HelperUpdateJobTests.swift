import XCTest
@testable import ZCCore

/// What the macOS helper needs decided for an update (0.4.0): its stage, the one-shot job, the test
/// trust file and the status flag that says one is in use; and the rule for protected apps in the
/// owner's ~/Applications.
final class HelperUpdateJobTests: XCTestCase {
    private let digest = String(repeating: "c4", count: 32)
    private let app = HelperUpdate.stageDirectory + "/stage.Ab3xYz/unpacked/ZoneCloak.app"
    private let zip = HelperUpdate.stageDirectory + "/stage.Ab3xYz/payload.zip"
    private let home = "/Users/sample"

    // MARK: Files

    func testEveryFileOfAnUpdateIsInTheHelpersOwnFolder() {
        for path in [HelperUpdate.stageDirectory, HelperUpdate.jobFile, HelperUpdate.jobLogFile, HelperUpdate.testTrustFile,
                     HelperUpdate.markerFile] {
            XCTAssertTrue(path.hasPrefix(HelperNames.dataDirectory + "/"), path)
        }
        XCTAssertTrue(HelperUpdate.stageTemplate.hasPrefix(HelperUpdate.stageDirectory + "/stage."))
        XCTAssertTrue(HelperUpdate.stageTemplate.hasSuffix("XXXXXX"))
        XCTAssertFalse(HelperUpdate.jobFile.hasPrefix("/Library/LaunchDaemons"))
    }

    func testOnlyTheHelpersOwnStagesAreTakenForStages() {
        XCTAssertTrue(HelperUpdate.isStageName("stage.Ab3xYz"))
        XCTAssertTrue(HelperUpdate.isStageName("stage.000000"))
        XCTAssertFalse(HelperUpdate.isStageName("stage."))
        XCTAssertFalse(HelperUpdate.isStageName("stage.a/b"))
        XCTAssertFalse(HelperUpdate.isStageName("stage.a.b"))
        XCTAssertFalse(HelperUpdate.isStageName("job.plist"))
        XCTAssertFalse(HelperUpdate.isStageName("update.log"))
        XCTAssertFalse(HelperUpdate.isStageName("Stage.abcdef"))
        XCTAssertFalse(HelperUpdate.isStageName("stage." + String(repeating: "a", count: 17)))
    }

    func testTheArchiveMustHoldTheAppAndNothingElse() {
        XCTAssertTrue(HelperUpdate.unpackedIsOneApp(["ZoneCloak.app"]))
        XCTAssertFalse(HelperUpdate.unpackedIsOneApp([]))
        XCTAssertFalse(HelperUpdate.unpackedIsOneApp(["ZoneCloak.app", "__MACOSX"]))
        XCTAssertFalse(HelperUpdate.unpackedIsOneApp(["Other.app"]))
        XCTAssertFalse(HelperUpdate.unpackedIsOneApp(["zonecloak.app"]))
    }

    func testASubmittedFileMustBeTheOwnersOwnAndItsOnlyName() {
        XCTAssertEqual(HelperUpdate.submittedShape(isRegularFile: true, bytes: 1200, fileOwner: 501, linkCount: 1, owner: 501),
                       UpdateFileShape(isRegularFile: true, bytes: 1200))
        XCTAssertNil(HelperUpdate.submittedShape(isRegularFile: true, bytes: 1200, fileOwner: 0, linkCount: 1, owner: 501), "root's")
        XCTAssertNil(HelperUpdate.submittedShape(isRegularFile: true, bytes: 1200, fileOwner: 502, linkCount: 1, owner: 501))
        XCTAssertNil(HelperUpdate.submittedShape(isRegularFile: true, bytes: 1200, fileOwner: 501, linkCount: 2, owner: 501), "two links")
        XCTAssertNil(HelperUpdate.submittedShape(isRegularFile: true, bytes: 1200, fileOwner: 0, linkCount: 1, owner: 0))
        XCTAssertEqual(HelperUpdate.submittedShape(isRegularFile: false, bytes: 96, fileOwner: 501, linkCount: 3, owner: 501),
                       UpdateFileShape(isRegularFile: false, bytes: 96))
        XCTAssertEqual(HelperUpdate.submittedShape(isRegularFile: true, bytes: -1, fileOwner: 501, linkCount: 1, owner: 501)?.bytes, 0)
        // And then the portable rule on the shape.
        let shape = HelperUpdate.submittedShape(isRegularFile: true, bytes: 1200, fileOwner: 502, linkCount: 1, owner: 501)
        XCTAssertEqual(HelperUpdate.stagingFailure(zip: shape, bundle: UpdateFileShape(isRegularFile: true, bytes: 900)), .unreadable)
    }

    func testTheUpdatesFolderIsOpenedOneFolderAtATimeFromTheHome() {
        XCTAssertEqual(HelperUpdate.updatesFolderParts(userHome: home), ["Library", "Application Support", "ZoneCloak", "updates"])
        XCTAssertNil(HelperUpdate.updatesFolderParts(userHome: "/"))
        XCTAssertNil(HelperUpdate.updatesFolderParts(userHome: "/Users/../sample"))
        XCTAssertNil(HelperUpdate.updatesFolderParts(userHome: "Users/sample"))
    }

    // MARK: The test trust

    func testTheTestTrustIsReadOnlyFromAFileOfRootsAlone() {
        XCTAssertTrue(HelperUpdate.testTrustFileIsTrusted(ownerUID: 0, mode: 0o100600, isRegularFile: true, bytes: 900))
        XCTAssertTrue(HelperUpdate.testTrustFileIsTrusted(ownerUID: 0, mode: 0o600, isRegularFile: true, bytes: SigstoreTrust.maxFileBytes))
        XCTAssertFalse(HelperUpdate.testTrustFileIsTrusted(ownerUID: 501, mode: 0o600, isRegularFile: true, bytes: 900))
        XCTAssertFalse(HelperUpdate.testTrustFileIsTrusted(ownerUID: 0, mode: 0o644, isRegularFile: true, bytes: 900))
        XCTAssertFalse(HelperUpdate.testTrustFileIsTrusted(ownerUID: 0, mode: 0o640, isRegularFile: true, bytes: 900))
        XCTAssertFalse(HelperUpdate.testTrustFileIsTrusted(ownerUID: 0, mode: 0o400, isRegularFile: true, bytes: 900))
        XCTAssertFalse(HelperUpdate.testTrustFileIsTrusted(ownerUID: 0, mode: 0o4600, isRegularFile: true, bytes: 900))
        XCTAssertFalse(HelperUpdate.testTrustFileIsTrusted(ownerUID: 0, mode: 0o600, isRegularFile: false, bytes: 900))
        XCTAssertFalse(HelperUpdate.testTrustFileIsTrusted(ownerUID: 0, mode: 0o600, isRegularFile: true, bytes: 0))
        XCTAssertFalse(HelperUpdate.testTrustFileIsTrusted(ownerUID: 0, mode: 0o600, isRegularFile: true, bytes: SigstoreTrust.maxFileBytes + 1))
    }

    func testTheStatusSaysWhenATestTrustIsInUseAndOnlyThen() throws {
        let plain = HelperStatus(record: HelperRecord(), lock: LockState(frozen: false, since: 0), exit: .unconfirmed, fixes: [:], cannotHide: [])
        let plainWire = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        XCTAssertFalse(plainWire.contains("testTrust"), "on the wire only when true")
        XCTAssertFalse(try JSONDecoder().decode(HelperStatus.self, from: Data(plainWire.utf8)).testTrust)

        let flagged = HelperStatus(record: HelperRecord(), lock: LockState(frozen: false, since: 0), exit: .unconfirmed, fixes: [:], cannotHide: [],
                                   testTrust: true)
        let wire = try JSONEncoder().encode(flagged)
        XCTAssertTrue(String(decoding: wire, as: UTF8.self).contains(#""testTrust":true"#))
        let decoded = try JSONDecoder().decode(HelperStatus.self, from: wire)
        XCTAssertTrue(decoded.testTrust)
        XCTAssertEqual(decoded, flagged)
        XCTAssertTrue(flagged.description.contains("test trust in use"))
        XCTAssertFalse(plain.description.contains("test trust"))
    }

    func testTheWindowSaysInRedOnEveryPageThatThisMacShouldOnlyBeATestMachine() {
        var helper = WindowSamples.helper()
        helper.testTrust = true
        for language in [Language.zhHans, .en] {
            var input = WindowSamples.input(helper)
            input.language = language
            for page in WindowPage.allCases {
                var ui = WindowUIState()
                ui.page = page
                let content = WindowModel.build(input, ui: ui)
                let banner = content.banners.first { $0.id == "banner.testtrust" }
                XCTAssertNotNil(banner, "\(page) \(language)")
                XCTAssertEqual(banner?.tone, .problem)
                XCTAssertEqual(banner?.text, Strings.text(.updTestTrust, language))
            }
        }
        XCTAssertEqual(Strings.text(.updTestTrust, .zhHans), "测试信任根已启用，这台 Mac 应仅用于测试")
        let usual = WindowModel.build(WindowSamples.input(WindowSamples.helper()), ui: WindowUIState())
        XCTAssertFalse(usual.banners.contains { $0.id == "banner.testtrust" })
    }

    // MARK: The job

    func testTheJobRunsTheNewBundlesScriptWithTheArgumentsOfItsUpdateMode() throws {
        let version = try XCTUnwrap(ReleaseVersion("0.4.1"))
        let arguments = try XCTUnwrap(HelperUpdate.jobArguments(stagedApp: app, zip: zip, zipSHA256: digest, version: version, ownerUID: 501))
        XCTAssertEqual(arguments, ["/bin/bash", app + "/Contents/Resources/update-root.sh", zip, digest, "0.4.1", "501", "-", "current", "update"])
    }

    func testNoJobIsMadeFromValuesOfTheWrongForm() throws {
        let version = try XCTUnwrap(ReleaseVersion("0.4.1"))
        let dev = try XCTUnwrap(ReleaseVersion("0.4.1-dev"))
        XCTAssertNil(HelperUpdate.jobArguments(stagedApp: app, zip: zip, zipSHA256: digest, version: dev, ownerUID: 501))
        XCTAssertNil(HelperUpdate.jobArguments(stagedApp: app, zip: zip, zipSHA256: digest, version: version, ownerUID: 0))
        XCTAssertNil(HelperUpdate.jobArguments(stagedApp: app, zip: zip, zipSHA256: digest.uppercased(), version: version, ownerUID: 501))
        XCTAssertNil(HelperUpdate.jobArguments(stagedApp: "relative/ZoneCloak.app", zip: zip, zipSHA256: digest, version: version, ownerUID: 501))
        XCTAssertNil(HelperUpdate.jobArguments(stagedApp: app + "/../x", zip: zip, zipSHA256: digest, version: version, ownerUID: 501))
        XCTAssertNil(HelperUpdate.jobArguments(stagedApp: app, zip: zip + "\n", zipSHA256: digest, version: version, ownerUID: 501))
        XCTAssertNil(HelperUpdate.jobDefinition(arguments: ["/bin/sh", "x"], logPath: HelperUpdate.jobLogFile))
        let arguments = try XCTUnwrap(HelperUpdate.jobArguments(stagedApp: app, zip: zip, zipSHA256: digest, version: version, ownerUID: 501))
        XCTAssertNil(HelperUpdate.jobDefinition(arguments: arguments, logPath: "update.log"))
    }

    func testTheJobRunsOnceAsTheSystemsOwnJobWithItsOutputInRootsLog() throws {
        let version = try XCTUnwrap(ReleaseVersion("0.4.1"))
        let arguments = try XCTUnwrap(HelperUpdate.jobArguments(stagedApp: app, zip: zip, zipSHA256: digest, version: version, ownerUID: 501))
        let data = try XCTUnwrap(HelperUpdate.jobDefinition(arguments: arguments, logPath: HelperUpdate.jobLogFile))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).hasPrefix("<?xml"))
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(Set(plist.keys), ["Label", "ProgramArguments", "RunAtLoad", "ProcessType", "EnvironmentVariables",
                                          "StandardOutPath", "StandardErrorPath", "ExitTimeOut"])
        XCTAssertEqual(plist["Label"] as? String, "dev.lumen.helper.update")
        XCTAssertEqual(plist["ProgramArguments"] as? [String], arguments)
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertNil(plist["KeepAlive"], "run once, never again")
        XCTAssertEqual(plist["ProcessType"] as? String, "Standard")
        XCTAssertEqual(plist["EnvironmentVariables"] as? [String: String], ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"])
        XCTAssertEqual(plist["StandardOutPath"] as? String, HelperUpdate.jobLogFile)
        XCTAssertEqual(plist["StandardErrorPath"] as? String, HelperUpdate.jobLogFile)
        XCTAssertEqual((plist["ExitTimeOut"] as? NSNumber)?.intValue, 60)
    }

    func testAJobThatCouldNotStartLeavesAResultThatTheAgentTakesForThisAttempt() throws {
        let version = try XCTUnwrap(ReleaseVersion("0.4.1"))
        let marker = try XCTUnwrap(UpdateMarker(version: version, zipSHA256: digest, startedAt: 1_800_000_000.4))
        let result = try XCTUnwrap(HelperUpdate.notStartedResult(marker: marker, now: 1_800_000_001))
        XCTAssertEqual(result.outcome, .rolledBack(.notPrepared))
        XCTAssertTrue(HelperUpdate.isResult(result, of: marker))
        XCTAssertEqual(UpdateResult.parse(result.encoded()), result)
        XCTAssertTrue(String(decoding: result.encoded(), as: UTF8.self).contains("outcome=rolled-back\nreason=check\n"))
    }

    // MARK: User copies

    func testACopyInTheOwnersApplicationsIsAUserCopy() {
        XCTAssertTrue(UserCopy.isUserCopy("/Users/sample/Applications/Firefox.app", userHome: home))
        XCTAssertFalse(UserCopy.isUserCopy("/Applications/Firefox.app", userHome: home))
        XCTAssertFalse(UserCopy.isUserCopy("/Users/sample/Applications2/Firefox.app", userHome: home))
        XCTAssertFalse(UserCopy.isUserCopy("/Users/samplex/Applications/Firefox.app", userHome: home))
        XCTAssertFalse(UserCopy.isUserCopy("/Users/sample/Applications/Firefox.app", userHome: "relative"))
    }

    func testTheChainRunsFromTheBundleDownToItsExecutable() {
        let bundle = "/Users/sample/Applications/Firefox.app"
        XCTAssertEqual(UserCopy.chain(bundle: bundle, executable: bundle + "/Contents/MacOS/firefox"),
                       [bundle, bundle + "/Contents", bundle + "/Contents/MacOS", bundle + "/Contents/MacOS/firefox"])
        XCTAssertNil(UserCopy.chain(bundle: bundle, executable: "/usr/local/bin/firefox"))
        XCTAssertNil(UserCopy.chain(bundle: bundle, executable: bundle + "/Contents/"))
        XCTAssertNil(UserCopy.chain(bundle: bundle, executable: bundle + "/Contents/../../x"))
        XCTAssertNil(UserCopy.chain(bundle: bundle, executable: bundle + "Other/Contents/MacOS/x"))
    }

    func testAChainIsSafeOnlyWhenNobodyButTheOwnerOrRootCanChangeIt() {
        let mine = FileOwnership(uid: 501, mode: 0o40755, isSymbolicLink: false)
        let roots = FileOwnership(uid: 0, mode: 0o100755, isSymbolicLink: false)
        XCTAssertTrue(UserCopy.chainIsSafe([mine, mine, roots], ownerUID: 501))
        XCTAssertFalse(UserCopy.chainIsSafe([], ownerUID: 501))
        XCTAssertFalse(UserCopy.chainIsSafe([mine, nil], ownerUID: 501), "a path that is not there")
        XCTAssertFalse(UserCopy.chainIsSafe([mine, FileOwnership(uid: 502, mode: 0o40755, isSymbolicLink: false)], ownerUID: 501))
        XCTAssertFalse(UserCopy.chainIsSafe([mine, FileOwnership(uid: 501, mode: 0o40775, isSymbolicLink: false)], ownerUID: 501))
        XCTAssertFalse(UserCopy.chainIsSafe([mine, FileOwnership(uid: 501, mode: 0o40757, isSymbolicLink: false)], ownerUID: 501))
        XCTAssertFalse(UserCopy.chainIsSafe([mine, FileOwnership(uid: 501, mode: 0o120755, isSymbolicLink: true)], ownerUID: 501))
        XCTAssertFalse(UserCopy.chainIsSafe([roots], ownerUID: 0), "root is nobody's owner")
    }

    func testAUserCopyIsProtectedOnlyWhenItsChainIsSafe() {
        let bundle = "/Users/sample/Applications/Firefox.app"
        var app = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: bundle)
        app.resolvedBundlePath = bundle
        app.resolvedExecutable = bundle + "/Contents/MacOS/firefox"
        let mine = FileOwnership(uid: 501, mode: 0o40755, isSymbolicLink: false)
        var asked: [String] = []
        let safe = ProtectedAppResolution.checkUserCopy(.success(app), userHome: home, ownerUID: 501) { path in
            asked.append(path)
            return mine
        }
        XCTAssertEqual(safe, .success(app))
        XCTAssertEqual(asked, [bundle, bundle + "/Contents", bundle + "/Contents/MacOS", bundle + "/Contents/MacOS/firefox"])
        let groupWritable = ProtectedAppResolution.checkUserCopy(.success(app), userHome: home, ownerUID: 501) { path in
            path.hasSuffix("/MacOS") ? FileOwnership(uid: 501, mode: 0o40775, isSymbolicLink: false) : mine
        }
        XCTAssertEqual(groupWritable, .failure(.userCopyUnsafe))
        let linked = ProtectedAppResolution.checkUserCopy(.success(app), userHome: home, ownerUID: 501) { path in
            path.hasSuffix("/Contents") ? FileOwnership(uid: 501, mode: 0o120755, isSymbolicLink: true) : mine
        }
        XCTAssertEqual(linked, .failure(.userCopyUnsafe))

        // Declared in ~/Applications, resolved elsewhere: the resolved chain is what is held.
        var moved = app
        moved.resolvedBundlePath = "/Applications/Firefox.app"
        moved.resolvedExecutable = "/Applications/Firefox.app/Contents/MacOS/firefox"
        let other = ProtectedAppResolution.checkUserCopy(.success(moved), userHome: home, ownerUID: 501) { _ in
            FileOwnership(uid: 502, mode: 0o40755, isSymbolicLink: false)
        }
        XCTAssertEqual(other, .failure(.userCopyUnsafe))

        // A copy in /Applications is not looked at here, and a failure stays what it was.
        var system = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app")
        system.resolvedBundlePath = "/Applications/Firefox.app"
        system.resolvedExecutable = "/Applications/Firefox.app/Contents/MacOS/firefox"
        XCTAssertEqual(ProtectedAppResolution.checkUserCopy(.success(system), userHome: home, ownerUID: 501) { _ in nil }, .success(system))
        XCTAssertEqual(ProtectedAppResolution.checkUserCopy(.failure(.identifier), userHome: home, ownerUID: 501) { _ in mine },
                       .failure(.identifier))
    }

    func testAProcessFromAUserCopyCountsForTheFreezeOnlyWhenItsRealUserIsItsOwn() {
        let copies = ["/Users/sample/Applications/Firefox.app"]
        let program = "/Users/sample/Applications/Firefox.app/Contents/MacOS/firefox"
        XCTAssertEqual(UserCopy.freezeUID(effective: 501, real: 501, executablePath: program, userCopies: copies), 501)
        XCTAssertEqual(UserCopy.freezeUID(effective: 501, real: 0, executablePath: program, userCopies: copies), 0)
        XCTAssertEqual(UserCopy.freezeUID(effective: 501, real: 502, executablePath: program, userCopies: copies), 0)
        XCTAssertEqual(UserCopy.freezeUID(effective: 501, real: nil, executablePath: program, userCopies: copies), 0)
        XCTAssertEqual(UserCopy.freezeUID(effective: 0, real: 501, executablePath: program, userCopies: copies), 0)
        // Elsewhere, as ever: the effective user.
        XCTAssertEqual(UserCopy.freezeUID(effective: 501, real: 0, executablePath: "/Applications/Safari.app/Contents/MacOS/Safari",
                                          userCopies: copies), 501)
        XCTAssertEqual(UserCopy.freezeUID(effective: 501, real: 0, executablePath: "/Users/sample/Applications/Firefox.app2/x",
                                          userCopies: copies), 501)
        XCTAssertEqual(UserCopy.freezeUID(effective: 501, real: 0, executablePath: nil, userCopies: copies), 501)
    }

    func testTheUserCopiesAreTheProtectedBundlesInTheOwnersApplications() {
        var a = ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Users/sample/Applications/Firefox.app")
        a.resolvedBundlePath = "/Users/sample/Applications/Firefox.app"
        var b = ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app")
        b.resolvedBundlePath = "/Applications/Safari.app"
        var c = ProtectedApp(bundleID: "com.example.chat", bundlePath: "/Users/sample/Applications/Chat.app")
        c.resolvedBundlePath = "/Users/sample/Applications/Real Chat.app"
        XCTAssertEqual(UserCopy.userCopies([a, b, c], userHome: home),
                       ["/Users/sample/Applications/Firefox.app", "/Users/sample/Applications/Chat.app",
                        "/Users/sample/Applications/Real Chat.app"])
    }
}
