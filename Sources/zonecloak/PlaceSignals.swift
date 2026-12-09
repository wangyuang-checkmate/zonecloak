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
        let router = routerAddress()
        facts.routerMACReadable = router.map { routerHasHardwareAddress($0) } ?? nil
        facts.dhcpNamesISP = dhcpNamesServers()
        return facts
    }

    // MARK: Wi‑Fi

    /// The radio's country code (802.11d, from the networks nearby) and the number of saved
    /// networks. No Wi‑Fi interface, or the radio off: "" and nil. A code macOS keeps from apps
    /// (without Location Services' permission on recent systems [需核实]) is nil.
    static func wifiReadings() -> (country: String?, saved: Int?) {
        guard let interface = CWWiFiClient.shared().interface() else { return ("", nil) }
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

    private static func globalIPv4(_ store: SCDynamicStore) -> [String: Any]? {
        SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
    }

    /// The default router's IPv4 address, kept only while the ARP table is read.
    static func routerAddress() -> String? {
        guard let store = dynamicStore() else { return nil }
        return globalIPv4(store)?["Router"] as? String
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

    /// Whether the network's DHCP server handed out DNS servers (option 6) or a domain name
    /// (option 15) on the primary service, which any app can read. Nil when it cannot be read.
    static func dhcpNamesServers() -> Bool? {
        guard let store = dynamicStore(), let service = globalIPv4(store)?["PrimaryService"] as? String else { return nil }
        guard let dhcp = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service)/DHCP" as CFString) as? [String: Any] else {
            // A service set up by hand has no DHCP entry: nothing from the network.
            return false
        }
        return dhcp["Option_6"] != nil || dhcp["Option_15"] != nil
    }
}
