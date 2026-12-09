import XCTest
@testable import ZCCore

/// The updater under an adversarial review (0.4.0). Every test here failed against the code as it
/// was handed over: each is one concrete input that was settled wrongly, or one sentence that
/// said more than the code knew.
final class UpdateReviewTests: XCTestCase {
    private typealias P = UpdatePolicyTests
    private static let start = UpdateCoordinatorTests.start
    private static let day: Double = 86_400

    private var host = FakeUpdateHost(now: start)
    private var fetcher = FakeUpdateFetcher()
    private let manifest = UpdatePolicyTests.manifest()
    private let proven = ReleaseVersion("0.4.1")!

    override func setUp() {
        host = FakeUpdateHost(now: UpdateReviewTests.start)
        fetcher = FakeUpdateFetcher()
    }

    private var repository: UpdateRepository { UpdateRepository(UpdateCoordinatorTests.repository)! }
    private var manifestURL: String { UpdateChannel.manifestURL(repository) }
    private var zipURL: String { UpdateChannel.zipURL(repository, manifest) }
    private var bundleURL: String { UpdateChannel.bundleURL(repository, manifest) }

    private func publish() {
        fetcher.answers[manifestURL] = .success(.bytes(manifest.encoded()))
        fetcher.answers[bundleURL] = .success(.file(name: manifest.bundleName, bytes: 4000, sha256: P.otherDigest))
        fetcher.answers[zipURL] = .success(.file(name: manifest.zipName, bytes: manifest.zipBytes, sha256: manifest.zipSHA256))
    }

    private func coordinator(_ mode: UpdateMode = .automatic, state: UpdateState = UpdateState()) -> UpdateCoordinator {
        UpdateCoordinator(host: host, fetcher: fetcher, repository: UpdateCoordinatorTests.repository, userHome: UpdateCoordinatorTests.home,
                          kept: UpdatePersisted(settings: UpdateSettings(mode: mode), state: state),
                          startedAt: UpdateReviewTests.start, jitter: 0)
    }

    private func after(_ seconds: Double) { host.facts.now = UpdateReviewTests.start + seconds }

    private func result(_ outcome: UpdateResult.Outcome, at: Timestamp) -> UpdateResult {
        UpdateResult(version: proven, zipSHA256: manifest.zipSHA256, outcome: outcome, at: at)!
    }

    /// The updates section of the settings page, as the window words it.
    private func section(_ view: UpdateView, _ language: Language) -> String {
        var input = WindowSamples.sample("configured")!.input
        input.language = language
        input.update = view
        input.repository = UpdateCoordinatorTests.repository
        var ui = WindowUIState()
        ui.page = .settings
        let content = WindowModel.build(input, ui: ui)
        let only = WindowContent(windowTitle: content.windowTitle, page: content.page, navigation: [], heading: "", subheading: nil,
                                 banners: [], sections: content.sections.filter { $0.id == "settings.update" }, message: nil,
                                 confirmation: nil)
        return only.render().joined(separator: "\n")
    }

    // MARK: A result is the result of ONE attempt

    /// The result file stays in the helper's folder until the next update job writes another. An
    /// archive that was rolled back is tried again after seven days: the result of the FIRST
    /// attempt names the same archive, and lay there when the second was handed over. It was read
    /// as the second attempt's result the moment the helper accepted: the user was told the update
    /// had failed (with the Terminal command) while the job was putting it in place.
    func testTheResultOfAnEarlierAttemptAtTheSameArchiveSettlesNothing() {
        let before = UpdateReviewTests.start - 8 * UpdateReviewTests.day
        var state = P.state(manifest)
        state.failures = [UpdateState.Failure(zipSHA256: manifest.zipSHA256, kind: .swap(.helperNotStarted), at: before, provenVersion: proven)]
        host.result = result(.rolledBack(.helperNotStarted), at: before + 30)
        publish()
        host.reply = .some(.accepted(version: proven))
        host.facts.protectedAppRunning = false
        let updater = coordinator(state: state)
        after(60)
        updater.wake()
        XCTAssertEqual(host.submissions.count, 1, "seven days are over: tried again")
        XCTAssertEqual(updater.kept.state.installing?.acceptedVersion, proven, "the install is in flight until ITS result comes")
        XCTAssertTrue(host.notices.isEmpty, "\(host.notices)")
        XCTAssertEqual(updater.view().status, .installing(proven))
        XCTAssertEqual(host.cleared, 0)
        XCTAssertEqual(updater.kept.state.failures.count, 1)

        // The job's word on this attempt is the one that settles it.
        after(90)
        host.facts.installedVersion = "0.4.1"
        host.result = result(.installed, at: UpdateReviewTests.start + 85)
        updater.wake()
        XCTAssertEqual(host.notices, [.installed(proven)])
        XCTAssertNil(updater.kept.state.installing)
    }

    func testAResultCountsFromTheSecondTheArchiveWasHandedOver() {
        func flying(since: Timestamp) -> UpdateState {
            var state = P.state(manifest, downloaded: true)
            state.submitted(manifest, now: since)
            state.answered(.accepted(version: proven), now: since + 1)
            return state
        }
        // (when the result was written, relative to the hand-over; whether it settles)
        let table: [(Double, Bool)] = [(-8 * UpdateReviewTests.day, false), (-3600, false), (-2, false), (0, true), (1, true), (500, true)]
        for (offset, settles) in table {
            for outcome in [UpdateResult.Outcome.installed, .rolledBack(.appNotReplaced), .failed(.notPrepared)] {
                var state = flying(since: P.now)
                let settled = state.settled(result(outcome, at: P.now + offset), now: P.now + 600)
                XCTAssertEqual(settled != nil, settles, "\(offset) \(outcome)")
                XCTAssertEqual(state.installing == nil, settles, "\(offset) \(outcome)")
                if !settles {
                    XCTAssertTrue(state.failures.isEmpty)
                    XCTAssertNil(state.lastInstalled)
                }
            }
        }
        // The job writes whole seconds: a result of the very second of the hand-over is this attempt's.
        var state = flying(since: P.now + 0.9)
        XCTAssertNotNil(state.settled(result(.installed, at: P.now), now: P.now + 5))
        // An install that never gets its own result ends as one without a result, as ever.
        state = flying(since: P.now)
        XCTAssertNil(state.settled(result(.rolledBack(.interrupted), at: P.now - 9000), now: P.now + 30))
        guard let flight = state.installing else { return XCTFail("an earlier attempt's result settled this one") }
        XCTAssertEqual(UpdatePolicy.next(settings: UpdateSettings(), state: state, facts: P.facts(now: P.now + 600)), .expire(flight))
    }

    /// The helper's side of the same: a marker that went stale beside the result of an EARLIER
    /// attempt at the same archive is a job that died without a word. The helper wrote no result
    /// then, and the agent waited its ten minutes for nothing.
    func testTheHelperTakesOnlyThisAttemptsResultForAStaleMarker() throws {
        let t0: Timestamp = 1_800_000_000
        let marker = try XCTUnwrap(UpdateMarker(version: proven, zipSHA256: manifest.zipSHA256, startedAt: t0 + 0.4))
        let failed = UpdateResult(version: proven, zipSHA256: manifest.zipSHA256, outcome: .failed(.timedOut), at: t0 + 301)
        XCTAssertNotNil(failed)
        let earlier = result(.rolledBack(.helperNotStarted), at: t0 - 8 * UpdateReviewTests.day)
        XCTAssertEqual(HelperUpdate.settle(present: true, marker: marker, result: earlier, now: t0 + 301), .clear(writing: failed))
        XCTAssertEqual(HelperUpdate.settle(present: true, marker: marker, result: result(.installed, at: t0 - 1), now: t0 + 301),
                       .clear(writing: failed))
        // This attempt's own word stands, from the second the marker was written.
        for at in [t0, t0 + 20, t0 + 300] {
            XCTAssertEqual(HelperUpdate.settle(present: true, marker: marker, result: result(.rolledBack(.helperNotStarted), at: at),
                                               now: t0 + 301), .clear(writing: nil), "\(at - t0)")
        }
    }

    // MARK: Words that say no more than is known

    private static let backZh = "当前版本仍在运行"
    private static let backEn = "Your current version is still running"

    /// "The previous version is back" was said of every swap that failed, and of an install that
    /// never had a result at all. Only a result that says `rolledBack` knows that.
    func testOnlyARollBackIsSaidToHavePutThePreviousVersionBack() throws {
        func told(_ outcome: UpdateResult.Outcome?) throws -> UpdateState.Failure {
            var state = P.state(manifest, downloaded: true)
            state.submitted(manifest, now: P.now)
            state.answered(.accepted(version: proven), now: P.now + 1)
            let settled: UpdateState.Settled?
            if let outcome = outcome {
                settled = state.settled(result(outcome, at: P.now + 20), now: P.now + 30)
            } else {
                settled = state.expired(installedVersion: "0.4.0", now: P.now + 600)
            }
            guard case .failed(let failure)? = settled else {
                XCTFail("no failure for \(String(describing: outcome))")
                throw CocoaError(.featureUnsupported)
            }
            return failure
        }
        func says(_ failure: UpdateState.Failure, back: Bool, _ what: String) {
            for repository in [UpdateCoordinatorTests.repository, nil] {
                for language in Language.allCases {
                    let phrase = language == .zhHans ? UpdateReviewTests.backZh : UpdateReviewTests.backEn
                    let text = UpdateText.failure(failure, repository: repository, language: language).text
                    let notice = UpdateText.notice(.failed(failure), repository: repository, language: language)
                    XCTAssertEqual(text.contains(phrase), back, "\(what) \(language): \(text)")
                    XCTAssertEqual(notice.contains(phrase), back, "\(what) \(language): \(notice)")
                    XCTAssertFalse(text.contains("{"), text)
                    XCTAssertFalse(notice.contains("{"), notice)
                }
            }
            // Proven by the helper all the same: the command may follow.
            XCTAssertNotNil(UpdateText.failure(failure, repository: UpdateCoordinatorTests.repository, language: .en).command, what)
        }
        for word in UpdateFailureWord.allCases where word != .rollbackIncomplete {
            says(try told(.rolledBack(word)), back: true, "rolledBack(\(word))")
        }
        // The job said it failed otherwise, the job died (the helper's word for a stale marker), or no word came at all.
        for word in UpdateFailureWord.allCases {
            says(try told(.failed(word)), back: false, "failed(\(word))")
        }
        says(try told(.rolledBack(.rollbackIncomplete)), back: false, "rolledBack(rollbackIncomplete)")
        says(try told(nil), back: false, "no result")

        // Not everything back is still said as that, whichever way the job put it.
        for outcome in [UpdateResult.Outcome.failed(.rollbackIncomplete), .rolledBack(.rollbackIncomplete)] {
            let failure = try told(outcome)
            for language in Language.allCases {
                XCTAssertEqual(UpdateText.failure(failure, repository: UpdateCoordinatorTests.repository, language: language).text,
                               Strings.text(.updFailedIncomplete, language, ["version": "0.4.1"]), "\(outcome)")
            }
        }
    }

    /// The helper refuses a build made for a newer macOS as "not for this Mac now"; the sentence
    /// for that class named two other reasons and not this one.
    func testABuildForANewerSystemIsNotSaidToBeOldOrNoRelease() {
        XCTAssertEqual(UpdateRefusal.systemTooOld.refusalClass, .notApplicable)
        let failure = UpdateState.Failure(zipSHA256: manifest.zipSHA256, kind: .refused(.systemTooOld), at: P.now)
        for language in Language.allCases {
            let text = UpdateText.failure(failure, repository: UpdateCoordinatorTests.repository, language: language).text
            XCTAssertTrue(text.contains("macOS"), "\(language): \(text)")
        }
    }

    // MARK: No promise of a second try that is not made

    /// "It will be tried again later" stood under a check the user made by hand with the mode
    /// `off`, where nothing is ever tried by itself.
    func testACheckThatFailedIsOnlySaidToBeTriedAgainWhereItIs() {
        for mode in UpdateMode.allCases {
            for language in Language.allCases {
                setUp()
                fetcher.answers[manifestURL] = .failure(.network)
                let updater = coordinator(mode)
                XCTAssertEqual(updater.request(.check, offTunnelConfirmed: false), .started)
                XCTAssertEqual(updater.view().status, .checkFailed(at: UpdateReviewTests.start))
                let again = host.wakes.last
                XCTAssertEqual(again != nil, mode != .off, "\(mode): whether another check is scheduled")
                let promise = language == .zhHans ? "自动重试" : "try again later"
                let line = UpdateCoordinator.command(.status, of: updater, language: language).output
                XCTAssertEqual(line.contains(promise), mode != .off, "\(mode) \(language): \(line)")
                XCTAssertEqual(section(updater.view(), language).contains(promise), mode != .off, "\(mode) \(language)")
                XCTAssertFalse(line.contains("{"), line)
            }
        }
    }

    /// The same under a download: only `automatic` downloads again by itself. Where the user
    /// started it, the line says how to start it again.
    func testADownloadThatFailedIsOnlySaidToBeTriedAgainWhereItIs() {
        for mode in UpdateMode.allCases {
            for language in Language.allCases {
                setUp()
                publish()
                fetcher.answers[zipURL] = .failure(.network)
                let updater = coordinator(mode)
                after(60)
                if mode == .automatic {
                    updater.wake()
                } else {
                    XCTAssertEqual(updater.request(.check, offTunnelConfirmed: false), .started)
                    XCTAssertEqual(updater.request(.install, offTunnelConfirmed: false), .started)
                }
                XCTAssertEqual(updater.view().status, .downloadFailed(manifest.version), "\(mode)")
                // Hours later, with nobody at the Mac: only `automatic` has asked for the archive again.
                let asked = fetcher.requests.filter { $0.url == zipURL }.count
                after(60 + 2 * 3600)
                updater.wake()
                let retried = fetcher.requests.filter { $0.url == zipURL }.count > asked
                XCTAssertEqual(retried, mode == .automatic, "\(mode)")

                setUp()
                publish()
                fetcher.answers[zipURL] = .failure(.network)
                let second = coordinator(mode)
                after(60)
                if mode == .automatic {
                    second.wake()
                } else {
                    _ = second.request(.check, offTunnelConfirmed: false)
                    _ = second.request(.install, offTunnelConfirmed: false)
                }
                let promise = language == .zhHans ? "自动重试" : "try again later"
                let line = UpdateCoordinator.command(.status, of: second, language: language).output
                XCTAssertEqual(line.contains(promise), mode == .automatic, "\(mode) \(language): \(line)")
                XCTAssertEqual(section(second.view(), language).contains(promise), mode == .automatic, "\(mode) \(language)")
                XCTAssertTrue(line.contains("0.4.1"), line)
                if mode != .automatic {
                    XCTAssertTrue(line.contains(Strings.text(.updInstall, language)), "\(mode) \(language): names the button: \(line)")
                }
            }
        }
    }

    // MARK: The command line's one line

    /// `zonecloak update status` printed the window's sentence for a proven swap failure, which
    /// ends in "…by running this command in Terminal:", and then no command (by design the
    /// command is the window's alone). The line now says where to look.
    func testTheStatusLineOfAFailureAnnouncesNothingThatDoesNotFollow() {
        var kinds: [UpdateFailureKind] = UpdateRefusal.allCases.map { .refused($0) } + UpdateFailureWord.allCases.map { .swap($0) }
        kinds += [.noResult, .unsettled]
        for kind in kinds {
            for version in [nil, proven] {
                for language in Language.allCases {
                    let failure = UpdateState.Failure(zipSHA256: manifest.zipSHA256, kind: kind, at: P.now, provenVersion: version)
                    let line = UpdateText.status(.failed(failure), now: P.now + 5, repository: UpdateCoordinatorTests.repository, language: language)
                    XCTAssertFalse(line.hasSuffix(":") || line.hasSuffix("："), "\(kind) \(language): \(line)")
                    for lead in ["curl", "http", "install.sh", "下面这条命令", "this command"] {
                        XCTAssertFalse(line.contains(lead), "\(kind) \(language): \(line)")
                    }
                    XCTAssertFalse(line.contains("\n"))
                    XCTAssertFalse(line.isEmpty)
                }
            }
        }
        // End to end: the helper proved it, the swap was rolled back, and the command line is asked.
        publish()
        host.reply = .some(.accepted(version: proven))
        host.facts.protectedAppRunning = false
        let updater = coordinator()
        after(60)
        updater.wake()
        host.result = result(.rolledBack(.helperNotStarted), at: UpdateReviewTests.start + 70)
        after(80)
        updater.wake()
        for language in Language.allCases {
            let told = UpdateCoordinator.command(.status, of: updater, language: language)
            XCTAssertEqual(told.exitCode, CLIExit.ok)
            XCTAssertTrue(told.output.contains("0.4.1"), told.output)
            XCTAssertFalse(told.output.hasSuffix(":") || told.output.hasSuffix("："), told.output)
            XCTAssertTrue(told.output.contains("ZoneCloak"), "it says where the rest is: \(told.output)")
        }
    }
}
