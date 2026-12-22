import Foundation
import TOMLDecoder

/// Untyped config data, read from JSON or TOML.
public enum Value: Sendable, Hashable, Decodable {
    case object([String: Value]), array([Value]), string(String), number(Double), bool(Bool), null

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        if let box = try? decoder.container(keyedBy: Key.self) {
            var result: [String: Value] = [:]
            for key in box.allKeys { result[key.stringValue] = try box.decode(Value.self, forKey: key) }
            self = .object(result)
        } else if var box = try? decoder.unkeyedContainer() {
            var result: [Value] = []
            while !box.isAtEnd { result.append(try box.decode(Value.self)) }
            self = .array(result)
        } else {
            let box = try decoder.singleValueContainer()
            if box.decodeNil() { self = .null }
            else if let v = try? box.decode(Bool.self) { self = .bool(v) }
            else if let v = try? box.decode(String.self) { self = .string(v) }
            else if let v = try? box.decode(Double.self) { self = .number(v) }
            else { self = .null }
        }
    }

    public static func json(_ data: Data) throws -> Value { try JSONDecoder().decode(Value.self, from: data) }
    public static func toml(_ data: Data) throws -> Value {
        do { return try Value(TOMLTable(source: data)) } catch { throw AtlasError("Not valid TOML: \(error)") }
    }

    private init(_ table: TOMLTable) {
        var result: [String: Value] = [:]
        for key in table.keys {
            if let v = try? table.table(forKey: key) { result[key] = Value(v) }
            else if let v = try? table.array(forKey: key) { result[key] = Value(v) }
            else if let v = try? table.string(forKey: key) { result[key] = .string(v) }
            else if let v = try? table.bool(forKey: key) { result[key] = .bool(v) }
            else if let v = try? table.integer(forKey: key) { result[key] = .number(Double(v)) }
            else if let v = try? table.float(forKey: key) { result[key] = .number(v) }
            else { result[key] = .null } // dates: nothing here needs them
        }
        self = .object(result)
    }

    private init(_ array: TOMLArray) {
        self = .array((0..<array.count).map { index in
            if let v = try? array.table(atIndex: index) { return Value(v) }
            if let v = try? array.array(atIndex: index) { return Value(v) }
            if let v = try? array.string(atIndex: index) { return .string(v) }
            if let v = try? array.bool(atIndex: index) { return .bool(v) }
            if let v = try? array.integer(atIndex: index) { return .number(Double(v)) }
            if let v = try? array.float(atIndex: index) { return .number(v) }
            return .null
        })
    }

    public subscript(key: String) -> Value? { object?[key] }
    public var object: [String: Value]? { if case .object(let v) = self { v } else { nil } }
    public var array: [Value]? { if case .array(let v) = self { v } else { nil } }
    public var string: String? { if case .string(let v) = self { v } else { nil } }
    public var bool: Bool? { if case .bool(let v) = self { v } else { nil } }

    /// Every string anywhere inside.
    var allStrings: [String] {
        switch self {
        case .string(let v): [v]
        case .array(let v): v.flatMap(\.allStrings)
        case .object(let v): v.values.flatMap(\.allStrings)
        default: []
        }
    }
}
