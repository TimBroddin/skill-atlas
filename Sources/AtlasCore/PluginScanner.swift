import Foundation

/// What Codex says it loads, from `codex debug prompt-input`.
public struct CodexReport: Sendable, Hashable {
    public let skillFiles: [String]
    public init(skillFiles: [String]) { self.skillFiles = skillFiles }

    public static func parse(_ data: Data) throws -> CodexReport {
        // Codex's own instructions mention the heading too, so take the text that really lists skills.
        let lists = try Value.json(data).allStrings.filter { $0.contains("### Available skills") }.map(files)
        guard let longest = lists.max(by: { $0.count < $1.count }), !longest.isEmpty else {
            throw AtlasError("Codex's report has no skill list. Its format may have changed.")
        }
        return CodexReport(skillFiles: longest)
    }

    private static func files(in text: String) -> [String] {
        var roots: [String: String] = [:]
        var files: [String] = []
        for line in text.components(separatedBy: "\n") {
            if let match = line.firstMatch(of: /^- `(r\d+)` = `(.+)`$/) {
                roots[String(match.1)] = String(match.2)
            } else if let match = line.firstMatch(of: /.*\(file: (.+\/SKILL\.md)\)\s*$/) {
                let path = String(match.1)
                let parts = path.split(separator: "/", maxSplits: 1).map(String.init)
                if !path.hasPrefix("/"), parts.count == 2, let root = roots[parts[0]] {
                    files.append(root + "/" + parts[1])
                } else {
                    files.append(path)
                }
            }
        }
        return files
    }
}

public struct PluginScanner: Sendable {
    let home: AtlasHome
    public init(home: AtlasHome) { self.home = home }

    // MARK: Claude

    /// With a project, `enabled` is what applies inside that project.
    public func claude(project: URL? = nil) -> [Plugin] {
        guard let installed = Self.json(home.installedPlugins)?["plugins"]?.object else { return [] }
        let enabled = Self.json(home.claudeSettings)?["enabledPlugins"]?.object ?? [:]
        var effective = enabled
        for file in ["settings.json", "settings.local.json"] {
            guard let project else { break }
            effective.merge(Self.json(project.appendingPathComponent(".claude/\(file)"))?["enabledPlugins"]?.object ?? [:]) { $1 }
        }
        return installed.compactMap { id, installs -> Plugin? in
            let all = installs.array ?? []
            guard let install = all.first(where: { $0["scope"]?.string == "user" }) ?? all.first,
                  let path = install["installPath"]?.string else { return nil }
            let folder = URL(fileURLWithPath: path)
            let name = id.split(separator: "@").first.map(String.init) ?? id
            let manifest = Self.manifest(folder, name: name)
            let origin = SkillOrigin.plugin(.claude, id)
            let found = Self.skillFolders(folder, manifest: manifest.value, isMarketplace: manifest.isMarketplace)
                .compactMap { SkillScanner.inspect($0, tools: [.claude]) }
            return Plugin(
                id: id, tool: .claude, version: install["version"]?.string, folder: folder,
                enabled: effective[id]?.bool ?? false,
                isSetByProject: (effective[id]?.bool ?? false) != (enabled[id]?.bool ?? false),
                hooks: Self.hooks(folder, manifest: manifest.value),
                skills: SkillScanner.group(found, origin: origin) { _ in nil })
        }
        .sorted { $0.id < $1.id }
    }

    private static func manifest(_ folder: URL, name: String) -> (value: Value?, isMarketplace: Bool) {
        if let own = json(folder.appendingPathComponent(".claude-plugin/plugin.json")) { return (own, false) }
        let market = json(folder.appendingPathComponent(".claude-plugin/marketplace.json"))
        return (market?["plugins"]?.array?.first { $0["name"]?.string == name }, true)
    }

    private static func skillFolders(_ folder: URL, manifest: Value?, isMarketplace: Bool) -> [URL] {
        let listed = strings(manifest?["skills"])
        var result: [URL] = []
        func add(_ path: String) {
            let target = folder.appendingPathComponent(path).standardizedFileURL
            if SkillScanner.exists(target.appendingPathComponent("SKILL.md")) {
                result.append(target)
            } else {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []
                result += names.filter { !$0.hasPrefix(".") }.map(target.appendingPathComponent)
                    .filter { SkillScanner.exists($0.appendingPathComponent("SKILL.md")) }
            }
        }
        // A marketplace entry that lists skills picks a subset of a shared folder.
        if !(isMarketplace && !listed.isEmpty) { add("skills") }
        listed.forEach(add)
        var seen = Set<String>()
        return result.filter { seen.insert($0.path).inserted }
    }

    private static func hooks(_ folder: URL, manifest: Value?) -> [PluginHook] {
        var sources = [json(folder.appendingPathComponent("hooks/hooks.json"))]
        if manifest?["hooks"]?.object != nil { sources.append(manifest?["hooks"]) }
        sources += strings(manifest?["hooks"]).map { json(folder.appendingPathComponent($0)) }
        var seen = Set<PluginHook>()
        return sources.compactMap { $0 }.flatMap { source -> [PluginHook] in
            let events = (source["hooks"] ?? source).object ?? [:]
            return events.sorted { $0.key < $1.key }.flatMap { event, groups in
                (groups.array ?? []).flatMap { group in
                    (group["hooks"]?.array ?? []).map { hook in
                        let command = ([hook["command"]?.string ?? hook["type"]?.string ?? "?"] + strings(hook["args"]))
                        return PluginHook(event: event, matcher: group["matcher"]?.string,
                                          command: command.joined(separator: " "))
                    }
                }
            }
        }
        .filter { seen.insert($0).inserted }
    }

    // MARK: Codex

    /// Uses Codex's own report when available; otherwise looks through its plugin cache.
    public func codex(report: CodexReport?) -> [Plugin] {
        let config = CodexConfig(home: home)
        let cache = home.path(".codex/plugins/cache").path + "/"
        var files = Set((report?.skillFiles ?? []).filter { $0.hasPrefix(cache) })
        // Skills that are off are missing from the report, so add them back while they exist on disk.
        files.formUnion(config.disabledPaths.filter { $0.hasPrefix(cache) && SkillScanner.exists(URL(fileURLWithPath: $0)) })
        let known = config.plugins
        if report == nil { files.formUnion(known.keys.flatMap { cachedSkillFiles($0, cache: cache) }) }

        var byPlugin: [String: [URL]] = [:]
        for file in files {
            let parts = file.dropFirst(cache.count).split(separator: "/").map(String.init)
            guard parts.count > 3 else { continue }
            byPlugin["\(parts[1])@\(parts[0])", default: []].append(URL(fileURLWithPath: file).deletingLastPathComponent())
        }
        return byPlugin.map { id, folders in
            let version = folders.first.map { $0.path.dropFirst(cache.count).split(separator: "/")[2] }.map(String.init)
            let parts = id.split(separator: "@").map(String.init)
            let folder = URL(fileURLWithPath: cache + "\(parts[1])/\(parts[0])/\(version ?? "")")
            let found = folders.compactMap { SkillScanner.inspect($0, tools: [.codex]) }
            return Plugin(id: id, tool: .codex, version: version, folder: folder, enabled: known[id] ?? true,
                          hooks: Self.hooks(folder, manifest: Self.json(folder.appendingPathComponent(".codex-plugin/plugin.json"))),
                          skills: SkillScanner.group(found, origin: .plugin(.codex, id)) { _ in nil })
        }
        .sorted { $0.id < $1.id }
    }

    private func cachedSkillFiles(_ id: String, cache: String) -> [String] {
        let parts = id.split(separator: "@").map(String.init)
        guard parts.count == 2 else { return [] }
        let base = URL(fileURLWithPath: cache + "\(parts[1])/\(parts[0])")
        let versions = (try? FileManager.default.contentsOfDirectory(
            at: base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        guard let newest = versions.max(by: { date($0) < date($1) }) else { return [] }
        return SkillScanner.find(in: newest.appendingPathComponent("skills"), tools: [.codex], depth: 2)
            .filter { $0.problem == nil }.map { $0.link.folder.appendingPathComponent("SKILL.md").path }
    }

    // MARK: Helpers

    static func json(_ url: URL) -> Value? { (try? Data(contentsOf: url)).flatMap { try? Value.json($0) } }
    static func strings(_ value: Value?) -> [String] {
        value?.string.map { [$0] } ?? value?.array?.compactMap(\.string) ?? []
    }
}
