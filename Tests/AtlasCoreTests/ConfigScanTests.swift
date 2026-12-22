import Foundation
import Testing
@testable import AtlasCore

@Suite struct ConfigScanTests {
    @Test func projectsAreTheUnionOfBothToolsThatExist() throws {
        let f = try Fixture()
        for name in ["one", "two"] { try f.write("code/\(name)/x", "") }
        let one = f.url("code/one").path, two = f.url("code/two").path
        try f.write(".claude.json", #"{"projects":{"\#(one)":{},"/gone":{},"\#(f.root.path)":{}}}"#)
        try f.write(".codex/config.toml", "[projects.\"\(one)\"]\ntrust_level = \"trusted\"\n[projects.\"\(two)\"]\ntrust_level = \"trusted\"\n")
        #expect(ProjectScanner(home: f.home).projects().map(\.path) == [one, two])
    }

    @Test func instructionStates() throws {
        let f = try Fixture()
        try f.write(".claude/CLAUDE.md", "\n")
        try f.write("app/CLAUDE.md", "@AGENTS.md\n")
        try f.write("app/AGENTS.md", "Rules")
        try f.write("b/CLAUDE.md", "one"); try f.write("b/AGENTS.md", "two")
        try f.write("c/CLAUDE.md", "same"); try f.write("c/AGENTS.md", "same")
        let scanner = InstructionScanner(home: f.home)
        let global = scanner.global()
        #expect(global.map(\.name) == ["CLAUDE.md"])
        #expect(global[0].isEmpty && global[0].tool == "Claude")
        let app = scanner.project(f.url("app"))
        #expect(app.map(\.name) == ["CLAUDE.md", "AGENTS.md"])
        #expect(app[0].imports == ["AGENTS.md"])
        #expect(InstructionFile.relation(app) == .imported)
        #expect(InstructionFile.relation(scanner.project(f.url("b"))) == .differ)
        #expect(InstructionFile.relation(scanner.project(f.url("c"))) == .same)
        #expect(InstructionFile.relation(global) == nil)
        try f.write(".codex/AGENTS.md", "")
        #expect(InstructionFile.relation(scanner.global()) == .same) // both effectively empty
    }

    @Test func importsIgnoreEmailsAndCode() {
        #expect(InstructionFile.imports(in: "mail me@x.com\n`@nope.md`\n```\n@also/nope.md\n```\nsee @docs/a.md.\n") == ["docs/a.md"])
    }

    @Test func serversFromAllTools() throws {
        let f = try Fixture()
        let app = f.url("app").path
        try f.write("app/.mcp.json", #"{"mcpServers":{"proj":{"command":"npx","args":["-y","thing"]}}}"#)
        try f.write("app/.codex/config.toml", "[mcp_servers.cxproj]\nurl = \"https://c\"\n")
        try f.write(".claude.json", #"{"mcpServers":{"apex":{"type":"http","url":"https://a","headers":{"Authorization":"Bearer abc"}}},"projects":{"\#(app)":{"mcpServers":{"mine":{"command":"x"}}}}}"#)
        try f.write(".codex/config.toml", "[mcp_servers.pencil]\ncommand = \"p\"\nenabled = false\n[mcp_servers.pencil.tools.t]\na = 1\n")
        try f.write(".gemini/config/mcp_config.json", #"{"mcpServers":{"g":{"serverUrl":"https://g","disabled":true}}}"#)
        let scanner = MCPScanner(home: f.home)
        let global = scanner.global()
        #expect(global.servers.map(\.name) == ["apex", "pencil", "g"])
        #expect(global.servers.map(\.tool) == [.claude, .codex, .antigravity])
        #expect(global.servers.map(\.enabled) == [true, false, false])
        #expect(global.servers[0].details == [MCPDetail(label: "Authorization", value: "Bearer abc", isSecret: true)])
        #expect(global.problems.isEmpty)
        #expect(scanner.project(f.url("app")).servers.map(\.name) == ["mine", "proj", "cxproj"])
    }

    @Test func pluginServersMayLiveInAReferencedFile() throws {
        let f = try Fixture()
        try f.write("p/.claude-plugin/plugin.json", #"{"mcpServers":"./sub/.mcp.json"}"#)
        try f.write("p/sub/.mcp.json", #"{"mcpServers":{"rc":{"url":"https://rc"}}}"#)
        let plugin = Plugin(id: "rc@m", tool: .claude, version: nil, folder: f.url("p"), enabled: true, hooks: [], skills: [])
        let servers = MCPScanner(home: f.home).global(plugins: [plugin]).servers
        #expect(servers.map(\.name) == ["rc"])
        #expect(servers.first?.plugin == "rc")
        #expect(servers.first?.file.lastPathComponent == ".mcp.json")
    }

    @Test func emptyAndBrokenConfigsAreReported() throws {
        let f = try Fixture()
        try f.write(".gemini/config/mcp_config.json", "")
        try f.write(".codex/config.toml", "a = [")
        let result = MCPScanner(home: f.home).global()
        #expect(result.servers.isEmpty)
        #expect(result.problems.map(\.reason) == ["Not valid TOML", "Empty file"])
    }

    @Test(arguments: [
        (["--api-key", "sk-123", "run"], "--api-key •••••• run"),
        (["--token=abc", "x"], "--token=•••••• x"),
        (["https://u:p@h/x?api_key=zzz&a=1"], "https://••••••@h/x?api_key=••••••&a=••••••"),
        (["-H", "Authorization: Bearer abc"], "-H Authorization: ••••••"),
        (["API_TOKEN=abc", "ok"], "API_TOKEN=•••••• ok"),
        (["--key", "AbCd1234secret"], "--key ••••••"),
        (["-e", "OPENAI_KEY=sk-proj-abc", "-e", "GITHUB_PAT=ghp_x"], "-e OPENAI_KEY=•••••• -e GITHUB_PAT=••••••"),
        (["https://h/mcp?key=AIzaabc&k=sk-proj-1#x"], "https://h/mcp?key=••••••&k=••••••"),
        (["-c", "server --token hunter2abc --port 80"], "-c server --token •••••• --port 80"),
        (["--header", "Authorization: Token hunter2abc"], "--header Authorization: ••••••"),
        (["--header", "Cookie: a=1; b=secret two"], "--header Cookie: ••••••"),
        (["curl -H \"X-Api-Key: abc def\" https://h"], "curl -H \"X-Api-Key: ••••••\" https://h"),
        (["prefix:sk-abcdefghijklmnop"], "prefix:••••••"),
        (["ghp_abcdefghijklmnopqrstuvwxyz0123"], "••••••"),
        (["-y", "@scope/pkg@latest", "/Users/me/token-tool/index.js"], "-y @scope/pkg@latest /Users/me/token-tool/index.js"),
    ])
    func argumentsAreMasked(args: [String], expected: String) {
        #expect(Secrets.mask(arguments: args).joined(separator: " ") == expected)
    }

    @Test func urlPathTokensAreMasked() {
        #expect(Secrets.mask("https://mcp.x.com/s/9f8a7b6c5d4e3f2a1b0c9d8e7f6a5b4c/mcp") == "https://mcp.x.com/s/••••••/mcp")
        #expect(Secrets.mask("https://mcp.linear.app/mcp") == "https://mcp.linear.app/mcp")
    }
}
