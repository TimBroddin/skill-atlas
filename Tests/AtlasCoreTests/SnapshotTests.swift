import Foundation
import Testing
@testable import AtlasCore

@Suite struct SnapshotTests {
    func skill(_ snapshot: Snapshot, _ name: String) throws -> Skill {
        try #require((snapshot.skills + snapshot.projectSkills).first { $0.name == name })
    }

    @Test func switchStates() throws {
        let f = try Fixture()
        try f.skill(".agents/skills/ads")
        try f.link(".claude/skills/ads", to: ".agents/skills/ads")
        try f.skill(".codex/skills/ads")
        try f.write(".claude/settings.json", #"{"skillOverrides":{"ads":"off"}}"#)
        try f.write(".codex/config.toml", "[[skills.config]]\npath = \"\(f.url(".codex/skills/ads").path)/SKILL.md\"\nenabled = false\n")
        let snapshot = Snapshot.load(home: f.home, project: nil, report: nil)
        let ads = try skill(snapshot, "ads")
        #expect(snapshot.state(of: ads, in: .claude) == .off)
        #expect(snapshot.state(of: ads, in: .codex) == .mixed)
        #expect(snapshot.state(of: ads, in: .antigravity) == .locked(isOn: true, reason: "Antigravity has no per-skill switch"))
    }

    @Test func codexSwitchCoversEveryCopyAndEveryLink() throws {
        let f = try Fixture()
        try f.skill(".agents/skills/ads")
        try f.skill("else/ads")
        try f.link(".codex/skills/ads", to: "else/ads")
        // An entry written by hand for the link, not the real folder.
        try f.write(".codex/config.toml", "[[skills.config]]\npath = \"\(f.url(".codex/skills/ads").path)/SKILL.md\"\nenabled = false\n")
        func load() -> Snapshot { .load(home: f.home, project: nil, report: nil) }
        var ads = try skill(load(), "ads")
        #expect(load().state(of: ads, in: .codex) == .mixed)
        try load().set(ads, in: .codex, enabled: false)
        #expect(load().state(of: ads, in: .codex) == .off)
        ads = try skill(load(), "ads")
        try load().set(ads, in: .codex, enabled: true)
        #expect(load().state(of: ads, in: .codex) == .on)
        #expect(CodexConfig(home: f.home).disabledPaths.isEmpty)
    }

    @Test func pluginSkillsAreLockedInClaude() throws {
        let f = try Fixture()
        try f.skill("p/skills/one")
        try f.write(".claude/plugins/installed_plugins.json",
            #"{"plugins":{"k@m":[{"scope":"user","installPath":"\#(f.url("p").path)"}]}}"#)
        try f.write(".claude/settings.json", #"{"enabledPlugins":{"k@m":true}}"#)
        let snapshot = Snapshot.load(home: f.home, project: nil, report: nil)
        let one = try #require(snapshot.plugins.first?.skills.first)
        #expect(snapshot.state(of: one, in: .claude) == .locked(isOn: true, reason: "Claude can only switch the whole plugin"))
        #expect(snapshot.state(of: one, in: .codex) == .notLoaded)
        #expect(throws: AtlasError.self) { try snapshot.set(one, in: .claude, enabled: false) }
    }

    @Test func codexPluginsAreNotGuessedUnlessAsked() throws {
        let f = try Fixture()
        try f.write(".codex/config.toml", "[plugins.\"kit@shop\"]\nenabled = true\n")
        try f.skill(".codex/plugins/cache/shop/kit/1.0/skills/draw")
        #expect(Snapshot.load(home: f.home, project: nil, report: nil).plugins.isEmpty)
        #expect(Snapshot.load(home: f.home, project: nil, report: nil, guessCodexPlugins: true).plugins.map(\.id) == ["kit@shop"])
        #expect(Snapshot.load(home: f.home, project: nil, report: CodexReport(skillFiles: ["/x/SKILL.md"])).plugins.isEmpty)
    }

    @Test func overlapsAreCountedPerTool() throws {
        let f = try Fixture()
        // Same name in a Claude plugin and as a standalone Claude skill: overlap.
        try f.skill("p/skills/seo"); try f.skill(".claude/skills/seo")
        // Same name, but each tool only sees one of them: no overlap.
        try f.skill(".claude/skills/solo"); try f.skill(".codex/skills/solo")
        // One folder reached twice: no overlap.
        try f.skill(".agents/skills/linked"); try f.link(".codex/skills/linked", to: ".agents/skills/linked")
        try f.write(".claude/plugins/installed_plugins.json",
            #"{"plugins":{"k@m":[{"scope":"user","installPath":"\#(f.url("p").path)"}]}}"#)
        try f.write(".claude/settings.json", #"{"enabledPlugins":{"k@m":true}}"#)
        #expect(Snapshot.load(home: f.home, project: nil, report: nil).overlaps == ["seo": [.claude]])
        try f.write(".claude/settings.json", #"{"enabledPlugins":{"k@m":false}}"#)
        #expect(Snapshot.load(home: f.home, project: nil, report: nil).overlaps.isEmpty)
    }

    @Test func codexEntriesByNameCount() throws {
        let f = try Fixture()
        try f.skill(".agents/skills/ads", name: "Ads Pro")
        try f.write(".codex/config.toml", "[[skills.config]]\nname = \"Ads Pro\"\nenabled = false\n")
        func load() -> Snapshot { .load(home: f.home, project: nil, report: nil) }
        let ads = try skill(load(), "ads")
        #expect(load().state(of: ads, in: .codex) == .off)
        try load().set(ads, in: .codex, enabled: true)
        #expect(load().state(of: ads, in: .codex) == .on)
        try load().set(ads, in: .codex, enabled: false)
        #expect(load().state(of: ads, in: .codex) == .off)
        #expect(try f.read(".codex/config.toml").contains("name = \"Ads Pro\"\nenabled = false"))
    }

    @Test func aSkillCodexStillLoadsIsNeverShownAsOff() throws {
        let f = try Fixture()
        let file = try f.skill(".agents/skills/ads")
        try f.write(".codex/config.toml", "[[skills.config]]\npath = \"\(file.path)\"\nenabled = false\n")
        let honest = Snapshot.load(home: f.home, project: nil, report: CodexReport(skillFiles: [file.path]))
        #expect(honest.state(of: try skill(honest, "ads"), in: .codex) == .mixed)
    }

    @Test func skillsOnlyCodexKnowsAboutAreListed() throws {
        let f = try Fixture()
        let nested = try f.skill(".agents/skills/group/inner")
        let local = try f.skill("app/.agents/skills/g/deep")
        try f.skill("app/.codex/skills/own")
        let report = CodexReport(skillFiles: [nested.path, local.path])
        let snapshot = Snapshot.load(home: f.home, project: f.url("app"), report: report)
        #expect(snapshot.skills.map(\.name) == ["inner"]) // and "group" isn't called broken
        #expect(snapshot.projectSkills.map(\.name) == ["deep", "own"])
        #expect(snapshot.skills[0].tools == [.codex])
        // Off means it leaves the report, but it must stay in the list.
        try snapshot.set(snapshot.skills[0], in: .codex, enabled: false)
        let after = Snapshot.load(home: f.home, project: nil, report: CodexReport(skillFiles: []))
        #expect(after.state(of: try skill(after, "inner"), in: .codex) == .off)
    }

    @Test func aDuplicateThatIsOffIsNoLongerADuplicate() throws {
        let f = try Fixture()
        try f.skill("p/skills/seo"); try f.skill(".claude/skills/seo")
        try f.write(".claude/plugins/installed_plugins.json",
            #"{"plugins":{"k@m":[{"scope":"user","installPath":"\#(f.url("p").path)"}]}}"#)
        try f.write(".claude/settings.json", #"{"enabledPlugins":{"k@m":true},"skillOverrides":{"seo":"off"}}"#)
        #expect(Snapshot.load(home: f.home, project: nil, report: nil).overlaps.isEmpty)
    }

    @Test func projectSkillSwitchesStayInTheProject() throws {
        let f = try Fixture()
        try f.skill("app/.claude/skills/local")
        let snapshot = Snapshot.load(home: f.home, project: f.url("app"), report: nil)
        let local = try skill(snapshot, "local")
        try snapshot.set(local, in: .claude, enabled: false)
        let after = Snapshot.load(home: f.home, project: f.url("app"), report: nil)
        #expect(after.state(of: local, in: .claude) == .off)
        #expect(!SkillScanner.exists(f.home.claudeSettings))
    }

    @Test func stillLoadedNoticesACopyCodexKept() throws {
        let f = try Fixture()
        let file = try f.skill(".codex/skills/ads")
        let skill = try skill(.load(home: f.home, project: nil, report: nil), "ads")
        #expect(CodexReport(skillFiles: [file.path]).loads(skill))
        #expect(!CodexReport(skillFiles: ["/x/SKILL.md"]).loads(skill))
    }
}
