import Foundation

/// Any JSON value. Used to carry keys droidbar does not know through a load and save unchanged.
public enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }
}

struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Collects the keys of the current object that are not in `known`.
func decodeUnknownKeys<Keys: CodingKey & CaseIterable>(from decoder: any Decoder, known: Keys.Type) throws -> [String: JSONValue] {
    let knownNames = Set(Keys.allCases.map(\.stringValue))
    let container = try decoder.container(keyedBy: AnyCodingKey.self)
    var extra: [String: JSONValue] = [:]
    for key in container.allKeys where !knownNames.contains(key.stringValue) {
        extra[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
    }
    return extra
}

func encodeUnknownKeys(_ extra: [String: JSONValue], to encoder: any Encoder) throws {
    guard !extra.isEmpty else { return }
    var container = encoder.container(keyedBy: AnyCodingKey.self)
    for (key, value) in extra {
        try container.encode(value, forKey: AnyCodingKey(key))
    }
}
