import Foundation
import Testing
@testable import AtlasCore

/// Switching something inherited for one project only.
@Suite struct ProjectChoiceTests {
    let f: Fixture
    let local = "code/app/.claude/settings.local.json"

    init() throws {
        f = try Fixture()
        try f.skill(".claude/skills/a"); try f.skill(".codex/skills/codex-only"); try f.skill("code/app/.claude/skills/own")
        try f.skill("p/skills/one")
        try f.write(".claude/plugins/installed_plugins.json",
            #"{"plugins":{"k@m":[{"scope":"user","installPath":"\#(f.url("p").path)"}]}}"#)
        try f.write(".claude/settings.json", #"{"enabledPlugins":{"k@m":true}}"#)
        try f.write("code/app/x", ""); try f.write("code/other/x", "")
    }

    func load(_ project: String? = "code/app") -> Snapshot { .load(home: f.home, project: project.map { f.url($0) }, report: nil) }
    func skill(_ s: Snapshot, _ name: String = "a") throws -> Skill { try #require((s.skills + s.projectSkills).first { $0.name == name }) }

    @Test func offInOneProjectOnly() throws {
        let global = try f.read(".claude/settings.json")
        var s = load()
        #expect(s.choice(for: try skill(s)) == ProjectChoice(own: nil, fallback: true, fallbackIsShared: false))
        try s.setHere(try skill(s), to: false)
        s = load()
        #expect(s.choice(for: try skill(s))?.own == false)
        #expect(s.state(of: try skill(s), in: .claude) == .locked(isOn: false, reason: Snapshot.projectDecides))
        #expect(load(nil).state(of: try skill(s), in: .claude) == .on)
        #expect(load("code/other").state(of: try skill(s), in: .claude) == .on)
        #expect(try f.read(".claude/settings.json") == global)
    }

    @Test func onInOneProjectOnlyAndBack() throws {
        try f.write(".claude/settings.json", #"{"skillOverrides":{"a":"off"}}"#)
        try f.write(local, "{\n  \"model\": \"opus\"\n}\n")
        var s = load()
        #expect(s.choice(for: try skill(s)) == ProjectChoice(own: nil, fallback: false, fallbackIsShared: false))
        try s.setHere(try skill(s), to: true)
        s = load()
        #expect(s.state(of: try skill(s), in: .claude) == .locked(isOn: true, reason: Snapshot.projectDecides))
        #expect(load("code/other").state(of: try skill(s), in: .claude) == .off)
        try s.setHere(try skill(s), to: nil)
        #expect(try f.read(local) == "{\n  \"model\": \"opus\"\n}\n")
        #expect(load().state(of: try skill(s), in: .claude) == .off)
    }

    /// A choice that matches the current global switch must survive that switch changing later.
    @Test func aChoiceIsWrittenEvenWhenItChangesNothingYet() throws {
        try load().setHere(try skill(load()), to: true)
        #expect(load().choice(for: try skill(load()))?.own == true)
        try load(nil).set(try skill(load(nil)), in: .claude, enabled: false)
        #expect(load().state(of: try skill(load()), in: .claude) == .locked(isOn: true, reason: Snapshot.projectDecides))
    }

    @Test func theProjectsSharedSettingsAreTheFallback() throws {
        let shared = #"{"skillOverrides":{"a":"off"},"enabledPlugins":{"k@m":false}}"#
        try f.write("code/app/.claude/settings.json", shared)
        var s = load()
        let expected = ProjectChoice(own: nil, fallback: false, fallbackIsShared: true)
        #expect(s.choice(for: try skill(s)) == expected)
        #expect(s.choice(for: s.plugins[0]) == expected)
        try s.setHere(try skill(s), to: true); try s.setHere(s.plugins[0], to: true)
        s = load()
        #expect(s.state(of: try skill(s), in: .claude) == .on && s.plugins[0].enabled)
        #expect(try f.read("code/app/.claude/settings.json") == shared)
    }

    @Test func wholePluginsToo() throws {
        let global = try f.read(".claude/settings.json")
        var s = load()
        #expect(s.choice(for: s.plugins[0]) == ProjectChoice(own: nil, fallback: true, fallbackIsShared: false))
        try s.setHere(s.plugins[0], to: false)
        #expect(try f.read(local).contains(#""k@m": false"#)) // a real false, not text
        s = load()
        #expect(!s.plugins[0].enabled && s.plugins[0].isSetByProject)
        #expect(s.choice(for: s.plugins[0])?.own == false)
        #expect(load("code/other").plugins[0].enabled && load(nil).plugins[0].enabled)
        #expect(try f.read(".claude/settings.json") == global)
        try s.setHere(s.plugins[0], to: nil)
        #expect(load().plugins[0].enabled && load().choice(for: load().plugins[0])?.own == nil)
    }

    @Test func onlyOfferedWhereItWorks() throws {
        #expect(load(nil).choice(for: try skill(load(nil))) == nil)
        #expect(load(nil).choice(for: load(nil).plugins[0]) == nil)
        let s = load()
        #expect(s.choice(for: try skill(s, "codex-only")) == nil) // Codex ignores project switches
        #expect(s.choice(for: try skill(s, "own")) == nil) // its normal switch is already for this project
        #expect(s.choice(for: s.plugins[0].skills[0]) == nil) // Claude switches the whole plugin
        #expect(throws: AtlasError.self) { try s.setHere(try skill(s, "codex-only"), to: false) }
        #expect(!SkillScanner.exists(f.url(local)))
    }

    @Test func otherSettingsSurviveAndDamagedFilesAreLeftAlone() throws {
        let before = "{\n  \"permissions\": {\"allow\": [\"Bash(ls:*)\"]},\n  \"enabledPlugins\": {\"z@m\": true}\n}\n"
        try f.write(local, before)
        try load().setHere(load().plugins[0], to: false)
        #expect(try f.read(local) == before.replacingOccurrences(of: "true}", with: "true, \"k@m\": false}"))
        try load().setHere(load().plugins[0], to: nil)
        #expect(try f.read(local) == before)
        try f.write(local, "{ broken")
        #expect(throws: AtlasError.self) { try load().setHere(load().plugins[0], to: false) }
        #expect(try f.read(local) == "{ broken")
    }
}
