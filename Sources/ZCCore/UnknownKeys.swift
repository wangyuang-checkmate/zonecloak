import Foundation

// What a file of ZoneCloak's holds that this version does not know (0.4.1, U15.1 H). A later
// version may add an original, a fix or a part of the agent's state; should the Mac go back to
// this version (an update rolled back, an older install command run by hand), this version reads
// the file, changes what it knows, and writes it back. Whatever it did not know goes back into the
// file exactly as it was read: it is never interpreted, never dropped, and never logged. Without
// this the later version would come back to a file that has lost what it recorded, an original
// among it.

/// Any JSON value, kept as read and written back as it was. Numbers keep their kind: a whole
/// number stays a whole number of the same value, a fraction a fraction.
public indirect enum JSONValue: Equatable, Codable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case uint(UInt64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        if var list = try? decoder.unkeyedContainer() {
            var items: [JSONValue] = []
            while !list.isAtEnd { items.append(try list.decode(JSONValue.self)) }
            self = .array(items)
            return
        }
        if let keyed = try? decoder.container(keyedBy: AnyCodingKey.self) {
            var fields: [String: JSONValue] = [:]
            for key in keyed.allKeys { fields[key.stringValue] = try keyed.decode(JSONValue.self, forKey: key) }
            self = .object(fields)
            return
        }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            self = .null
        } else if let value = try? single.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? single.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? single.decode(UInt64.self) {
            self = .uint(value)
        } else if let value = try? single.decode(Double.self) {
            self = .double(value)
        } else {
            self = .string(try single.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .null:
            var single = encoder.singleValueContainer()
            try single.encodeNil()
        case .bool(let value):
            var single = encoder.singleValueContainer()
            try single.encode(value)
        case .int(let value):
            var single = encoder.singleValueContainer()
            try single.encode(value)
        case .uint(let value):
            var single = encoder.singleValueContainer()
            try single.encode(value)
        case .double(let value):
            var single = encoder.singleValueContainer()
            try single.encode(value)
        case .string(let value):
            var single = encoder.singleValueContainer()
            try single.encode(value)
        case .array(let items):
            var list = encoder.unkeyedContainer()
            for item in items { try list.encode(item) }
        case .object(let fields):
            var keyed = encoder.container(keyedBy: AnyCodingKey.self)
            for (name, value) in fields { try keyed.encode(value, forKey: AnyCodingKey(name)) }
        }
    }
}

/// A key by its name, for the keys of a file that this version does not know.
public struct AnyCodingKey: CodingKey, Hashable, Sendable {
    public var stringValue: String
    public var intValue: Int? { nil }

    public init(_ name: String) { stringValue = name }
    public init?(stringValue: String) { self.stringValue = stringValue }
    public init?(intValue: Int) { return nil }
}

/// The keys of a JSON object that are not among `known`, with their values as read. A value that
/// cannot be read as JSON is left out (it could not have been written by any version either).
public enum UnknownKeys {
    public static func read(from decoder: Decoder, known: Set<String>) -> [String: JSONValue] {
        guard let container = try? decoder.container(keyedBy: AnyCodingKey.self) else { return [:] }
        var out: [String: JSONValue] = [:]
        for key in container.allKeys where !known.contains(key.stringValue) {
            if let value = try? container.decode(JSONValue.self, forKey: key) { out[key.stringValue] = value }
        }
        return out
    }

    /// Writes them next to what the type wrote itself, into the same object. A key the type wrote
    /// is never replaced: `read` only ever keeps keys the type does not know.
    public static func write(_ fields: [String: JSONValue], to encoder: Encoder, known: Set<String>) throws {
        guard !fields.isEmpty else { return }
        var container = encoder.container(keyedBy: AnyCodingKey.self)
        for (name, value) in fields where !known.contains(name) {
            try container.encode(value, forKey: AnyCodingKey(name))
        }
    }
}
