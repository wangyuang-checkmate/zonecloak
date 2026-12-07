import XCTest
@testable import ZCCore

/// The fake-IP probe asked of a DNS server on this Mac directly: the question's bytes and the
/// reading of the answer.
final class DNSWireTests: XCTestCase {

    private let probed = "0011223344556677.8899aabb.qwertyuiop"

    /// A reply to `query` with these A records (and optionally other records before them).
    private func reply(to query: [UInt8], addresses: [[UInt8]], code: UInt8 = 0, extra: [UInt8] = [], extraCount: Int = 0,
                       flags: UInt8 = 0x81) -> [UInt8] {
        var out = Array(query[0..<2]) + [flags, 0x80 | code, 0, 1, 0, UInt8(addresses.count + extraCount), 0, 0, 0, 0]
        out += query[12...]
        out += extra
        for address in addresses {
            out += [0xC0, 0x0C, 0, 1, 0, 1, 0, 0, 0, 0, 0, 4] + address
        }
        return out
    }

    func testTheQuestionIsOneAQueryWithRecursionDesired() throws {
        let query = try XCTUnwrap(DNSWire.query(name: "ab.cde", id: 0xBEEF))
        XCTAssertEqual(query, [0xBE, 0xEF, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0,
                               2, 97, 98, 3, 99, 100, 101, 0, 0, 1, 0, 1])
        // The probe's own names can be asked.
        let random = (0..<DNSProbe.randomBytes).map { UInt8($0 * 7 % 256) }
        XCTAssertNotNil(DNSWire.query(name: try XCTUnwrap(DNSProbe.name(random: random)), id: 1))
        // What cannot be a question is not asked.
        XCTAssertNil(DNSWire.query(name: "", id: 1))
        XCTAssertNil(DNSWire.query(name: "a..b", id: 1))
        XCTAssertNil(DNSWire.query(name: "a.", id: 1))
        XCTAssertNil(DNSWire.query(name: String(repeating: "x", count: 64) + ".y", id: 1))
        XCTAssertNil(DNSWire.query(name: Array(repeating: String(repeating: "x", count: 50), count: 6).joined(separator: "."), id: 1))
    }

    func testAnAnswerWithAFakeAddressIsFakeIP() throws {
        let query = try XCTUnwrap(DNSWire.query(name: probed, id: 7))
        let fake = DNSWire.outcome(reply: reply(to: query, addresses: [[198, 18, 0, 9]]), id: 7)
        XCTAssertEqual(fake, .addresses(["198.18.0.9"]))
        XCTAssertEqual(DNSProbe.fakeIP(fake), true)
        let real = DNSWire.outcome(reply: reply(to: query, addresses: [[203, 0, 113, 9], [203, 0, 113, 10]]), id: 7)
        XCTAssertEqual(real, .addresses(["203.0.113.9", "203.0.113.10"]))
        XCTAssertEqual(DNSProbe.fakeIP(real), false)
    }

    /// A server that resolves for real knows no such name: not fake-IP, whichever way it says so.
    func testNoSuchNameAndNoAddressAreNotFound() throws {
        let query = try XCTUnwrap(DNSWire.query(name: probed, id: 7))
        XCTAssertEqual(DNSWire.outcome(reply: reply(to: query, addresses: [], code: 3), id: 7), .notFound)
        XCTAssertEqual(DNSWire.outcome(reply: reply(to: query, addresses: []), id: 7), .notFound)
        // Another kind of record only (a CNAME, with its name spelled out): no address.
        let cname: [UInt8] = [1, 97, 0, 0, 5, 0, 1, 0, 0, 0, 0, 0, 3, 1, 98, 0]
        XCTAssertEqual(DNSWire.outcome(reply: reply(to: query, addresses: [], extra: cname, extraCount: 1), id: 7), .notFound)
        // The address after it is read.
        XCTAssertEqual(DNSWire.outcome(reply: reply(to: query, addresses: [[198, 19, 255, 1]], extra: cname, extraCount: 1), id: 7),
                       .addresses(["198.19.255.1"]))
        XCTAssertEqual(DNSProbe.fakeIP(.notFound), false)
    }

    /// What is no answer to this question says nothing: the probe's word stays "not known".
    func testWhatIsNoAnswerToTheQuestionFails() throws {
        let query = try XCTUnwrap(DNSWire.query(name: probed, id: 7))
        let good = reply(to: query, addresses: [[198, 18, 0, 9]])
        XCTAssertEqual(DNSWire.outcome(reply: good, id: 8), .failed, "another question's id")
        XCTAssertEqual(DNSWire.outcome(reply: query, id: 7), .failed, "the question itself, no response")
        XCTAssertEqual(DNSWire.outcome(reply: reply(to: query, addresses: [], code: 2), id: 7), .failed, "the server failed")
        XCTAssertEqual(DNSWire.outcome(reply: reply(to: query, addresses: [], code: 5), id: 7), .failed, "refused")
        XCTAssertEqual(DNSWire.outcome(reply: reply(to: query, addresses: [[198, 18, 0, 9]], flags: 0x83), id: 7), .failed, "cut off")
        XCTAssertEqual(DNSWire.outcome(reply: [], id: 7), .failed)
        XCTAssertEqual(DNSWire.outcome(reply: Array(good[0..<11]), id: 7), .failed)
        // Cut anywhere, it never reads past the end and never invents an address.
        for length in 12..<good.count {
            let cut = DNSWire.outcome(reply: Array(good[0..<length]), id: 7)
            XCTAssertEqual(cut, .failed, "cut at \(length)")
        }
        // A record whose data runs past the end, and a name that never ends.
        var long = good
        long[long.count - 5] = 200
        XCTAssertEqual(DNSWire.outcome(reply: long, id: 7), .failed)
        XCTAssertEqual(DNSWire.outcome(reply: Array(query[0..<2]) + [0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0, 63], id: 7), .failed)
        XCTAssertEqual(DNSProbe.fakeIP(.failed), nil)
    }

    /// Every DNS server on this Mac has to answer with a fake address; one that answers for real
    /// is enough for "not fake-IP" (the resolver may ask any of them).
    func testTheWordOfSeveralServers() {
        XCTAssertEqual(DNSWire.fakeIP(perServer: [true]), true)
        XCTAssertEqual(DNSWire.fakeIP(perServer: [true, true]), true)
        XCTAssertEqual(DNSWire.fakeIP(perServer: [true, false]), false)
        XCTAssertEqual(DNSWire.fakeIP(perServer: [nil, false]), false)
        XCTAssertNil(DNSWire.fakeIP(perServer: [true, nil]))
        XCTAssertNil(DNSWire.fakeIP(perServer: [nil]))
        XCTAssertNil(DNSWire.fakeIP(perServer: []))
    }

    /// A DNS server on this Mac is asked itself, never through the system resolver (which answers
    /// from the servers of before right after a change); without one, the resolver is asked.
    func testTheProbeAsksTheDNSServersOnThisMacThemselves() {
        var asked: [String] = []
        var lookedUp = 0
        func word(_ servers: [String], _ answers: [String: DNSProbe.Outcome], resolver: DNSProbe.Outcome = .addresses(["198.18.0.3"])) -> Bool? {
            asked = []
            lookedUp = 0
            return DNSProbe.word(servers: servers, lookup: { lookedUp += 1; return resolver },
                                 ask: { asked.append($0); return answers[$0] ?? .failed })
        }
        let fake = DNSProbe.Outcome.addresses(["198.18.0.9"])
        let real = DNSProbe.Outcome.addresses(["203.0.113.9"])
        // The resolver would still say fake-IP (the servers of before): the server itself says no.
        XCTAssertEqual(word(["127.0.0.2"], ["127.0.0.2": real]), false)
        XCTAssertEqual(asked, ["127.0.0.2"])
        XCTAssertEqual(lookedUp, 0)
        XCTAssertEqual(word(["127.0.0.1"], ["127.0.0.1": fake]), true)
        XCTAssertEqual(word(["127.0.0.1"], ["127.0.0.1": .notFound]), false)
        XCTAssertNil(word(["127.0.0.1"], [:]), "no answer: not known")
        // Each of several, and all of them fake.
        XCTAssertEqual(word(["127.0.0.1", "::1"], ["127.0.0.1": fake, "::1": fake]), true)
        XCTAssertEqual(asked, ["127.0.0.1", "::1"])
        XCTAssertEqual(word(["127.0.0.1", "::1"], ["127.0.0.1": fake, "::1": real]), false)
        XCTAssertNil(word(["127.0.0.1", "::1"], ["127.0.0.1": fake]))
        // Others beside it are judged by their route: only the one on this Mac is asked.
        XCTAssertEqual(word(["192.168.1.1", "127.0.0.1"], ["127.0.0.1": fake]), true)
        XCTAssertEqual(asked, ["127.0.0.1"])
        XCTAssertEqual(lookedUp, 0)
        // None on this Mac: the system resolver, as before.
        XCTAssertEqual(word(["198.18.0.2"], [:]), true)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(lookedUp, 1)
        XCTAssertEqual(word([], [:], resolver: .notFound), false)
        XCTAssertNil(word(["8.8.8.8"], [:], resolver: .failed))
        // The reading binds the word to the servers it was asked under.
        let reading = DNSProbe.reading(word: false, serversBefore: ["127.0.0.2"], serversAfter: ["127.0.0.2"])
        XCTAssertEqual(reading.fakeIP, false)
        XCTAssertEqual(reading.servers, DNSProbe.digest(servers: ["127.0.0.2"]))
        XCTAssertEqual(DNSProbe.reading(word: true, serversBefore: ["127.0.0.2"], serversAfter: ["127.0.0.1"]), .unknown)
    }

    func testOnlyTheDNSServersOnThisMacAreAskedDirectly() {
        XCTAssertEqual(DNSWire.loopbackServers(["127.0.0.1"]), ["127.0.0.1"])
        XCTAssertEqual(DNSWire.loopbackServers(["198.18.0.2", "127.0.0.2", "::1", "127.0.0.2", "192.168.1.1", "::1%lo0"]), ["127.0.0.2", "::1"])
        XCTAssertEqual(DNSWire.loopbackServers(["198.18.0.2", "8.8.8.8"]), [])
        XCTAssertEqual(DNSWire.loopbackServers([]), [])
    }
}
