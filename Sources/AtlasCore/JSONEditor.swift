import Foundation

/// Changes one value in JSON text and leaves every other byte as it was.
/// The caller must have checked that the text is valid JSON.
enum JSONEditor {
    private struct Member { let key: String; let start: Int; let valueStart: Int; let end: Int }
    private struct Object { let open: Int; let close: Int; let members: [Member] }

    /// Sets `path` to a string, or removes it when `value` is nil. Objects left empty by a removal go too.
    static func set(_ text: String, path: [String], to value: String?) throws -> String {
        try set(text, path: path, toLiteral: value.map(quote))
    }

    /// The same, with the new value written as JSON.
    static func set(_ text: String, path: [String], toLiteral value: String?) throws -> String {
        var bytes = Array(text.utf8)
        if text.allSatisfy(\.isWhitespace) { bytes = Array("{\n}\n".utf8) }
        guard let start = bytes.firstIndex(where: { !isSpace($0) }), bytes[start] == UInt8(ascii: "{") else {
            throw AtlasError("The settings file doesn't contain a JSON object.")
        }
        var chain = [try object(bytes, at: start)]
        for key in path.dropLast() {
            // JSON readers use the last of any repeated keys, so edit that one.
            guard let member = chain.last!.members.last(where: { $0.key == key }) else { break }
            guard bytes[member.valueStart] == UInt8(ascii: "{") else { throw AtlasError("\"\(key)\" isn't an object in the settings file.") }
            chain.append(try object(bytes, at: member.valueStart))
        }

        if let value {
            let parent = chain.last!
            let missing = Array(path.dropFirst(chain.count - 1))
            if missing.count == 1, let existing = parent.members.last(where: { $0.key == missing[0] }) {
                bytes.replaceSubrange(existing.valueStart..<existing.end, with: value.utf8)
            } else {
                insert(into: &bytes, parent: parent, keys: missing, value: value)
            }
        } else if chain.count == path.count {
            var depth = path.count - 1
            guard chain[depth].members.contains(where: { $0.key == path[depth] }) else { return text }
            while depth > 0, chain[depth].members.count == 1 { depth -= 1 }
            remove(from: &bytes, parent: chain[depth], key: path[depth])
        } else {
            return text
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func insert(into bytes: inout [UInt8], parent: Object, keys: [String], value: String) {
        let outer = lineIndent(bytes, before: parent.open)
        var indent = outer + "  "
        var multiline = true
        if let last = parent.members.last {
            multiline = bytes[parent.open..<last.start].contains(UInt8(ascii: "\n"))
            if multiline { indent = lineIndent(bytes, before: last.start) }
        }
        let step = indent.hasPrefix(outer) && indent.count > outer.count ? String(indent.dropFirst(outer.count)) : "  "

        func render(_ keys: ArraySlice<String>, _ indent: String) -> String {
            let key = quote(keys.first!) + ": "
            if keys.count == 1 { return key + value }
            let inner = render(keys.dropFirst(), indent + step)
            return multiline ? key + "{\n\(indent)\(step)\(inner)\n\(indent)}" : key + "{\(inner)}"
        }
        let member = render(keys[...], indent)
        if let last = parent.members.last {
            bytes.insert(contentsOf: (multiline ? ",\n\(indent)\(member)" : ", \(member)").utf8, at: last.end)
        } else {
            bytes.replaceSubrange((parent.open + 1)..<parent.close, with: "\n\(indent)\(member)\n\(outer)".utf8)
        }
    }

    private static func remove(from bytes: inout [UInt8], parent: Object, key: String) {
        while true {
            guard let current = try? object(bytes, at: parent.open),
                  let index = current.members.firstIndex(where: { $0.key == key }) else { return }
            let member = current.members[index]
            if index > 0 {
                bytes.removeSubrange(current.members[index - 1].end..<member.end)
            } else if current.members.count > 1 {
                bytes.removeSubrange(member.start..<current.members[1].start)
            } else {
                bytes.removeSubrange((current.open + 1)..<current.close)
            }
        }
    }

    // MARK: Reading

    private static func object(_ bytes: [UInt8], at open: Int) throws -> Object {
        var members: [Member] = []
        var index = skipSpace(bytes, open + 1)
        while index < bytes.count, bytes[index] != UInt8(ascii: "}") {
            let start = index
            let keyEnd = try skipString(bytes, index)
            guard let key = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<keyEnd])) else { throw malformed }
            index = skipSpace(bytes, keyEnd)
            guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw malformed }
            let valueStart = skipSpace(bytes, index + 1)
            let end = try skipValue(bytes, valueStart)
            members.append(Member(key: key, start: start, valueStart: valueStart, end: end))
            index = skipSpace(bytes, end)
            if index < bytes.count, bytes[index] == UInt8(ascii: ",") { index = skipSpace(bytes, index + 1) }
        }
        guard index < bytes.count else { throw malformed }
        return Object(open: open, close: index, members: members)
    }

    private static func skipValue(_ bytes: [UInt8], _ start: Int) throws -> Int {
        guard start < bytes.count else { throw malformed }
        if bytes[start] == UInt8(ascii: "\"") { return try skipString(bytes, start) }
        var index = start, depth = 0
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\""): index = try skipString(bytes, index); continue
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return index }
                depth -= 1
                if depth == 0 { return index + 1 }
            case UInt8(ascii: ",") where depth == 0: return index
            case let byte where isSpace(byte) && depth == 0: return index
            default: break
            }
            index += 1
        }
        throw malformed
    }

    private static func skipString(_ bytes: [UInt8], _ start: Int) throws -> Int {
        guard start < bytes.count, bytes[start] == UInt8(ascii: "\"") else { throw malformed }
        var index = start + 1
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "\\") { index += 2; continue }
            if bytes[index] == UInt8(ascii: "\"") { return index + 1 }
            index += 1
        }
        throw malformed
    }

    private static var malformed: AtlasError { AtlasError("The settings file isn't valid JSON, so it was not changed.") }
    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }
    private static func skipSpace(_ bytes: [UInt8], _ start: Int) -> Int {
        var index = start
        while index < bytes.count, isSpace(bytes[index]) { index += 1 }
        return index
    }
    private static func lineIndent(_ bytes: [UInt8], before position: Int) -> String {
        let lineStart = (bytes[..<position].lastIndex(of: 10) ?? -1) + 1
        return String(decoding: bytes[lineStart..<position].prefix { $0 == 32 || $0 == 9 }, as: UTF8.self)
    }
    private static func quote(_ text: String) -> String { quoted(text) }
}

/// A JSON string literal, which is also a valid TOML basic string.
func quoted(_ text: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return (try? encoder.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
}
