import Foundation

// The fake-IP probe asked of a DNS server itself (0.3.1). The system resolver takes a moment to
// take up a change of the DNS servers: a lookup made through it right after the change is still
// answered by the servers of before (measured in z3 on macOS 15, 26 and 27: the probe that followed
// a switch to a server answering for real said "fake-IP", and the lock let the apps run until the
// next probe a minute later). A DNS server on this Mac is what the probe's word decides about
// (`HelperLoop.resolverIsClient`), so it is asked directly: one UDP question to its loopback
// address, which never leaves the Mac, and no cache or resolver state in between. Since 0.4.1 the
// probe never uses the system resolver at all: other servers are asked the same way, and only while
// every one of them is reached through a tunnel (`DNSProbe.word`).

/// The one question the probe asks and the reading of its answer, as bytes (RFC 1035).
public enum DNSWire {
    /// A query for the IPv4 addresses of `name`, recursion desired. `nil` for a name that cannot
    /// be asked (an empty label, one longer than 63 bytes, more than 253 in all).
    public static func query(name: String, id: UInt16) -> [UInt8]? {
        let labels = name.split(separator: ".", omittingEmptySubsequences: false).map { Array($0.utf8) }
        guard !labels.isEmpty, labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 }), name.utf8.count <= 253 else { return nil }
        var out: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF), 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in labels {
            out.append(UInt8(label.count))
            out.append(contentsOf: label)
        }
        out.append(0)
        out.append(contentsOf: [0, 1, 0, 1])   // type A, class IN
        return out
    }

    /// What a server's reply to that query says. Addresses when it holds A records; "not found"
    /// when it says there is no such name, or answers without an address; failed for anything that
    /// is no answer to this question (another id, no response, a server failure, cut off, broken).
    public static func outcome(reply: [UInt8], id: UInt16) -> DNSProbe.Outcome {
        guard reply.count >= 12, UInt16(reply[0]) << 8 | UInt16(reply[1]) == id, reply[2] & 0x80 != 0 else { return .failed }
        // Truncated: the rest would come over TCP, which the probe does not ask for.
        guard reply[2] & 0x02 == 0 else { return .failed }
        let code = reply[3] & 0x0F
        if code == 3 { return .notFound }
        guard code == 0 else { return .failed }
        let questions = Int(reply[4]) << 8 | Int(reply[5])
        let answers = Int(reply[6]) << 8 | Int(reply[7])
        var index = 12
        for _ in 0..<questions {
            guard let after = skipName(reply, at: index), after + 4 <= reply.count else { return .failed }
            index = after + 4
        }
        var addresses: [String] = []
        for _ in 0..<answers {
            guard let after = skipName(reply, at: index), after + 10 <= reply.count else { return .failed }
            let kind = Int(reply[after]) << 8 | Int(reply[after + 1])
            let klass = Int(reply[after + 2]) << 8 | Int(reply[after + 3])
            let length = Int(reply[after + 8]) << 8 | Int(reply[after + 9])
            let data = after + 10
            guard data + length <= reply.count else { return .failed }
            if kind == 1, klass == 1, length == 4 {
                addresses.append(reply[data..<data + 4].map(String.init).joined(separator: "."))
            }
            index = data + length
        }
        return addresses.isEmpty ? .notFound : .addresses(addresses)
    }

    /// The index after the name that starts at `index`: labels up to the root, or up to a pointer
    /// (two bytes, which end the name where it stands). `nil` when it runs past the end.
    static func skipName(_ bytes: [UInt8], at start: Int) -> Int? {
        var index = start
        while true {
            guard index < bytes.count else { return nil }
            let length = Int(bytes[index])
            if length == 0 { return index + 1 }
            if length & 0xC0 == 0xC0 { return index + 2 <= bytes.count ? index + 2 : nil }
            guard length & 0xC0 == 0 else { return nil }
            index += 1 + length
        }
    }

    /// The probe's word from what each DNS server on this Mac said (`DNSProbe.fakeIP` of each):
    /// fake-IP only when every one of them answered with a fake address; not fake-IP as soon as one
    /// answered for real (the resolver may ask any of them); not known otherwise, and with none.
    public static func fakeIP(perServer: [Bool?]) -> Bool? {
        guard !perServer.isEmpty else { return nil }
        if perServer.contains(false) { return false }
        return perServer.allSatisfy { $0 == true } ? true : nil
    }

    /// The DNS servers the probe asks directly: the loopback ones among the system's (a scope
    /// after "%" dropped, each once, in their order). Others are judged by their route, not by a
    /// question sent to them.
    public static func loopbackServers(_ servers: [String]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for server in servers {
            let bare = server.split(separator: "%", maxSplits: 1).first.map(String.init) ?? server
            guard EnvironmentParse.isLoopback(bare), seen.insert(bare.lowercased()).inserted else { continue }
            out.append(bare)
        }
        return out
    }
}
