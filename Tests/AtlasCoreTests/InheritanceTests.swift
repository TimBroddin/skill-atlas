import Foundation
import Testing
@testable import AtlasCore

@Suite struct InheritanceTests {
    func load(_ f: Fixture, _ project: String? = "code/app") -> Snapshot {
        .load(home: f.home, project: project.map { f.url($0) }, report: nil)
    }

    @Test func aProjectListsItsOwnAndTheGlobalThings() throws {
        let f = try Fixture()
        try f.skill(".claude/skills/everywhere"); try f.skill("code/app/.claude/skills/own")
        try f.write(".claude/CLAUDE.md", "global"); try f.write("code/app/CLAUDE.md", "own")
        try f.write(".claude.json", #"{"mcpServers":{"g":{"url":"https://g"}}}"#)
        try f.write("code/app/.mcp.json", #"{"mcpServers":{"p":{"url":"https://p"}}}"#)
        let project = load(f)
        #expect(project.projectSkills.map(\.name) == ["own"])
        #expect(project.skills.map(\.name) == ["everywhere"])
        #expect(project.instructions.map(\.text) == ["own"])
        #expect(project.inheritedInstructions.map(\.text) == ["global"])
        #expect(project.servers.servers.map(\.name) == ["p"])
        #expect(project.inheritedServers.servers.map(\.name) == ["g"])
        let everywhere = load(f, nil)
        #expect(everywhere.instructions.map(\.text) == ["global"])
        #expect(everywhere.inheritedInstructions.isEmpty && everywhere.inheritedServers.servers.isEmpty)
    }

    @Test func parentFoldersPassOnClaudeInstructions() throws {
        let f = try Fixture()
        try f.write("code/CLAUDE.md", "team"); try f.write("CLAUDE.md", "home")
        try f.write("code/AGENTS.md", "not in the same repository")
        try f.write("code/app/x", "")
        #expect(load(f).inheritedInstructions.map(\.text) == ["home", "team"])
    }

    @Test func codexInheritsWithinItsRepositoryOnly() throws {
        let f = try Fixture()
        try f.write("AGENTS.md", "outside")
        try f.write("code/.git/HEAD", ""); try f.write("code/AGENTS.md", "repo root")
        try f.write("code/app/x", "")
        #expect(load(f).inheritedInstructions.map(\.text) == ["repo root"])
        try f.write("code/app/.git/HEAD", "") // its own repository now
        #expect(load(f).inheritedInstructions.isEmpty)
    }

    @Test func aProjectOverrideShowsAndIsNotSilentlyChanged() throws {
        let f = try Fixture()
        try f.skill(".claude/skills/a"); try f.skill(".claude/skills/b")
        try f.write("code/app/.claude/settings.json", #"{"skillOverrides":{"a":"off"}}"#)
        let project = load(f)
        let a = project.skills[0], b = project.skills[1]
        #expect(project.state(of: a, in: .claude) == .locked(isOn: false, reason: "This project's own settings decide this"))
        #expect(project.state(of: b, in: .claude) == .on)
        #expect(load(f, nil).state(of: a, in: .claude) == .on)
        // Switching an inherited skill changes it everywhere, not in the project.
        try project.set(b, in: .claude, enabled: false)
        #expect(load(f, nil).state(of: b, in: .claude) == .off)
        #expect(!SkillScanner.exists(f.url("code/app/.claude/settings.local.json")))
    }

    @Test func pluginsFollowTheProjectsSettings() throws {
        let f = try Fixture()
        try f.skill("p/skills/one")
        try f.write(".claude/plugins/installed_plugins.json",
            #"{"plugins":{"k@m":[{"scope":"user","installPath":"\#(f.url("p").path)"}]}}"#)
        try f.write(".claude/settings.json", #"{"enabledPlugins":{"k@m":false}}"#)
        try f.write("code/app/.claude/settings.json", #"{"enabledPlugins":{"k@m":true}}"#)
        #expect(load(f, nil).plugins[0].enabled == false)
        let plugin = load(f).plugins[0]
        #expect(plugin.enabled)
        #expect(plugin.isSetByProject)
        try f.write("code/app/.claude/settings.local.json", #"{"enabledPlugins":{"k@m":false}}"#)
        #expect(load(f).plugins[0].enabled == false)
        #expect(!load(f).plugins[0].isSetByProject) // same as everywhere
    }
}
