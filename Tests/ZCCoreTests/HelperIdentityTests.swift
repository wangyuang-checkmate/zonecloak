import XCTest
@testable import ZCCore

/// Which programs are the VPN client's, by code identity (WP2; spec v2 §2.5, §2.6).
final class HelperIdentityTests: XCTestCase {
    private let verge = "/Applications/Clash Verge.app"
    private let vergeID = "io.github.clash-verge-rev.clash-verge-rev"

    /// Every folder root's 0755 and the file root's 0755, but where the test says otherwise.
    private func stat(_ overrides: [String: FileOwnership] = [:]) -> (String) -> FileOwnership? {
        { path in overrides[path] ?? FileOwnership(uid: 0, mode: 0o40755, isSymbolicLink: false) }
    }

    private func bundleIDs(_ map: [String: String]) -> (String) -> String? { { map[$0] } }

    func testTheBundleOfAnExecutableIsTheOutermostAppWithContents() {
        XCTAssertEqual(ClientIdentity.bundle(ofExecutable: verge + "/Contents/MacOS/verge-mihomo"), verge)
        XCTAssertEqual(ClientIdentity.bundle(ofExecutable: verge + "/Contents/Library/LoginItems/Helper.app/Contents/MacOS/Helper"), verge)
        XCTAssertNil(ClientIdentity.bundle(ofExecutable: "/usr/local/bin/mihomo"))
        XCTAssertNil(ClientIdentity.bundle(ofExecutable: "/Applications/Clash Verge.app"))
        XCTAssertNil(ClientIdentity.bundle(ofExecutable: "/Applications/X.app/Contents"))
        XCTAssertNil(ClientIdentity.bundle(ofExecutable: "/Applications/../X.app/Contents/MacOS/x"))
        XCTAssertNil(ClientIdentity.bundle(ofExecutable: "relative/X.app/Contents/MacOS/x"))
    }

    func testAProgramInsideACataloguedClientsBundleIsTheClients() {
        let ids = bundleIDs([verge: vergeID, "/Applications/Other.app": "com.example.other"])
        XCTAssertTrue(ClientIdentity.isClientCode(executable: verge + "/Contents/MacOS/verge-mihomo", bundleID: ids, stat: stat()))
        // Case does not matter, as for the system.
        XCTAssertTrue(ClientIdentity.isClientCode(executable: verge + "/Contents/MacOS/x",
                                                  bundleID: bundleIDs([verge: vergeID.uppercased()]), stat: stat()))
        XCTAssertFalse(ClientIdentity.isClientCode(executable: "/Applications/Other.app/Contents/MacOS/mihomo-ish", bundleID: ids,
                                                   stat: stat()))
        XCTAssertFalse(ClientIdentity.isClientCode(executable: nil, bundleID: ids, stat: stat()))
    }

    func testACoreNameAloneIsNotEnough() {
        // A mihomo the user put in a folder of their own: any program can be named so.
        let userOwned = stat(["/opt/homebrew": FileOwnership(uid: 501, mode: 0o40755, isSymbolicLink: false)])
        XCTAssertFalse(ClientIdentity.isClientCode(executable: "/opt/homebrew/bin/mihomo", bundleID: bundleIDs([:]), stat: userOwned))
        // The same in a folder only root can write to: root put it there.
        XCTAssertTrue(ClientIdentity.isClientCode(executable: "/opt/zc/bin/mihomo", bundleID: bundleIDs([:]), stat: stat()))
        // A core inside an app bundle that is not a client's counts by the bundle only.
        XCTAssertFalse(ClientIdentity.isClientCode(executable: "/Applications/Other.app/Contents/MacOS/mihomo",
                                                   bundleID: bundleIDs(["/Applications/Other.app": "com.example.other"]),
                                                   stat: stat(["/Applications": FileOwnership(uid: 0, mode: 0o40775, isSymbolicLink: false)])))
        // ClashX Meta's core, named after its helper.
        XCTAssertTrue(ClientIdentity.isClientCode(executable: "/Library/PrivilegedHelperTools/com.metacubex.ClashX.ProxyConfigHelper.meta",
                                                  bundleID: bundleIDs([:]), stat: stat()))
        XCTAssertFalse(ClientIdentity.isClientCode(executable: "/opt/zc/bin/dnsmasq", bundleID: bundleIDs([:]), stat: stat()))
    }

    func testRootOnlyMeansEveryFolderRootsNotWritableByOthersAndNoLink() {
        XCTAssertTrue(ClientIdentity.isRootOnly("/opt/zc/bin/mihomo", stat: stat()))
        XCTAssertFalse(ClientIdentity.isRootOnly("/opt/zc/bin/mihomo",
                                                 stat: stat(["/opt/zc": FileOwnership(uid: 0, mode: 0o40775, isSymbolicLink: false)])))
        XCTAssertFalse(ClientIdentity.isRootOnly("/opt/zc/bin/mihomo",
                                                 stat: stat(["/opt/zc/bin/mihomo": FileOwnership(uid: 0, mode: 0o100757, isSymbolicLink: false)])))
        XCTAssertFalse(ClientIdentity.isRootOnly("/opt/zc/bin/mihomo",
                                                 stat: stat(["/opt": FileOwnership(uid: 0, mode: 0o120755, isSymbolicLink: true)])))
        XCTAssertFalse(ClientIdentity.isRootOnly("/opt/zc/bin/mihomo", stat: { $0 == "/opt/zc" ? nil : FileOwnership(uid: 0, mode: 0o755, isSymbolicLink: false) }))
        XCTAssertFalse(ClientIdentity.isRootOnly("/opt/./zc/mihomo", stat: stat()))
        XCTAssertFalse(ClientIdentity.isRootOnly("opt/zc/mihomo", stat: stat()))
    }

    // MARK: The DNS server on this Mac

    private func listener(_ address: String, uid: UInt32 = 0, client: Bool = true, udp: Bool = true) -> ResolverListener {
        ResolverListener(pid: 400, uid: uid, address: address, udp: udp, isClientCode: client)
    }

    func testRootsClientCoreOnTheResolversAddressIsTheClient() {
        XCTAssertEqual(ClientIdentity.resolverOwnerIsClient(resolvers: ["127.0.0.1"], listeners: [listener("127.0.0.1"),
                                                                                                  listener("127.0.0.1", udp: false)]), true)
        // On the wildcard address it receives the queries too.
        XCTAssertEqual(ClientIdentity.resolverOwnerIsClient(resolvers: ["127.0.0.1"], listeners: [listener("0.0.0.0")]), true)
        // Sockets on other addresses do not matter.
        XCTAssertEqual(ClientIdentity.resolverOwnerIsClient(resolvers: ["127.0.0.1"],
                                                            listeners: [listener("127.0.0.1"), listener("192.0.2.1", uid: 501, client: false)]), true)
    }

    func testAnyOtherSocketThatCanReceiveTheQueriesLeavesItOpen() {
        // A user's process on the wildcard address, next to the client.
        XCTAssertEqual(ClientIdentity.resolverOwnerIsClient(resolvers: ["127.0.0.1"],
                                                            listeners: [listener("127.0.0.1"), listener("0.0.0.0", uid: 501, client: false)]), false)
        // The client's code, but not running as root.
        XCTAssertEqual(ClientIdentity.resolverOwnerIsClient(resolvers: ["127.0.0.1"], listeners: [listener("127.0.0.1", uid: 501)]), false)
        // Root, but not the client's code (a DNS server of another program).
        XCTAssertEqual(ClientIdentity.resolverOwnerIsClient(resolvers: ["127.0.0.1"], listeners: [listener("127.0.0.1", client: false)]), false)
        // A dual-stack wildcard socket receives IPv4 queries as well.
        XCTAssertEqual(ClientIdentity.resolverOwnerIsClient(resolvers: ["127.0.0.1"],
                                                            listeners: [listener("127.0.0.1"), listener("::", uid: 501, client: false)]), false)
        // Nothing listens at all, or only over TCP.
        XCTAssertEqual(ClientIdentity.resolverOwnerIsClient(resolvers: ["127.0.0.1"], listeners: []), false)
        XCTAssertEqual(ClientIdentity.resolverOwnerIsClient(resolvers: ["127.0.0.1"], listeners: [listener("127.0.0.1", udp: false)]), false)
    }

    func testWithoutALoopbackResolverThereIsNothingToAsk() {
        XCTAssertNil(ClientIdentity.resolverOwnerIsClient(resolvers: ["198.18.0.2", "192.0.2.53"], listeners: [listener("127.0.0.1")]))
        XCTAssertNil(ClientIdentity.resolverOwnerIsClient(resolvers: [], listeners: []))
        XCTAssertEqual(ClientIdentity.resolverOwnerIsClient(resolvers: ["::1"], listeners: [listener("::1")]), true)
    }

    // MARK: Coalitions kept out of the freeze

    private func entry(_ pid: Int32, ppid: Int32 = 1, path: String, coalition: UInt64?) -> ProcessEntry {
        ProcessEntry(pid: pid, ppid: ppid, uid: 501, executablePath: path, name: "x", startTime: 1, coalition: coalition)
    }

    func testTheClientsCoalitionIsKeptOutUnlessAProtectedAppIsInIt() {
        let client = verge + "/Contents/MacOS/clash-verge"
        let safari = ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app",
                                  resolvedBundlePath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
                                  resolvedExecutable: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari")
        let table = [
            entry(10, path: client, coalition: 900),
            entry(11, path: "/System/Library/Frameworks/WebKit.framework/XPCServices/x", coalition: 900),
            entry(20, path: safari.resolvedExecutable!, coalition: 901),
        ]
        XCTAssertEqual(ClientIdentity.excludedCoalitions(table: table, clientMainExecutables: [client], protectedApps: [safari]), [900])
        // Started from inside a protected app (it shares the app's coalition): not kept out.
        let inside = [entry(20, path: safari.resolvedExecutable!, coalition: 901), entry(30, ppid: 20, path: client, coalition: 901)]
        XCTAssertEqual(ClientIdentity.excludedCoalitions(table: inside, clientMainExecutables: [client], protectedApps: [safari]), [])
        // Not started by launchd: a copy some program ran, not the client the user opened.
        let child = [entry(40, ppid: 33, path: client, coalition: 902)]
        XCTAssertEqual(ClientIdentity.excludedCoalitions(table: child, clientMainExecutables: [client], protectedApps: []), [])
        // No coalition read, or the kernel's "none".
        XCTAssertEqual(ClientIdentity.excludedCoalitions(table: [entry(10, path: client, coalition: nil), entry(12, path: client, coalition: 0)],
                                                         clientMainExecutables: [client], protectedApps: []), [])
    }

    func testRunningClientBundlesAreFoundByTheirIdentifier() {
        let table = [entry(10, path: verge + "/Contents/MacOS/clash-verge", coalition: 1),
                     entry(11, path: verge + "/Contents/MacOS/verge-mihomo", coalition: 1),
                     entry(12, path: "/Applications/Other.app/Contents/MacOS/Other", coalition: 2),
                     entry(13, path: "/usr/bin/true", coalition: 3)]
        var asked: [String] = []
        let bundles = ClientIdentity.clientBundles(table: table, bundleID: { bundle in
            asked.append(bundle)
            return bundle == self.verge ? self.vergeID : "com.example.other"
        })
        XCTAssertEqual(bundles, [verge])
        XCTAssertEqual(asked, [verge, "/Applications/Other.app"], "each bundle is read once")
    }
}
