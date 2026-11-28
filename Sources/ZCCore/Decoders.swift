import Foundation

// Decoders for what the IP services of the exit sync send back.
//
// Each format below was written against an answer recorded by experiment S12 on a hosted runner;
// the recorded bodies are in DecodersTests.swift. Services that only answered with an error
// there (a 403 challenge page, a 429) have no decoder.
//
// The rule for every decoder: strict about what it returns, tolerant about the rest of the body.
// An address must parse, a zone must have the shape Region/City, a network number must be a
// positive integer. Unknown fields, field order and whitespace do not matter. A body that does
// not give the answer in the recorded shape is "undecodable" (`nil`), never a best guess: the
// caller keeps the zone it had.

/// What an endpoint is asked for.
public enum EndpointRole: Equatable, Sendable {
    /// "Which address do you see me coming from?"
    case echo
    /// "Which time zone is this address in?", answered with a single zone.
    case zone
    /// The same question, answered with every zone of the address's country. Such an answer can
    /// contradict a zone but can never decide one.
    case zoneList
}

/// The shape of an endpoint's answer. The raw values are what a configuration file names.
public enum DecoderKind: String, Codable, Sendable, CaseIterable {
    /// The address and nothing else, as text. Recorded from checkip.amazonaws.com,
    /// whatismyip.akamai.com, api.ipify.org and ipv4.icanhazip.com.
    case plainAddress
    /// Lines of the form key=value, one of them "ip=". Recorded from www.cloudflare.com/cdn-cgi/trace
    /// and 1.1.1.1/cdn-cgi/trace.
    case cloudflareTrace
    /// A JSON object with the address under "ip". Recorded from api.ipify.org/?format=json.
    case jsonIP
    /// get.geojs.io: "timezone", and "asn" as an integer.
    case geojs
    /// ipinfo.io: "timezone", and "org" beginning with "AS<number> ".
    case ipinfo
    /// ipwho.is: "timezone" is an object with "id", "connection" an object with "asn"; "success" says whether the lookup worked.
    case ipwhois
    /// free.freeipapi.com: "timeZones" lists every zone of the country, "asn" is a string of digits.
    case freeipapi

    public var role: EndpointRole {
        switch self {
        case .plainAddress, .cloudflareTrace, .jsonIP: return .echo
        case .geojs, .ipinfo, .ipwhois: return .zone
        case .freeipapi: return .zoneList
        }
    }
}

/// One service's statement about the zone of an address.
public struct ZoneAnswer: Equatable, Sendable {
    /// A name of the shape Region/City. Whether this Mac knows such a zone is for the caller to check.
    public var zone: String
    /// The autonomous system number of the network the address is in, when the service gave a usable one.
    public var asn: UInt32?
    /// The address the service says it is talking about, when it says so.
    public var subject: IPAddress?

    public init(zone: String, asn: UInt32? = nil, subject: IPAddress? = nil) {
        self.zone = zone
        self.asn = asn
        self.subject = subject
    }
}

/// One service's list of the zones an address could be in.
public struct ZoneListAnswer: Equatable, Sendable {
    /// At least one name, each of the shape Region/City.
    public var zones: [String]
    public var asn: UInt32?
    public var subject: IPAddress?

    public init(zones: [String], asn: UInt32? = nil, subject: IPAddress? = nil) {
        self.zones = zones
        self.asn = asn
        self.subject = subject
    }
}

public enum Decoded: Equatable, Sendable {
    case address(IPAddress)
    case zone(ZoneAnswer)
    case zoneList(ZoneListAnswer)
}

public enum Decoders {

    /// A body longer than this is not looked at. The largest recorded answer is 1.3 kB, and the
    /// transport hands over a few kilobytes at most.
    public static let maxBodyBytes = 16 * 1024

    /// Reads `body` as an answer of the given kind. `nil` means undecodable.
    public static func decode(_ kind: DecoderKind, _ body: Data) -> Decoded? {
        guard !body.isEmpty, body.count <= maxBodyBytes else { return nil }
        switch kind {
        case .plainAddress:
            return plainAddress(Array(body)).map(Decoded.address)
        case .cloudflareTrace:
            return cloudflareTrace(Array(body)).map(Decoded.address)
        case .jsonIP:
            guard let parsed = json(AddressBody.self, body), let address = IPAddress(parsed.ip) else { return nil }
            return .address(address)
        case .geojs:
            guard let parsed = json(GeoJSBody.self, body) else { return nil }
            return zoneAnswer(parsed.timezone, parsed.asn, parsed.ip)
        case .ipinfo:
            guard let parsed = json(IPInfoBody.self, body) else { return nil }
            return zoneAnswer(parsed.timezone, parsed.org.flatMap(asn(organisation:)), parsed.ip)
        case .ipwhois:
            guard let parsed = json(IPWhoisBody.self, body) else { return nil }
            return zoneAnswer(parsed.zone, parsed.asn, parsed.ip)
        case .freeipapi:
            guard let parsed = json(FreeIPAPIBody.self, body) else { return nil }
            // Entries that are not zone names are dropped; what is left must still be a list.
            var zones: [String] = []
            for name in parsed.zones where ZoneCatalog.isWellFormed(name) && !zones.contains(name) {
                zones.append(name)
            }
            guard !zones.isEmpty else { return nil }
            return .zoneList(ZoneListAnswer(zones: zones, asn: parsed.asn, subject: parsed.ip.flatMap { IPAddress($0) }))
        }
    }

    private static func zoneAnswer(_ zone: String, _ asn: UInt32?, _ subject: String?) -> Decoded? {
        guard ZoneCatalog.isWellFormed(zone) else { return nil }
        return .zone(ZoneAnswer(zone: zone, asn: asn, subject: subject.flatMap { IPAddress($0) }))
    }

    // MARK: Text formats

    /// The whole body is one address; only ASCII white space around it is tolerated.
    private static func plainAddress(_ body: [UInt8]) -> IPAddress? {
        IPAddress(String(decoding: trim(body[...]), as: UTF8.self))
    }

    /// The value of the "ip" line. Other lines are not interpreted. More than one "ip" line is
    /// accepted only when they all say the same.
    private static func cloudflareTrace(_ body: [UInt8]) -> IPAddress? {
        var found: IPAddress?
        for rawLine in body.split(separator: UInt8(ascii: "\n")) {
            let line = trim(rawLine)
            guard let equals = line.firstIndex(of: UInt8(ascii: "=")) else { continue }
            guard line[..<equals].elementsEqual("ip".utf8) else { continue }
            let value = trim(line[(equals + 1)...])
            guard let address = IPAddress(String(decoding: value, as: UTF8.self)) else { return nil }
            if let earlier = found, earlier != address { return nil }
            found = address
        }
        return found
    }

    private static func trim(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0d || byte == 0x0a }
        var slice = bytes
        while let first = slice.first, isSpace(first) { slice = slice.dropFirst() }
        while let last = slice.last, isSpace(last) { slice = slice.dropLast() }
        return slice
    }

    // MARK: Network numbers

    static func asn(_ number: Int64) -> UInt32? {
        number >= 1 && number <= Int64(UInt32.max) ? UInt32(number) : nil
    }

    /// A positive decimal number in plain digits, the way one service sends its "asn".
    static func asn(digits text: String) -> UInt32? {
        let digits = Array(text.utf8)
        guard !digits.isEmpty, digits.count <= 10, digits[0] != UInt8(ascii: "0"),
              digits.allSatisfy({ $0 >= 48 && $0 <= 57 }), let value = Int64(text) else { return nil }
        return asn(value)
    }

    /// "AS8075 Example Corporation": the number between "AS" and the first space.
    static func asn(organisation text: String) -> UInt32? {
        guard text.hasPrefix("AS") else { return nil }
        return asn(digits: String(text.dropFirst(2).prefix { $0 != " " }))
    }

    /// A network number under `key`, as a JSON integer or as a string of digits. Anything else is "not given".
    fileprivate static func asn<Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, _ key: Key) -> UInt32? {
        if let number = try? container.decode(Int64.self, forKey: key) { return asn(number) }
        if let text = try? container.decode(String.self, forKey: key) { return asn(digits: text) }
        return nil
    }

    // MARK: JSON formats

    private static func json<Body: Decodable>(_ type: Body.Type, _ body: Data) -> Body? {
        try? JSONDecoder().decode(type, from: body)
    }
}

// The JSON bodies, reduced to the fields that are used. The field that carries the answer must be
// present with the recorded type, or decoding fails. The fields that only add to the answer (the
// network number, the address the answer is about) are optional: when one is missing or has
// another type, it is simply not given.

private struct AddressBody: Decodable {
    var ip: String
}

private struct GeoJSBody: Decodable {
    var timezone: String
    var asn: UInt32?
    var ip: String?

    private enum Key: String, CodingKey { case timezone, asn, ip }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        timezone = try container.decode(String.self, forKey: .timezone)
        asn = Decoders.asn(container, .asn)
        ip = try? container.decode(String.self, forKey: .ip)
    }
}

private struct IPInfoBody: Decodable {
    var timezone: String
    var org: String?
    var ip: String?

    private enum Key: String, CodingKey { case timezone, org, ip }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        timezone = try container.decode(String.self, forKey: .timezone)
        org = try? container.decode(String.self, forKey: .org)
        ip = try? container.decode(String.self, forKey: .ip)
    }
}

private struct IPWhoisBody: Decodable {
    var zone: String
    var asn: UInt32?
    var ip: String?

    private enum Key: String, CodingKey { case success, timezone, connection, ip }
    private enum ZoneKey: String, CodingKey { case id }
    private enum ConnectionKey: String, CodingKey { case asn }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        // The service marks a lookup that did not work; such a body is not an answer, whatever else it carries.
        if container.contains(.success), (try? container.decode(Bool.self, forKey: .success)) != true {
            throw DecodingError.dataCorruptedError(forKey: .success, in: container, debugDescription: "lookup not successful")
        }
        zone = try container.nestedContainer(keyedBy: ZoneKey.self, forKey: .timezone).decode(String.self, forKey: .id)
        if let connection = try? container.nestedContainer(keyedBy: ConnectionKey.self, forKey: .connection) {
            asn = Decoders.asn(connection, .asn)
        }
        ip = try? container.decode(String.self, forKey: .ip)
    }
}

private struct FreeIPAPIBody: Decodable {
    /// A list entry of any JSON type; only strings are kept.
    private struct Entry: Decodable {
        var text: String?

        init(from decoder: Decoder) throws {
            text = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    var zones: [String]
    var asn: UInt32?
    var ip: String?

    private enum Key: String, CodingKey { case timeZones, asn, ipAddress }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        zones = try container.decode([Entry].self, forKey: .timeZones).compactMap(\.text)
        asn = Decoders.asn(container, .asn)
        ip = try? container.decode(String.self, forKey: .ipAddress)
    }
}
