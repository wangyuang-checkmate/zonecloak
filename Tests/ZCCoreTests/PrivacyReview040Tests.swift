import XCTest
@testable import ZCCore

/// Security review of 0.4.0, privacy and network lens: the updater's tunnel gate.
///
/// The rule (`UpdatePolicy`, top of the file): automatic requests only while the default route
/// goes through the tunnel, and what the user asks for by hand without the tunnel only after their
/// yes. A download is two requests (the provenance bundle, then the archive of up to 64 MiB). The
/// gate is asked once, before the first; the second leaves whatever the route is by then.
final class PrivacyReview040Tests: XCTestCase {
    static let start: Timestamp = 1_800_000_000
    static let repository = "some-owner/some.repo"

    /// A transport that runs a hook right before it answers a request whose address ends in `suffix`
    /// (the network changing while that request was under way), and records every request.
    private final class RouteDropFetcher: UpdateFetching {
        var requests: [UpdateFetchRequest] = []
        var answers: [String: Result<UpdateFetched, UpdateFetchError>] = [:]
        var beforeAnswering: [String: () -> Void] = [:]

        func fetch(_ request: UpdateFetchRequest, completion: @escaping (Result<UpdateFetched, UpdateFetchError>) -> Void) {
            requests.append(request)
            for (suffix, hook) in beforeAnswering where request.url.hasSuffix(suffix) { hook() }
            completion(answers[request.url] ?? .failure(.network))
        }
    }

    private let manifest = UpdatePolicyTests.manifest()
    private var repository: UpdateRepository { UpdateRepository(PrivacyReview040Tests.repository)! }

    private func setUp(_ mode: UpdateMode, available: Bool) -> (UpdateCoordinator, FakeUpdateHost, RouteDropFetcher) {
        let host = FakeUpdateHost(now: PrivacyReview040Tests.start)
        let fetcher = RouteDropFetcher()
        fetcher.answers[UpdateChannel.manifestURL(repository)] = .success(.bytes(manifest.encoded()))
        fetcher.answers[UpdateChannel.bundleURL(repository, manifest)] =
            .success(.file(name: manifest.bundleName, bytes: 4000, sha256: UpdatePolicyTests.otherDigest))
        fetcher.answers[UpdateChannel.zipURL(repository, manifest)] =
            .success(.file(name: manifest.zipName, bytes: manifest.zipBytes, sha256: manifest.zipSHA256))
        var state = UpdateState()
        if available {
            state.available = manifest
            state.lastCheck = UpdateState.Check(at: PrivacyReview040Tests.start - 60, outcome: .read)
        }
        let updater = UpdateCoordinator(host: host, fetcher: fetcher, repository: PrivacyReview040Tests.repository,
                                        userHome: "/Users/someone",
                                        kept: UpdatePersisted(settings: UpdateSettings(mode: mode), state: state),
                                        startedAt: PrivacyReview040Tests.start, jitter: 0)
        return (updater, host, fetcher)
    }

    /// Automatic mode: the download starts through the tunnel; the VPN drops while the bundle is
    /// fetched. The 64 MiB archive must not then be asked for off the VPN (the user never said yes).
    func testAutomaticArchiveFetchIsNotMadeAfterTheTunnelDroppedDuringTheBundle() {
        let (updater, host, fetcher) = setUp(.automatic, available: true)
        host.facts.now = PrivacyReview040Tests.start + 120
        fetcher.beforeAnswering[".sigstore.json"] = { host.facts.tunnelIsDefaultRoute = false }
        updater.wake()
        let bundleURL = UpdateChannel.bundleURL(repository, manifest)
        let zipURL = UpdateChannel.zipURL(repository, manifest)
        XCTAssertEqual(fetcher.requests.first?.url, bundleURL, "the download started through the tunnel")
        XCTAssertFalse(fetcher.requests.map(\.url).contains(zipURL),
                       "the archive was requested although the default route no longer goes through the tunnel: "
                       + "\(fetcher.requests.map(\.url))")
    }

    /// By hand, with the tunnel up (so the user was never asked): the VPN drops while the bundle
    /// is fetched. The archive request now leaves without the VPN and without the user's yes.
    func testManualInstallDoesNotFetchTheArchiveOffTheVPNWithoutAYes() {
        let (updater, host, fetcher) = setUp(.notify, available: true)
        host.facts.now = PrivacyReview040Tests.start + 120
        fetcher.beforeAnswering[".sigstore.json"] = { host.facts.tunnelIsDefaultRoute = false }
        XCTAssertEqual(updater.request(.install, offTunnelConfirmed: false), .started)
        let zipURL = UpdateChannel.zipURL(repository, manifest)
        XCTAssertFalse(fetcher.requests.map(\.url).contains(zipURL),
                       "the archive was requested off the VPN without the user's yes: \(fetcher.requests.map(\.url))")
    }
}
