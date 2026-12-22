import Foundation
import Testing
@testable import AtlasCore

@Suite struct SkillScannerTests {
    @Test func symlinkIsOneCopyWithTwoLinks() throws {
        let f = try Fixture()
        try f.skill(".agents/skills/copywriting")
        try f.link(".claude/skills/copywriting", to: ".agents/skills/copywriting")
        let skills = SkillScanner(home: f.home).standalone()
        #expect(skills.count == 1)
        let copy = try #require(skills.first?.copies.first)
        #expect(skills[0].copies.count == 1)
        #expect(copy.links.count == 2)
        #expect(copy.realFolder.path == f.url(".agents/skills/copywriting").path)
        #expect(copy.tools == [.claude, .codex, .antigravity])
        #expect(!skills[0].isDuplicated)
    }

    @Test func separateFoldersAreTwoCopies() throws {
        let f = try Fixture()
        try f.skill(".agents/skills/react-doctor")
        try f.skill(".codex/skills/react-doctor")
        let skill = try #require(SkillScanner(home: f.home).standalone().first)
        #expect(skill.copies.count == 2)
        #expect(skill.isDuplicated)
        #expect(!skill.tools.contains(.claude))
    }

    @Test func danglingSkillFileIsBroken() throws {
        let f = try Fixture()
        try f.link(".claude/skills/autoplan/SKILL.md", to: "gone/SKILL.md")
        let skill = try #require(SkillScanner(home: f.home).standalone().first)
        #expect(skill.isBroken)
        #expect(skill.tools.isEmpty)
        #expect(skill.copies[0].problem?.contains("gone/SKILL.md") == true)
    }

    @Test func danglingFolderAndEmptyFolderAreBroken() throws {
        let f = try Fixture()
        try f.link(".claude/skills/a", to: "nowhere")
        try FileManager.default.createDirectory(at: f.url(".claude/skills/b"), withIntermediateDirectories: true)
        let skills = SkillScanner(home: f.home).standalone()
        #expect(skills.map(\.name) == ["a", "b"])
        #expect(skills.allSatisfy { $0.isBroken })
    }

    @Test func hiddenFoldersAndLooseFilesAreSkipped() throws {
        let f = try Fixture()
        try f.skill(".claude/skills/.trash")
        try f.write(".claude/skills/README.md", "hi")
        #expect(SkillScanner(home: f.home).standalone().isEmpty)
    }

    @Test func codexFindsNestedAndBuiltInSkills() throws {
        let f = try Fixture()
        try f.skill(".codex/skills/runtime/slides")
        try f.skill(".codex/skills/.system/imagegen")
        let skills = SkillScanner(home: f.home).standalone()
        #expect(skills.map(\.name) == ["imagegen", "slides"])
        #expect(skills[0].origin == .codexBuiltIn)
        #expect(skills.allSatisfy { $0.tools == [.codex] })
    }

    @Test func folderNameIsTheKeyNotTheDisplayName() throws {
        let f = try Fixture()
        try f.skill(".claude/skills/expo-ui-swiftui", name: "Expo UI SwiftUI")
        #expect(SkillScanner(home: f.home).standalone().first?.name == "expo-ui-swiftui")
    }

    @Test func lockFileSuppliesSource() throws {
        let f = try Fixture()
        try f.skill(".agents/skills/ads")
        try f.skill(".agents/skills/mine")
        try f.write(".agents/.skill-lock.json", #"{"version":3,"skills":{"ads":{"source":"acme/skills"}}}"#)
        let skills = SkillScanner(home: f.home).standalone()
        #expect(skills.first { $0.name == "ads" }?.source == "acme/skills")
        #expect(skills.first { $0.name == "mine" }?.source == nil)
    }

    @Test func projectSkillsAreSeparate() throws {
        let f = try Fixture()
        try f.skill(".claude/skills/global")
        try f.skill("code/app/.claude/skills/local")
        try f.skill("code/app/.agents/skills/shared")
        let scanner = SkillScanner(home: f.home)
        #expect(scanner.standalone().map(\.name) == ["global"])
        let project = scanner.project(f.url("code/app"))
        #expect(project.map(\.name) == ["local", "shared"])
        #expect(project[0].tools == [.claude])
        #expect(project[1].tools == [.codex, .antigravity])
        #expect(project[0].origin == .project(f.url("code/app").path))
    }

    @Test func frontmatterForms() {
        #expect(Frontmatter.parse("---\ndescription: >-\n  one\n  two\nname: x\n---\nbody")["description"] == "one two")
        #expect(Frontmatter.parse("---\ndescription: \"say \\\"hi\\\": ok\"\n---\n")["description"] == "say \"hi\": ok")
        #expect(Frontmatter.parse("---\ndescription: 'it''s'\n---\n")["description"] == "it's")
        #expect(Frontmatter.parse("---\r\nname: win\r\n---\r\n")["name"] == "win")
        #expect(Frontmatter.parse("no frontmatter").isEmpty)
        #expect(Frontmatter.parse("---\nmetadata:\n  version: 1\nname: y\n---\n")["name"] == "y")
    }
}
