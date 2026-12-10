import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6 §2.1: "Block traffic outside the tunnel" (`FixID.tunnelOutsideBlocked`, `TunnelGuard`).
final class TunnelGuardTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let node4 = IPAddress("203.0.113.7")!
    private let node6 = IPAddress("2001:db8::7")!
    private let router = IPAddress("192.168.1.1")!

    private func ready(_ interfaces: [String] = [], nodes: Set<IPAddress> = [], tokens: Set<String> = [], enabled: Bool = false)
        -> TunnelGuardReading {
        TunnelGuardReading(pfEnabled: enabled, loaded: TunnelGuardLoaded(interfaces: interfaces, nodes: nodes), tokens: tokens,
                           mainReachesAnchor: true)
    }

    private func input(wanted: Bool = true, tunnel: Bool? = true, interfaces: [String]? = ["en0"], nodes: [IPAddress]? = nil,
                       dnsSafe: Bool? = true, reading: TunnelGuardReading? = nil, entry: TunnelGuardEntry? = nil,
                       confirmation: TunnelGuardConfirmation = .notWaiting, holding: Bool = false, probation: Bool = false,
                       stopping: Bool = false, laterVersion: Bool = false, now: Timestamp? = nil) -> TunnelGuardInput {
        TunnelGuardInput(now: now ?? t0, wanted: wanted, protectionEnabled: true, tunnelCarriesDefault: tunnel, interfaces: interfaces,
                         nodes: nodes ?? [node4], dnsSafe: dnsSafe, reading: reading ?? ready(), entry: entry, laterVersion: laterVersion, holding: holding,
                         probation: probation, stopping: stopping, confirmation: confirmation)
    }

    // MARK: Rules

    func testTheRulesPassOnlyDHCPNeighbourDiscoveryAndTheNodes() throws {
        let rules = try XCTUnwrap(TunnelGuard.rules(interfaces: ["en0", "en0; pass", "-en1"], nodes: [node6, node4]))
        XCTAssertEqual(rules, """
            pass out quick on en0 inet proto udp from any port 68 to any port 67
            pass out quick on en0 inet6 proto udp from any port 546 to any port 547
            pass out quick on en0 inet6 proto ipv6-icmp icmp6-type { 133, 134, 135, 136 }
            pass out quick on en0 inet from any to 203.0.113.7
            pass out quick on en0 inet6 from any to 2001:db8::7
            block drop out quick on en0 all

            """)
        // One block per interface, sorted.
        let two = try XCTUnwrap(TunnelGuard.rules(interfaces: ["en5", "en0"], nodes: [node4]))
        XCTAssertEqual(two.split(separator: "\n").filter { $0.hasPrefix("block") },
                       ["block drop out quick on en0 all", "block drop out quick on en5 all"])
        // Never without a node (the tunnel itself would be cut), never without an interface.
        XCTAssertNil(TunnelGuard.rules(interfaces: ["en0"], nodes: []))
        XCTAssertNil(TunnelGuard.rules(interfaces: ["utun3!"], nodes: [node4]))
        XCTAssertEqual(TunnelGuard.anchor, "com.apple/251.ZoneCloakTunnel")
        XCTAssertNotEqual(TunnelGuard.anchor, RouterBlock.anchor, "flushing one never touches the other")
    }

    func testTheLoadedRulesAreReadBackLeniently() {
        // pfctl prints the rules in its own normalised form [需核实: the exact form].
        let listed = """
            pass out quick on en0 inet proto udp from any port = 68 to any port = 67 keep state
            pass out quick on en0 inet6 proto udp from any port = 546 to any port = 547 keep state
            pass out quick on en0 inet6 proto ipv6-icmp all icmp6-type routersol keep state
            pass out quick on en0 inet6 proto ipv6-icmp all icmp6-type neighbrsol keep state
            pass out quick on en0 inet from any to 203.0.113.7 flags S/SA keep state
            pass out quick on en0 inet6 from any to 2001:db8::7/128 flags S/SA keep state
            block drop out quick on en0 all
            """
        XCTAssertEqual(TunnelGuard.loaded(rules: listed), TunnelGuardLoaded(interfaces: ["en0"], nodes: [node4, node6]))
        XCTAssertEqual(TunnelGuard.loaded(rules: ""), TunnelGuardLoaded(interfaces: [], nodes: []))
        XCTAssertEqual(TunnelGuard.loaded(rules: TunnelGuard.rules(interfaces: ["en0", "en7"], nodes: [node4]) ?? ""),
                       TunnelGuardLoaded(interfaces: ["en0", "en7"], nodes: [node4]))
        // A rule of another shape: unreadable, loaded again.
        XCTAssertNil(TunnelGuard.loaded(rules: "pass out all\n"))
        XCTAssertNil(TunnelGuard.loaded(rules: "pass out quick on en0 inet from any to vpn.example.com\n"))
        // Rules for an interface without its closing block are not the guard's: loaded again.
        XCTAssertNil(TunnelGuard.loaded(rules: "pass out quick on en0 inet from any to 203.0.113.7\n"))
    }

    // MARK: Nodes

    func testNodesAreTheStaticHostRoutesThroughAPhysicalRouter() {
        let physical: [String: Set<IPAddress>] = ["en0": [router]]
        let routes = [
            TunnelGuardRoute(destination: node4, host: true, gateway: router, interface: "en0", isStatic: true, cloned: false),
            // A destination cloned for traffic that went out on en0: a leak, never a node.
            TunnelGuardRoute(destination: IPAddress("198.51.100.9")!, host: true, gateway: router, interface: "en0", isStatic: false,
                             cloned: true),
            // Through the tunnel, or not through the router, or a network: none is a node.
            TunnelGuardRoute(destination: IPAddress("198.51.100.10")!, host: true, gateway: nil, interface: "utun4", isStatic: true,
                             cloned: false),
            TunnelGuardRoute(destination: IPAddress("198.51.100.11")!, host: true, gateway: IPAddress("192.168.1.2"), interface: "en0",
                             isStatic: true, cloned: false),
            TunnelGuardRoute(destination: IPAddress("10.0.0.0")!, host: false, gateway: router, interface: "en0", isStatic: true,
                             cloned: false),
            // The router itself is no node.
            TunnelGuardRoute(destination: router, host: true, gateway: router, interface: "en0", isStatic: true, cloned: false),
        ]
        XCTAssertEqual(TunnelGuard.nodes(routes: routes, physical: physical), [node4])
        XCTAssertEqual(TunnelGuard.nodes(routes: routes, physical: [:]), [])
    }

    func testRoutesAreReadFromNetstat() {
        // `netstat -rn` [需核实: the columns on 15, 26 and 27].
        let output = """
            Routing tables

            Internet:
            Destination        Gateway            Flags               Netif Expire
            0/1                198.18.0.1         UGScg               utun4
            default            192.168.1.1        UGScg                 en0
            203.0.113.7        192.168.1.1        UGHS                  en0
            198.51.100.9       192.168.1.1        UGHWIi                en0     12
            192.168.1          link#6             UCS                   en0      !

            Internet6:
            Destination                             Gateway                                 Flags               Netif Expire
            2001:db8::7                             fe80::1%en0                             UGHS                  en0
            """
        let routes = TunnelGuard.routes(netstat: output)
        let host = routes.filter(\.host)
        XCTAssertEqual(host.count, 3)
        XCTAssertEqual(host.first { $0.destination == node4 }?.gateway, router)
        XCTAssertEqual(host.first { $0.destination == node4 }?.isStatic, true)
        XCTAssertEqual(host.first { $0.destination == IPAddress("198.51.100.9") }?.cloned, true)
        XCTAssertEqual(host.first { $0.destination == node6 }?.gateway, IPAddress("fe80::1"))
        XCTAssertEqual(TunnelGuard.nodes(routes: routes, physical: ["en0": [router, IPAddress("fe80::1")!]]), [node4, node6])
    }

    func testDNSMustNotDependOnAPhysicalResolver() {
        XCTAssertEqual(TunnelGuard.dnsSafe([.loopback, .throughTunnel]), true)
        XCTAssertEqual(TunnelGuard.dnsSafe([]), true)
        XCTAssertEqual(TunnelGuard.dnsSafe([.loopback, .physical]), false)
        XCTAssertNil(TunnelGuard.dnsSafe([.throughTunnel, .unknown]))
        XCTAssertNil(TunnelGuard.dnsSafe(nil))
        XCTAssertEqual(TunnelGuard.resolverPath(IPAddress("127.0.0.1")!, route: .interface("en0"), physical: ["en0"]), .loopback)
        XCTAssertEqual(TunnelGuard.resolverPath(IPAddress("198.18.0.2")!, route: .interface("utun4"), physical: ["en0"]), .throughTunnel)
        XCTAssertEqual(TunnelGuard.resolverPath(router, route: .interface("en0"), physical: ["en0"]), .physical)
        XCTAssertEqual(TunnelGuard.resolverPath(router, route: .unknown, physical: ["en0"]), .unknown)
        XCTAssertEqual(TunnelGuard.resolverPath(router, route: .noRoute, physical: ["en0"]), .unknown)
    }

    // MARK: Decide

    func testTheGuardIsAppliedOnlyWithTheTunnelANodeAndDNSThroughTheTunnel() {
        XCTAssertEqual(TunnelGuard.decide(input()), .apply(interfaces: ["en0"], nodes: [node4], enable: true))
        XCTAssertEqual(TunnelGuard.decide(input(tunnel: false)), .wait(.noTunnel))
        XCTAssertEqual(TunnelGuard.decide(input(tunnel: nil)), .wait(.unreadable))
        XCTAssertEqual(TunnelGuard.decide(input(nodes: [])), .wait(.noNode))
        XCTAssertEqual(TunnelGuard.decide(input(dnsSafe: false)), .wait(.dnsOnPhysical))
        XCTAssertEqual(TunnelGuard.decide(input(dnsSafe: nil)), .wait(.unreadable))
        XCTAssertEqual(TunnelGuard.decide(input(interfaces: [])), .wait(.noInterface))
        XCTAssertEqual(TunnelGuard.decide(input(probation: true)), .wait(.probation))
        XCTAssertEqual(TunnelGuard.decide(input(holding: true)), .wait(.holding))
        XCTAssertEqual(TunnelGuard.decide(input(wanted: false)), .wait(.notWanted))
        XCTAssertEqual(TunnelGuard.decide(input(laterVersion: true)), .wait(.laterVersion))
        var missing = ready()
        missing.mainReachesAnchor = false
        XCTAssertEqual(TunnelGuard.decide(input(reading: missing)), .wait(.mainRulesMissAnchor))
        let unread = TunnelGuardReading(pfEnabled: nil, loaded: nil, tokens: nil, mainReachesAnchor: nil)
        XCTAssertEqual(TunnelGuard.decide(input(reading: unread)), .wait(.unreadable))
    }

    func testTheGuardStaysInEffectAndFollowsANewNode() {
        let entry = TunnelGuardEntry(token: "1234567890", interfaces: ["en0"], nodes: [node4], at: t0)
        let loaded = ready(["en0"], nodes: [node4], tokens: ["1234567890"], enabled: true)
        let effect = TunnelGuard.decide(input(reading: loaded, entry: entry))
        XCTAssertEqual(effect, .inEffect)
        XCTAssertEqual(TunnelGuard.status(effect, wanted: true, failures: 0), .applied)
        // The client moved to another server: loaded again for it, the reference kept.
        XCTAssertEqual(TunnelGuard.decide(input(nodes: [node6], reading: loaded, entry: entry)),
                       .apply(interfaces: ["en0"], nodes: [node6], enable: false))
        // A restart of the Mac took the token: enabled again, the stale token dropped, never released.
        XCTAssertEqual(TunnelGuard.decide(input(reading: ready(["en0"], nodes: [node4], enabled: true), entry: entry)),
                       .apply(interfaces: ["en0"], nodes: [node4], enable: true))
        XCTAssertNil(TunnelGuard.entryBeforeApply(entry, interfaces: ["en0"], nodes: [node4], tokens: [], now: t0).token)
        XCTAssertEqual(TunnelGuard.entryBeforeApply(entry, interfaces: ["en0"], nodes: [node4], tokens: ["1234567890"], now: t0).token,
                       "1234567890")
    }

    func testTheGuardIsRevokedAtOnce() {
        let entry = TunnelGuardEntry(token: "1234567890", interfaces: ["en0"], nodes: [node4], at: t0)
        let loaded = ready(["en0"], nodes: [node4], tokens: ["1234567890"], enabled: true)
        XCTAssertEqual(TunnelGuard.decide(input(tunnel: false, reading: loaded, entry: entry)), .restore(.tunnelDown))
        XCTAssertEqual(TunnelGuard.decide(input(tunnel: nil, reading: loaded, entry: entry)), .restore(.tunnelDown))
        XCTAssertEqual(TunnelGuard.decide(input(wanted: false, reading: loaded, entry: entry)), .restore(.notWanted))
        XCTAssertEqual(TunnelGuard.decide(input(reading: loaded, entry: entry, stopping: true)), .restore(.stopping))
        XCTAssertEqual(TunnelGuard.decide(input(reading: loaded, entry: entry, confirmation: .failed)), .restore(.notConfirmed))
        XCTAssertEqual(TunnelGuard.decide(input(nodes: [], reading: loaded, entry: entry)), .restore(.noNode))
        XCTAssertEqual(TunnelGuard.decide(input(dnsSafe: false, reading: loaded, entry: entry)), .restore(.dnsOnPhysical))
        XCTAssertEqual(TunnelGuard.decide(input(interfaces: [], reading: loaded, entry: entry)), .restore(.noInterface))
        // Rules a helper that died left in the anchor (its name is ZoneCloak's alone) go too.
        XCTAssertEqual(TunnelGuard.decide(input(wanted: false, reading: loaded)), .restore(.notWanted))
        // Even on probation and while holding: taking back is always allowed.
        XCTAssertEqual(TunnelGuard.decide(input(tunnel: false, reading: loaded, entry: entry, holding: true, probation: true)),
                       .restore(.tunnelDown))
        // A later version's entry is never touched, but rules standing in the anchor at a stop are
        // flushed (review: they must not outlive a helper's watch); none standing, nothing to do.
        XCTAssertEqual(TunnelGuard.decide(input(reading: loaded, stopping: true, laterVersion: true)), .restore(.stopping))
        XCTAssertEqual(TunnelGuard.decide(input(stopping: true, laterVersion: true)), .wait(.laterVersion))
    }

    // MARK: Insurance

    func testConfirmOrRevoke() {
        var memory = TunnelGuardMemory()
        XCTAssertEqual(TunnelGuard.confirmation(memory, exitConfirmedAt: nil, now: t0), .notWaiting)
        TunnelGuard.noteApplied(&memory, now: t0)
        XCTAssertEqual(TunnelGuard.confirmation(memory, exitConfirmedAt: nil, now: t0 + 30), .waiting)
        XCTAssertEqual(TunnelGuard.confirmation(memory, exitConfirmedAt: t0 - 5, now: t0 + 30), .waiting, "from before the apply")
        XCTAssertEqual(TunnelGuard.confirmation(memory, exitConfirmedAt: t0 + 20, now: t0 + 30), .confirmed)
        XCTAssertEqual(TunnelGuard.confirmation(memory, exitConfirmedAt: nil, now: t0 + TunnelGuard.confirmWindow), .failed)
        XCTAssertEqual(TunnelGuard.confirmWindow, 90)
        // Confirmed: nothing more to wait for, the failures start afresh.
        var good = memory
        TunnelGuard.noteConfirmed(&good)
        XCTAssertEqual(TunnelGuard.confirmation(good, exitConfirmedAt: nil, now: t0 + 500), .notWaiting)
        // Failed: counted, held for `hold`, cannot on this Mac after three.
        TunnelGuard.noteFailed(&memory, now: t0 + 90)
        XCTAssertEqual(memory.failures, 1)
        XCTAssertTrue(TunnelGuard.holding(memory, now: t0 + 90 + 599))
        XCTAssertFalse(TunnelGuard.holding(memory, now: t0 + 90 + TunnelGuard.hold))
        XCTAssertEqual(TunnelGuard.confirmation(memory, exitConfirmedAt: nil, now: t0 + 200), .notWaiting)
        TunnelGuard.noteFailed(&memory, now: t0 + 1000)
        TunnelGuard.noteFailed(&memory, now: t0 + 2000)
        XCTAssertEqual(TunnelGuard.status(.wait(.noTunnel), wanted: true, failures: memory.failures), .cannotOnThisMac)
        XCTAssertEqual(TunnelGuard.status(.wait(.noTunnel), wanted: true, failures: 2), .pending)
        XCTAssertEqual(TunnelGuard.status(.wait(.holding), wanted: true, failures: 1), .pending)
        XCTAssertEqual(TunnelGuard.status(.wait(.holding), wanted: true, failures: 3), .cannotOnThisMac)
        XCTAssertNil(TunnelGuard.status(.wait(.notWanted), wanted: false, failures: 0))
    }

    func testTheWatchdogFlushesWhenTheCoreQueueStalls() {
        XCTAssertEqual(TunnelGuard.watchdogLimit, 120)
        XCTAssertFalse(TunnelGuard.watchdogShouldFlush(lastTick: t0, now: t0 + 119))
        XCTAssertTrue(TunnelGuard.watchdogShouldFlush(lastTick: t0, now: t0 + 120))
        XCTAssertTrue(TunnelGuard.watchdogShouldFlush(lastTick: .nan, now: t0))
        XCTAssertFalse(TunnelGuard.watchdogShouldFlush(lastTick: t0 + 5, now: t0), "a tick after now is no stall")
    }

    func testThePauseIsBoundedAndSurvivesARestart() throws {
        XCTAssertEqual(TunnelGuard.pausedUntil(minutes: 5, now: t0), t0 + 300)
        XCTAssertEqual(TunnelGuard.pausedUntil(minutes: 15, now: t0), t0 + 900)
        XCTAssertNil(TunnelGuard.pausedUntil(minutes: 16, now: t0))
        XCTAssertNil(TunnelGuard.pausedUntil(minutes: -1, now: t0))
        XCTAssertNil(TunnelGuard.pausedUntil(minutes: 0, now: t0), "0 ends a pause")
        var entry = TunnelGuardEntry(token: "1234567890", interfaces: ["en0"], nodes: [node4], at: t0)
        entry.pausedUntil = t0 + 300
        let loaded = ready(["en0"], nodes: [node4], tokens: ["1234567890"], enabled: true)
        XCTAssertEqual(TunnelGuard.decide(input(reading: loaded, entry: entry, now: t0 + 10)), .restore(.paused))
        // Restored for the pause: only the pause stays on record, across a restart of the helper.
        let kept = try XCTUnwrap(TunnelGuard.entryAfterRestore(entry, now: t0 + 10))
        XCTAssertNil(kept.token)
        XCTAssertEqual(kept.interfaces, [])
        XCTAssertFalse(kept.holdsRules)
        XCTAssertEqual(kept.pausedUntil, t0 + 300)
        XCTAssertEqual(TunnelGuard.decide(input(entry: kept, now: t0 + 20)), .wait(.paused))
        let read = try JSONDecoder().decode(TunnelGuardEntry.self, from: JSONEncoder().encode(kept))
        XCTAssertEqual(read, kept)
        // Over: the normal decision runs again.
        XCTAssertEqual(TunnelGuard.decide(input(entry: kept, now: t0 + 300)), .apply(interfaces: ["en0"], nodes: [node4], enable: true))
        XCTAssertNil(TunnelGuard.entryAfterRestore(kept, now: t0 + 300))
        XCTAssertNil(TunnelGuard.entryAfterRestore(TunnelGuardEntry(token: "1", interfaces: [], nodes: [], at: t0), now: t0))
        // A pause asked for with nothing on record is recorded; ended with nothing standing, nothing is left.
        XCTAssertEqual(TunnelGuard.entryPaused(nil, until: t0 + 300, now: t0)?.pausedUntil, t0 + 300)
        XCTAssertNil(TunnelGuard.entryPaused(kept, until: nil, now: t0))
        XCTAssertEqual(TunnelGuard.entryPaused(entry, until: nil, now: t0)?.token, "1234567890", "rules on record stay to be taken back")
    }

    func testStatesOpenedBeforeTheBlockAreKilledOnlyAwayFromTheNodes() {
        // `pfctl -s states` [需核实: the form on 15, 26 and 27].
        let output = """
            ALL tcp 192.168.1.20:50001 -> 198.51.100.9:443       ESTABLISHED:ESTABLISHED
            ALL udp 192.168.1.20:51820 -> 203.0.113.7:51820       MULTIPLE:MULTIPLE
            ALL tcp 198.18.0.1:50002 -> 198.51.100.9:443       ESTABLISHED:ESTABLISHED
            ALL tcp 192.168.1.20:50003 -> 198.51.100.10:443       ESTABLISHED:ESTABLISHED
            garbage line
            """
        let states = TunnelGuard.states(output)
        XCTAssertEqual(states.count, 4)
        let kills = TunnelGuard.statesToKill(states, local: [IPAddress("192.168.1.20")!], nodes: [node4])
        XCTAssertEqual(kills.map(\.remote), [IPAddress("198.51.100.9")!, IPAddress("198.51.100.10")!])
        XCTAssertEqual(TunnelGuard.killArguments(kills[0]), ["-k", "192.168.1.20", "-k", "198.51.100.9"])
    }

    // MARK: The record

    func testTheEntryKeepsLaterFieldsAndRefusesValuesItWouldNotWrite() throws {
        var entry = TunnelGuardEntry(token: "1234567890", interfaces: ["en0"], nodes: [node4, node6], at: t0)
        entry.pausedUntil = t0 + 300
        let data = try JSONEncoder().encode(entry)
        XCTAssertEqual(try JSONDecoder().decode(TunnelGuardEntry.self, from: data), entry)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["later"] = ["kept": true]
        let later = try JSONDecoder().decode(TunnelGuardEntry.self, from: JSONSerialization.data(withJSONObject: object))
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(later)) as? [String: Any])
        XCTAssertEqual(again["later"] as? [String: Bool], ["kept": true])
        for (key, bad) in [("token", "12ab" as Any), ("interfaces", ["en0; pass"]), ("nodes", ["vpn.example.com"])] {
            var wrong = object
            wrong[key] = bad
            XCTAssertThrowsError(try JSONDecoder().decode(TunnelGuardEntry.self, from: JSONSerialization.data(withJSONObject: wrong)), key)
        }
        // Nothing of it in a description or a mirror.
        for text in ["\(entry)", String(reflecting: entry), "\(TunnelGuardDecision.apply(interfaces: ["en0"], nodes: [node4], enable: true))"] {
            XCTAssertFalse(text.contains("203.0"), text)
            XCTAssertFalse(text.contains("1234567890"), text)
            XCTAssertFalse(text.contains("en0"), text)
        }
        XCTAssertTrue(Mirror(reflecting: entry).children.isEmpty)
    }

    func testTheOriginalsKeepTheGuardAndA045ReaderKeepsItAsUnknown() throws {
        let empty = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(HelperOriginals())) as? [String: Any])
        XCTAssertNil(empty["tunnelGuard"], "written only when present: the same bytes as 0.4.5 without it")
        var originals = HelperOriginals()
        originals.tunnelGuard = TunnelGuardEntry(token: "1234567890", interfaces: ["en0"], nodes: [node4], at: t0)
        let data = try JSONEncoder().encode(originals)
        XCTAssertEqual(try JSONDecoder().decode(HelperOriginals.self, from: data), originals)
        XCTAssertTrue(originals.recordedItems.contains("tunnelGuard"))
        // 0.4.5's decoding rules: the item is not among its keys, so it lands in `unknownItems` and is written back as read.
        let as045 = try JSONDecoder().decode(Reader045.self, from: data)
        XCTAssertNotNil(as045.unknown["tunnelGuard"])
        // A later version's form of it here: kept as read, never acted on.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["tunnelGuard"] = ["shape": "of a later version"]
        let later = try JSONDecoder().decode(HelperOriginals.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(later.tunnelGuard)
        XCTAssertNotNil(later.unknownItems["tunnelGuard"])
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(later)) as? [String: Any])
        XCTAssertEqual(again["tunnelGuard"] as? [String: String], ["shape": "of a later version"])
        XCTAssertFalse("\(originals)".contains("203.0"))
    }
}

/// `HelperOriginals` as 0.4.5 decodes it: its keys, everything else into `unknownItems`
/// (`UnknownKeys.read`), which it writes back unchanged.
struct Reader045: Decodable {
    static let keys: Set<String> = ["zoneLink", "automaticZone", "cityKeys", "locationServices", "ipv6Modes", "computerName", "localHostName",
                                    "hostName", "regionFormat", "ipconfigVerbose", "dnsServers", "deviceRegion", "ipconfigHideWiFiInfo",
                                    "timeServer", "routerBlock", "leasePin"]
    let unknown: [String: JSONValue]

    init(from decoder: Decoder) throws {
        unknown = UnknownKeys.read(from: decoder, known: Reader045.keys)
    }
}
