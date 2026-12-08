import XCTest
@testable import ZCCore

/// A transport that answers from a table, at once or when it is told to: nothing here waits.
final class FakeUpdateFetcher: UpdateFetching {
    var requests: [UpdateFetchRequest] = []
    var answers: [String: Result<UpdateFetched, UpdateFetchError>] = [:]
    /// Keep the answers back until `release()`.
    var holds = false
    private var held: [(UpdateFetchRequest, (Result<UpdateFetched, UpdateFetchError>) -> Void)] = []

    func fetch(_ request: UpdateFetchRequest, completion: @escaping (Result<UpdateFetched, UpdateFetchError>) -> Void) {
        requests.append(request)
        if holds {
            held.append((request, completion))
        } else {
            completion(answers[request.url] ?? .failure(.network))
        }
    }

    func release() {
        let waiting = held
        held = []
        for (request, completion) in waiting { completion(answers[request.url] ?? .failure(.network)) }
    }
}

final class FakeUpdateHost: UpdateHost {
    var facts: UpdateSystemFacts
    /// What the helper says to a submission; `.some(nil)` is a helper that does not answer.
    var reply: UpdateReply?? = .some(nil)
    var submissions: [UpdateSubmission] = []
    /// Whether the install in flight was already saved when the submission left.
    var savedBeforeSubmitting: [Bool] = []
    var result: UpdateResult?
    var cleared = 0
    var notices: [UpdateNotice] = []
    var saved: [UpdatePersisted] = []
    var changes = 0
    var wakes: [Timestamp] = []

    init(now: Timestamp) {
        facts = UpdateSystemFacts(now: now, installedVersion: "0.4.0", systemVersion: "15.5", tunnelIsDefaultRoute: true,
                                  dnsThroughTunnel: true, secondsSinceInput: 5, protectedAppRunning: true, sessionEnding: false)
    }

    func updateFacts() -> UpdateSystemFacts { facts }
    func submitUpdate(_ submission: UpdateSubmission, completion: @escaping (UpdateReply?) -> Void) {
        submissions.append(submission)
        savedBeforeSubmitting.append(saved.last?.state.installing != nil)
        if let reply = reply { completion(reply) }
    }
    func readUpdateResult() -> UpdateResult? { result }
    func clearUpdateDownloads() { cleared += 1 }
    func post(_ notice: UpdateNotice) { notices.append(notice) }
    func saveUpdate(_ kept: UpdatePersisted) { saved.append(kept) }
    func updateChanged() { changes += 1 }
    func scheduleUpdateWake(at: Timestamp) { wakes.append(at) }
}

/// The updater end to end against a fake transport and a fake Mac (0.4.0): what is fetched, in
/// which order and when; what the helper is handed; what the user is told.
final class UpdateCoordinatorTests: XCTestCase {
    static let start: Timestamp = 1_800_000_000
    static let home = "/Users/someone"
    static let repository = "some-owner/some.repo"

    private var host = FakeUpdateHost(now: start)
    private var fetcher = FakeUpdateFetcher()
    private let manifest = UpdatePolicyTests.manifest()
    private let proven = ReleaseVersion("0.4.1")!

    override func setUp() {
        host = FakeUpdateHost(now: UpdateCoordinatorTests.start)
        fetcher = FakeUpdateFetcher()
    }

    private var manifestURL: String { UpdateChannel.manifestURL(UpdateRepository(UpdateCoordinatorTests.repository)!) }
    private var zipURL: String { UpdateChannel.zipURL(UpdateRepository(UpdateCoordinatorTests.repository)!, manifest) }
    private var bundleURL: String { UpdateChannel.bundleURL(UpdateRepository(UpdateCoordinatorTests.repository)!, manifest) }

    /// The channel names the manifest, and both downloads arrive as published.
    private func publish() {
        fetcher.answers[manifestURL] = .success(.bytes(manifest.encoded()))
        fetcher.answers[bundleURL] = .success(.file(name: manifest.bundleName, bytes: 4000, sha256: UpdatePolicyTests.otherDigest))
        fetcher.answers[zipURL] = .success(.file(name: manifest.zipName, bytes: manifest.zipBytes, sha256: manifest.zipSHA256))
    }

    private func coordinator(_ mode: UpdateMode = .automatic, repository: String? = repository, state: UpdateState = UpdateState()) -> UpdateCoordinator {
        UpdateCoordinator(host: host, fetcher: fetcher, repository: repository, userHome: UpdateCoordinatorTests.home,
                          kept: UpdatePersisted(settings: UpdateSettings(mode: mode), state: state),
                          startedAt: UpdateCoordinatorTests.start, jitter: 0)
    }

    private func after(_ seconds: Double) { host.facts.now = UpdateCoordinatorTests.start + seconds }

    // MARK: The whole way

    func testAutomaticGoesFromTheCheckToTheInstalledVersion() throws {
        publish()
        host.reply = .some(.accepted(version: proven))
        let updater = coordinator()

        // Just started: nothing is fetched before the delay.
        updater.wake()
        XCTAssertTrue(fetcher.requests.isEmpty)
        XCTAssertEqual(host.wakes.last, UpdateCoordinatorTests.start + 60)
        XCTAssertEqual(updater.view().status, .neverChecked)

        // The delay is over: the manifest, then the bundle, then the archive, each to its place and under its cap.
        after(60)
        updater.wake()
        XCTAssertEqual(fetcher.requests.map(\.url), [manifestURL, bundleURL, zipURL])
        XCTAssertEqual(fetcher.requests.map(\.destination), [.memory, .file(name: manifest.bundleName), .file(name: manifest.zipName)])
        XCTAssertEqual(fetcher.requests.map(\.cap), [UpdateLimits.manifestBytes, UpdateLimits.bundleBytes, manifest.zipBytes])
        for request in fetcher.requests { XCTAssertTrue(UpdateTransportRules.allows(request.url), request.url) }
        // The Mac is in use: the install waits, and is asked about again when two minutes could be over.
        XCTAssertTrue(host.submissions.isEmpty)
        XCTAssertEqual(updater.view().status, .waitingForQuiet(manifest.version))
        XCTAssertTrue(updater.view().downloaded)
        XCTAssertEqual(host.wakes.last, UpdateCoordinatorTests.start + 60 + 115)
        XCTAssertTrue(host.notices.isEmpty)

        // Quiet: the helper is handed the two files in the user's updates folder.
        after(200)
        host.facts.secondsSinceInput = 140
        updater.wake()
        let folder = UpdatePaths.directory(userHome: UpdateCoordinatorTests.home)
        XCTAssertEqual(host.submissions.map(\.zipPath), [folder + "/" + manifest.zipName])
        XCTAssertEqual(host.submissions.map(\.bundlePath), [folder + "/" + manifest.bundleName])
        XCTAssertEqual(host.savedBeforeSubmitting, [true], "the agent may be replaced before the answer comes")
        XCTAssertEqual(updater.kept.state.installing, UpdateState.InFlight(zipSHA256: manifest.zipSHA256, acceptedVersion: proven,
                                                                          since: UpdateCoordinatorTests.start + 200))
        XCTAssertEqual(updater.view().status, .installing(proven))
        XCTAssertFalse(updater.view().canCheck)
        XCTAssertEqual(updater.request(.check, offTunnelConfirmed: true), .busy)
        XCTAssertEqual(host.wakes.last, UpdateCoordinatorTests.start + 200 + 600)
        XCTAssertEqual(host.cleared, 0)

        // The helper's result: told once, and nothing of the download stays.
        after(230)
        host.facts.installedVersion = "0.4.1"
        host.result = UpdateResult(version: proven, zipSHA256: manifest.zipSHA256, outcome: .installed, at: UpdateCoordinatorTests.start + 225)
        updater.wake()
        XCTAssertEqual(host.notices, [.installed(proven)])
        XCTAssertEqual(host.cleared, 1)
        XCTAssertEqual(updater.view().status, .installed(proven))
        XCTAssertEqual(host.saved.last, updater.kept)
        XCTAssertNil(updater.kept.state.installing)
        // The same result read again is no news.
        updater.wake()
        XCTAssertEqual(host.notices.count, 1)
        XCTAssertEqual(fetcher.requests.count, 3)
        XCTAssertEqual(host.submissions.count, 1)
    }

    func testANewAgentReadsTheResultOfTheInstallThatReplacedItsPredecessor() {
        // Replaced before the helper's answer reached the old agent: the file says an install is in flight.
        var state = UpdatePolicyTests.state(manifest, downloaded: true)
        state.submitted(manifest, now: UpdateCoordinatorTests.start - 20)
        host.facts.installedVersion = "0.4.1"
        host.result = UpdateResult(version: proven, zipSHA256: manifest.zipSHA256, outcome: .installed, at: UpdateCoordinatorTests.start - 5)
        // Even a build that names no channel settles what its predecessor began.
        for repository in [UpdateCoordinatorTests.repository, nil] {
            setUp()
            host.facts.installedVersion = "0.4.1"
            host.result = UpdateResult(version: proven, zipSHA256: manifest.zipSHA256, outcome: .installed, at: UpdateCoordinatorTests.start - 5)
            let updater = coordinator(repository: repository, state: state)
            updater.wake()
            XCTAssertEqual(host.notices, [.installed(proven)])
            XCTAssertNil(updater.kept.state.installing)
            XCTAssertEqual(updater.kept.state.lastInstalled?.version, proven)
            XCTAssertTrue(fetcher.requests.isEmpty)
        }
    }

    // MARK: The tunnel

    func testNothingIsFetchedByItselfWithoutATunnel() {
        publish()
        host.facts.tunnelIsDefaultRoute = false
        let updater = coordinator()
        let times: [Double] = [0, 60, 600, 86_400, 2_592_000]
        for seconds in times {
            after(seconds)
            updater.wake()
        }
        XCTAssertTrue(fetcher.requests.isEmpty)
        XCTAssertFalse(updater.view().tunnel)
        // The tunnel is back: the check that was due is made.
        host.facts.tunnelIsDefaultRoute = true
        updater.wake()
        XCTAssertEqual(fetcher.requests.first?.url, manifestURL)
    }

    func testNothingIsFetchedByItselfWhileDNSIsBoundOutsideTheTunnel() {
        publish()
        host.facts.dnsThroughTunnel = false
        let updater = coordinator()
        for seconds in [0.0, 60, 600, 86_400, 2_592_000] {
            after(seconds)
            updater.wake()
        }
        XCTAssertTrue(fetcher.requests.isEmpty)
        XCTAssertTrue(updater.view().tunnel, "the route is the tunnel's")
        XCTAssertFalse(updater.view().dnsThroughTunnel)
        XCTAssertFalse(updater.view().throughVPN)
        // By hand: asked first.
        XCTAssertEqual(updater.request(.check, offTunnelConfirmed: false), .needsConfirmation)
        XCTAssertTrue(fetcher.requests.isEmpty)
        // DNS goes through the tunnel again: the check that was due is made.
        host.facts.dnsThroughTunnel = true
        updater.wake()
        XCTAssertEqual(fetcher.requests.first?.url, manifestURL)
    }

    func testTheCommandLineSaysTheUpdaterWaitsForDNSThroughTheVPN() {
        publish()
        for language in Language.allCases {
            setUp()
            publish()
            let updater = coordinator(.automatic)
            host.facts.dnsThroughTunnel = false
            var told = UpdateCoordinator.command(.status, of: updater, language: language)
            XCTAssertEqual(told.exitCode, CLIExit.ok)
            XCTAssertTrue(told.output.contains(Strings.text(.updNever, language)))
            XCTAssertTrue(told.output.contains(Strings.text(.updNoDNSTunnelNote, language)), told.output)
            XCTAssertFalse(told.output.contains("\n"), "one line")
            told = UpdateCoordinator.command(.check, of: updater, language: language)
            XCTAssertEqual(told.exitCode, CLIExit.refused)
            XCTAssertEqual(told.output, Strings.text(.updCliNeedsWindowDNS, language))
            XCTAssertTrue(fetcher.requests.isEmpty)
            // Without the route the route is named, as before.
            host.facts.tunnelIsDefaultRoute = false
            told = UpdateCoordinator.command(.status, of: updater, language: language)
            XCTAssertTrue(told.output.contains(Strings.text(.updNoTunnelNote, language)))
            XCTAssertFalse(told.output.contains(Strings.text(.updNoDNSTunnelNote, language)))
            // Through the VPN, and with the mode off, nothing is waited for.
            host.facts.tunnelIsDefaultRoute = true
            host.facts.dnsThroughTunnel = true
            XCTAssertEqual(UpdateCoordinator.command(.status, of: updater, language: language).output, Strings.text(.updNever, language))
            host.facts.dnsThroughTunnel = false
            let off = coordinator(.off)
            XCTAssertEqual(UpdateCoordinator.command(.status, of: off, language: language).output, Strings.text(.updNever, language))
        }
    }

    func testWhatTheUserAsksForWithoutTheVPNNeedsTheirYes() {
        publish()
        host.facts.tunnelIsDefaultRoute = false
        let updater = coordinator(.off)
        XCTAssertEqual(updater.request(.check, offTunnelConfirmed: false), .needsConfirmation)
        XCTAssertTrue(fetcher.requests.isEmpty)
        updater.wake()
        XCTAssertTrue(fetcher.requests.isEmpty, "asking is not carried over to a later wake")
        XCTAssertEqual(updater.request(.check, offTunnelConfirmed: true), .started)
        XCTAssertEqual(fetcher.requests.map(\.url), [manifestURL], "the mode is off: the check, and no download by itself")
        XCTAssertEqual(updater.view().status, .available(manifest.version))

        // The download leaves the Mac too: asked again; installing what is here does not.
        XCTAssertEqual(updater.request(.install, offTunnelConfirmed: false), .needsConfirmation)
        XCTAssertEqual(fetcher.requests.count, 1)
        host.reply = .some(.accepted(version: proven))
        XCTAssertEqual(updater.request(.install, offTunnelConfirmed: true), .started)
        XCTAssertEqual(fetcher.requests.map(\.url), [manifestURL, bundleURL, zipURL])
        XCTAssertEqual(host.submissions.count, 1, "the user's word is the quiet moment")
    }

    func testOneThingAtATime() {
        publish()
        fetcher.holds = true
        let updater = coordinator(.notify)
        XCTAssertEqual(updater.request(.check, offTunnelConfirmed: false), .started)
        XCTAssertEqual(updater.view().status, .checking)
        XCTAssertFalse(updater.view().canCheck)
        XCTAssertEqual(updater.request(.check, offTunnelConfirmed: false), .busy)
        XCTAssertEqual(updater.request(.install, offTunnelConfirmed: false), .busy)
        updater.wake()
        XCTAssertEqual(fetcher.requests.count, 1)
        fetcher.release()
        XCTAssertEqual(updater.view().status, .available(manifest.version))
        XCTAssertTrue(updater.view().canCheck)
    }

    // MARK: Notify

    func testNotifyTellsOnceAndInstallsOnTheUsersWord() {
        publish()
        host.reply = .some(.accepted(version: proven))
        let updater = coordinator(.notify)
        XCTAssertEqual(updater.request(.install, offTunnelConfirmed: false), .nothingToInstall, "nothing is known yet")
        after(60)
        updater.wake()
        XCTAssertEqual(fetcher.requests.map(\.url), [manifestURL], "nothing is downloaded before the user says so")
        XCTAssertEqual(host.notices, [.available(manifest.version)])
        XCTAssertEqual(updater.view().status, .available(manifest.version))
        XCTAssertTrue(updater.view().canInstall)
        after(3600)
        updater.wake()
        XCTAssertEqual(host.notices.count, 1, "once")

        XCTAssertEqual(updater.request(.install, offTunnelConfirmed: false), .started)
        XCTAssertEqual(fetcher.requests.map(\.url), [manifestURL, bundleURL, zipURL])
        XCTAssertEqual(host.submissions.count, 1, "at once, though the Mac is in use")
    }

    // MARK: Failures

    func testARefusalIsToldOnceAndTheArchiveIsLeftAlone() {
        publish()
        host.reply = .some(.refused(.provenance))
        host.facts.protectedAppRunning = false
        let updater = coordinator()
        after(60)
        updater.wake()
        XCTAssertEqual(host.submissions.count, 1)
        let failure = UpdateState.Failure(zipSHA256: manifest.zipSHA256, kind: .refused(.provenance), at: UpdateCoordinatorTests.start + 60)
        XCTAssertEqual(host.notices, [.failed(failure)])
        XCTAssertEqual(host.cleared, 1, "nothing of it stays")
        XCTAssertNil(updater.kept.state.downloadedSHA256)
        XCTAssertNil(updater.kept.state.installing)
        XCTAssertEqual(updater.view().status, .failed(failure))
        XCTAssertFalse(updater.view().canInstall)
        // Days of waking: the same archive is not fetched or handed over again, by itself or by the user's word.
        for day in 1...6 {
            after(60 + Double(day) * 86_400)
            updater.wake()
            XCTAssertEqual(updater.request(.install, offTunnelConfirmed: true), .nothingToInstall)
        }
        XCTAssertEqual(fetcher.requests.filter { $0.url == zipURL }.count, 1)
        XCTAssertEqual(host.submissions.count, 1)
        XCTAssertEqual(host.notices.count, 1)
        // Another archive under the same version is another update.
        let other = UpdatePolicyTests.manifest(digest: UpdatePolicyTests.otherDigest)
        fetcher.answers[manifestURL] = .success(.bytes(other.encoded()))
        fetcher.answers[zipURL] = .success(.file(name: other.zipName, bytes: other.zipBytes, sha256: other.zipSHA256))
        host.reply = .some(.accepted(version: proven))
        XCTAssertEqual(updater.request(.check, offTunnelConfirmed: false), .started)
        XCTAssertEqual(host.submissions.count, 2)
    }

    func testWhatIsNotTheArchiveIsNeverHandedToTheHelper() {
        publish()
        host.facts.protectedAppRunning = false
        // The bundle does not come: the archive is not even asked for.
        fetcher.answers[bundleURL] = .failure(.status)
        var updater = coordinator()
        after(60)
        updater.wake()
        XCTAssertEqual(fetcher.requests.map(\.url), [manifestURL, bundleURL])
        XCTAssertTrue(host.submissions.isEmpty)
        XCTAssertEqual(updater.view().status, .downloadFailed(manifest.version))
        XCTAssertEqual(host.cleared, 1)
        XCTAssertTrue(host.notices.isEmpty, "tried again later, without a word")
        XCTAssertTrue(updater.kept.state.failures.isEmpty)
        XCTAssertEqual(host.wakes.last, UpdateCoordinatorTests.start + 60 + 3600)

        // Other bytes behind the archive's name.
        setUp()
        publish()
        host.facts.protectedAppRunning = false
        fetcher.answers[zipURL] = .success(.file(name: manifest.zipName, bytes: manifest.zipBytes, sha256: UpdatePolicyTests.otherDigest))
        updater = coordinator()
        after(60)
        updater.wake()
        XCTAssertEqual(fetcher.requests.map(\.url), [manifestURL, bundleURL, zipURL])
        XCTAssertTrue(host.submissions.isEmpty)
        XCTAssertEqual(host.cleared, 1)
        // An hour later it is tried again, and this time it is the archive.
        publish()
        host.reply = .some(.accepted(version: proven))
        after(60 + 3600)
        updater.wake()
        XCTAssertEqual(host.submissions.count, 1)
    }

    func testAHelperThatDoesNotAnswerIsAskedAgainLaterWithTheSameFiles() {
        publish()
        host.reply = .some(nil)
        host.facts.protectedAppRunning = false
        let updater = coordinator()
        after(60)
        updater.wake()
        XCTAssertEqual(host.submissions.count, 1)
        XCTAssertTrue(host.notices.isEmpty)
        XCTAssertEqual(host.cleared, 0)
        XCTAssertNil(updater.kept.state.installing)
        XCTAssertEqual(updater.view().status, .waitingForQuiet(manifest.version))
        after(120)
        updater.wake()
        XCTAssertEqual(host.submissions.count, 1, "not at once")
        after(60 + 3600)
        host.reply = .some(.refused(.busy))
        updater.wake()
        XCTAssertEqual(host.submissions.count, 2)
        XCTAssertTrue(updater.kept.state.failures.isEmpty, "busy says nothing against the archive")
        XCTAssertEqual(fetcher.requests.filter { $0.url == zipURL }.count, 1, "not downloaded again")
    }

    func testAnAcceptedInstallWithoutAResultFailsAfterTenMinutesAndOnlyThenOffersTheCommand() {
        publish()
        host.reply = .some(.accepted(version: proven))
        host.facts.protectedAppRunning = false
        let updater = coordinator()
        after(60)
        updater.wake()
        XCTAssertEqual(updater.view().status, .installing(proven))
        after(60 + 599)
        updater.wake()
        XCTAssertTrue(host.notices.isEmpty)
        after(60 + 600)
        updater.wake()
        let failure = UpdateState.Failure(zipSHA256: manifest.zipSHA256, kind: .noResult, at: UpdateCoordinatorTests.start + 660, provenVersion: proven)
        XCTAssertEqual(host.notices, [.failed(failure)])
        XCTAssertEqual(updater.view().status, .failed(failure))
        XCTAssertEqual(host.cleared, 1)
        let told = UpdateText.failure(failure, repository: UpdateCoordinatorTests.repository, language: .en)
        XCTAssertEqual(told.command, "curl -fsSL https://github.com/some-owner/some.repo/releases/download/v0.4.1/install.sh | bash")
    }

    func testAFailedSwapIsToldWithTheVersionTheHelperProved() {
        publish()
        // The helper proved another version than the manifest stated: its word is the one that is shown.
        let helpers = ReleaseVersion("0.4.2")!
        host.reply = .some(.accepted(version: helpers))
        host.facts.protectedAppRunning = false
        let updater = coordinator()
        after(60)
        updater.wake()
        host.result = UpdateResult(version: helpers, zipSHA256: manifest.zipSHA256, outcome: .rolledBack(.helperNotStarted),
                                   at: UpdateCoordinatorTests.start + 70)
        after(80)
        updater.wake()
        let failure = UpdateState.Failure(zipSHA256: manifest.zipSHA256, kind: .swap(.helperNotStarted), at: UpdateCoordinatorTests.start + 80,
                                          provenVersion: helpers)
        XCTAssertEqual(host.notices, [.failed(failure)])
        XCTAssertEqual(UpdateText.failure(failure, repository: UpdateCoordinatorTests.repository, language: .zhHans).command,
                       "curl -fsSL https://github.com/some-owner/some.repo/releases/download/v0.4.2/install.sh | bash")
    }

    // MARK: The user's choice, and a build without a channel

    func testTheModeIsSavedAndTakesEffectAtOnce() {
        publish()
        let updater = coordinator(.off)
        after(86_400)
        updater.wake()
        XCTAssertTrue(fetcher.requests.isEmpty)
        updater.setMode(.off)
        XCTAssertTrue(host.saved.isEmpty, "the same choice again writes nothing")
        updater.setMode(.notify)
        XCTAssertEqual(host.saved.first?.settings.mode, .notify)
        XCTAssertEqual(updater.view().mode, .notify)
        XCTAssertEqual(fetcher.requests.map(\.url), [manifestURL], "a check was due")
        XCTAssertEqual(host.notices, [.available(manifest.version)])
    }

    func testABuildThatNamesNoChannelFetchesNothing() {
        publish()
        for repository in [nil, "", "no-slash", "a/b/c", "owner/na me", "https://example.com/x"] as [String?] {
            let updater = coordinator(repository: repository)
            after(86_400)
            updater.wake()
            XCTAssertEqual(updater.request(.check, offTunnelConfirmed: true), .noChannel)
            XCTAssertEqual(updater.request(.install, offTunnelConfirmed: true), .noChannel)
            XCTAssertEqual(updater.view().status, .unavailable)
            XCTAssertFalse(updater.view().canCheck)
            let told = UpdateCoordinator.command(.check, of: updater, language: .en)
            XCTAssertEqual(told.exitCode, CLIExit.error)
            XCTAssertEqual(told.output, Strings.text(.updNoRepository, .en))
        }
        XCTAssertTrue(fetcher.requests.isEmpty)
        XCTAssertTrue(host.wakes.isEmpty)
    }

    // MARK: The command line

    func testTheCommandLineSaysWhatHappenedInOneLine() {
        publish()
        for language in Language.allCases {
            setUp()
            publish()
            XCTAssertEqual(UpdateCoordinator.command(.status, of: nil, language: language).exitCode, CLIExit.error)
            let updater = coordinator(.notify)
            var told = UpdateCoordinator.command(.status, of: updater, language: language)
            XCTAssertEqual(told.exitCode, CLIExit.ok)
            XCTAssertEqual(told.output, Strings.text(.updNever, language))
            XCTAssertTrue(fetcher.requests.isEmpty, "asking how things stand starts nothing")

            told = UpdateCoordinator.command(.install, of: updater, language: language)
            XCTAssertEqual(told.exitCode, CLIExit.error)
            XCTAssertEqual(told.output, Strings.text(.updMsgNothingToInstall, language))

            // Never off the VPN from the command line: any program of the user can run it.
            host.facts.tunnelIsDefaultRoute = false
            told = UpdateCoordinator.command(.check, of: updater, language: language)
            XCTAssertEqual(told.exitCode, CLIExit.refused)
            XCTAssertEqual(told.output, Strings.text(.updCliNeedsWindow, language))
            XCTAssertTrue(fetcher.requests.isEmpty)

            host.facts.tunnelIsDefaultRoute = true
            told = UpdateCoordinator.command(.check, of: updater, language: language)
            XCTAssertEqual(told.exitCode, CLIExit.ok)
            XCTAssertEqual(told.output, Strings.text(.updCliCheckStarted, language))
            XCTAssertEqual(fetcher.requests.map(\.url), [manifestURL])
            told = UpdateCoordinator.command(.status, of: updater, language: language)
            XCTAssertEqual(told.output, Strings.text(.updAvailable, language, ["version": "0.4.1"]))

            fetcher.holds = true
            told = UpdateCoordinator.command(.install, of: updater, language: language)
            XCTAssertEqual(told.exitCode, CLIExit.ok)
            XCTAssertEqual(told.output, Strings.text(.updCliInstallStarted, language))
            told = UpdateCoordinator.command(.check, of: updater, language: language)
            XCTAssertEqual(told.exitCode, CLIExit.refused)
            XCTAssertEqual(told.output, Strings.text(.updMsgBusy, language))
            for line in [told.output] { XCTAssertFalse(line.contains("\n")) }
        }
    }

    func testTheUpdateCommandIsParsedAndCarriedOnTheWire() throws {
        func parsed(_ arguments: [String]) -> CLICommand? {
            if case .success(let invocation) = CLIArguments.parse(arguments, language: .en) { return invocation.command }
            return nil
        }
        XCTAssertEqual(parsed(["update"]), .update(.status))
        XCTAssertEqual(parsed(["update", "status"]), .update(.status))
        XCTAssertEqual(parsed(["update", "check"]), .update(.check))
        XCTAssertEqual(parsed(["update", "install"]), .update(.install))
        for wrong in [["update", "now"], ["update", "check", "install"], ["update", "--yes"], ["update", "CHECK"], ["update", ""]] {
            XCTAssertNil(parsed(wrong), "\(wrong)")
        }
        for language in Language.allCases {
            guard case .failure(let error) = CLIArguments.parse(["update", "now"], language: language) else { return XCTFail("parsed") }
            XCTAssertEqual(error.message, Strings.text(.updCliUsage, language))
            XCTAssertTrue(CLIArguments.usage(language).contains("update [check|install|status]"))
        }
        let id = "0F8FAD5B-D9CB-469F-A165-70867728950E"
        for verb in UpdateVerb.allCases {
            let request = CLIRequest(id: id, createdAt: 100, command: .update(verb))
            let data = try CLIProtocol.encode(request)
            XCTAssertEqual(try CLIProtocol.decode(data, now: 101), request, "\(verb)")
        }
        // A word the agent does not know, or none, is no command.
        let sent = try XCTUnwrap(String(data: try CLIProtocol.encode(CLIRequest(id: id, createdAt: 100, command: .update(.check))), encoding: .utf8))
        XCTAssertTrue(sent.contains("\"check\""))
        for other in ["\"downgrade\"", "\"CHECK\"", "\"\"", "7", "null"] {
            let odd = sent.replacingOccurrences(of: "\"check\"", with: other)
            XCTAssertThrowsError(try CLIProtocol.decode(Data(odd.utf8), now: 101), other)
        }
    }
}
