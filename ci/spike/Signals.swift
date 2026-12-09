import AppKit
import CoreLocation
import CoreWLAN
import IOKit
import StoreKit
import SystemConfiguration

// ZCSignals (experiment L1, ci/spike/l1.sh): what an ordinary app can read on this Mac that tells
// where the Mac really is, besides the time zone ZoneCloak already sets. Built on the runner twice
// with `xcrun swiftc`, plain and signed with the App Sandbox entitlement, and started through
// LaunchServices, like ZCTraces (E5):
//
//   open -n -g ZCSignals.app --args --out FILE
//
// One JSON object goes to FILE (a sandboxed copy falls back to <container>/tmp/<file name>). Each
// row says whether the thing could be read, and how (needs authorization, refused, empty). What is
// published is reduced on purpose: counts, booleans, and two-letter codes of the runner (a hosted
// machine in a data centre). Never an address, a network name, a MAC or a coordinate.

var report: [String: Any] = [:]
let started = Date()

func row(_ name: String, _ fields: [String: Any]) { report[name] = fields }

func run(_ path: String, _ arguments: [String], limit: TimeInterval = 10) -> (status: Int32, out: String, error: String?) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return (-1, "", "\(error)") }
    let deadline = Date().addingTimeInterval(limit)
    while process.isRunning && Date() < deadline { usleep(50_000) }
    if process.isRunning { process.terminate(); return (-2, "", "timed out") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self), nil)
}

func twoLetters(_ text: String?) -> String? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    let upper = text.uppercased()
    return upper.count <= 3 && upper.allSatisfy({ $0.isLetter }) ? upper : "?shape:\(upper.count)"
}

// 1. Location Services, as this process sees it (reading the status never asks the user).
do {
    let manager = CLLocationManager()
    row("location", ["servicesEnabled": CLLocationManager.locationServicesEnabled(),
                     "authorization": manager.authorizationStatus.rawValue])
}

// 2. Wi-Fi: the radio's country code (802.11d, from nearby beacons) and whether names can be read.
do {
    let client = CWWiFiClient.shared()
    let names = CWWiFiClient.interfaceNames() ?? []
    if let interface = client.interface() {
        row("wifi", ["interfaces": names.count, "powerOn": interface.powerOn(),
                     "countryCode": twoLetters(interface.countryCode()) as Any,
                     "ssidReadable": interface.ssid() != nil, "bssidReadable": interface.bssid() != nil,
                     "profiles": interface.configuration()?.networkProfiles.count as Any])
    } else {
        row("wifi", ["interfaces": names.count, "noInterface": true])
    }
}

// 3. The region the Mac was made for (e.g. "LL/A"), in the I/O registry.
do {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    var fields: [String: Any] = ["service": service != 0]
    if service != 0 {
        for key in ["region-info", "model-number", "target-sub-type"] {
            let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            if let data = value as? Data {
                let text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
                // Only the region is published: "XX/A" shapes; the model number identifies the machine.
                fields[key] = key == "region-info" ? text : "present:\(text.count)"
            } else {
                fields[key] = value == nil ? "absent" : "type:\(CFGetTypeID(value!))"
            }
        }
        IOObjectRelease(service)
    }
    row("deviceRegion", fields)
}

// 4. The App Store storefront of the signed-in account (StoreKit 1 and 2).
do {
    row("storefrontLegacy", ["countryCode": twoLetters(SKPaymentQueue.default().storefront?.countryCode) as Any])
    let done = DispatchSemaphore(value: 0)
    var code: String?
    Task.detached {
        code = await Storefront.current?.countryCode
        done.signal()
    }
    let answered = done.wait(timeout: .now() + 12) == .success
    row("storefront", ["answered": answered, "countryCode": twoLetters(code) as Any])
}

// 5. The default router and what the network's DHCP server said (SystemConfiguration).
var routerAddress: String?
do {
    var fields: [String: Any] = [:]
    if let store = SCDynamicStoreCreate(nil, "ZCSignals" as CFString, nil, nil) {
        let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        fields["globalIPv4"] = global != nil
        routerAddress = global?["Router"] as? String
        fields["routerReadable"] = routerAddress != nil
        if let service = global?["PrimaryService"] as? String {
            let dhcp = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service)/DHCP" as CFString) as? [String: Any]
            fields["dhcpReadable"] = dhcp != nil
            fields["dhcpKeys"] = dhcp?.count ?? 0
            // Option 6 (DNS servers) and 15 (domain name), as present or not.
            fields["dhcpDNS"] = dhcp?["Option_6"] != nil
            fields["dhcpDomain"] = dhcp?["Option_15"] != nil
        }
        let dns = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        fields["dnsServers"] = (dns?["ServerAddresses"] as? [String])?.count ?? 0
        fields["dnsDomain"] = dns?["DomainName"] != nil
    } else {
        fields["store"] = false
    }
    row("systemConfiguration", fields)
}

// 6. The ARP table: MAC addresses of hosts on the local network, the router's among them.
do {
    var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
    var size = 0
    var fields: [String: Any] = [:]
    if sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) != 0 {
        fields["error"] = String(cString: strerror(errno))
    } else {
        var buffer = [UInt8](repeating: 0, count: max(size, 1))
        if sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) != 0 {
            fields["error"] = String(cString: strerror(errno))
        } else {
            var offset = 0
            var withMAC = 0
            var routerHasMAC = false
            let header = MemoryLayout<rt_msghdr>.size
            func roundUp(_ length: Int) -> Int { length > 0 ? 1 + ((length - 1) | 3) : 4 }
            while offset + header <= size {
                let length = Int(buffer[offset]) | Int(buffer[offset + 1]) << 8
                guard length > 0, offset + length <= size else { break }
                var at = offset + header
                var destination: String?
                if at + 8 <= offset + length, buffer[at + 1] == UInt8(AF_INET) {
                    destination = "\(buffer[at + 4]).\(buffer[at + 5]).\(buffer[at + 6]).\(buffer[at + 7])"
                }
                at += roundUp(Int(buffer[at]))
                if at + 8 <= offset + length, buffer[at + 1] == UInt8(AF_LINK) {
                    let nameLength = Int(buffer[at + 5]), addressLength = Int(buffer[at + 6])
                    let start = at + 8 + nameLength
                    if addressLength == 6, start + 6 <= offset + length, buffer[start..<start + 6].contains(where: { $0 != 0 }) {
                        withMAC += 1
                        if destination != nil, destination == routerAddress { routerHasMAC = true }
                    }
                }
                offset += length
            }
            fields["entriesWithMAC"] = withMAC
            fields["routerMACReadable"] = routerHasMAC
        }
    }
    row("arp", fields)
}

// 7. What command-line tools hand an app (each may be refused in the sandbox).
do {
    let wifiDevice: String = {
        let ports = run("/usr/sbin/networksetup", ["-listallhardwareports"]).out
        var last = ""
        for line in ports.split(separator: "\n") {
            if line.hasPrefix("Hardware Port:") { last = String(line) }
            if line.hasPrefix("Device:"), last.contains("Wi-Fi") || last.contains("AirPort") {
                return line.replacingOccurrences(of: "Device:", with: "").trimmingCharacters(in: .whitespaces)
            }
        }
        return ""
    }()
    var fields: [String: Any] = ["wifiDevice": !wifiDevice.isEmpty]
    if !wifiDevice.isEmpty {
        let preferred = run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", wifiDevice])
        fields["preferredStatus"] = preferred.status
        fields["preferredCount"] = max(0, preferred.out.split(separator: "\n").count - 1)
        fields["preferredError"] = preferred.error as Any
    }
    let primary = (SCDynamicStoreCopyValue(SCDynamicStoreCreate(nil, "ZCSignals" as CFString, nil, nil)!,
                                          "State:/Network/Global/IPv4" as CFString) as? [String: Any])?["PrimaryInterface"] as? String
    if let primary = primary {
        let packet = run("/usr/sbin/ipconfig", ["getpacket", primary])
        fields["getpacketStatus"] = packet.status
        fields["getpacketLines"] = packet.out.split(separator: "\n").count
        fields["getpacketHasDNS"] = packet.out.contains("domain_name_server")
        fields["getpacketHasDomain"] = packet.out.contains("domain_name ")
        fields["getpacketError"] = packet.error as Any
        let summary = run("/usr/sbin/ipconfig", ["getsummary", primary])
        fields["getsummaryRedacts"] = summary.out.contains("<redacted>")
    }
    let arp = run("/usr/sbin/arp", ["-an"])
    fields["arpToolStatus"] = arp.status
    fields["arpToolLines"] = arp.out.split(separator: "\n").count
    fields["knownNetworksFileReadable"] = FileManager.default.isReadableFile(atPath: "/Library/Preferences/com.apple.wifi.known-networks.plist")
    row("tools", fields)
}

// 8. The locale and languages the system hands every app (shapes only).
row("locale", ["region": twoLetters(Locale.current.region?.identifier) as Any,
               "languages": Locale.preferredLanguages.count,
               "languagesWithRegion": Locale.preferredLanguages.filter { $0.split(separator: "-").last.map { $0.count == 2 && $0.uppercased() == $0 } ?? false }.count])

// Written, then the app goes.
var out: String?
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() { if argument == "--out" { out = arguments.next() } }
report["seconds"] = Date().timeIntervalSince(started)
report["sandboxed"] = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
if let out = out, let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
    let url = URL(fileURLWithPath: out)
    if (try? data.write(to: url)) == nil {
        let fallback = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
        try? data.write(to: fallback)
    }
}
exit(0)
