import Foundation

/// JSON of no fixed shape: resources from the sharing sources go back to the server just as they came.
public enum OSMJSONValue: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([OSMJSONValue])
    case object([String: OSMJSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? c.decode(Double.self) {
            self = .double(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([OSMJSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: OSMJSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .int(let value): try c.encode(value)
        case .double(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }

    /// `.null` for a missing key. Setting only works on objects.
    public subscript(key: String) -> OSMJSONValue {
        get { object[key] ?? .null }
        set {
            var values = object
            values[key] = newValue
            self = .object(values)
        }
    }

    public var object: [String: OSMJSONValue] {
        if case .object(let value) = self { value } else { [:] }
    }

    public var array: [OSMJSONValue] {
        if case .array(let value) = self { value } else { [] }
    }

    /// Trimmed text or a number as text. Empty for everything else.
    public var text: String {
        switch self {
        case .string(let value): value.trimmingCharacters(in: .whitespacesAndNewlines)
        case .int(let value): String(value)
        case .double(let value): String(value)
        default: ""
        }
    }

    public var number: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value): value
        case .string: Double(text)
        default: nil
        }
    }

    public var int: Int? { number.flatMap { Int(exactly: $0) } }

    public var isTrue: Bool { self == .bool(true) }
}
