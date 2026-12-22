import Foundation

public struct MCPDetail: Sendable, Hashable, Identifiable {
    public let label: String
    public let value: String
    public let isSecret: Bool
    public var id: String { label }
    public init(label: String, value: String, isSecret: Bool) {
        self.label = label; self.value = value; self.isSecret = isSecret
    }
}

public struct MCPServer: Sendable, Hashable, Identifiable {
    public let name: String
    public let tool: Tool
    public let enabled: Bool
    /// The command line or URL exactly as configured. Show `maskedTarget` unless asked.
    public let target: String
    public let maskedTarget: String
    public let details: [MCPDetail]
    public let file: URL
    /// The plugin that brings it, if any.
    public let plugin: String?
    public var id: String { "\(tool.rawValue)|\(file.path)|\(plugin ?? "")|\(name)" }
}

public struct ConfigProblem: Sendable, Hashable, Identifiable {
    public let file: URL
    public let reason: String
    public var id: String { file.path }
}

public struct MCPScan: Sendable, Hashable {
    public var servers: [MCPServer] = []
    public var problems: [ConfigProblem] = []
}

public struct MCPScanner: Sendable {
    let home: AtlasHome
    public init(home: AtlasHome) { self.home = home }

    public func global(plugins: [Plugin] = []) -> MCPScan {
        var scan = MCPScan()
        read(home.claudeState, .claude, into: &scan) { $0["mcpServers"] }
        for plugin in plugins where plugin.tool == .claude && plugin.enabled {
            guard let folder = plugin.folder else { continue }
            let own = PluginScanner.json(folder.appendingPathComponent(".mcp.json"))
            let file = folder.appendingPathComponent(".mcp.json")
            add(own?["mcpServers"] ?? own, .claude, file: file, plugin: plugin.shortName, into: &scan)
            let manifest = folder.appendingPathComponent(".claude-plugin/plugin.json")
            let declared = PluginScanner.json(manifest)?["mcpServers"]
            if declared?.object != nil { add(declared, .claude, file: manifest, plugin: plugin.shortName, into: &scan) }
            for path in PluginScanner.strings(declared) {
                let other = folder.appendingPathComponent(path).standardizedFileURL
                guard other.path != file.standardizedFileURL.path, let value = PluginScanner.json(other) else { continue }
                add(value["mcpServers"] ?? value, .claude, file: other, plugin: plugin.shortName, into: &scan)
            }
        }
        read(home.codexConfig, .codex, into: &scan) { $0["mcp_servers"] }
        for path in [".gemini/config/mcp_config.json", ".gemini/antigravity/mcp_config.json", ".gemini/antigravity-ide/mcp_config.json"] {
            read(home.path(path), .antigravity, into: &scan) { $0["mcpServers"] }
        }
        return scan
    }

    public func project(_ folder: URL) -> MCPScan {
        var scan = MCPScan()
        read(home.claudeState, .claude, into: &scan) { $0["projects"]?[folder.path]?["mcpServers"] }
        read(folder.appendingPathComponent(".mcp.json"), .claude, into: &scan) { $0["mcpServers"] }
        read(folder.appendingPathComponent(".codex/config.toml"), .codex, into: &scan) { $0["mcp_servers"] }
        read(folder.appendingPathComponent(".agents/mcp_config.json"), .antigravity, into: &scan) { $0["mcpServers"] }
        return scan
    }

    private func read(_ file: URL, _ tool: Tool, into scan: inout MCPScan, pick: (Value) -> Value?) {
        guard let data = try? Data(contentsOf: file) else {
            if SkillScanner.exists(file) { scan.problems.append(ConfigProblem(file: file, reason: "Can't be opened")) }
            return
        }
        guard !String(decoding: data, as: UTF8.self).allSatisfy({ $0.isWhitespace || $0 == "\0" }) else {
            scan.problems.append(ConfigProblem(file: file, reason: "Empty file"))
            return
        }
        let isTOML = file.pathExtension == "toml"
        guard let value = try? isTOML ? Value.toml(data) : Value.json(data) else {
            scan.problems.append(ConfigProblem(file: file, reason: "Not valid \(isTOML ? "TOML" : "JSON")"))
            return
        }
        add(pick(value), tool, file: file, plugin: nil, into: &scan)
    }

    private func add(_ servers: Value?, _ tool: Tool, file: URL, plugin: String?, into scan: inout MCPScan) {
        for (name, server) in (servers?.object ?? [:]).sorted(by: { $0.key < $1.key }) where server.object != nil {
            let command = server["command"]?.string
            let arguments = PluginScanner.strings(server["args"])
            let url = (server["url"] ?? server["serverUrl"] ?? server["httpUrl"])?.string
            let secrets = ["env", "headers", "http_headers"].flatMap { key in
                (server[key]?.object ?? [:]).sorted { $0.key < $1.key }
                    .map { MCPDetail(label: $0.key, value: $0.value.string ?? "", isSecret: true) }
            }
            scan.servers.append(MCPServer(
                name: name, tool: tool,
                enabled: server["enabled"]?.bool ?? !(server["disabled"]?.bool ?? false),
                target: url ?? ([command ?? ""] + arguments).joined(separator: " "),
                maskedTarget: url.map(Secrets.mask) ?? Secrets.mask(arguments: [command ?? ""] + arguments).joined(separator: " "),
                details: secrets, file: file, plugin: plugin))
        }
    }
}
