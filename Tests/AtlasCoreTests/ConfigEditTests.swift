import Foundation
import Testing
@testable import AtlasCore

@Suite struct ClaudeSettingsTests {
    let sample = """
    {
      "$schema": "https://x",
      "nested": { "skillOverrides": { "ads": "off" } },
      "note": "quote \\" and } and skillOverrides",
      "list": [1, 2,   3],
      "last": true
    }

    """

    @Test func offThenOnRestoresTheOriginalBytes() throws {
        let f = try Fixture()
        try f.write(".claude/settings.json", sample)
        let settings = ClaudeSettings(home: f.home)
        try settings.setSkill("ads", enabled: false)
        let edited = try f.read(".claude/settings.json")
        #expect(edited.contains("\"list\": [1, 2,   3]"))
        #expect(try Value.json(Data(edited.utf8))["skillOverrides"]?["ads"]?.string == "off")
        #expect(!settings.isSkillOn("ads"))
        try settings.setSkill("ads", enabled: true)
        #expect(try f.read(".claude/settings.json") == sample)
        #expect(settings.isSkillOn("ads"))
    }

    @Test func otherOverridesSurvive() throws {
        let f = try Fixture()
        try f.write(".claude/settings.json", #"{"skillOverrides":{"a":"name-only","b":"off","c":"off"},"z":1}"#)
        let settings = ClaudeSettings(home: f.home)
        for name in ["b", "c"] { try settings.setSkill(name, enabled: true) }
        try settings.setSkill("d", enabled: false)
        let value = try Value.json(Data(f.read(".claude/settings.json").utf8))
        #expect(value["skillOverrides"] == .object(["a": .string("name-only"), "d": .string("off")]))
        #expect(value["z"] == .number(1))
    }

    @Test(arguments: [nil, "", "{}", "{\n}\n"] as [String?])
    func missingOrEmptyFileBecomesValid(content: String?) throws {
        let f = try Fixture()
        if let content { try f.write(".claude/settings.json", content) }
        try ClaudeSettings(home: f.home).setSkill("a \"b\" é", enabled: false)
        let value = try Value.json(Data(f.read(".claude/settings.json").utf8))
        #expect(value["skillOverrides"]?["a \"b\" é"]?.string == "off")
    }

    @Test func invalidFileIsLeftAlone() throws {
        let f = try Fixture()
        try f.write(".claude/settings.json", "{ // comment\n}")
        #expect(throws: AtlasError.self) { try ClaudeSettings(home: f.home).setSkill("a", enabled: false) }
        #expect(try f.read(".claude/settings.json") == "{ // comment\n}")
    }

    @Test func aRepeatedKeyIsRefusedRatherThanLosingASwitch() throws {
        let f = try Fixture()
        let text = #"{"skillOverrides":{"a":"off","b":"off"},"skillOverrides":{"a":"off"}}"#
        try f.write(".claude/settings.json", text)
        let settings = ClaudeSettings(home: f.home)
        let before = settings.disabledSkills()
        try? settings.setSkill("a", enabled: true)
        #expect(settings.disabledSkills().subtracting(["a"]) == before.subtracting(["a"]))
    }

    @Test func projectSkillsUseTheLocalFile() throws {
        let f = try Fixture()
        try f.write("app/.claude/settings.json", #"{"skillOverrides":{"x":"off"}}"#)
        let settings = ClaudeSettings(home: f.home, project: f.url("app"))
        #expect(!settings.isSkillOn("x"))
        try settings.setSkill("x", enabled: true)
        #expect(settings.isSkillOn("x"))
        #expect(try f.read("app/.claude/settings.json") == #"{"skillOverrides":{"x":"off"}}"#)
        try settings.setSkill("y", enabled: false)
        #expect(try f.read("app/.claude/settings.local.json").contains("\"y\": \"off\""))
        #expect(!FileManager.default.fileExists(atPath: f.home.claudeSettings.path))
    }
}

@Suite struct CodexConfigTests {
    let sample = """
    # my config
    model = "x"
    notes = \"\"\"
    [[skills.config]]
    path = "/s/ads/SKILL.md"
    enabled = false
    \"\"\"
    args = [
      "[not a header]",
    ]

    [[skills.config]]
    path = "/s/old/SKILL.md"
    enabled = false

    # about features
    [features]
    a = true

    """

    @Test func offThenOnRestoresTheOriginalBytes() throws {
        let f = try Fixture()
        try f.write(".codex/config.toml", sample)
        #expect(CodexConfig(home: f.home).disabledPaths == ["/s/old/SKILL.md"])
        try CodexConfig(home: f.home).setSkills(paths: ["/s/ads/SKILL.md", "/t/ads/SKILL.md"], enabled: false)
        #expect(CodexConfig(home: f.home).disabledPaths == ["/s/old/SKILL.md", "/s/ads/SKILL.md", "/t/ads/SKILL.md"])
        try CodexConfig(home: f.home).setSkills(paths: ["/s/ads/SKILL.md", "/t/ads/SKILL.md"], enabled: true)
        #expect(try f.read(".codex/config.toml") == sample)
    }

    @Test func disablingTwiceAddsOneEntry() throws {
        let f = try Fixture()
        for _ in 0..<2 { try CodexConfig(home: f.home).setSkills(paths: ["/a/SKILL.md"], enabled: false) }
        #expect(try f.read(".codex/config.toml").components(separatedBy: "[[skills.config]]").count == 2)
    }

    @Test func existingEntryIsReused() throws {
        let f = try Fixture()
        try f.write(".codex/config.toml", "[[skills.config]]\nenabled = true # keep\npath = '/a/SKILL.md'\nextra = 1\n")
        try CodexConfig(home: f.home).setSkills(paths: ["/a/SKILL.md"], enabled: false)
        #expect(try f.read(".codex/config.toml") == "[[skills.config]]\nenabled = false # keep\npath = '/a/SKILL.md'\nextra = 1\n")
        try CodexConfig(home: f.home).setSkills(paths: ["/a/SKILL.md"], enabled: true)
        #expect(try f.read(".codex/config.toml") == "[[skills.config]]\nenabled = true # keep\npath = '/a/SKILL.md'\nextra = 1\n")
    }

    @Test func commentsInsideAnEntrySurvive() throws {
        let f = try Fixture()
        try f.write(".codex/config.toml", "[[skills.config]]\n# too noisy\npath = \"/a/SKILL.md\"\nenabled = false\n")
        try CodexConfig(home: f.home).setSkills(paths: ["/a/SKILL.md"], enabled: true)
        #expect(try f.read(".codex/config.toml").contains("# too noisy"))
        #expect(CodexConfig(home: f.home).disabledPaths.isEmpty)
    }

    @Test func pathsWithQuotesAreEscaped() throws {
        let f = try Fixture()
        let path = #"/a "b"\c/SKILL.md"#
        try CodexConfig(home: f.home).setSkills(paths: [path], enabled: false)
        #expect(CodexConfig(home: f.home).disabledPaths == [path])
    }

    @Test func windowsLineEndingsSurvive() throws {
        let f = try Fixture()
        try f.write(".codex/config.toml", "model = \"x\"\r\n[tui]\r\na = 1\r\n")
        try CodexConfig(home: f.home).setSkills(paths: ["/a/SKILL.md"], enabled: false)
        let text = try f.read(".codex/config.toml")
        #expect(text.unicodeScalars.filter { $0 == "\n" }.count == text.unicodeScalars.filter { $0 == "\r" }.count)
        #expect(CodexConfig(home: f.home).disabledPaths == ["/a/SKILL.md"])
    }

    @Test func inlineSkillsFormIsRefusedNotBroken() throws {
        let f = try Fixture()
        let text = "[skills]\nconfig = [{ path = \"/a/SKILL.md\", enabled = false }]\n"
        try f.write(".codex/config.toml", text)
        #expect(throws: AtlasError.self) { try CodexConfig(home: f.home).setSkills(paths: ["/b/SKILL.md"], enabled: false) }
        #expect(try f.read(".codex/config.toml") == text)
    }

    @Test func brokenTOMLIsRejected() {
        #expect(throws: AtlasError.self) { try Value.toml(Data("a = [1, \nb = ".utf8)) }
        #expect(throws: AtlasError.self) { try Value.toml(Data("a = 1\na = 2\n".utf8)) }
    }
}

@Suite struct SafeFileTests {
    let accept: @Sendable (Data) throws -> Void = { _ in }

    @Test func symlinkAndPermissionsSurviveAndABackupIsMade() throws {
        let f = try Fixture()
        try f.write("dotfiles/c.json", "old")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.url("dotfiles/c.json").path)
        try f.link("c.json", to: "dotfiles/c.json")
        try SafeFile.edit(f.url("c.json"), backups: f.url("b"), validate: accept) { _ in "new" }
        #expect(SkillScanner.linkTarget(f.url("c.json")) != nil)
        #expect(try f.read("dotfiles/c.json") == "new")
        let mode = try FileManager.default.attributesOfItem(atPath: f.url("dotfiles/c.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let backups = try FileManager.default.contentsOfDirectory(at: f.url("b"), includingPropertiesForKeys: nil)
        #expect(try backups.map { try String(contentsOf: $0, encoding: .utf8) } == ["old"])
    }

    @Test func aChangeByAnotherProgramAborts() throws {
        let f = try Fixture()
        let file = try f.write("c.json", "old")
        #expect(throws: AtlasError.self) {
            try SafeFile.edit(file, backups: f.url("b"), validate: accept) { _ in
                try Data("theirs".utf8).write(to: file)
                return "mine"
            }
        }
        #expect(try f.read("c.json") == "theirs")
    }

    @Test func anInvalidResultIsNeverWritten() throws {
        let f = try Fixture()
        let file = try f.write("c.json", "{}")
        #expect(throws: (any Error).self) {
            try SafeFile.edit(file, backups: f.url("b"), validate: { _ = try Value.json($0) }) { _ in "{" }
        }
        #expect(try f.read("c.json") == "{}")
    }

    @Test func danglingLinkIsRefused() throws {
        let f = try Fixture()
        try f.link("c.json", to: "gone.json")
        #expect(throws: AtlasError.self) {
            try SafeFile.edit(f.url("c.json"), backups: f.url("b"), validate: accept) { _ in "x" }
        }
    }
}
