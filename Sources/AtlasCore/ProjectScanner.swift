import Foundation

public struct Project: Sendable, Hashable, Identifiable {
    public let folder: URL
    /// Whether it has skills, instructions or MCP servers of its own.
    public let hasOwnSetup: Bool
    public var id: String { folder.path }
    public var path: String { folder.path }
    public var name: String { folder.lastPathComponent }
}

/// Projects Claude and Codex already know about. The disk is not searched.
public struct ProjectScanner: Sendable {
    let home: AtlasHome
    public init(home: AtlasHome) { self.home = home }

    public func projects() -> [Project] {
        let claude = PluginScanner.json(home.claudeState)?["projects"]?.object ?? [:]
        let codex = CodexConfig(home: home).value?["projects"]?.object ?? [:]
        return Set(claude.keys).union(codex.keys)
            .filter { $0 != home.url.path && $0 != "/" && SkillScanner.isFolder(URL(fileURLWithPath: $0)) }
            .map { path in
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                let markers = InstructionScanner.projectFiles.map(\.path)
                    + [".mcp.json", ".codex/config.toml", ".agents/mcp_config.json"]
                let own = !(claude[path]?["mcpServers"]?.object ?? [:]).isEmpty
                    || markers.contains { SkillScanner.exists(folder.appendingPathComponent($0)) }
                    || !SkillScanner(home: home).project(folder).isEmpty
                return Project(folder: folder, hasOwnSetup: own)
            }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
