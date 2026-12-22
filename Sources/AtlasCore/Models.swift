import Foundation

public enum Tool: String, CaseIterable, Sendable, Identifiable, Hashable {
    case claude, codex, antigravity
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }
}

public struct AtlasError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Every location the app reads or writes, derived from one injected home folder.
public struct AtlasHome: Sendable, Hashable {
    public let url: URL
    public init(_ url: URL) { self.url = url }
    public static var current: AtlasHome { AtlasHome(FileManager.default.homeDirectoryForCurrentUser) }

    public func path(_ relative: String) -> URL { url.appendingPathComponent(relative) }
    public var claudeSettings: URL { path(".claude/settings.json") }
    public var claudeState: URL { path(".claude.json") }
    public var installedPlugins: URL { path(".claude/plugins/installed_plugins.json") }
    public var codexConfig: URL { path(".codex/config.toml") }
    public var skillLock: URL { path(".agents/.skill-lock.json") }
    public var sharedSkills: URL { path(".agents/skills") }
    public var backups: URL { path("Library/Application Support/SkillAtlas/Backups") }

    /// Only the owner may look inside: backups can contain credentials.
    public func prepareBackups() throws {
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// Shortens a path for display: `~/.claude/skills`.
    public func display(_ url: URL) -> String { display(url.path) }
    public func display(_ path: String) -> String {
        let base = self.url.path
        if path == base { return "~" }
        return path.hasPrefix(base + "/") ? "~" + path.dropFirst(base.count) : path
    }
}

/// One place a tool finds a skill. Several links can lead to the same copy.
public struct SkillLink: Sendable, Hashable, Identifiable {
    public let folder: URL
    public let tools: Set<Tool>
    public let isSymlink: Bool
    public var id: String { folder.path }
}

/// One real folder on disk.
public struct SkillCopy: Sendable, Hashable, Identifiable {
    public let realFolder: URL
    public var links: [SkillLink]
    /// Why no tool can load this copy, or nil when it is fine.
    public let problem: String?
    /// The `name` in SKILL.md. Codex goes by this; Claude goes by the folder.
    public let declaredName: String?

    public init(realFolder: URL, links: [SkillLink], problem: String? = nil, declaredName: String? = nil) {
        self.declaredName = declaredName
        self.realFolder = realFolder
        self.links = links
        self.problem = problem
    }

    public var id: String { realFolder.path }
    public var skillFile: URL { realFolder.appendingPathComponent("SKILL.md") }
    public var tools: Set<Tool> { problem == nil ? links.reduce(into: []) { $0.formUnion($1.tools) } : [] }
}

public enum SkillOrigin: Sendable, Hashable {
    case standalone
    case codexBuiltIn
    case project(String)
    case plugin(Tool, String)
}

/// One row: all copies sharing a name within one origin.
public struct Skill: Sendable, Hashable, Identifiable {
    /// The folder name, which is the key the tools use.
    public let name: String
    public let summary: String
    public let origin: SkillOrigin
    /// The repository recorded in the skills lock file, if any.
    public let source: String?
    /// Its name in the lock file, which can differ from the folder name.
    public let lockName: String?
    public let copies: [SkillCopy]

    public init(name: String, summary: String, origin: SkillOrigin, source: String? = nil, lockName: String? = nil, copies: [SkillCopy]) {
        self.lockName = lockName
        self.name = name
        self.summary = summary
        self.origin = origin
        self.source = source
        self.copies = copies
    }

    public var id: String {
        switch origin {
        case .standalone: "standalone|\(name)"
        case .codexBuiltIn: "builtin|\(name)"
        case .project(let path): "project|\(path)|\(name)"
        case .plugin(let tool, let plugin): "plugin|\(tool.rawValue)|\(plugin)|\(name)"
        }
    }
    public var tools: Set<Tool> { copies.reduce(into: []) { $0.formUnion($1.tools) } }
    public var isBroken: Bool { copies.allSatisfy { $0.problem != nil } }
    public var isDuplicated: Bool { copies.count { $0.problem == nil } > 1 }
}

public struct PluginHook: Sendable, Hashable, Identifiable {
    public let event: String
    public let matcher: String?
    public let command: String
    public var id: String { "\(event)|\(matcher ?? "")|\(command)" }
    /// These two events can add text to the model's context without being asked.
    public var addsContext: Bool { event == "SessionStart" || event == "UserPromptSubmit" }
}

public struct Plugin: Sendable, Hashable, Identifiable {
    public let id: String
    public let tool: Tool
    public let version: String?
    public let folder: URL?
    public let enabled: Bool
    /// The selected project's settings give a different answer than the global ones.
    public var isSetByProject = false
    public let hooks: [PluginHook]
    public let skills: [Skill]

    public var shortName: String { id.split(separator: "@").first.map(String.init) ?? id }
    public var marketplace: String? { id.split(separator: "@").dropFirst().last.map(String.init) }
    public var injectsItself: Bool { hooks.contains { $0.addsContext } }
}
