import Foundation
import XCTest
@testable import ZCCore

/// "Pin the lease" (0.4.5, `FixID.localNetworkDetailsHidden`): the primary physical service's DHCP
/// lease is kept as a manual setup with the same values while wanted, renewed before T1, given up
/// at once on any sign of another network, and never left behind.
final class LeasePinTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    /// A service serviceName as users choose them: it may serviceName a person, and nothing may print it.
    private let serviceName = "Ethernet of Jane Doe"
    private let location = "Automatic"

    private func lease(_ seconds: UInt32? = 3600, address: String = "192.168.1.20", router: String = "192.168.1.1",
                       dns: [String] = ["203.0.113.53", "203.0.113.54"], start: Timestamp? = nil) -> LeasePinLease {
        LeasePinLease(address: address, mask: "255.255.255.0", router: router, dnsServers: dns, seconds: seconds, start: start)
    }

    private func dhcpService(_ lease: LeasePinLease? = nil, link: Bool = true, routerKey: String? = "digest-a",
                             dns: DNSSetting? = .automatic) -> LeasePinService {
        LeasePinService(name: serviceName, device: "en0", method: .dhcp, clientID: nil, linkActive: link, lease: lease ?? self.lease(),
                        routerKey: routerKey, dns: dns)
    }

    private func pinnedService(_ entry: LeasePinEntry, link: Bool = true, routerKey: String? = "digest-a",
                               dns: DNSSetting? = nil) -> LeasePinService {
        LeasePinService(name: serviceName, device: "en0", method: entry.pinnedMethod, linkActive: link, lease: nil, routerKey: routerKey,
                        dns: dns ?? entry.dnsOurs)
    }

    private func input(_ now: Timestamp, entry: LeasePinEntry? = nil, wanted: Bool = true, protection: Bool = true,
                       candidate: LeasePinService? = nil, pinned: LeasePinService? = nil, routerAnswers: Bool? = nil,
                       stopping: Bool = false) -> LeasePinInput {
        LeasePinInput(now: now, wanted: wanted, protectionEnabled: protection, stopping: stopping, location: location, entry: entry,
                      candidate: candidate, pinned: pinned, routerAnswers: routerAnswers)
    }

    /// A first pin decided and completed with its DNS.
    private func firstPin(routerAnswersDNS: Bool = true, dns: DNSSetting? = .automatic,
                          follow: LeasePinFollow = .none) -> (entry: LeasePinEntry, write: LeasePinDNS, handOver: DNSSetting?) {
        let service = dhcpService(dns: dns)
        let (decision, _) = LeasePin.decide(input(t0, candidate: service), memory: LeasePinMemory())
        let full = LeasePin.withDNS(decision, service: service, routerAnswersDNS: routerAnswersDNS, follow: follow)
        guard case .pin(let entry, let write, let handOver) = full else {
            XCTFail("expected a pin, got \(full)")
            return (LeasePinEntry(service: "", device: "", location: nil, phase: .pinned, address: "", mask: "", router: "", clientID: nil,
                                  dnsOriginal: nil, dnsOurs: nil, routerKey: nil, pinnedAt: 0, renewAt: 0), .leave, nil)
        }
        return (entry, write, handOver)
    }

    // MARK: Timers

    func testRenewalIsAtHalfTheLeaseWithinFloorAndCeiling() {
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: 3600), t0 + 1800)
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: 7 * 86_400), t0 + LeasePin.renewCeiling)
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: 400), t0 + 300, "the floor")
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: 200), t0 + 175, "never past seven eighths of the lease")
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: nil), t0 + LeasePin.renewCeiling)
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: UInt32.max), t0 + LeasePin.renewCeiling, "an infinite lease")
    }

    // MARK: When it pins

    func testAWantedDHCPServicePinsWithTheLeaseValues() {
        let pin = firstPin()
        XCTAssertEqual(pin.entry.address, "192.168.1.20")
        XCTAssertEqual(pin.entry.router, "192.168.1.1")
        XCTAssertEqual(pin.entry.phase, .pinned)
        XCTAssertEqual(pin.entry.renewAt, t0 + 1800)
        XCTAssertEqual(pin.entry.location, location)
        XCTAssertEqual(LeasePin.manualArguments(pin.entry), ["-setmanual", serviceName, "192.168.1.20", "255.255.255.0", "192.168.1.1"])
        // The router answers DNS: it is the DNS; the original is "automatic".
        XCTAssertEqual(pin.write, .set(.manual(["192.168.1.1"])))
        XCTAssertEqual(pin.entry.dnsOriginal, .automatic)
        XCTAssertEqual(pin.entry.dnsOurs, .manual(["192.168.1.1"]))
        XCTAssertNil(pin.handOver)
    }

    func testARouterThatDoesNotAnswerDNSLeavesTheNetworksServers() {
        let pin = firstPin(routerAnswersDNS: false)
        XCTAssertEqual(pin.write, .set(.manual(["203.0.113.53", "203.0.113.54"])))
        // Nothing handed out for DNS: the router all the same.
        XCTAssertEqual(LeasePin.pinDNS(lease: lease(dns: []), routerAnswersDNS: false), .manual(["192.168.1.1"]))
    }

    func testDNSSetByHandIsTheUsersAndLeftAlone() {
        let pin = firstPin(dns: .manual(["198.51.100.1"]))
        XCTAssertEqual(pin.write, .leave)
        XCTAssertNil(pin.entry.dnsOriginal)
        XCTAssertNil(pin.entry.dnsOurs)
    }

    func testNothingIsPinnedUnlessEverythingSaysSo() {
        let memory = LeasePinMemory()
        func wait(_ made: LeasePinInput) -> LeasePinWait? {
            if case .wait(let why) = LeasePin.decide(made, memory: memory).0 { return why }
            return nil
        }
        XCTAssertEqual(wait(input(t0, wanted: false, candidate: dhcpService())), .notWanted)
        XCTAssertEqual(wait(input(t0, protection: false, candidate: dhcpService())), .protectionOff)
        XCTAssertEqual(wait(input(t0, candidate: nil)), .noService)
        var probation = input(t0, candidate: dhcpService())
        probation.probation = true
        XCTAssertEqual(wait(probation), .probation)
        var noLocation = input(t0, candidate: dhcpService())
        noLocation.location = nil
        XCTAssertEqual(wait(noLocation), .otherLocation)
        XCTAssertEqual(wait(input(t0, candidate: dhcpService(link: false))), .noLease)
        XCTAssertEqual(wait(input(t0, candidate: dhcpService(lease(300)))), .leaseTooShort)
        var manual = dhcpService()
        manual.method = .manual(address: "192.168.1.20", mask: "255.255.255.0", router: "192.168.1.1")
        XCTAssertEqual(wait(input(t0, candidate: manual)), .noLease, "a service set up by hand is the user's")
        var tunnelish = dhcpService()
        tunnelish.device = "-en0"
        XCTAssertEqual(wait(input(t0, candidate: tunnelish)), .noLease)
        var later = input(t0, candidate: dhcpService())
        later.laterVersion = true
        XCTAssertEqual(wait(later), .laterVersion)
    }

    // MARK: After the pin: the router must answer

    func testTheRouterIsWaitedForAndASilentOneIsGivenUpAndHeld() {
        let pin = firstPin()
        var memory = LeasePinMemory()
        LeasePin.notePin(&memory, written: true, now: t0)
        let pinned = pinnedService(pin.entry)
        var (decision, next) = LeasePin.decide(input(t0 + 3, entry: pin.entry, pinned: pinned, routerAnswers: false), memory: memory)
        XCTAssertEqual(decision, .wait(.verifying))
        XCTAssertEqual(LeasePin.status(decision, wanted: true, memory: next), .pending)
        (decision, next) = LeasePin.decide(input(t0 + 10, entry: pin.entry, pinned: pinned, routerAnswers: false), memory: next)
        XCTAssertEqual(decision, .restore(.routerSilent))
        XCTAssertEqual(LeasePin.status(decision, wanted: true, memory: next), .cannotOnThisMac)
        // Back on DHCP, the entry forgotten: the same network is not pinned again…
        (decision, next) = LeasePin.decide(input(t0 + 20, candidate: dhcpService()), memory: next)
        XCTAssertEqual(decision, .wait(.holding))
        // …until the Mac is on another one, which is pinned, and the hold is forgotten.
        let other = dhcpService(lease(router: "10.0.0.1"), routerKey: "digest-b")
        (decision, next) = LeasePin.decide(input(t0 + 30, candidate: other), memory: next)
        guard case .pin = decision else { return XCTFail("another network is pinned: \(decision)") }
        XCTAssertTrue(next.held.isEmpty)
    }

    func testARouterThatAnswersMakesThePinInEffect() {
        let pin = firstPin()
        var memory = LeasePinMemory()
        LeasePin.notePin(&memory, written: true, now: t0)
        let (decision, next) = LeasePin.decide(input(t0 + 2, entry: pin.entry, pinned: pinnedService(pin.entry), routerAnswers: true),
                                               memory: memory)
        XCTAssertEqual(decision, .wait(.inEffect))
        XCTAssertNil(next.verifyingSince)
        XCTAssertEqual(LeasePin.status(decision, wanted: true, memory: next), .applied)
        XCTAssertNil(LeasePin.status(decision, wanted: false, memory: next), "not wanted: not on the wire")
    }

    func testWritesThatFailTooOftenAreGivenUp() {
        var memory = LeasePinMemory()
        for _ in 0..<LeasePin.failuresBeforeCannot { LeasePin.notePin(&memory, written: false, now: t0) }
        let (decision, next) = LeasePin.decide(input(t0, candidate: dhcpService()), memory: memory)
        XCTAssertEqual(decision, .wait(.holding))
        XCTAssertEqual(LeasePin.status(decision, wanted: true, memory: next), .cannotOnThisMac)
        // Turning the fix off and on starts afresh.
        let (_, cleared) = LeasePin.decide(input(t0, wanted: false, candidate: dhcpService()), memory: next)
        XCTAssertEqual(cleared.failures, 0)
    }

    // MARK: Renewal

    func testRenewalGoesBackToDHCPAndPinsTheNewLease() {
        let pin = firstPin()
        let memory = LeasePinMemory()
        var (decision, _) = LeasePin.decide(input(t0 + 1799, entry: pin.entry, pinned: pinnedService(pin.entry)), memory: memory)
        XCTAssertEqual(decision, .wait(.inEffect))
        (decision, _) = LeasePin.decide(input(t0 + 1800, entry: pin.entry, pinned: pinnedService(pin.entry)), memory: memory)
        guard case .renew(let renewing) = decision else { return XCTFail("renewal due: \(decision)") }
        XCTAssertEqual(renewing.phase, .renewing)
        XCTAssertEqual(renewing.renewingSince, t0 + 1800)
        XCTAssertEqual(LeasePin.dhcpArguments(service: renewing.service, clientID: renewing.clientID), ["-setdhcp", serviceName])
        // While DHCP asks: waiting.
        let asking = LeasePinService(name: serviceName, device: "en0", method: .dhcp, linkActive: true, lease: nil, routerKey: "digest-a",
                                     dns: .manual(["192.168.1.1"]))
        (decision, _) = LeasePin.decide(input(t0 + 1810, entry: renewing, pinned: asking), memory: memory)
        XCTAssertEqual(decision, .wait(.renewing))
        // A new lease (another address on the same network): pinned again, the DNS left as it is.
        let renewed = dhcpService(lease(7200, address: "192.168.1.21"), dns: .manual(["192.168.1.1"]))
        (decision, _) = LeasePin.decide(input(t0 + 1815, entry: renewing, pinned: renewed), memory: memory)
        guard case .pin(let again, _, _) = decision else { return XCTFail("pinned again: \(decision)") }
        XCTAssertEqual(again.phase, .pinned)
        XCTAssertEqual(again.address, "192.168.1.21")
        XCTAssertEqual(again.renewAt, t0 + 1815 + 3600)
        XCTAssertNil(again.renewingSince)
        XCTAssertEqual(again.dnsOriginal, .automatic, "the original is from before the first pin")
        XCTAssertEqual(LeasePin.withDNS(decision, service: renewed, routerAnswersDNS: true, follow: .none),
                       .pin(entry: again, dns: .leave, handOver: nil))
        // The DNS reset to the network's by the move to DHCP: ours written again.
        let reset = dhcpService(lease(7200, address: "192.168.1.21"), dns: .automatic)
        XCTAssertEqual(LeasePin.withDNS(decision, service: reset, routerAnswersDNS: true, follow: .none),
                       .pin(entry: again, dns: .set(.manual(["192.168.1.1"])), handOver: nil))
    }

    func testARenewalThatGetsNoLeaseInTimeStaysOnDHCP() {
        var renewing = firstPin().entry
        renewing.phase = .renewing
        renewing.renewingSince = t0
        let asking = LeasePinService(name: serviceName, device: "en0", method: .dhcp, linkActive: true, dns: .automatic)
        XCTAssertEqual(LeasePin.decide(input(t0 + 29, entry: renewing, pinned: asking), memory: LeasePinMemory()).0, .wait(.renewing))
        XCTAssertEqual(LeasePin.decide(input(t0 + 30, entry: renewing, pinned: asking), memory: LeasePinMemory()).0,
                       .restore(.noLeaseOnRenewal))
        XCTAssertEqual(LeasePin.decide(input(t0 - 5, entry: renewing, pinned: asking), memory: LeasePinMemory()).0,
                       .restore(.noLeaseOnRenewal), "a clock set back does not keep it waiting")
        // Another network answered the renewal: back, and the next look pins it afresh.
        let other = dhcpService(lease(router: "10.0.0.1"), routerKey: "digest-b")
        XCTAssertEqual(LeasePin.decide(input(t0 + 5, entry: renewing, pinned: other), memory: LeasePinMemory()).0,
                       .restore(.networkChanged))
    }

    // MARK: Network changes

    func testAnySignOfAnotherNetworkGoesBackToDHCPAtOnce() {
        let entry = firstPin().entry
        let memory = LeasePinMemory()
        // A link down (the moment after a wake, before Wi-Fi has joined again) gets the same short
        // grace as a router gone: back to DHCP only if it stays down for the verify limit.
        let down = pinnedService(entry, link: false)
        let (first, waiting) = LeasePin.decide(input(t0 + 60, entry: entry, pinned: down), memory: memory)
        XCTAssertEqual(first, .wait(.routerAway), "a link down for a moment is no other network")
        XCTAssertEqual(LeasePin.decide(input(t0 + 64, entry: entry, pinned: pinnedService(entry), routerAnswers: true), memory: waiting).0,
                       .wait(.inEffect), "the link up again on the same network: still pinned")
        XCTAssertEqual(LeasePin.decide(input(t0 + 60 + LeasePin.verifyLimit, entry: entry, pinned: down), memory: waiting).0,
                       .restore(.networkChanged))
        XCTAssertEqual(LeasePin.decide(input(t0 + 60, entry: entry, pinned: pinnedService(entry, routerKey: "digest-b")),
                                       memory: memory).0, .restore(.networkChanged))
        // The router gone (not in the ARP table, no answer): a short grace, then back to DHCP.
        let gone = pinnedService(entry, routerKey: nil)
        var (decision, next) = LeasePin.decide(input(t0 + 60, entry: entry, pinned: gone, routerAnswers: false), memory: memory)
        XCTAssertEqual(decision, .wait(.routerAway), "a router silent for one look is looked at again soon")
        XCTAssertEqual(LeasePin.status(decision, wanted: true, memory: next), .applied)
        (decision, next) = LeasePin.decide(input(t0 + 60 + LeasePin.verifyLimit, entry: entry, pinned: gone, routerAnswers: false),
                                           memory: next)
        XCTAssertEqual(decision, .restore(.networkChanged), "silent for the verify limit: another network")
        XCTAssertNil(next.routerMissingSince)
        // No check made and no key read: the same.
        (decision, next) = LeasePin.decide(input(t0 + 60, entry: entry, pinned: gone), memory: memory)
        XCTAssertEqual(decision, .wait(.routerAway))
        (decision, next) = LeasePin.decide(input(t0 + 70, entry: entry, pinned: gone), memory: next)
        XCTAssertEqual(decision, .restore(.networkChanged))
        // A router that answers, its hardware address not read for a moment: in effect, and the
        // grace is forgotten once it answers.
        (decision, next) = LeasePin.decide(input(t0 + 60, entry: entry, pinned: gone, routerAnswers: false), memory: memory)
        (decision, next) = LeasePin.decide(input(t0 + 65, entry: entry, pinned: gone, routerAnswers: true), memory: next)
        XCTAssertEqual(decision, .wait(.inEffect), "a router not in the ARP table for a moment is no other network")
        XCTAssertNil(next.routerMissingSince)
        var changed = pinnedService(entry)
        changed.method = .dhcp
        XCTAssertEqual(LeasePin.decide(input(t0 + 60, entry: entry, pinned: changed), memory: memory).0, .restore(.changedSince))
    }

    /// SAFETY-1: the Mac woke on another network, the link up again, the service still set up with
    /// the old network's values. The old router is gone (no ARP entry, no answer): back to DHCP
    /// within seconds, never at the renewal hours later.
    func testAPinnedServiceOnAnotherNetworkWhoseOldRouterIsGoneIsGivenBack() {
        let entry = firstPin(dns: .automatic).entry
        XCTAssertEqual(entry.renewAt, t0 + 1800)
        var verified = LeasePinMemory()
        LeasePin.notePin(&verified, written: true, now: t0)
        (_, verified) = LeasePin.decide(input(t0 + 2, entry: entry, pinned: pinnedService(entry), routerAnswers: true), memory: verified)
        XCTAssertNil(verified.verifyingSince)
        let gone = pinnedService(entry, routerKey: nil)
        for later: Timestamp in [600, 1200, 1700] {
            var memory = verified
            var decision: LeasePinDecision
            (decision, memory) = LeasePin.decide(input(t0 + later, entry: entry, pinned: gone, routerAnswers: false), memory: memory)
            XCTAssertNotEqual(decision, .wait(.inEffect), "+\(later)")
            (decision, memory) = LeasePin.decide(input(t0 + later + LeasePin.verifyLimit, entry: entry, pinned: gone, routerAnswers: false),
                                                 memory: memory)
            XCTAssertEqual(decision, .restore(.networkChanged), "+\(later)")
        }
    }

    /// SAFETY-1: an entry recorded before the router's hardware address was known is never
    /// compared against nothing: the key is recorded once the router answered after the pin, and
    /// an unkeyed entry seeing a router later is another network until it is pinned afresh.
    func testAnUnkeyedPinLearnsItsRouterAndNeverComparesAgainstNothing() {
        let service = dhcpService(routerKey: nil)
        let (decided, _) = LeasePin.decide(input(t0, candidate: service), memory: LeasePinMemory())
        guard case .pin(let entry, _, _) = LeasePin.withDNS(decided, service: service, routerAnswersDNS: true, follow: .none) else {
            return XCTFail("pinned without the router's key")
        }
        XCTAssertNil(entry.routerKey)
        var memory = LeasePinMemory()
        LeasePin.notePin(&memory, written: true, now: t0)
        var decision: LeasePinDecision
        (decision, memory) = LeasePin.decide(input(t0 + 2, entry: entry, pinned: pinnedService(entry, routerKey: "digest-a"),
                                                   routerAnswers: true), memory: memory)
        guard case .keep(let keyed) = decision else { return XCTFail("the router's key is recorded: \(decision)") }
        XCTAssertEqual(keyed.routerKey, "digest-a")
        XCTAssertEqual(keyed.phase, .pinned)
        XCTAssertEqual(LeasePin.status(decision, wanted: true, memory: memory), .applied)
        XCTAssertNil(memory.verifyingSince)
        XCTAssertFalse("\(decision)".contains("digest"))
        // From then on another router's key is another network.
        XCTAssertEqual(LeasePin.decide(input(t0 + 60, entry: keyed, pinned: pinnedService(keyed, routerKey: "digest-b"), routerAnswers: true),
                                       memory: memory).0, .restore(.networkChanged))
        // An unkeyed entry past its check (a helper restarted, the key not read then) that now
        // sees a router: not known to be the same one, so back to DHCP and pinned afresh.
        XCTAssertEqual(LeasePin.decide(input(t0 + 60, entry: entry, pinned: pinnedService(entry, routerKey: "digest-b"), routerAnswers: true),
                                       memory: LeasePinMemory()).0, .restore(.networkChanged))
        // Unkeyed and no key read: the router's answer decides, as for any entry.
        XCTAssertEqual(LeasePin.decide(input(t0 + 60, entry: entry, pinned: pinnedService(entry, routerKey: nil), routerAnswers: true),
                                       memory: LeasePinMemory()).0, .wait(.inEffect))
    }

    /// SAFETY-1: a wake is looked at afresh. The clocks of the checks started before the sleep do
    /// not count the sleep: a pin verified when the Mac went to sleep gets its full time again.
    func testAWakeStartsTheRouterChecksAfresh() {
        let entry = firstPin().entry
        var memory = LeasePinMemory()
        LeasePin.notePin(&memory, written: true, now: t0)
        memory.routerMissingSince = t0 + 1
        LeasePin.noteWake(&memory, now: t0 + 900)
        XCTAssertEqual(memory.verifyingSince, t0 + 900)
        XCTAssertNil(memory.routerMissingSince)
        let (decision, next) = LeasePin.decide(input(t0 + 901, entry: entry, pinned: pinnedService(entry, routerKey: nil), routerAnswers: false),
                                               memory: memory)
        XCTAssertEqual(decision, .wait(.verifying), "not held for a router that had no time since the wake")
        XCTAssertTrue(next.held.isEmpty)
        XCTAssertEqual(LeasePin.decide(input(t0 + 900 + LeasePin.verifyLimit, entry: entry, pinned: pinnedService(entry, routerKey: nil),
                                             routerAnswers: false), memory: next).0, .restore(.routerSilent))
    }

    // MARK: The lease's age (SAFETY-2)

    func testRenewalIsTimedFromWhenTheLeaseWasGranted() {
        // A one-hour lease granted 20 minutes before the pin: renewed at its half, 10 minutes on.
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: 3600, leaseStart: t0 - 1200), t0 + 600)
        // Close to its half: the floor, still well before it runs out.
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: 3600, leaseStart: t0 - 1750), t0 + 300)
        XCTAssertLessThan(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: 3600, leaseStart: t0 - 1750), t0 - 1750 + 3600)
        // A week's lease granted a day ago: the ceiling from the pin.
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: 7 * 86_400, leaseStart: t0 - 86_400), t0 + LeasePin.renewCeiling)
        // A start that makes no sense (later than now, or older than the lease): as if unknown.
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: 3600, leaseStart: t0 + 60), t0 + 1800)
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: 3600, leaseStart: t0 - 7200), t0 + 1800)
        XCTAssertEqual(LeasePin.renewAt(pinnedAt: t0, leaseSeconds: nil, leaseStart: t0 - 60), t0 + LeasePin.renewCeiling)
    }

    func testTheRenewalComesBeforeTheLeaseRunsOut() {
        // Granted at 10:00 for an hour, pinned at 10:55: not pinned (the Mac's DHCP renews first).
        let old = dhcpService(lease(3600, start: t0 - 3300))
        XCTAssertEqual(LeasePin.decide(input(t0, candidate: old), memory: LeasePinMemory()).0, .wait(.leaseTooShort))
        XCTAssertEqual(LeasePin.decide(input(t0, candidate: dhcpService(lease(3600, start: t0 - 1801))), memory: LeasePinMemory()).0,
                       .wait(.leaseTooShort), "more than half used")
        // Granted 20 minutes ago: pinned, renewed at its half.
        let young = dhcpService(lease(3600, start: t0 - 1200))
        guard case .pin(let entry, _, _) = LeasePin.decide(input(t0, candidate: young), memory: LeasePinMemory()).0 else {
            return XCTFail("a young lease is pinned")
        }
        XCTAssertEqual(entry.renewAt, t0 + 600)
        // A renewal answered with an old stored lease waits for the fresh one…
        var renewing = entry
        renewing.phase = .renewing
        renewing.renewingSince = t0 + 600
        let stale = dhcpService(lease(3600, start: t0 - 1200), dns: .manual(["192.168.1.1"]))
        XCTAssertEqual(LeasePin.decide(input(t0 + 605, entry: renewing, pinned: stale), memory: LeasePinMemory()).0, .wait(.renewing))
        XCTAssertEqual(LeasePin.decide(input(t0 + 630, entry: renewing, pinned: stale), memory: LeasePinMemory()).0,
                       .restore(.noLeaseOnRenewal))
        // …and the fresh one is pinned, renewed from when it was granted.
        let fresh = dhcpService(lease(3600, start: t0 + 604), dns: .manual(["192.168.1.1"]))
        guard case .pin(let again, _, _) = LeasePin.decide(input(t0 + 606, entry: renewing, pinned: fresh), memory: LeasePinMemory()).0 else {
            return XCTFail("the fresh lease is pinned again")
        }
        XCTAssertEqual(again.renewAt, t0 + 604 + 1800)
    }

    // MARK: The DNS (SAFETY-3, SAFETY-5)

    /// SAFETY-3: the DNS goes back, or is handed back to the system DNS fix, only once the service
    /// reads as DHCP again. A service still set up by hand keeps a DNS that works on it.
    /// The user moved the pinned service to their own setup (not DHCP): it is left as it is, but
    /// the record of the pin's DNS stays while the service still holds it (or while the system DNS
    /// fix holds the pin's DNS as its original), so that a later return to DHCP, restoring
    /// everything or the uninstaller can still put the DNS from before the pin back.
    /// A hand-over to the system DNS fix, then the service renamed: the DNS fix's entry stays under
    /// the old name, still holding the pin's DNS as its original. Back on DHCP, the pin's record must
    /// stay while any DNS-fix entry holds the pin's DNS, so that renaming back lets it hand the
    /// original (automatic) back; forgetting it would leave the old network's DNS wired in for good.
    func testBackOnDHCPTheRecordStaysWhileTheDNSFixStillHoldsThePinsDNS() {
        let entry = firstPin(dns: .automatic).entry
        guard let ours = entry.dnsOurs else { return XCTFail("the pin has no DNS") }
        let dhcp = LeasePinService(name: "Renamed", device: "en0", method: .dhcp, linkActive: true, dns: .manual(["127.0.0.1"]))
        XCTAssertTrue(LeasePin.settled(entry: entry, after: dhcp, handedBack: false), "without a DNS fix holding it: settled")
        XCTAssertFalse(LeasePin.settled(entry: entry, after: dhcp, handedBack: false, followHoldsOurs: true),
                       "a DNS-fix entry still holds \(ours): kept, to hand the original back")
        XCTAssertTrue(LeasePin.settled(entry: entry, after: dhcp, handedBack: true, followHoldsOurs: true), "handed back: settled")
    }

    /// The record is kept only for the DNS-fix entry the pin handed its DNS over to (its service's
    /// name then, unchanged by a rename): an entry of another service whose original is the same
    /// servers by coincidence, or one the DNS fix leaves to the user, never keeps it (else the pin
    /// would restore on every look and never pin again).
    func testOnlyTheEntryThePinHandedItsDNSToKeepsTheRecord() throws {
        let handed = firstPin(dns: .automatic, follow: LeasePinFollow(active: true, original: .automatic))
        XCTAssertNotNil(handed.handOver)
        XCTAssertEqual(handed.entry.dnsHandedOverAs, serviceName)
        XCTAssertEqual(handed.entry.followKey, serviceName)
        let own = firstPin(dns: .automatic).entry
        XCTAssertNil(own.dnsHandedOverAs, "no hand-over: nothing recorded")
        XCTAssertEqual(own.followKey, serviceName)
        guard let ours = handed.entry.dnsOurs else { return XCTFail("the pin has no DNS") }

        // Renamed: the entry follows the new name, the hand-over stays with the old one.
        let renamed = LeasePinService(name: "Renamed", device: "en0", method: handed.entry.pinnedMethod, linkActive: true,
                                      dns: ours, id: "SERVICE-ID-1")
        var moved = handed.entry
        moved.serviceID = "SERVICE-ID-1"
        let following = try XCTUnwrap(LeasePin.following(moved, found: renamed))
        XCTAssertEqual(following.service, "Renamed")
        XCTAssertEqual(following.followKey, serviceName, "handed back to the entry it was handed over to")

        XCTAssertTrue(LeasePin.followHoldsOurs(entry: handed.entry, follow: LeasePinFollow(active: true, original: ours)))
        XCTAssertFalse(LeasePin.followHoldsOurs(entry: handed.entry, follow: LeasePinFollow(active: false, original: nil)),
                       "left to the user: the DNS fix never writes its original back")
        XCTAssertFalse(LeasePin.followHoldsOurs(entry: handed.entry, follow: LeasePinFollow(active: true, original: .automatic)),
                       "handed back already")
        XCTAssertFalse(LeasePin.followHoldsOurs(entry: own, follow: .none))

        // Round trip; an entry without the field reads as before.
        let data = try JSONEncoder().encode(following)
        XCTAssertEqual(try JSONDecoder().decode(LeasePinEntry.self, from: data), following)
        var bare = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        bare.removeValue(forKey: "dnsHandedOverAs")
        let old = try JSONDecoder().decode(LeasePinEntry.self, from: JSONSerialization.data(withJSONObject: bare))
        XCTAssertNil(old.dnsHandedOverAs)
        XCTAssertEqual(old.followKey, "Renamed")
    }

    func testTheUsersOwnSetupKeepsTheRecordOfThePinsDNS() {
        let entry = firstPin(dns: .automatic).entry
        XCTAssertNotNil(entry.dnsOurs)
        var own = pinnedService(entry)
        own.method = .other
        own.dns = entry.dnsOurs
        XCTAssertFalse(LeasePin.settled(entry: entry, after: own, handedBack: false), "the pin's DNS is still there")
        XCTAssertFalse(LeasePin.settled(entry: entry, after: own, handedBack: false, followHoldsOurs: true))
        var changed = own
        changed.dns = .manual(["192.0.2.53"])
        XCTAssertTrue(LeasePin.settled(entry: entry, after: changed, handedBack: false), "the user changed the DNS too")
        XCTAssertFalse(LeasePin.settled(entry: entry, after: changed, handedBack: false, followHoldsOurs: true),
                       "the DNS fix still holds the pin's DNS as its original: kept to hand it back")
        var unreadable = own
        unreadable.dns = nil
        XCTAssertFalse(LeasePin.settled(entry: entry, after: unreadable, handedBack: false))
        // The restore writes nothing on the user's own setup.
        let plan = LeasePin.restorePlan(entry: entry, service: own, follow: LeasePinFollow(active: false, original: nil))
        XCTAssertFalse(plan.setDHCP)
        let step = LeasePin.dnsStep(plan, after: own)
        XCTAssertNil(step.dns)
        XCTAssertNil(step.handBack)
    }

    func testTheDNSGoesBackOnlyOnceTheServiceReadsAsDHCPAgain() {
        let entry = firstPin().entry
        let plan = LeasePin.restorePlan(entry: entry, service: pinnedService(entry), follow: .none)
        XCTAssertEqual(plan.dns, .automatic)
        let stillPinned = LeasePin.dnsStep(plan, after: pinnedService(entry))
        XCTAssertFalse(stillPinned.dhcpBack)
        XCTAssertNil(stillPinned.dns, "no empty DNS on a service set up by hand")
        XCTAssertNil(LeasePin.dnsStep(plan, after: nil).dns, "not read again: nothing")
        let back = LeasePinService(name: serviceName, device: "en0", method: .dhcp, linkActive: true, dns: .manual(["192.168.1.1"]))
        let step = LeasePin.dnsStep(plan, after: back)
        XCTAssertTrue(step.dhcpBack)
        XCTAssertEqual(step.dns, .automatic)

        // The system DNS fix owns the service: its original is handed back only once DHCP is back.
        let follow = LeasePinFollow(active: true, original: .automatic)
        let owned = firstPin(dns: .manual(["10.64.0.1"]), follow: follow).entry
        let during = LeasePin.restorePlan(entry: owned, service: pinnedService(owned, dns: .manual(["10.64.0.1"])),
                                          follow: LeasePinFollow(active: true, original: .manual(["192.168.1.1"])))
        XCTAssertEqual(during.handBack, .automatic)
        XCTAssertNil(LeasePin.dnsStep(during, after: pinnedService(owned, dns: .manual(["10.64.0.1"]))).handBack,
                     "the DNS fix keeps the pin's DNS as its original while the service is still set up by hand")
        let dhcp = LeasePinService(name: serviceName, device: "en0", method: .dhcp, linkActive: true, dns: .manual(["10.64.0.1"]))
        XCTAssertEqual(LeasePin.dnsStep(during, after: dhcp).handBack, .automatic)

        // The user set the service up by hand themselves: its DNS is left; the record stays while
        // the service still holds the pin's DNS (testTheUsersOwnSetupKeepsTheRecordOfThePinsDNS).
        var theirs = pinnedService(entry)
        theirs.method = .manual(address: "192.168.1.99", mask: "255.255.255.0", router: "192.168.1.1")
        XCTAssertNil(LeasePin.dnsStep(plan, after: theirs).dns)
        XCTAssertEqual(LeasePin.settled(entry: entry, after: theirs, handedBack: false),
                       entry.dnsOurs == nil || theirs.dns?.normalized != entry.dnsOurs?.normalized)
    }

    /// SAFETY-5: a service whose DNS setting cannot be read is not pinned (a DNS that was the
    /// network's would be gone), and a renewal does not pin it again while it cannot be read.
    func testNothingIsPinnedWhileTheServicesDNSCannotBeRead() {
        XCTAssertEqual(LeasePin.decide(input(t0, candidate: dhcpService(dns: nil)), memory: LeasePinMemory()).0, .wait(.noLease))
        var renewing = firstPin().entry
        renewing.phase = .renewing
        renewing.renewingSince = t0
        let unread = dhcpService(lease(3600), dns: nil)
        XCTAssertEqual(LeasePin.decide(input(t0 + 5, entry: renewing, pinned: unread), memory: LeasePinMemory()).0, .wait(.renewing))
        XCTAssertEqual(LeasePin.decide(input(t0 + 30, entry: renewing, pinned: unread), memory: LeasePinMemory()).0,
                       .restore(.noLeaseOnRenewal))
    }

    func testNeverLeftByHand() {
        let entry = firstPin().entry
        let pinned = pinnedService(entry)
        let memory = LeasePinMemory()
        XCTAssertEqual(LeasePin.decide(input(t0, entry: entry, wanted: false, pinned: pinned), memory: memory).0, .restore(.notWanted))
        XCTAssertEqual(LeasePin.decide(input(t0, entry: entry, protection: false, pinned: pinned), memory: memory).0,
                       .restore(.protectionOff))
        XCTAssertEqual(LeasePin.decide(input(t0, entry: entry, pinned: pinned, stopping: true), memory: memory).0,
                       .restore(.helperStopping))
        XCTAssertLessThanOrEqual(LeasePin.stopBudget + DNSFollow.stopBudget, 20, "the stop stays well within launchd's patience")
    }

    func testAnotherLocationsEntryIsLeftForThatLocation() {
        let entry = firstPin().entry
        var made = input(t0, entry: entry, pinned: pinnedService(entry))
        made.location = "Office"
        XCTAssertEqual(LeasePin.decide(made, memory: LeasePinMemory()).0, .wait(.otherLocation))
    }

    // MARK: Restore, three-way

    func testRestorePutsBackOnlyWhatIsStillTheHelpers() {
        let entry = firstPin().entry
        let plan = LeasePin.restorePlan(entry: entry, service: pinnedService(entry), follow: .none)
        XCTAssertTrue(plan.setDHCP)
        XCTAssertEqual(plan.dns, .automatic)
        XCTAssertEqual(plan.conflicts, 0)
        // The user set another address and DNS since: neither is touched.
        var changed = pinnedService(entry, dns: .manual(["198.51.100.1"]))
        changed.method = .manual(address: "192.168.1.99", mask: "255.255.255.0", router: "192.168.1.1")
        let theirs = LeasePin.restorePlan(entry: entry, service: changed, follow: .none)
        XCTAssertFalse(theirs.setDHCP)
        XCTAssertNil(theirs.dns)
        XCTAssertEqual(theirs.conflicts, 2)
        // Not readable: nothing written, the entry stays.
        XCTAssertTrue(LeasePin.restorePlan(entry: entry, service: nil, follow: .none).unreadable)
        XCTAssertFalse(LeasePin.settled(entry: entry, after: nil, handedBack: false))
        // After the writes: settled once the service is DHCP and the DNS no longer ours.
        let back = LeasePinService(name: serviceName, device: "en0", method: .dhcp, linkActive: true, dns: .automatic)
        XCTAssertTrue(LeasePin.settled(entry: entry, after: back, handedBack: false))
        XCTAssertFalse(LeasePin.settled(entry: entry, after: pinnedService(entry), handedBack: false))
    }

    func testTheSystemDNSFixAndThePinHandTheOriginalOver() {
        // Before: the user's DNS automatic; the system DNS fix owns the service, its original "automatic".
        let follow = LeasePinFollow(active: true, original: .automatic)
        let pin = firstPin(dns: .manual(["10.64.0.1"]), follow: follow)
        // The pin writes nothing (the DNS fix's servers stay), keeps the DNS fix's original, and
        // hands the pin's DNS over as what the DNS fix puts back.
        XCTAssertEqual(pin.write, .leave)
        XCTAssertEqual(pin.entry.dnsOriginal, .automatic)
        XCTAssertEqual(pin.entry.dnsOurs, .manual(["192.168.1.1"]))
        XCTAssertEqual(pin.handOver, .manual(["192.168.1.1"]))

        // Order 1: the VPN drops while pinned. The DNS fix puts back its original (now the pin's
        // DNS); the pin, unpinned later, finds its own DNS and puts the user's original back.
        let afterFollow = pinnedService(pin.entry, dns: .manual(["192.168.1.1"]))
        let plan = LeasePin.restorePlan(entry: pin.entry, service: afterFollow, follow: .none)
        XCTAssertEqual(plan.dns, .automatic)
        XCTAssertNil(plan.handBack)

        // Order 2: unpinned while the DNS fix still owns the service: nothing written; the user's
        // original handed back to the DNS fix, whose own restore writes it.
        let followingNow = LeasePinFollow(active: true, original: .manual(["192.168.1.1"]))
        let during = LeasePin.restorePlan(entry: pin.entry, service: pinnedService(pin.entry, dns: .manual(["10.64.0.1"])),
                                          follow: followingNow)
        XCTAssertTrue(during.setDHCP)
        XCTAssertNil(during.dns)
        XCTAssertEqual(during.handBack, .automatic)
        XCTAssertTrue(LeasePin.settled(entry: pin.entry, after: LeasePinService(name: serviceName, device: "en0", method: .dhcp,
                                                                                    linkActive: true, dns: .manual(["10.64.0.1"])),
                                       handedBack: true))

        // Order 3: the user changed the DNS fix's original by hand meanwhile: not handed back,
        // and the service's DNS (the DNS fix's) is not the pin's to write.
        let theirs = LeasePinFollow(active: true, original: .manual(["198.51.100.1"]))
        let mixed = LeasePin.restorePlan(entry: pin.entry, service: pinnedService(pin.entry, dns: .manual(["10.64.0.1"])), follow: theirs)
        XCTAssertNil(mixed.handBack)
        XCTAssertNil(mixed.dns)
        XCTAssertEqual(mixed.conflicts, 1)
    }

    /// DNS the user set by hand stays theirs while the system DNS fix holds it: the hand-over is
    /// only for an "automatic" original (which a manual setup would turn into no DNS at all). The
    /// user's own servers work on the pin's manual setup, so the DNS fix keeps them as its
    /// original, and the pin records and writes nothing of the DNS.
    func testThePinLeavesTheUsersOwnServersHeldByTheSystemDNSFix() {
        let follow = LeasePinFollow(active: true, original: .manual(["9.9.9.9"]))
        let pin = firstPin(dns: .manual(["10.64.0.1"]), follow: follow)
        XCTAssertNil(pin.handOver, "the DNS fix's original stays the user's own servers")
        XCTAssertEqual(pin.write, .leave)
        XCTAssertNil(pin.entry.dnsOurs, "the user's own DNS is not the pin's to own")
        XCTAssertNil(pin.entry.dnsOriginal)
        // Unpinned later: nothing of the DNS is written or handed back.
        let plan = LeasePin.restorePlan(entry: pin.entry, service: pinnedService(pin.entry, dns: .manual(["10.64.0.1"])), follow: follow)
        XCTAssertTrue(plan.setDHCP)
        XCTAssertNil(plan.dns)
        XCTAssertNil(plan.handBack)
    }

    /// A service read as exactly the helper's pin goes back to DHCP even when its DNS could not be
    /// read (the stop reads with a 2-second timeout, and `-getdnsservers` is a separate run): the
    /// pin's DNS works on either setup. The DNS step is skipped and the entry stays on record until
    /// the DNS is read again. Only a service, or a method, that cannot be read stops the restore.
    func testAServiceReadAsThePinGoesBackToDHCPWhenOnlyItsDNSCannotBeRead() {
        let entry = firstPin().entry
        var noDNS = pinnedService(entry)
        noDNS.dns = nil
        let stop = input(t0 + 60, entry: entry, pinned: noDNS, stopping: true)
        XCTAssertEqual(LeasePin.decide(stop, memory: LeasePinMemory()).0, .restore(.helperStopping))
        let plan = LeasePin.restorePlan(entry: entry, service: noDNS, follow: .none)
        XCTAssertTrue(plan.setDHCP)
        XCTAssertFalse(plan.unreadable, "only an unreadable service or method keeps the service set up by hand")
        XCTAssertTrue(plan.dnsUnread)
        XCTAssertNil(plan.dns, "no DNS is written that was not read")
        XCTAssertEqual(plan.clientID, entry.clientID)
        // After `-setdhcp`: DHCP again, no DNS to write; the entry stays while the DNS is unread or
        // still the pin's, and goes once a reading shows it is not.
        let back = LeasePinService(name: serviceName, device: "en0", method: .dhcp, linkActive: true, dns: nil)
        let step = LeasePin.dnsStep(plan, after: back)
        XCTAssertTrue(step.dhcpBack)
        XCTAssertNil(step.dns)
        XCTAssertFalse(LeasePin.settled(entry: entry, after: back, handedBack: false))
        var stillOurs = back
        stillOurs.dns = entry.dnsOurs
        XCTAssertFalse(LeasePin.settled(entry: entry, after: stillOurs, handedBack: false))
        // The next restore reads the DNS and puts the original back.
        let next = LeasePin.restorePlan(entry: entry, service: stillOurs, follow: .none)
        XCTAssertFalse(next.setDHCP)
        XCTAssertEqual(next.dns, .automatic)
        // An unreadable method is still unreadable.
        var noMethod = noDNS
        noMethod.method = nil
        XCTAssertTrue(LeasePin.restorePlan(entry: entry, service: noMethod, follow: .none).unreadable)
    }

    // MARK: A service renamed while pinned

    /// The entry records the service's ID (stable across a rename) and the service is found by it,
    /// else by its name, else as the one service on the entry's device set up exactly as the pin.
    /// The entry then follows the service's name, so every write reaches it.
    func testARenamedServiceIsStillFoundAndPutBack() {
        var service = dhcpService()
        service.id = "8A5A1D2C-0000-4000-8000-00000000000A"
        let (decision, _) = LeasePin.decide(input(t0, candidate: service), memory: LeasePinMemory())
        guard case .pin(let entry, _, _) = LeasePin.withDNS(decision, service: service, routerAnswersDNS: true, follow: .none) else {
            return XCTFail("expected a pin")
        }
        XCTAssertEqual(entry.serviceID, service.id, "the pin records the service's ID")

        // Renamed: found by its ID, not by the name now taken by another service.
        let listed = [LeasePinListing(id: "OTHER", name: serviceName, device: "en5"),
                      LeasePinListing(id: "8A5A1D2C-0000-4000-8000-00000000000A", name: "Dock Ethernet", device: "en0")]
        XCTAssertEqual(LeasePin.listedIndex(of: entry, in: listed), 1)
        // Its ID gone: by its name.
        XCTAssertEqual(LeasePin.listedIndex(of: entry, in: [LeasePinListing(id: "NEW", name: serviceName, device: "en0")]), 0)
        // An entry recorded without an ID: by its name, and not found once renamed.
        var noID = entry
        noID.serviceID = nil
        XCTAssertEqual(LeasePin.listedIndex(of: noID, in: listed), 0)
        XCTAssertNil(LeasePin.listedIndex(of: noID, in: [LeasePinListing(id: "X", name: "Dock Ethernet", device: "en0")]))

        // Neither listed: the one service on the entry's device set up exactly as the pin.
        var renamed = pinnedService(noID)
        renamed.name = "Dock Ethernet"
        renamed.id = "X"
        var other = dhcpService()
        other.name = "Ethernet 2"
        var elsewhere = pinnedService(noID)
        elsewhere.name = "Thunderbolt"
        elsewhere.device = "en7"
        XCTAssertEqual(LeasePin.fallbackIndex(of: noID, in: [other, elsewhere, renamed]), 2)
        XCTAssertNil(LeasePin.fallbackIndex(of: noID, in: [other, elsewhere]), "none set up as the pin on its device")
        var twin = renamed
        twin.name = "Dock Ethernet 2"
        XCTAssertNil(LeasePin.fallbackIndex(of: noID, in: [renamed, twin]), "two such services: neither is known to be the pin")

        // The entry follows the found service's name and learns its ID; the writes then use the
        // new name, and the restore puts it back.
        guard let following = LeasePin.following(noID, found: renamed) else { return XCTFail("the entry follows the rename") }
        XCTAssertEqual(following.service, "Dock Ethernet")
        XCTAssertEqual(following.serviceID, "X")
        XCTAssertEqual(LeasePin.manualArguments(following)?[1], "Dock Ethernet")
        XCTAssertNil(LeasePin.following(following, found: renamed), "nothing changed")
        XCTAssertNil(LeasePin.following(following, found: nil))
        let off = input(t0 + 60, entry: following, wanted: false, pinned: renamed)
        XCTAssertEqual(LeasePin.decide(off, memory: LeasePinMemory()).0, .restore(.notWanted))
        let plan = LeasePin.restorePlan(entry: following, service: renamed, follow: .none)
        XCTAssertTrue(plan.setDHCP)
        XCTAssertFalse(plan.unreadable)
        XCTAssertEqual(LeasePin.dhcpArguments(service: following.service, clientID: plan.clientID), ["-setdhcp", "Dock Ethernet"])

        // A renewal keeps the ID.
        var renewing = entry
        renewing.phase = .renewing
        renewing.renewingSince = t0 + 1800
        var renewedService = dhcpService(lease(3600, start: t0 + 1805), dns: .manual(["192.168.1.1"]))
        renewedService.id = entry.serviceID
        guard case .pin(let again, _, _) = LeasePin.decide(input(t0 + 1806, entry: renewing, pinned: renewedService),
                                                          memory: LeasePinMemory()).0 else { return XCTFail("pinned again") }
        XCTAssertEqual(again.serviceID, entry.serviceID)
    }

    /// The ID is a new, optional field of the record: an entry without it (or with one this
    /// version cannot read) still reads, by its name; it is never printed.
    func testTheServiceIDIsReadLenientlyAndNeverPrinted() throws {
        var entry = firstPin().entry
        entry.serviceID = "8A5A1D2C-0000-4000-8000-00000000000A"
        let read = try JSONDecoder().decode(LeasePinEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(read, entry)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        object["serviceID"] = nil
        let without = try JSONDecoder().decode(LeasePinEntry.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(without.serviceID)
        XCTAssertEqual(without.service, serviceName)
        let encodedWithout = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(without)) as? [String: Any])
        XCTAssertNil(encodedWithout["serviceID"], "written only when present")
        for bad: Any in [7, "", "a/b", String(repeating: "A", count: 300)] {
            object["serviceID"] = bad
            let lenient = try JSONDecoder().decode(LeasePinEntry.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertNil(lenient.serviceID)
            XCTAssertNil(lenient.unknownFields["serviceID"])
        }
        let text = "\(entry) " + String(reflecting: entry)
        XCTAssertFalse(text.contains("8A5A1D2C"))
        var service = dhcpService()
        service.id = "8A5A1D2C-0000-4000-8000-00000000000A"
        XCTAssertFalse(String(reflecting: service).contains("8A5A1D2C"))
        XCTAssertFalse(String(reflecting: LeasePinListing(id: "8A5A1D2C", name: serviceName, device: "en0")).contains("8A5A1D2C"))
    }

    // MARK: A helper restarted mid-way

    func testAHelperRestartedMidRenewalCarriesOnFromTheRecord() throws {
        var renewing = firstPin().entry
        renewing.phase = .renewing
        renewing.renewingSince = t0
        let data = try JSONEncoder().encode(renewing)
        let read = try JSONDecoder().decode(LeasePinEntry.self, from: data)
        XCTAssertEqual(read, renewing)
        // Fresh memory: the renewal goes on, and a lease that came meanwhile is pinned.
        let renewed = dhcpService(lease(3600), dns: .manual(["192.168.1.1"]))
        guard case .pin(let again, _, _) = LeasePin.decide(input(t0 + 12, entry: read, pinned: renewed), memory: LeasePinMemory()).0 else {
            return XCTFail("pinned again after the restart")
        }
        XCTAssertEqual(again.phase, .pinned)
        // Restarted while pinned: no verification owed, in effect.
        let pinned = firstPin().entry
        XCTAssertEqual(LeasePin.decide(input(t0 + 5, entry: pinned, pinned: pinnedService(pinned)), memory: LeasePinMemory()).0,
                       .wait(.inEffect))
    }

    // MARK: The record

    func testTheEntryKeepsWhatALaterVersionAddsAndRefusesNonsense() throws {
        let entry = firstPin().entry
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        object["later"] = ["kept": true]
        let read = try JSONDecoder().decode(LeasePinEntry.self, from: JSONSerialization.data(withJSONObject: object))
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(read)) as? [String: Any])
        XCTAssertEqual(again["later"] as? [String: Bool], ["kept": true])
        var bad = object
        bad["address"] = "not an address"
        XCTAssertThrowsError(try JSONDecoder().decode(LeasePinEntry.self, from: JSONSerialization.data(withJSONObject: bad)))
    }

    func testNothingItPrintsNamesTheNetwork() {
        let pin = firstPin()
        let text = "\(pin.entry) \(LeasePinDecision.pin(entry: pin.entry, dns: pin.write, handOver: pin.handOver)) "
            + "\(input(t0, entry: pin.entry, candidate: dhcpService()))"
        for secret in [serviceName, "192.168.1", "203.0.113", "digest-a", location] {
            XCTAssertFalse(text.contains(secret), "printed: \(secret)")
        }
        let mirrored = String(reflecting: pin.entry) + String(reflecting: dhcpService()) + String(reflecting: lease())
        XCTAssertFalse(mirrored.contains("192.168"))
    }

    // MARK: networksetup

    func testNetworksetupInfoIsRead() {
        let dhcp = "DHCP Configuration\nIP address: 192.168.1.20\nSubnet mask: 255.255.255.0\nRouter: 192.168.1.1\nClient ID: box\n"
        XCTAssertEqual(LeasePin.parseInfo(dhcp).method, .dhcp)
        XCTAssertEqual(LeasePin.parseInfo(dhcp).clientID, "box")
        let manual = "Manual Configuration\nIP address: 192.168.1.20\nSubnet mask: 255.255.255.0\nRouter: 192.168.1.1\nClient ID: \n"
        XCTAssertEqual(LeasePin.parseInfo(manual).method, .manual(address: "192.168.1.20", mask: "255.255.255.0", router: "192.168.1.1"))
        XCTAssertNil(LeasePin.parseInfo(manual).clientID)
        XCTAssertEqual(LeasePin.parseInfo("BOOTP Configuration\n").method, .other)
        XCTAssertNil(LeasePin.parseInfo("** Error: The parameters were not valid.").method)
        XCTAssertEqual(LeasePin.dhcpArguments(service: serviceName, clientID: "box"), ["-setdhcp", serviceName, "box"])
        XCTAssertNil(LeasePin.dhcpArguments(service: "-x", clientID: nil))
        var bad = firstPin().entry
        bad.address = "192.168.1.300"
        XCTAssertNil(LeasePin.manualArguments(bad))
    }
}
