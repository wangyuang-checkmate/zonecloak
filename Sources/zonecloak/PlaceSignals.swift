import CoreWLAN
import Darwin
import Foundation
import IOKit
import SystemConfiguration
import ZCCore
import ZCMac

// What any app on this Mac can read of where it is (0.4.4, the Leak Test's "Where Your Mac Really
// Is"): the Wi‑Fi radio's country code, the region the Mac was made for, whether the router's
// hardware address is in the ARP table, whether the network's DHCP server handed out DNS details,
// and how many Wi‑Fi networks are saved. Read by the agent, as the user, exactly as any other app
// reads them; never by the helper (root reads more than an app can). 0.4.5 no longer reads the
// App Store's country. The readings are kept in memory only, and `EnvironmentCheck` turns them into
// conclusions; no value is logged, written or shown. A reading that fails is nil: its line is
// left out.
//
// The calls are the ones the 0.4.4 spike ran on macOS 15, 26 and 27 (ci/spike/Signals.swift,
// docs/DESIGN.md §15): region-info, the ARP table and the DHCP options were read
// there by a plain and by a sandboxed app; the runners have no Wi‑Fi, so the Wi‑Fi readings are
// [需核实] on a Mac with Wi‑Fi.
enum PlaceSignals {
    /// Fills the place readings into facts read by `EnvironmentProbe.collect()`. Blocking (it runs
    /// a system tool): call it off the main thread.
    static func add(to facts: EnvironmentFacts) -> EnvironmentFacts {
        var facts = facts
        let wifi = wifiReadings()
        facts.wifiCountryCode = wifi.country
        facts.savedWiFiNetworks = wifi.saved
        facts.savedWiFiNamesReadable = wifi.namesReadable
        facts.deviceRegion = deviceRegion()
        facts.estimatedCountry = estimatedCountry()
        let physical = physicalServices()
        facts.routerMACReadable = routerReadable(physical)
        facts.dhcpNamesISP = dhcpNamesServers(physical)
        // 0.4.5 (workstream B): what DHCP handed out, judged (router only, or more); the DNS of a
        // service set up by hand (the helper's kept lease) when it is the network's; and whether
        // the Wi‑Fi in use goes by its real hardware address. Conclusions only, as above.
        facts.dhcpExposure = dhcpExposure(physical)
        facts.pinnedDNSFromNetwork = manualServiceUsesNetworkDNS(physical)
        facts.wifiHardwareAddress = wifiUsesHardwareAddress()
        // 0.4.6: whether Wi‑Fi is on (the captive probe's line; nil without a Wi‑Fi interface),
        // then what any app reads of names, printers, trust settings and the browsers
        // (`EnvironmentProbe046`), all conclusions as above.
        facts.wifiOn = CWWiFiClient.shared().interface().map { $0.powerOn() }
        return EnvironmentProbe046.add(to: facts)
    }

    // MARK: Wi‑Fi

    /// The radio's country code (802.11d, from the networks nearby) and the number of saved
    /// networks. No Wi‑Fi interface: nil and nil (the line is left out: a Mac with no Wi‑Fi is
    /// not one whose Wi‑Fi is off). The radio off: "" ("Wi‑Fi is off"). A code macOS keeps from
    /// apps (without Location Services' permission on recent systems [需核实]) is nil.
    ///
    /// 0.4.5: and how many of the saved networks' names an app can read: the profiles whose SSID
    /// CoreWLAN gives, or networksetup's preferred list as the user runs it, whichever names more.
    /// Counted only: no name is kept.
    static func wifiReadings() -> (country: String?, saved: Int?, namesReadable: Int?) {
        guard let interface = CWWiFiClient.shared().interface() else { return (nil, nil, nil) }
        let profiles = interface.configuration().map { $0.networkProfiles.array.compactMap { ($0 as? CWNetworkProfile)?.ssid } }
        let saved = interface.configuration().map { $0.networkProfiles.count }
        let listed = interface.interfaceName.flatMap { preferredNamesCount(device: $0) }
        let readable: Int? = [profiles?.count, listed].compactMap { $0 }.max()
        guard interface.powerOn() else { return ("", saved, readable) }
        let code = interface.countryCode()?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return (code.flatMap { $0.isEmpty ? nil : $0 }, saved, readable)
    }

    /// How many names `networksetup -listpreferredwirelessnetworks <device>` prints to the user
    /// [unverified: whether recent systems keep them from apps]; nil when it did not answer.
    static func preferredNamesCount(device: String) -> Int? {
        guard SavedWiFi.isInterface(device) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        process.arguments = ["-listpreferredwirelessnetworks", device]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let ended = DispatchSemaphore(value: 0)
        var data = Data()
        DispatchQueue.global(qos: .utility).async {
            data = output.fileHandleForReading.readDataToEndOfFile()
            ended.signal()
        }
        if ended.wait(timeout: .now() + 10) == .timedOut {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return SavedWiFi.parsePreferred(String(decoding: data, as: UTF8.self)).count
    }

    // MARK: The region the Mac was made for

    /// The I/O registry's region-info ("LL/A"), a NUL-padded string. Nil when it is not there.
    /// The country countryd keeps for where the Mac is, as any app reads it (0.4.5 spike P6: the
    /// cache is 0444). `nil` when it cannot be read or names none (`EnvironmentCheck.estimatedCountry`).
    static func estimatedCountry() -> String? {
        let url = URL(fileURLWithPath: "/private/var/db/com.apple.countryd/countryCodeCache.plist")
        guard let data = try? Data(contentsOf: url), data.count <= 1 << 20,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return nil }
        return EnvironmentCheck.estimatedCountry(cache: plist)
    }

    static func deviceRegion() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "region-info" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue(), let data = value as? Data else { return nil }
        let text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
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

    // MARK: 0.4.5: what DHCP hands out, the kept lease's DNS, the Wi‑Fi address

    /// What the physical networks' DHCP handed out, judged (`LocalNetwork.exposure`): only the
    /// router and nothing that names a place, or more. Nil when no physical service has a DHCP
    /// entry (none up, or all set up by hand), or the store cannot be read.
    static func dhcpExposure(_ physical: [(id: String, router: String?)]?) -> DHCPExposure? {
        guard let physical = physical, let store = dynamicStore() else { return nil }
        var found: [DHCPExposure] = []
        for service in physical {
            guard let dhcp = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service.id)/DHCP" as CFString) as? [String: Any] else { continue }
            let option6 = (dhcp["Option_6"] as? Data).map { [UInt8]($0) }
            let option15 = (dhcp["Option_15"] as? Data).map { [UInt8]($0) }
            found.append(LocalNetwork.exposure(option6: option6, option15: option15))
        }
        return LocalNetwork.worst(found)
    }

    /// Whether a physical service with no DHCP entry (set up by hand: the helper's kept lease, or
    /// the user's) names DNS servers other than its router and the resolvers in use: servers any
    /// app can read that came from the network, the ISP's. Nil when there is no such service.
    /// `EnvironmentCheck.addHelper` keeps it only while the helper says the lease is kept.
    /// [unverified: State:/Network/Service/<id>/DNS of a service whose DNS was set with networksetup]
    static func manualServiceUsesNetworkDNS(_ physical: [(id: String, router: String?)]?) -> Bool? {
        guard let physical = physical, let store = dynamicStore() else { return nil }
        let global = (SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any])?["ServerAddresses"] as? [String] ?? []
        var answer: Bool?
        for service in physical {
            guard SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service.id)/DHCP" as CFString) == nil else { continue }
            let state = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service.id)/DNS" as CFString) as? [String: Any]
            let setup = SCDynamicStoreCopyValue(store, "Setup:/Network/Service/\(service.id)/DNS" as CFString) as? [String: Any]
            let servers = (state?["ServerAddresses"] as? [String]) ?? (setup?["ServerAddresses"] as? [String]) ?? []
            let known = Set(global + [service.router].compactMap { $0 })
            let other = servers.contains { !known.contains($0) }
            answer = (answer ?? false) || other
        }
        return answer
    }

    /// Whether the Wi‑Fi interface, while its link is up, uses the hardware address it was made
    /// with: its link-layer address now (getifaddrs, what ifconfig shows as "ether") against the
    /// controller's built-in one (the I/O registry's IOMACAddress). Nil with no Wi‑Fi, its link
    /// down, or either not readable. [unverified: the runners have no Wi‑Fi; whether IOMACAddress
    /// stays the built-in address while a private Wi‑Fi address is in use]
    static func wifiUsesHardwareAddress() -> Bool? {
        guard let name = CWWiFiClient.shared().interface()?.interfaceName, !name.isEmpty, let store = dynamicStore(),
              let link = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(name)/Link" as CFString) as? [String: Any],
              link["Active"] as? Bool == true else { return nil }
        return LocalNetwork.usesHardwareAddress(current: currentLinkAddress(name), hardware: builtInAddress(name))
    }

    /// The interface's link-layer address now, as "aa:bb:cc:dd:ee:ff"; nil when not found.
    static func currentLinkAddress(_ name: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  String(cString: entry.pointee.ifa_name) == name else { continue }
            let bytes: [UInt8]? = address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { link in
                let nameLength = Int(link.pointee.sdl_nlen), length = Int(link.pointee.sdl_alen)
                guard length == 6 else { return nil }
                return withUnsafeBytes(of: link.pointee.sdl_data) { raw in
                    guard nameLength + 6 <= raw.count else { return nil }
                    return Array(raw[nameLength..<nameLength + 6])
                }
            }
            if let bytes = bytes { return bytes.map { String(format: "%02x", $0) }.joined(separator: ":") }
        }
        return nil
    }

    /// The built-in address of the interface's controller (IOMACAddress), as "aa:bb:…"; nil when
    /// the registry does not have it.
    static func builtInAddress(_ name: String) -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parent) }
        guard let value = IORegistryEntryCreateCFProperty(parent, "IOMACAddress" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let data = value as? Data, data.count == 6 else { return nil }
        return data.map { String(format: "%02x", $0) }.joined(separator: ":")
    }
}
