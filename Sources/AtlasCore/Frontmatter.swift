import Foundation

/// Reads the top-level scalar keys of a SKILL.md header. Nested maps are ignored.
public enum Frontmatter {
    public static func parse(_ text: String) -> [String: String] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var result: [String: String] = [:]
        var index = 1
        while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces) != "---" {
            let line = lines[index]
            index += 1
            guard let first = line.first, !first.isWhitespace, first != "#",
                  let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            var continuation: [String] = []
            while index < lines.count, lines[index].isEmpty || lines[index].first?.isWhitespace == true {
                continuation.append(lines[index].trimmingCharacters(in: .whitespaces))
                index += 1
            }
            if value.first == "|" || value.first == ">" {
                value = continuation.joined(separator: value.first == "|" ? "\n" : " ")
            } else if value.isEmpty {
                continue
            } else {
                value = ([value] + continuation.filter { !$0.isEmpty }).joined(separator: " ")
            }
            result[key] = unquote(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let quote = value.first, quote == value.last else { return value }
        let inner = String(value.dropFirst().dropLast())
        if quote == "'" { return inner.replacingOccurrences(of: "''", with: "'") }
        if quote == "\"" {
            return inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        }
        return value
    }
}
