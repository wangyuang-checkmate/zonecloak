import Darwin
import Foundation
import SystemConfiguration
import ZCCore

// The local-network fixes of 0.4.5 (workstream B), as the helper carries them out. What is
// decided is ZCCore's (`LeasePin`, `RouterBlock`); here: reading the network as root, recording
// before writing, writing with fixed argument lists (never a shell), reading again, and one line
// into the log when a decision changes. The log has labels and counts only: never an address, a
// hardware address, a service's or a network's name, a domain or a token.
//
// [unverified] Everything in this file runs on macOS only and was written without a Mac at hand:
// z3's lease-pin and router-block scenarios are what check it.

// MARK: - Reading the local network (blocking)

/// One reading of the local network for the lease pin.
struct LeasePinReading {
    /// The primary physical service: the first in the service order on a physical interface
    /// with an IPv4 configuration in effect.
    var candidate: LeasePinService?
    /// The record's entry's service, as read now (`nil`: not found, or no entry): by its ID, else
    /// its name, else the one service on its device set up as the pin (`LeasePin.listedIndex`,
    /// `fallbackIndex`).
    var pinned: LeasePinService?
    /// The name of the entry this reading looked for (`nil`: none): the entry follows a rename
    /// only while the record still holds that entry.
    var entryName: String?
    /// The network location the services were read in (`nil`: not known, or it changed while
    /// reading).
    var location: String?
    /// While pinned (a new pin verified, or one in effect): whether the router answered on the
    /// pinned service's interface (`LANReading.routerReachable`). `nil` when not asked.
    var routerReachable: Bool?
}

enum LANReading {
    static func store() -> SCDynamicStore? {
        SCDynamicStoreCreate(nil, HelperNames.label as CFString, nil, nil)
    }

    static func value(_ store: SCDynamicStore, _ key: String) -> [String: Any]? {
        SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any]
    }

    /// The physical interfaces the system knows (Ethernet and Wi-Fi), by BSD name; `nil` when they
    /// cannot be listed.
    static func physicalInterfaces() -> [String]? {
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return nil }
        var names: [String] = []
        for interface in all {
            guard let name = SCNetworkInterfaceGetBSDName(interface).map({ $0 as String }),
                  EnvironmentParse.path(ofInterface: name) == .physical, RouterBlock.isInterfaceName(name) else { continue }
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// A service of the current set: its ID, name and device.
    struct Service {
        var id: String
        var name: String
        var device: String
    }

    /// The enabled services of the current set, in the service order; `nil` when the network
    /// preferences cannot be read.
    static func orderedServices() -> [Service]? {
        guard let prefs = SCPreferencesCreate(nil, HelperNames.label as CFString, nil),
              let set = SCNetworkSetCopyCurrent(prefs),
              let services = SCNetworkSetCopyServices(set) as? [SCNetworkService] else { return nil }
        let order = (SCNetworkSetGetServiceOrder(set) as? [String]) ?? []
        var found: [Service] = []
        for service in services where SCNetworkServiceGetEnabled(service) {
            guard let id = SCNetworkServiceGetServiceID(service).map({ $0 as String }),
                  let name = SCNetworkServiceGetName(service).map({ $0 as String }),
                  let interface = SCNetworkServiceGetInterface(service),
                  let device = SCNetworkInterfaceGetBSDName(interface).map({ $0 as String }) else { continue }
            found.append(Service(id: id, name: name, device: device))
        }
        return found.sorted { (order.firstIndex(of: $0.id) ?? Int.max) < (order.firstIndex(of: $1.id) ?? Int.max) }
    }

    /// The bytes of a DHCP option as IPConfiguration publishes it (`Option_<n>`, data).
    static func option(_ dhcp: [String: Any]?, _ code: Int) -> [UInt8]? {
        (dhcp?["Option_\(code)"] as? Data).map { [UInt8]($0) }
    }

    static func ipv4(_ bytes: [UInt8]?) -> String? {
        guard let bytes = bytes, bytes.count >= 4 else { return nil }
        return bytes.prefix(4).map(String.init).joined(separator: ".")
    }

    /// One service as the lease pin reads it: its method and client ID (networksetup -getinfo),
    /// its link, the lease DHCP gave (`State:/Network/Service/<id>/DHCP`, absent while it is set up
    /// by hand), the router's hardware address as a digest, and its DNS setting. Blocking.
    static func leaseService(_ service: Service, store: SCDynamicStore, timeout: Double) -> LeasePinService {
        let info = Runner.run("/usr/sbin/networksetup", ["-getinfo", service.name], timeout: timeout)
        let parsed = info.succeeded ? LeasePin.parseInfo(info.output) : (method: nil, clientID: nil)
        let link = value(store, "State:/Network/Interface/\(service.device)/Link")
        let linkActive = (link?["Active"] as? Bool) ?? false
        let state = value(store, "State:/Network/Service/\(service.id)/IPv4")
        let dhcp = value(store, "State:/Network/Service/\(service.id)/DHCP")
        var lease: LeasePinLease?
        if let dhcp = dhcp, let address = (state?["Addresses"] as? [String])?.first {
            let mask = ipv4(option(dhcp, 1)) ?? (state?["SubnetMasks"] as? [String])?.first
            let router = ipv4(option(dhcp, 3)) ?? (state?["Router"] as? String)
            let dns = option(dhcp, 6).flatMap(LocalNetwork.addresses(option6:))?.compactMap { ipv4($0) } ?? []
            var seconds: UInt32?
            if let raw = option(dhcp, 51), raw.count == 4 {
                seconds = raw.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            }
            // When the lease was granted, so a renewal comes before it runs out (in memory only).
            // [unverified: the key's name and type on macOS 15/26/27]
            let start = (dhcp["LeaseStartTime"] as? Date)?.timeIntervalSince1970
            if let mask = mask, let router = router {
                lease = LeasePinLease(address: address, mask: mask, router: router, dnsServers: dns, seconds: seconds, start: start)
            }
        }
        let routerAddress = lease?.router ?? (state?["Router"] as? String)
        let key = routerAddress.flatMap { routerKey(router: $0, timeout: timeout) }
        let dnsRead = Runner.run("/usr/sbin/networksetup", NetworkSetupParse.dnsReadArguments(service: service.name), timeout: timeout)
        let dns = dnsRead.timedOut ? nil : NetworkSetupParse.dnsSetting(getDNSServers: dnsRead.output)
        return LeasePinService(name: service.name, device: service.device, method: parsed.method, clientID: parsed.clientID,
                               linkActive: linkActive, lease: lease, routerKey: key, dns: dns, id: service.id)
    }

    /// A service's setup alone (networksetup -getinfo), for finding a renamed pin among the
    /// services on its device before one of them is read in full. Blocking.
    static func method(_ service: Service, timeout: Double) -> LeasePinMethod? {
        let info = Runner.run("/usr/sbin/networksetup", ["-getinfo", service.name], timeout: timeout)
        return info.succeeded ? LeasePin.parseInfo(info.output).method : nil
    }

    /// The router's hardware address from the ARP table, as a digest (kept in memory and in the
    /// record to tell one network from another; never logged). `nil` when not in the table.
    static func routerKey(router: String, timeout: Double) -> String? {
        guard LeasePin.isIPv4(router) else { return nil }
        let result = Runner.run("/usr/sbin/arp", ["-n", router], timeout: min(timeout, 5))
        guard result.succeeded else { return nil }
        // "? (192.0.2.1) at 0:11:22:33:44:55 on en0 ifscope [ethernet]"
        let words = result.output.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        guard let at = words.firstIndex(of: "at"), at + 1 < words.count, let bytes = LocalNetwork.macBytes(words[at + 1]) else {
            return nil
        }
        return String(SHA256.hex(Array("zonecloak.router.".utf8) + bytes).prefix(32))
    }

    /// The reading of a look: the candidate, the entry's service, the location before and after.
    /// `verifying`: the router is asked (on every look while pinned).
    static func leasePin(entry: LeasePinEntry?, verifying: Bool, timeout: Double = 10) -> LeasePinReading {
        let before = FixReading.networkLocation()
        var reading = LeasePinReading()
        reading.entryName = entry?.service
        guard let store = store(), let services = orderedServices() else { return reading }
        let physical = services.filter { EnvironmentParse.path(ofInterface: $0.device) == .physical }
        let first = physical.first(where: { value(store, "State:/Network/Service/\($0.id)/IPv4") != nil })
        if let first = first {
            reading.candidate = leaseService(first, store: store, timeout: timeout)
        }
        // The entry's service: by its ID (a rename keeps it), else its name; else, renamed and
        // recorded without an ID, the one service on its device set up exactly as the pin.
        var found: Service?
        if let entry = entry {
            let listings = physical.map { LeasePinListing(id: $0.id, name: $0.name, device: $0.device) }
            if let index = LeasePin.listedIndex(of: entry, in: listings) {
                found = physical[index]
            } else {
                let onDevice = physical.filter { $0.device == entry.device }
                let setups = onDevice.map { service -> LeasePinService in
                    let method: LeasePinMethod?
                    if service.id == first?.id, let candidate = reading.candidate {
                        method = candidate.method
                    } else {
                        method = LANReading.method(service, timeout: timeout)
                    }
                    return LeasePinService(name: service.name, device: service.device, method: method, linkActive: false, dns: nil,
                                           id: service.id)
                }
                if let index = LeasePin.fallbackIndex(of: entry, in: setups) { found = onDevice[index] }
            }
        }
        if let service = found {
            if service.id == first?.id, let candidate = reading.candidate {
                reading.pinned = candidate
            } else {
                reading.pinned = leaseService(service, store: store, timeout: timeout)
            }
            if verifying, let router = reading.pinned?.lease?.router ?? (value(store, "State:/Network/Service/\(service.id)/IPv4")?["Router"] as? String) {
                reading.routerReachable = routerReachable(router: router, device: service.device)
                // The ARP entry the ping just filled: the router's hardware address, read again
                // when it was not in the table before.
                if reading.routerReachable == true, reading.pinned?.routerKey == nil {
                    let key = routerKey(router: router, timeout: timeout)
                    reading.pinned?.routerKey = key
                    if service.id == first?.id { reading.candidate?.routerKey = key }
                }
            }
        }
        let after = FixReading.networkLocation()
        reading.location = before == after ? before : nil
        return reading
    }

    /// Whether the router answers on the interface: one ping, else a complete ARP entry for it
    /// (a router that drops pings still answers ARP, which the ping set off). [unverified: routers
    /// that answer neither within two seconds]
    static func routerReachable(router: String, device: String) -> Bool {
        guard LeasePin.isIPv4(router), RouterBlock.isInterfaceName(device) else { return false }
        // The router's ARP entry is dropped first: an entry left from before a sleep (or from the
        // old network) must not count as the router being here. The ping then makes the Mac ask
        // for it afresh, so a router that drops ICMP echo still answers by ARP. One second each:
        // this runs on every look while pinned, on the queue the DNS fix shares.
        _ = Runner.run("/usr/sbin/arp", ["-d", router], timeout: 2)
        if Runner.run("/sbin/ping", ["-n", "-q", "-c", "1", "-t", "1", "-b", device, router], timeout: 3).succeeded { return true }
        let arp = Runner.run("/usr/sbin/arp", ["-n", router], timeout: 2)
        guard arp.succeeded else { return false }
        return !arp.output.contains("incomplete") && arp.output.contains(" at ")
    }

    /// Whether the router answers one DNS query (`LeasePin.dnsQueryLimit`), asked on the
    /// interface. The name is a fixed, neutral one.
    static func routerAnswersDNS(router: String, device: String) -> Bool {
        let id = UInt16.random(in: 0...UInt16.max)
        guard let query = DNSWire.query(name: "www.apple.com", id: id),
              let reply = exchange(query, to: router, port: 53, device: device, seconds: Int(LeasePin.dnsQueryLimit)) else { return false }
        switch DNSWire.outcome(reply: reply, id: id) {
        case .addresses, .notFound: return true
        case .failed: return false
        }
    }

    /// NAT-PMP's external-address request to the router, once (`NATPMP`): whether it answers
    /// with an address. Never the address.
    static func natPMP(router: String, device: String) -> NATPMP.Answer {
        guard let reply = exchange(NATPMP.request, to: router, port: NATPMP.port, device: device, seconds: Int(NATPMP.timeout)) else {
            return .none
        }
        return NATPMP.answer(reply)
    }

    /// One UDP datagram to `address:port` out of `device` (IP_BOUND_IF: the router is asked on the
    /// physical interface, not through a tunnel), and the first answer within `seconds`.
    static func exchange(_ payload: [UInt8], to address: String, port: UInt16, device: String, seconds: Int) -> [UInt8]? {
        guard LeasePin.isIPv4(address), RouterBlock.isInterfaceName(device) else { return nil }
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        guard inet_pton(AF_INET, address, &target.sin_addr) == 1 else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var index = Int32(bitPattern: if_nametoindex(device))
        guard index != 0, setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return nil }
        var wait = timeval(tv_sec: seconds, tv_usec: 0)
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size)) == 0 else { return nil }
        let connected = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0, send(fd, payload, payload.count, 0) == payload.count else { return nil }
        var buffer = [UInt8](repeating: 0, count: 1500)
        let count = recv(fd, &buffer, buffer.count, 0)
        guard count > 0 else { return nil }
        return Array(buffer[0..<count])
    }

    /// The primary physical interface and its router, for the NAT-PMP probe.
    static func physicalRouter() -> (device: String, router: String)? {
        guard let store = store(), let services = orderedServices() else { return nil }
        for service in services where EnvironmentParse.path(ofInterface: service.device) == .physical {
            guard let state = value(store, "State:/Network/Service/\(service.id)/IPv4"), let router = state["Router"] as? String,
                  LeasePin.isIPv4(router) else { continue }
            return (service.device, router)
        }
        return nil
    }
}

/// pf as the router block reads and writes it. Blocking.
enum PFControl {
    static let pfctl = "/sbin/pfctl"

    struct Reading {
        /// With whether the main ruleset evaluates the `com.apple/*` anchors (loaded from
        /// /etc/pf.conf by com.apple.pfctl at boot; `nil` when not read). [unverified: a Mac whose
        /// pf.conf was changed by hand or by another firewall]
        var block: RouterBlockReading
    }

    static func read() -> Reading {
        let info = Runner.run(pfctl, ["-s", "info"], timeout: 10)
        let enabled = info.succeeded ? RouterBlock.enabled(info: info.output) : nil
        let anchor = Runner.run(pfctl, ["-a", RouterBlock.anchor, "-s", "rules"], timeout: 10)
        var interfaces: [String]?
        if anchor.succeeded {
            interfaces = RouterBlock.anchorInterfaces(rules: anchor.output)
        } else if anchor.errors.contains("does not exist") || anchor.output.contains("does not exist") {
            interfaces = []
        }
        let references = Runner.run(pfctl, ["-s", "References"], timeout: 10)
        let tokens = references.succeeded ? RouterBlock.tokens(references: references.output) : nil
        let main = Runner.run(pfctl, ["-s", "rules"], timeout: 10)
        let reaches = main.succeeded ? main.output.contains("anchor \"com.apple/*\"") : nil
        return Reading(block: RouterBlockReading(pfEnabled: enabled, anchorInterfaces: interfaces, tokens: tokens, mainReachesAnchor: reaches))
    }

    /// Loads the anchor's rules (they replace what it held).
    static func load(_ rules: String) -> Bool {
        Runner.run(pfctl, ["-a", RouterBlock.anchor, "-f", "-"], timeout: 10, input: Data(rules.utf8)).succeeded
    }

    /// Takes a reference on pf being enabled; the token it gives, `nil` when none.
    static func enable(timeout: Double = 10) -> String? {
        let result = Runner.run(pfctl, ["-E"], timeout: timeout)
        guard result.succeeded else { return nil }
        return RouterBlock.token(enableOutput: result.output + "\n" + result.errors)
    }

    static func release(_ token: String, timeout: Double = 10) -> Bool {
        guard RouterBlock.isToken(token) else { return false }
        return Runner.run(pfctl, ["-X", token], timeout: timeout).succeeded
    }

    static func flush() -> Bool {
        Runner.run(pfctl, ["-a", RouterBlock.anchor, "-F", "all"], timeout: 10).succeeded
    }
}

// MARK: - The router block

extension Helper {
    /// Whether the block is to be looked at: wanted, or something of it on record or in the
    /// anchor (to be taken back).
    var routerBlockConcerned: Bool {
        fixState.isWanted(.routerAddressQueriesBlocked) || record.originals.routerBlock != nil
            || record.originals.unknownItems["routerBlock"] != nil
    }

    /// A look at the router block, on the fixes queue: at the start, at every change of the
    /// network (its signature), every minute, when an administrator chooses the fixes, and at the
    /// restore of everything. The NAT-PMP probe for the leak test rides along while the block is
    /// not in effect (once per network).
    func considerRouterBlock(_ why: String, completion: (() -> Void)? = nil) {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else {
            completion?()
            return
        }
        let signature = events?.signature
        let probeWanted = routerProbeSignature == nil || routerProbeSignature != signature
        routerBlockLookedAt = signature
        routerBlockLooked = true
        fixesQueue.async { [self] in
            routerBlockPass(probe: probeWanted, signature: signature)
            core.async { completion?() }
        }
    }

    /// One pass, on the fixes queue.
    func routerBlockPass(probe: Bool, signature: NetworkSignature?) {
        let concerned = core.sync { routerBlockConcerned }
        var decision = RouterBlockDecision.wait(.notWanted)
        var line: String?
        if concerned {
            let interfaces = LANReading.physicalInterfaces()
            let reading = PFControl.read()
            // Not tied to protection being on: the block only drops three kinds of datagram
            // (SSDP to any address, UPnP discovery with it), never a connection, and stands as the
            // other fixes do. But not while an update is on probation (review PROBATION-1): nothing
            // is loaded or enabled until it ends (`settleUpdate` looks again then); a restore runs.
            let decided = core.sync { () -> RouterBlockDecision in
                let holding = (routerBlockHoldUntil ?? 0) > now
                let later = record.originals.unknownItems["routerBlock"] != nil
                return RouterBlock.decide(wanted: fixState.isWanted(.routerAddressQueriesBlocked), interfaces: interfaces,
                                          reading: reading.block, entry: record.originals.routerBlock, laterVersion: later, holding: holding,
                                          probation: updateProbation)
            }
            decision = decided
            switch decided {
            case .apply(let names, let enable):
                let applied = applyRouterBlock(names, enable: enable, tokens: reading.block.tokens)
                line = applied.line
                // Just written as decided: in effect from now (the next pass reads it again).
                if applied.ok { decision = .inEffect }
            case .restore:
                line = restoreRouterBlock()
                decision = .wait(.notWanted)
            case .wait(.mainRulesMissAnchor):
                // Rules nobody evaluates block nothing (RouterBlock.decide): not in effect, counted
                // as a failed apply, and said so. [unverified]
                line = "router-block: pf's main rules do not reach the anchor: not in effect"
                core.sync { noteRouterBlock(failed: true) }
            case .inEffect:
                // In place again after failures (the main ruleset reaches the anchor again).
                core.sync { if routerBlockFailures > 0 { noteRouterBlock(failed: false) } }
            case .wait:
                break
            }
            if line == nil { line = "router-block: \(decided)" }
        }
        // The leak test's question to the router: only while the block is not in effect (the
        // block would drop the helper's own question), once per network.
        var answer: Bool?
        var asked = false
        if probe, decision != .inEffect, let router = LANReading.physicalRouter() {
            answer = LANReading.natPMP(router: router.router, device: router.device) == .gaveAddress
            asked = true
        }
        core.sync {
            if asked {
                routerAnswers = answer
                routerProbeSignature = signature
            } else if decision == .inEffect {
                routerAnswers = nil
                // Asked again as soon as the block lapses (SAFETY-6), not only on a new network.
                routerProbeSignature = nil
            }
            let status = RouterBlock.status(decision, wanted: fixState.isWanted(.routerAddressQueriesBlocked), failures: routerBlockFailures)
            if fixState.status[.routerAddressQueriesBlocked] != status {
                fixState.status[.routerAddressQueriesBlocked] = status
                saveFixes()
            }
            if let line = line, concerned, line != lastRouterBlockLine {
                log.write(line)
                lastRouterBlockLine = line
            }
        }
    }

    /// Record, then load the rules, then take pf's reference (when needed); an earlier reference
    /// that pf no longer lists is not released (it is gone). On the fixes queue.
    private func applyRouterBlock(_ names: [String], enable: Bool, tokens: Set<String>?) -> (line: String, ok: Bool) {
        guard let rules = RouterBlock.rules(interfaces: names) else { return ("router-block: no interface to block on", false) }
        let saved: Bool = core.sync {
            record.originals.routerBlock = RouterBlock.entryBeforeApply(record.originals.routerBlock, interfaces: names, tokens: tokens, now: now)
            return saveRecord()
        }
        guard saved else { return ("router-block: the record could not be saved: nothing written", false) }
        guard PFControl.load(rules) else {
            core.sync { noteRouterBlock(failed: true) }
            return ("router-block: the rules could not be loaded", false)
        }
        if enable {
            guard let token = PFControl.enable() else {
                core.sync { noteRouterBlock(failed: true) }
                return ("router-block: pf could not be enabled", false)
            }
            let earlier: String? = core.sync {
                let old = record.originals.routerBlock?.token
                record.originals.routerBlock?.token = token
                saveRecord()
                return old
            }
            // A reference of an earlier apply that pf still lists (pf was disabled by someone
            // else meanwhile): released once the new one is on record.
            if let old = earlier, old != token, tokens?.contains(old) == true { _ = PFControl.release(old) }
        }
        core.sync { noteRouterBlock(failed: false) }
        return ("router-block: applied interfaces=\(names.count)" + (enable ? " enabled" : ""), true)
    }

    /// Flush the anchor, release the reference on record, forget the entry once the anchor reads
    /// as empty. On the fixes queue.
    private func restoreRouterBlock() -> String {
        let token: String? = core.sync { record.originals.routerBlock?.token }
        let flushed = PFControl.flush()
        let released = token.map { PFControl.release($0) } ?? true
        let after = PFControl.read()
        let empty = after.block.anchorInterfaces?.isEmpty == true
        let tokenGone = token.map { after.block.tokens?.contains($0) == false } ?? true
        core.sync {
            if empty && tokenGone {
                record.originals.routerBlock = nil
                saveRecord()
            }
            routerBlockFailures = 0
            routerBlockHoldUntil = nil
        }
        return "router-block: restored" + (flushed ? "" : " flushFailed") + (released ? "" : " releaseFailed")
            + (empty && tokenGone ? "" : " kept")
    }

    /// On the core queue: a failed apply counts; enough of them hold the fix off for a while.
    func noteRouterBlock(failed: Bool) {
        dispatchPrecondition(condition: .onQueue(core))
        guard failed else {
            routerBlockFailures = 0
            routerBlockHoldUntil = nil
            return
        }
        routerBlockFailures += 1
        if routerBlockFailures >= RouterBlock.failuresBeforeCannot { routerBlockHoldUntil = now + RouterBlock.hold }
    }
}

// MARK: - The lease pin

/// One look of the lease pin: what was decided on the core queue, and for what reading.
struct LeasePinLook {
    var decision: LeasePinDecision
    var input: LeasePinInput
    var follow: LeasePinFollow
    /// A restore: the plan.
    var restore: LeasePinRestore?
    /// The record was saved before the writes (a pin or a renewal).
    var saved = true
}

struct LeasePinDone {
    var look: LeasePinLook
    /// The pin's setup was written (networksetup said so).
    var written = false
    /// A restore: the pinned service read again after the writes.
    var after: LeasePinService?
    var afterRead = false
    /// A restore: the service read as DHCP again after `-setdhcp` (`LeasePin.dnsStep`); only then
    /// is the DNS written or handed back.
    var dhcpBack = false
}

extension Helper {
    var leasePinConcerned: Bool {
        fixState.isWanted(.localNetworkDetailsHidden) || record.originals.leasePin != nil
    }

    /// What the system DNS fix holds of a service, for the lease pin's DNS hand-over.
    func leasePinFollow(service: String?) -> LeasePinFollow {
        guard let name = service, let entry = record.originals.dnsServers[name], !entry.leftAlone else { return .none }
        return LeasePinFollow(active: true, original: entry.original)
    }

    /// One look, on the fixes queue (as the system DNS fix's): after every reading of the
    /// environment, at a wake, when an administrator chooses the fixes, and when one was due (a
    /// pin being verified, a router not seen, a renewal under way, the renewal time).
    func considerLeasePin(_ why: String) {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        guard leasePinConcerned else {
            if fixState.status[.localNetworkDetailsHidden] != nil {
                fixState.status[.localNetworkDetailsHidden] = nil
                saveFixes()
            }
            lastLeasePinLine = nil
            return
        }
        guard !leasePinRunning else {
            leasePinAgain = true
            return
        }
        leasePinRunning = true
        let entry = record.originals.leasePin
        // The router is asked on every look while pinned, not only right after the pin: a Mac that
        // woke on another network has the link up and the old setup, and only the router is gone.
        let verifying = leasePinMemory.verifyingSince != nil || record.originals.leasePin?.phase == .pinned
        fixesQueue.async { [self] in
            let done = leasePinPass(entry: entry, verifying: verifying, stopping: false, deadline: nil)
            core.async {
                self.leasePinRunning = false
                if let done = done { self.finishLeasePin(done) }
                if self.leasePinAgain {
                    self.leasePinAgain = false
                    self.considerLeasePin("again")
                }
            }
        }
    }

    /// A pass off the core queue: read, decide (core), ask the router about DNS for a new pin,
    /// record (core), write under `leaseWriteLock`, read again for a restore.
    func leasePinPass(entry: LeasePinEntry?, verifying: Bool, stopping: Bool, deadline: Date?) -> LeasePinDone? {
        let reading = LANReading.leasePin(entry: entry, verifying: verifying)
        guard var look = core.sync(execute: { decideLeasePin(reading, stopping: stopping) }) else { return nil }
        if case .pin(let entry, _, _) = look.decision {
            let first = core.sync { record.originals.leasePin == nil }
            let service = first ? look.input.candidate : look.input.pinned
            let answers = first ? LANReading.routerAnswersDNS(router: entry.router, device: entry.device) : false
            look = core.sync { recordLeasePin(look, service: service, routerAnswersDNS: answers) }
        } else if case .renew(let entry) = look.decision {
            look.saved = core.sync {
                record.originals.leasePin = entry
                return saveRecord()
            }
        }
        let locked = leaseWriteLock.lock(before: Date().addingTimeInterval(stopping ? 2 : 60))
        defer { if locked { leaseWriteLock.unlock() } }
        return writeLeasePin(look, deadline: deadline, locked: locked)
    }

    /// On the core queue: the decision, and for a restore its plan. `nil` when nothing was read.
    func decideLeasePin(_ reading: LeasePinReading, stopping: Bool) -> LeasePinLook? {
        dispatchPrecondition(condition: .onQueue(core))
        var entry = record.originals.leasePin
        // A service renamed since (found by its ID, or as the one on its device set up as the pin):
        // the entry follows its new name, so every write reaches it, and learns its ID. Only while
        // the record still holds the entry the reading looked for.
        if let current = entry, current.service == reading.entryName, let next = LeasePin.following(current, found: reading.pinned) {
            entry = next
            record.originals.leasePin = next
            saveRecord()
        }
        let input = LeasePinInput(now: now, wanted: fixState.isWanted(.localNetworkDetailsHidden), protectionEnabled: record.enabled,
                                  probation: updateProbation, stopping: stopping, location: reading.location, entry: entry,
                                  laterVersion: record.originals.unknownItems["leasePin"] != nil, candidate: reading.candidate,
                                  pinned: reading.pinned, routerAnswers: reading.routerReachable)
        let (decision, memory) = LeasePin.decide(input, memory: leasePinMemory)
        leasePinMemory = memory
        let follow = leasePinFollow(service: entry?.followKey ?? reading.candidate?.name)
        var look = LeasePinLook(decision: decision, input: input, follow: follow)
        if case .restore = decision, let entry = entry {
            look.restore = LeasePin.restorePlan(entry: entry, service: reading.pinned, follow: follow)
        }
        return look
    }

    /// On the core queue: a pin completed with its DNS, recorded before anything is written (and
    /// the system DNS fix's original handed over when it owns the service's DNS).
    func recordLeasePin(_ look: LeasePinLook, service: LeasePinService?, routerAnswersDNS: Bool) -> LeasePinLook {
        dispatchPrecondition(condition: .onQueue(core))
        var look = look
        let follow = leasePinFollow(service: service?.name)
        look.follow = follow
        look.decision = LeasePin.withDNS(look.decision, service: service, routerAnswersDNS: routerAnswersDNS, follow: follow)
        guard case .pin(let entry, _, let handOver) = look.decision else { return look }
        record.originals.leasePin = entry
        if let handOver = handOver { record.originals.dnsServers[entry.service]?.original = handOver }
        look.saved = saveRecord()
        if !look.saved { log.write("lease-pin: the record could not be saved: nothing written") }
        return look
    }

    /// The writes of a look (networksetup, fixed argument lists), only in the location the look
    /// read the services in, and for a restore the service read again after them. Blocking.
    func writeLeasePin(_ look: LeasePinLook, deadline: Date?, locked: Bool) -> LeasePinDone {
        var done = LeasePinDone(look: look)
        func limit() -> Double? { DNSFollow.timeLimit(15, deadline: deadline) }
        func run(_ arguments: [String]?) -> Bool {
            guard let arguments = arguments, let time = limit() else { return false }
            return Runner.run("/usr/sbin/networksetup", arguments, timeout: time).succeeded
        }
        guard FixReading.networkLocation() == look.input.location || look.input.location == nil else { return done }
        switch look.decision {
        case .pin(let entry, let dns, _):
            guard look.saved, !(leaseWriteGate.isClosed) else { return done }
            done.written = run(LeasePin.manualArguments(entry))
            if done.written, case .set(let setting) = dns {
                _ = run(NetworkSetupParse.dnsArguments(setting: setting, service: entry.service))
            }
        case .renew(let entry):
            guard look.saved, !(leaseWriteGate.isClosed) else { return done }
            done.written = run(LeasePin.dhcpArguments(service: entry.service, clientID: entry.clientID))
        case .restore:
            guard let entry = look.input.entry, let plan = look.restore, !plan.unreadable else { return done }
            if plan.setDHCP { _ = run(LeasePin.dhcpArguments(service: entry.service, clientID: plan.clientID ?? entry.clientID)) }
            // The DNS only once the service reads as DHCP again: on a service still set up by hand
            // (`-setdhcp` failed or had no time left) the network's DNS would be none at all.
            guard locked, let store = LANReading.store(), let services = LANReading.orderedServices() else { return done }
            let listings = services.map { LeasePinListing(id: $0.id, name: $0.name, device: $0.device) }
            guard let index = LeasePin.listedIndex(of: entry, in: listings) else { return done }
            let service = services[index]
            done.after = LANReading.leaseService(service, store: store, timeout: limit() ?? 2)
            done.afterRead = true
            let step = LeasePin.dnsStep(plan, after: done.after)
            done.dhcpBack = step.dhcpBack
            if let dns = step.dns, run(NetworkSetupParse.dnsArguments(setting: dns, service: entry.service)) {
                done.after = LANReading.leaseService(service, store: store, timeout: limit() ?? 2)
            }
        case .keep, .wait:
            break
        }
        return done
    }

    /// On the core queue: the record, the memory, the status, one log line when it changed, and
    /// the next look when one is due before the next reading.
    func finishLeasePin(_ done: LeasePinDone) {
        dispatchPrecondition(condition: .onQueue(core))
        let look = done.look
        var line = "lease-pin: \(look.decision)"
        switch look.decision {
        case .pin:
            LeasePin.notePin(&leasePinMemory, written: done.written, now: now)
            if !done.written { line += " failed" }
        case .renew:
            if !done.written { line += " failed" }
        case .keep(let entry):
            // The router's hardware address, learnt once it answered after the pin.
            if let current = record.originals.leasePin, current.service == entry.service, current.phase == .pinned,
               current.routerKey == nil {
                record.originals.leasePin?.routerKey = entry.routerKey
                saveRecord()
            }
        case .restore:
            if let entry = look.input.entry, let plan = look.restore {
                // Handed back only once DHCP is back: otherwise the DNS fix keeps the pin's DNS as
                // its original, which works on the service still set up by hand.
                if let back = plan.handBack, done.dhcpBack, record.originals.dnsServers[entry.followKey] != nil {
                    record.originals.dnsServers[entry.followKey]?.original = back
                }
                // The DNS-fix entry the pin handed its DNS over to (under the service's old name
                // after a rename) still holding it as its original: the record stays, to hand the
                // DNS from before the pin back. Only that entry; looked at after this pass's
                // hand-back above.
                let followHolds = LeasePin.followHoldsOurs(entry: entry, follow: leasePinFollow(service: entry.followKey))
                if done.afterRead, LeasePin.settled(entry: entry, after: done.after, handedBack: plan.handBack != nil && done.dhcpBack,
                                                    followHoldsOurs: followHolds) {
                    record.originals.leasePin = nil
                } else {
                    line += " kept"
                }
                if plan.dnsUnread { line += " dnsUnread" }
                if plan.conflicts > 0 { line += " changedSince=\(plan.conflicts)" }
                saveRecord()
            } else if look.input.entry != nil {
                line += " kept"
            }
        case .wait:
            break
        }
        let status = LeasePin.status(look.decision, wanted: fixState.isWanted(.localNetworkDetailsHidden), memory: leasePinMemory)
        if fixState.status[.localNetworkDetailsHidden] != status {
            fixState.status[.localNetworkDetailsHidden] = status
            saveFixes()
        }
        if line != lastLeasePinLine {
            log.write(line)
            lastLeasePinLine = line
        }
        let delay: Double?
        switch look.decision {
        case .pin, .renew, .wait(.verifying), .wait(.renewing), .wait(.routerAway): delay = 2
        case .wait(.inEffect), .keep:
            let due = (record.originals.leasePin?.renewAt ?? now + 60) - now
            delay = due < 10 ? max(0.5, due) : nil
        default: delay = nil
        }
        leasePinDue?.cancel()
        leasePinDue = nil
        guard let after = delay, !look.input.stopping else { return }
        let item = DispatchWorkItem { [weak self] in self?.considerLeasePin("a look that was due") }
        leasePinDue = item
        core.asyncAfter(deadline: .now() + after, execute: item)
    }

    /// At the stop, on the core queue, before the system DNS fix's: the service goes back to DHCP
    /// (a pin left behind by a helper that is gone would outlive its lease), within
    /// `LeasePin.stopBudget`. What the time does not allow stays on record for the next start.
    func restoreLeasePinOnStop() {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        leaseWriteGate.close()
        guard let entry = record.originals.leasePin else { return }
        let deadline = Date().addingTimeInterval(LeasePin.stopBudget)
        let locked = leaseWriteLock.lock(before: Date().addingTimeInterval(1.5))
        defer { if locked { leaseWriteLock.unlock() } }
        let reading = LANReading.leasePin(entry: entry, verifying: false, timeout: 2)
        guard let look = decideLeasePin(reading, stopping: true) else { return }
        let done = writeLeasePin(look, deadline: deadline, locked: locked)
        finishLeasePin(done)
    }

    /// For the restore of everything (`restoreAll`), on the fixes queue, after the fixes were set
    /// to none wanted: the pin and the block taken back. Returns the kinds not back.
    func restoreLocalNetwork() -> [String] {
        var left: [String] = []
        let entry: LeasePinEntry? = core.sync { record.originals.leasePin }
        if entry != nil, let done = leasePinPass(entry: entry, verifying: false, stopping: false, deadline: nil) {
            core.sync { finishLeasePin(done) }
        }
        routerBlockPass(probe: false, signature: nil)
        core.sync {
            if record.originals.leasePin != nil { left.append("the kept DHCP lease") }
            if record.originals.routerBlock != nil { left.append("the router-query block") }
        }
        return left
    }
}
