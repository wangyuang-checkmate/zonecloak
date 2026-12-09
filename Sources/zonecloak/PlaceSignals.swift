import CoreWLAN
import Darwin
import Foundation
import IOKit
import StoreKit
import SystemConfiguration
import ZCCore

// What any app on this Mac can read of where it is (0.4.4, the Leak Test's "Where Your Mac Really
// Is"): the Wi‑Fi radio's country code, the region the Mac was made for, the App Store's country,
// whether the router's hardware address is in the ARP table, whether the network's DHCP server
// handed out DNS details, and how many Wi‑Fi networks are saved. Read by the agent, as the user,
// exactly as any other app reads them; never by the helper (root reads another account's App
// Store and Wi‑Fi). The readings are kept in memory only, and `EnvironmentCheck` turns them into
// conclusions; no value is logged, written or shown. A reading that fails is nil: its line is
// left out.
//
// The calls are the ones the 0.4.4 spike ran on macOS 15, 26 and 27 (ci/spike/Signals.swift,
// docs/DESIGN.md §15): region-info, the storefront, the ARP table and the DHCP options were read
// there by a plain and by a sandboxed app; the runners have no Wi‑Fi, so the Wi‑Fi readings are
// [需核实] on a Mac with Wi‑Fi.
enum PlaceSignals {
    /// Fills the place readings into facts read by `EnvironmentProbe.collect()`. Blocking (the
    /// storefront is waited for, at most `storefrontLimit`): call it off the main thread.
    static func add(to facts: EnvironmentFacts) -> EnvironmentFacts {
        var facts = facts
        let wifi = wifiReadings()
        facts.wifiCountryCode = wifi.country
        facts.savedWiFiNetworks = wifi.saved
        facts.deviceRegion = deviceRegion()
        facts.storefrontCountry = storefrontCountry()
        let physical = physicalServices()
        facts.routerMACReadable = routerReadable(physical)
        facts.dhcpNamesISP = dhcpNamesServers(physical)
        return facts
    }

    // MARK: Wi‑Fi

    /// The radio's country code (802.11d, from the networks nearby) and the number of saved
    /// networks. No Wi‑Fi interface: nil and nil (the line is left out: a Mac with no Wi‑Fi is
    /// not one whose Wi‑Fi is off). The radio off: "" ("Wi‑Fi is off"). A code macOS keeps from
    /// apps (without Location Services' permission on recent systems [需核实]) is nil.
    static func wifiReadings() -> (country: String?, saved: Int?) {
        guard let interface = CWWiFiClient.shared().interface() else { return (nil, nil) }
        let saved = interface.configuration().map { $0.networkProfiles.count }
        guard interface.powerOn() else { return ("", saved) }
        let code = interface.countryCode()?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return (code.flatMap { $0.isEmpty ? nil : $0 }, saved)
    }

    // MARK: The region the Mac was made for

    /// The I/O registry's region-info ("LL/A"), a NUL-padded string. Nil when it is not there.
    static func deviceRegion() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "region-info" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue(), let data = value as? Data else { return nil }
        let text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: The App Store's country

    /// How long the storefront is waited for (it answered in under a second on the runners).
    static let storefrontLimit: TimeInterval = 3

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        func set(_ text: String?) { lock.lock(); value = text; lock.unlock() }
        func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// StoreKit's storefront, three capital letters ("USA"). Nil when StoreKit has none or does
    /// not answer in time.
    static func storefrontCountry() -> String? {
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            answer.set(await Storefront.current?.countryCode)
            done.signal()
        }
        guard done.wait(timeout: .now() + storefrontLimit) == .success,
              let code = answer.get()?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              code.count == 3, code.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return code
    }

    // MARK: The router and the network's DHCP

    private static func dynamicStore() -> SCDynamicStore? {
        SCDynamicStoreCreate(nil, "ZoneCloak" as CFString, nil, nil)
    }

    /// The services on a physical interface (Wi‑Fi, Ethernet): their IDs and IPv4 routers. Not the
    /// primary service: under a VPN that makes its own service primary (a Network Extension that
    /// carries the default route), the primary service is the tunnel's, with no DHCP entry and no
    /// router in the ARP table, while the physical network's still are, for any app to read.
    /// Nil when the store cannot be read.
    static func physicalServices() -> [(id: String, router: String?)]? {
        guard let store = dynamicStore(),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] else { return nil }
        var found: [(id: String, router: String?)] = []
        for key in keys.sorted() {
            guard let ipv4 = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  EnvironmentParse.path(ofInterface: ipv4["InterfaceName"] as? String) == .physical else { continue }
            let parts = key.split(separator: "/")
            guard parts.count == 5 else { continue }
            found.append((id: String(parts[3]), router: ipv4["Router"] as? String))
        }
        return found
    }

    /// Whether a physical network's router has its hardware address in the ARP table. Nil when no
    /// physical service has a router, or the table cannot be read.
    static func routerReadable(_ physical: [(id: String, router: String?)]?) -> Bool? {
        let routers = (physical ?? []).compactMap(\.router)
        guard !routers.isEmpty else { return nil }
        var readings: [Bool] = []
        for router in routers {
            guard let reading = routerHasHardwareAddress(router) else { continue }
            if reading { return true }
            readings.append(reading)
        }
        return readings.isEmpty ? nil : false
    }

    /// Whether the ARP table has a hardware address for the router (any app can read it):
    /// sysctl NET_RT_FLAGS with RTF_LLINFO, an AF_INET destination followed by an AF_LINK
    /// address of six bytes. Nil when the table cannot be read.
    static func routerHasHardwareAddress(_ router: String) -> Bool? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0 else { return nil }
        // Room for entries added between the two calls.
        size += 512
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }
        let header = MemoryLayout<rt_msghdr>.size
        func roundUp(_ length: Int) -> Int { length > 0 ? 1 + ((length - 1) | 3) : 4 }
        var offset = 0
        while offset + header <= size {
            let length = Int(buffer[offset]) | Int(buffer[offset + 1]) << 8
            guard length > 0, offset + length <= size else { break }
            defer { offset += length }
            var at = offset + header
            guard at + 8 <= offset + length, buffer[at + 1] == UInt8(AF_INET) else { continue }
            let destination = "\(buffer[at + 4]).\(buffer[at + 5]).\(buffer[at + 6]).\(buffer[at + 7])"
            at += roundUp(Int(buffer[at]))
            guard destination == router, at + 8 <= offset + length, buffer[at + 1] == UInt8(AF_LINK) else { continue }
            let nameLength = Int(buffer[at + 5]), addressLength = Int(buffer[at + 6])
            let start = at + 8 + nameLength
            if addressLength == 6, start + 6 <= offset + length, buffer[start..<start + 6].contains(where: { $0 != 0 }) {
                return true
            }
        }
        return false
    }

    /// Whether a physical network's DHCP server handed out DNS servers (option 6) or a domain name
    /// (option 15), which any app can read. A service set up by hand has no DHCP entry: nothing
    /// from the network. Nil when no physical service is up, or the store cannot be read.
    static func dhcpNamesServers(_ physical: [(id: String, router: String?)]?) -> Bool? {
        guard let physical = physical, !physical.isEmpty, let store = dynamicStore() else { return nil }
        for service in physical {
            guard let dhcp = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service.id)/DHCP" as CFString) as? [String: Any] else { continue }
            if dhcp["Option_6"] != nil || dhcp["Option_15"] != nil { return true }
        }
        return false
    }
}
