import Foundation

public struct SkillScanner: Sendable {
    let home: AtlasHome
    public init(home: AtlasHome) { self.home = home }

    private struct Root {
        let folder: URL
        let tools: Set<Tool>
        var recursive = false
        var builtIn = false
    }

    struct Found {
        let name: String
        let link: SkillLink
        let realFolder: URL
        let problem: String?
        var builtIn = false
    }

    /// Skills available everywhere.
    /// `extras` are skill folders found some other way, such as from Codex's own report.
    public func standalone(extras: [URL] = []) -> [Skill] {
        let roots = [
            Root(folder: home.path(".claude/skills"), tools: [.claude]),
            Root(folder: home.path(".codex/skills"), tools: [.codex], recursive: true),
            Root(folder: home.path(".codex/skills/.system"), tools: [.codex], recursive: true, builtIn: true),
            Root(folder: home.sharedSkills, tools: [.codex, .antigravity]),
            Root(folder: home.path(".gemini/config/skills"), tools: [.antigravity]),
            Root(folder: home.path(".gemini/skills"), tools: [.antigravity]),
        ]
        let found = scan(roots, extras: extras)
        let sources = lockSources()
        return group(found.filter { !$0.builtIn }, origin: .standalone, sources: sources)
            .merging(group(found.filter(\.builtIn), origin: .codexBuiltIn, sources: [:]))
    }

    /// Skills that exist only inside one project.
    public func project(_ project: URL, extras: [URL] = []) -> [Skill] {
        let roots = [
            Root(folder: project.appendingPathComponent(".claude/skills"), tools: [.claude]),
            Root(folder: project.appendingPathComponent(".codex/skills"), tools: [.codex], recursive: true),
            Root(folder: project.appendingPathComponent(".agents/skills"), tools: [.codex, .antigravity]),
            Root(folder: project.appendingPathComponent(".agent/skills"), tools: [.antigravity]),
        ]
        return group(scan(roots, extras: extras), origin: .project(project.path), sources: [:])
    }

    private func scan(_ roots: [Root], extras: [URL]) -> [Found] {
        let found = roots.flatMap { root in
            Self.find(in: root.folder, tools: root.tools, depth: root.recursive ? 4 : 1).map {
                var item = $0
                item.builtIn = root.builtIn
                return item
            }
        }
        // A folder that only groups other skills isn't broken.
        .filter { item in
            item.problem == nil || !extras.contains { $0.path.hasPrefix(item.link.folder.path + "/") }
        }
        return found + extras.compactMap { Self.inspect($0, tools: [.codex]) }
    }

    static func find(in folder: URL, tools: Set<Tool>, depth: Int) -> [Found] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().filter { !$0.hasPrefix(".") }.flatMap { name -> [Found] in
            let item = folder.appendingPathComponent(name)
            if depth > 1, isFolder(item), !exists(item.appendingPathComponent("SKILL.md")) {
                let nested = find(in: item, tools: tools, depth: depth - 1).filter { $0.problem == nil }
                if !nested.isEmpty { return nested }
            }
            return inspect(item, tools: tools).map { [$0] } ?? []
        }
    }

    /// Describes one candidate folder, or nil when it isn't a skill folder at all (a loose file).
    static func inspect(_ item: URL, tools: Set<Tool>) -> Found? {
        let target = linkTarget(item)
        guard isFolder(item) || target != nil else { return nil }
        if isFolder(item) == false, exists(item) { return nil }
        let file = item.appendingPathComponent("SKILL.md")
        var problem: String?
        if !exists(item) {
            problem = "Link points to a missing folder: \(target ?? "?")"
        } else if !exists(file) {
            problem = linkTarget(file).map { "SKILL.md links to a missing file: \($0)" } ?? "Folder has no SKILL.md"
        }
        return Found(
            name: item.lastPathComponent,
            link: SkillLink(folder: item, tools: tools, isSymlink: target != nil),
            realFolder: realFolder(item),
            problem: problem)
    }

    static func group(_ found: [Found], origin: SkillOrigin, source: (String) -> LockEntry?) -> [Skill] {
        Dictionary(grouping: found, by: \.name).map { name, items in
            var copies: [SkillCopy] = []
            var summary: String?
            for item in items {
                if let index = copies.firstIndex(where: { $0.realFolder == item.realFolder }) {
                    copies[index].links.append(item.link)
                } else {
                    let header = item.problem == nil ? Self.header(item.realFolder) : [:]
                    summary = summary ?? header["description"]
                    copies.append(SkillCopy(realFolder: item.realFolder, links: [item.link], problem: item.problem,
                                            declaredName: header["name"]))
                }
            }
            let entry = source(name)
            return Skill(name: name, summary: summary ?? "", origin: origin,
                         source: entry?.source, lockName: entry?.name, copies: copies)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func group(_ found: [Found], origin: SkillOrigin, sources: [String: LockEntry]) -> [Skill] {
        let shared = Self.realFolder(home.sharedSkills).path
        let inShared = Set(found.filter { $0.realFolder.deletingLastPathComponent().path == shared }.map(\.name))
        return Self.group(found, origin: origin) { inShared.contains($0) ? sources[$0] : nil }
    }

    struct LockEntry { let name: String; let source: String }

    /// Lock entries by folder name. The lock may say "Expo UI" for a folder called `expo-ui`.
    private func lockSources() -> [String: LockEntry] {
        let skills = PluginScanner.json(home.skillLock)?["skills"]?.object ?? [:]
        var result: [String: LockEntry] = [:]
        for (name, value) in skills {
            guard let source = value["source"]?.string else { continue }
            let entry = LockEntry(name: name, source: source)
            let folder = name.lowercased().replacing(/[^a-z0-9._]+/, with: "-")
            if folder != name, skills[folder] == nil { result[folder] = entry }
            result[name] = entry
        }
        return result
    }

    private static func header(_ folder: URL) -> [String: String] {
        (try? Data(contentsOf: folder.appendingPathComponent("SKILL.md")))
            .map { Frontmatter.parse(String(decoding: $0, as: UTF8.self)) } ?? [:]
    }

    /// One spelling per folder, so copies compare equal however they were reached.
    static func realFolder(_ item: URL) -> URL {
        guard let resolved = realpath(item.path, nil) else { return URL(fileURLWithPath: item.path, isDirectory: true) }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
    static func linkTarget(_ url: URL) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)
    }
}

private extension [Skill] {
    func merging(_ other: [Skill]) -> [Skill] {
        (self + other).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
