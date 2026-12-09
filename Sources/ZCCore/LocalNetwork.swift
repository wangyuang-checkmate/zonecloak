import Foundation

// What the local network hands out, judged (0.4.5, workstream B). The DHCP options any app reads
// (`State:/Network/Service/<id>/DHCP`, the bytes of option 6 and option 15) are judged here and
// forgotten: the judgement goes into the facts, never an address or a domain.

/// How much what the local network handed out says about where it is.
public enum DHCPExposure: String, Equatable, Sendable {
    /// Nothing for DNS, or only private, loopback or link-local addresses, and no domain or a
    /// generic home one ("lan", "home.arpa"): only the router's own address.
    case routerOnly
    /// A public DNS server address, or a domain other than a generic home one: it can name the
    /// provider, and with it a rough place.
    case details
}

public enum LocalNetwork {
    /// The domains a home router hands out that name no provider.
    public static let genericDomains: Set<String> = ["lan", "home", "local", "localdomain", "home.arpa", "internal"]

    /// The IPv4 addresses of option 6 (four bytes each). `nil` when the length is not a multiple of four.
    public static func addresses(option6 bytes: [UInt8]) -> [[UInt8]]? {
        guard bytes.count % 4 == 0 else { return nil }
        return stride(from: 0, to: bytes.count, by: 4).map { Array(bytes[$0..<$0 + 4]) }
    }

    /// Whether an IPv4 address is one no provider is named by: private (RFC 1918), loopback,
    /// link-local, carrier-grade NAT shared space (RFC 6598) or unspecified.
    public static func isLocal(_ address: [UInt8]) -> Bool {
        guard address.count == 4 else { return false }
        let (a, b) = (address[0], address[1])
        return a == 10 || a == 127 || a == 0 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
            || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
    }

    /// The domain of option 15: text up to the first NUL, trimmed, lowercased, without a final dot.
    public static func domain(option15 bytes: [UInt8]) -> String {
        let text = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.hasSuffix(".") ? String(text.dropLast()) : text
    }

    /// Whether a domain names no provider: none, or a generic home one.
    public static func isGenericDomain(_ domain: String) -> Bool {
        domain.isEmpty || genericDomains.contains(domain)
    }

    /// The judgement of what a network handed out. `option6`/`option15` are the options' bytes,
    /// `nil` when the network did not hand that option out. An option 6 that cannot be read is
    /// judged as details: it cannot be shown to be only the router.
    public static func exposure(option6: [UInt8]?, option15: [UInt8]?) -> DHCPExposure {
        if let bytes = option6 {
            guard let list = addresses(option6: bytes), list.allSatisfy(isLocal) else { return .details }
        }
        if let bytes = option15, !isGenericDomain(domain(option15: bytes)) { return .details }
        return .routerOnly
    }

    /// The worse of the networks' judgements (several physical services up at once).
    public static func worst(_ found: [DHCPExposure]) -> DHCPExposure? {
        found.isEmpty ? nil : (found.contains(.details) ? .details : .routerOnly)
    }

    /// Whether a Wi‑Fi interface uses its hardware address: the address it uses now (`ifconfig`'s
    /// "ether") is the one it was made with (`networksetup -getmacaddress`). Compared ignoring
    /// case and leading zeros of each part; `nil` when either cannot be read as one.
    public static func usesHardwareAddress(current: String?, hardware: String?) -> Bool? {
        guard let now = current.flatMap(macBytes), let made = hardware.flatMap(macBytes) else { return nil }
        return now == made
    }

    /// "a4:83:e7:1:2:3" → six bytes; `nil` otherwise. Also the address in `networksetup
    /// -getmacaddress`'s "Ethernet Address: … (Device: en0)" line.
    public static func macBytes(_ text: String) -> [UInt8]? {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
        for word in words {
            let parts = word.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 6 else { continue }
            let bytes = parts.compactMap { $0.count <= 2 && !$0.isEmpty ? UInt8($0, radix: 16) : nil }
            if bytes.count == 6 { return bytes }
        }
        return nil
    }
}
