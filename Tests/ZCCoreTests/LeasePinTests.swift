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
                       dns: [String] = ["203.0.113.53", "203.0.113.54"]) -> LeasePinLease {
        LeasePinLease(address: address, mask: "255.255.255.0", router: router, dnsServers: dns, seconds: seconds)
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
        XCTAssertEqual(LeasePin.decide(input(t0 + 60, entry: entry, pinned: pinnedService(entry, link: false)), memory: memory).0,
                       .restore(.networkChanged))
        XCTAssertEqual(LeasePin.decide(input(t0 + 60, entry: entry, pinned: pinnedService(entry, routerKey: "digest-b")),
                                       memory: memory).0, .restore(.networkChanged))
        XCTAssertEqual(LeasePin.decide(input(t0 + 60, entry: entry, pinned: pinnedService(entry, routerKey: nil)), memory: memory).0,
                       .wait(.inEffect), "a router not in the ARP table for a moment is no other network")
        var changed = pinnedService(entry)
        changed.method = .dhcp
        XCTAssertEqual(LeasePin.decide(input(t0 + 60, entry: entry, pinned: changed), memory: memory).0, .restore(.changedSince))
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
