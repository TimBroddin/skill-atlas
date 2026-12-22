import Foundation

public struct CodexConfig: Sendable {
    let home: AtlasHome
    let value: Value?

    public init(home: AtlasHome) {
        self.home = home
        value = (try? Data(contentsOf: home.codexConfig)).flatMap { try? Value.toml($0) }
    }

    /// Plugin id to whether it is on.
    public var plugins: [String: Bool] {
        value?["plugins"]?.object?.mapValues { $0["enabled"]?.bool ?? true } ?? [:]
    }

    /// One `[[skills.config]]` entry. It picks skills by path or by name.
    struct Entry: Hashable {
        let path: String?, name: String?, enabled: Bool
        func matches(_ target: Target) -> Bool {
            path.map(target.paths.contains) ?? name.map(target.names.contains) ?? false
        }
    }

    /// One copy of a skill: every path that leads to it (the first is used for new entries) and its names.
    public struct Target: Sendable, Hashable {
        public let paths: [String], names: [String]
        public init(paths: [String], names: [String] = []) { self.paths = paths; self.names = names }
    }

    static func entries(_ value: Value?) -> [Entry] {
        (value?["skills"]?["config"]?.array ?? []).map {
            Entry(path: $0["path"]?.string, name: $0["name"]?.string, enabled: $0["enabled"]?.bool ?? true)
        }
    }

    static func isOff(_ target: Target, in entries: [Entry]) -> Bool {
        entries.last { $0.matches(target) }?.enabled == false // the last matching entry wins
    }

    public func isOff(_ target: Target) -> Bool { Self.isOff(target, in: Self.entries(value)) }

    /// Paths that have an entry switching them off.
    public var disabledPaths: Set<String> {
        let entries = Self.entries(value)
        return Set(entries.compactMap(\.path).filter { Self.isOff(Target(paths: [$0]), in: entries) })
    }
}

// MARK: - Editing

extension CodexConfig {
    public func setSkills(paths: [String], enabled: Bool) throws {
        try setSkills(paths.map { Target(paths: [$0]) }, enabled: enabled)
    }

    /// Switches skills on or off, touching only their own `[[skills.config]]` entries.
    public func setSkills(_ targets: [Target], enabled: Bool) throws {
        let file = home.codexConfig
        var before: Value?
        func untouched(_ value: Value?) -> ([Entry], [String: Value]) {
            var rest = value?.object ?? [:]
            var skills = rest["skills"]?.object ?? [:]
            skills["config"] = nil
            rest["skills"] = skills.isEmpty ? nil : .object(skills)
            return (Self.entries(value).filter { entry in !targets.contains { entry.matches($0) } }, rest)
        }
        try SafeFile.edit(file, backups: home.backups, validate: { data in
            let after = try Value.toml(data)
            guard targets.allSatisfy({ Self.isOff($0, in: Self.entries(after)) != enabled }) else {
                throw AtlasError("The edit to config.toml didn't come out right, so it was not saved.")
            }
            guard untouched(before) == untouched(after) else {
                throw AtlasError("The edit would have changed other settings, so it was not saved.")
            }
        }, transform: { text in
            guard let value = try? Value.toml(Data(text.utf8)) else {
                throw AtlasError("\(home.display(file)) isn't valid TOML, so it was not changed.")
            }
            before = value
            var lines = text.components(separatedBy: "\n")
            // Entries written another way (an inline array) can't be extended without breaking the file.
            guard Self.blocks(lines).count == Self.entries(value).count else {
                throw AtlasError("config.toml lists skills in a form this app can't edit safely, so it was not changed.")
            }
            for target in targets { Self.set(target, enabled: enabled, in: &lines) }
            return lines.joined(separator: "\n")
        })
    }

    private struct Block {
        let start: Int      // the header line
        let end: Int        // one past the last line that isn't blank or a comment
        let entry: Value
    }

    private static func set(_ target: Target, enabled: Bool, in lines: inout [String]) {
        func matching() -> [Block] {
            blocks(lines).filter { block in block.entry["path"]?.string.map(target.paths.contains) ?? false }
        }
        func isDone() -> Bool {
            isOff(target, in: blocks(lines).map {
                Entry(path: $0.entry["path"]?.string, name: $0.entry["name"]?.string, enabled: $0.entry["enabled"]?.bool ?? true)
            }) != enabled
        }
        if enabled {
            // Back to front, so earlier line numbers stay right.
            for block in matching().reversed() where block.entry["enabled"]?.bool == false {
                let isOurs = Set(block.entry.object?.keys.map { $0 } ?? []).isSubset(of: ["path", "enabled"])
                    && !lines[block.start..<block.end].contains { $0.contains("#") }
                if isOurs {
                    let hasGap = block.start > 0 && lines[block.start - 1].allSatisfy(\.isWhitespace)
                    lines.removeSubrange((hasGap ? block.start - 1 : block.start)..<block.end)
                } else {
                    setFlag(true, in: &lines, block: block)
                }
            }
        } else if let block = matching().last {
            setFlag(false, in: &lines, block: block)
        }
        // Still not right when there was no entry yet, or when one that goes by name decides. A last entry wins.
        guard !isDone() else { return }
        let entry = ["", "[[skills.config]]", "path = \(quoted(target.paths[0]))", "enabled = \(enabled)"]
        if let last = blocks(lines).last {
            lines.insert(contentsOf: entry, at: last.end)
        } else {
            if lines.last == "" { lines.removeLast() }
            lines += entry + [""]
        }
    }

    private static func setFlag(_ on: Bool, in lines: inout [String], block: Block) {
        for index in (block.start + 1)..<block.end {
            if let match = lines[index].firstMatch(of: /^(\s*enabled\s*=\s*)(?:true|false)/) {
                lines[index].replaceSubrange(match.range, with: "\(match.1)\(on)")
                return
            }
        }
        lines.insert("enabled = \(on)", at: block.start + 1)
    }

    private static func blocks(_ lines: [String]) -> [Block] {
        let headers = headerLines(lines)
        return headers.enumerated().compactMap { offset, start in
            guard lines[start].wholeMatch(of: /\s*\[\[\s*skills\s*\.\s*config\s*\]\]\s*(?:#.*)?/) != nil else { return nil }
            var end = offset + 1 < headers.count ? headers[offset + 1] : lines.count
            while end > start + 1 {
                let line = lines[end - 1].trimmingCharacters(in: .whitespaces)
                guard line.isEmpty || line.hasPrefix("#") else { break }
                end -= 1
            }
            let body = lines[(start + 1)..<end].joined(separator: "\n")
            guard let entry = try? Value.toml(Data(body.utf8)) else { return nil }
            return Block(start: start, end: end, entry: entry)
        }
    }

    /// Lines that open a table, ignoring lookalikes inside multi-line strings and arrays.
    private static func headerLines(_ lines: [String]) -> [Int] {
        var result: [Int] = []
        var closing: String?   // the delimiter that ends the current multi-line string
        var depth = 0          // open brackets of a multi-line array
        for (number, line) in lines.enumerated() {
            if closing == nil, depth == 0, line.drop(while: \.isWhitespace).first == "[" {
                result.append(number)
                continue
            }
            var rest = Substring(line)
            scan: while let character = rest.first {
                if let end = closing {
                    if end == "\"\"\"", character == "\\" { rest = rest.dropFirst(2); continue }
                    if rest.hasPrefix(end) { closing = nil; rest = rest.dropFirst(3) } else { rest = rest.dropFirst() }
                    continue
                }
                switch character {
                case "#": break scan
                case "\"", "'":
                    let triple = String(repeating: character, count: 3)
                    if rest.hasPrefix(triple) { closing = triple; rest = rest.dropFirst(3); continue }
                    rest = rest.dropFirst()
                    while let next = rest.first, next != character {
                        rest = rest.dropFirst(character == "\"" && next == "\\" ? 2 : 1)
                    }
                case "[", "{": depth += 1
                case "]", "}": depth = max(0, depth - 1)
                default: break
                }
                rest = rest.dropFirst()
            }
        }
        return result
    }
}
