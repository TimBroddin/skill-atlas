import Foundation
import Testing
@testable import AtlasCore

@Suite struct PluginScannerTests {
    func install(_ f: Fixture, _ id: String, at path: String) throws {
        try f.write(".claude/plugins/installed_plugins.json",
            #"{"version":2,"plugins":{"\#(id)":[{"scope":"user","version":"1.2","installPath":"\#(f.url(path).path)"}]}}"#)
    }

    @Test func manifestPathsMayBeSkillsOrFoldersOfSkills() throws {
        let f = try Fixture()
        try install(f, "mk@shop", at: "p")
        try f.write("p/.claude-plugin/plugin.json", #"{"name":"mk","skills":["./deep/one","./many"]}"#)
        try f.skill("p/deep/one"); try f.skill("p/many/two"); try f.skill("p/many/three"); try f.skill("p/skills/four")
        try f.skill("p/examples/ignored")
        let plugin = try #require(PluginScanner(home: f.home).claude().first)
        #expect(plugin.skills.map(\.name) == ["four", "one", "three", "two"])
        #expect(plugin.version == "1.2")
        #expect(plugin.shortName == "mk")
    }

    @Test func marketplaceEntryIsUsedWithoutManifest() throws {
        let f = try Fixture()
        try install(f, "example-skills@anthropic", at: "p")
        try f.write("p/.claude-plugin/marketplace.json",
            #"{"plugins":[{"name":"docs","skills":["./skills/pdf"]},{"name":"example-skills","skills":["./skills/art"]}]}"#)
        try f.skill("p/skills/pdf"); try f.skill("p/skills/art")
        #expect(PluginScanner(home: f.home).claude().first?.skills.map(\.name) == ["art"])
    }

    @Test func enabledComesFromSettings() throws {
        let f = try Fixture()
        try install(f, "a@b", at: "p")
        try f.write(".claude/settings.json", #"{"enabledPlugins":{"a@b":false}}"#)
        #expect(PluginScanner(home: f.home).claude().first?.enabled == false)
    }

    @Test(arguments: [("SessionStart", true), ("UserPromptSubmit", true), ("PostToolUse", false)])
    func onlyContextHooksCountAsInjecting(event: String, expected: Bool) throws {
        let f = try Fixture()
        try install(f, "a@b", at: "p")
        try f.write("p/hooks/hooks.json",
            #"{"hooks":{"\#(event)":[{"matcher":"x|y","hooks":[{"type":"command","command":"bash","args":["go.sh"]}]}]}}"#)
        let plugin = try #require(PluginScanner(home: f.home).claude().first)
        #expect(plugin.injectsItself == expected)
        #expect(plugin.hooks.map(\.event) == [event])
        #expect(plugin.hooks.first?.command == "bash go.sh")
    }

    @Test func codexReportResolvesRoots() throws {
        let text = "Intro\n### Skill roots\n- `r0` = `/h/.codex/skills`\n- `r7` = `/h/.codex/plugins/cache/shop/kit`\n### Available skills\n- ads: Run ads (well). (file: r0/ads/SKILL.md)\n- kit:draw: (file: r7/1.0/skills/draw/SKILL.md)\n- abs: x (file: /abs (1)/s/SKILL.md)\n"
        let json = try JSONSerialization.data(withJSONObject: [["content": [["text": text]]]])
        #expect(try CodexReport.parse(json).skillFiles ==
            ["/h/.codex/skills/ads/SKILL.md", "/h/.codex/plugins/cache/shop/kit/1.0/skills/draw/SKILL.md", "/abs (1)/s/SKILL.md"])
    }

    @Test func codexReportIgnoresTheHeadingInsideOtherPrompts() throws {
        let decoy = "Skills are listed under\n### Available skills\nwhen present."
        let real = "### Available skills\n- ads: x (file: /s/ads/SKILL.md)"
        let json = try JSONSerialization.data(withJSONObject: [decoy, real, decoy])
        #expect(try CodexReport.parse(json).skillFiles == ["/s/ads/SKILL.md"])
        #expect(throws: AtlasError.self) { try CodexReport.parse(JSONSerialization.data(withJSONObject: [decoy])) }
    }

    @Test func codexReportWithoutSkillsIsAnError() {
        #expect(throws: AtlasError.self) { try CodexReport.parse(Data("[]".utf8)) }
    }

    @Test func codexPluginsUseReportPlusDisabledEntries() throws {
        let f = try Fixture()
        try f.write(".codex/config.toml", """
        [plugins."kit@shop"]
        enabled = true
        [[skills.config]]
        path = "\(f.url(".codex/plugins/cache/shop/kit/1.0/skills/off/SKILL.md").path)"
        enabled = false
        """)
        let on = try f.skill(".codex/plugins/cache/shop/kit/1.0/skills/draw")
        try f.skill(".codex/plugins/cache/shop/kit/1.0/skills/off")
        let plugins = PluginScanner(home: f.home).codex(report: CodexReport(skillFiles: [on.path]))
        #expect(plugins.map(\.id) == ["kit@shop"])
        #expect(plugins.first?.version == "1.0")
        #expect(plugins.first?.skills.map(\.name) == ["draw", "off"])
    }
}
