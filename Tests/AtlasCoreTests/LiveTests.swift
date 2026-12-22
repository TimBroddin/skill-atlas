import Foundation
import Testing
@testable import AtlasCore

/// Checks against the real CLIs. Off by default: run with `ATLAS_LIVE=1 swift test --filter LiveTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_LIVE"] != nil))
struct LiveTests {
    /// Reads the real home folder. Writes nothing.
    @Test func realHomeSummary() async throws {
        let home = AtlasHome.current
        let skills = SkillScanner(home: home).standalone()
        let claude = skills.filter { $0.tools.contains(.claude) }
        print("LIVE claude standalone", claude.count, "broken", skills.filter(\.isBroken).count,
              "duplicated", skills.filter(\.isDuplicated).map(\.name))
        for plugin in PluginScanner(home: home).claude() where !plugin.skills.isEmpty || plugin.injectsItself {
            print("LIVE claude", plugin.id, plugin.skills.count, plugin.injectsItself ? "INJECTS" : "")
        }
        let runner = await CommandRunner.loginShell(home: home)
        let report = try await Updater(home: home, runner: runner).codexReport()
        let known = Set(skills.flatMap(\.copies).filter { $0.tools.contains(.codex) }.flatMap(\.links).map { $0.folder.path + "/SKILL.md" })
        print("LIVE codex report", report.skillFiles.count, "unknown to scanner",
              report.skillFiles.filter { !known.contains($0) && !$0.contains("/plugins/cache/") })
        for plugin in PluginScanner(home: home).codex(report: report) {
            print("LIVE codex", plugin.id, plugin.version ?? "-", plugin.skills.count, plugin.injectsItself ? "INJECTS" : "")
        }
        let scan = MCPScanner(home: home).global(plugins: PluginScanner(home: home).claude())
        print("LIVE mcp", Dictionary(grouping: scan.servers, by: \.tool).mapValues(\.count), scan.problems.map { "\(home.display($0.file)): \($0.reason)" })
        let projects = ProjectScanner(home: home).projects()
        print("LIVE projects", projects.count, "with setup", projects.filter(\.hasOwnSetup).count)
        let relations = projects.compactMap { InstructionFile.relation(InstructionScanner(home: home).project($0.folder)) }
        print("LIVE relations", Dictionary(grouping: relations, by: { "\($0)" }).mapValues(\.count))
    }

    /// Codex obeys a switch written by the app, including for symlinked skills and separate copies.
    @Test(arguments: ["real", "link"]) func codexObeysTheSwitch(kind: String) async throws {
        let f = try Fixture()
        try f.skill(".agents/skills/zebra-one")
        try f.skill(".codex/skills/zebra-one")
        try f.skill("elsewhere/zebra-two")
        try f.link(".codex/skills/zebra-two", to: "elsewhere/zebra-two")
        try f.skill(".agents/skills/zebra-control")
        let codex = ProcessInfo.processInfo.environment["ATLAS_CODEX_DIR"].map { $0 + ":" } ?? "" // skips version-manager shims, which need the real home
        let runner = CommandRunner(searchPath: codex + (await CommandRunner.loginShell(home: .current)).searchPath, home: f.home)
        let updater = Updater(home: f.home, runner: runner)
        func loaded() async throws -> [String] { try await updater.codexReport().skillFiles.filter { $0.contains("zebra") }.sorted() }
        print("LIVE before", kind, try await loaded().map(f.home.display))
        let copies = SkillScanner(home: f.home).standalone().filter { $0.name != "zebra-control" }.flatMap(\.copies)
        let paths = copies.flatMap { copy in kind == "real" ? [copy.skillFile.path] : copy.links.map { $0.folder.path + "/SKILL.md" } }
        try CodexConfig(home: f.home).setSkills(paths: paths, enabled: false)
        let after = try await loaded()
        print("LIVE after", kind, after.map(f.home.display))
        #expect(after.allSatisfy { $0.contains("zebra-control") } && !after.isEmpty)
    }

    /// A path entry added by the app beats an earlier entry by name, and nested skills are found and switched.
    @Test func codexNameEntriesAndNestedSkills() async throws {
        let f = try Fixture()
        try f.skill(".agents/skills/zebra", name: "Zebra Pro")
        try f.skill(".agents/skills/group/inner-zebra")
        try f.write(".codex/config.toml", "[[skills.config]]\nname = \"Zebra Pro\"\nenabled = false\n")
        let codex = ProcessInfo.processInfo.environment["ATLAS_CODEX_DIR"].map { $0 + ":" } ?? ""
        let updater = Updater(home: f.home, runner: CommandRunner(
            searchPath: codex + (await CommandRunner.loginShell(home: .current)).searchPath, home: f.home))
        func load() async throws -> Snapshot { .load(home: f.home, project: nil, report: try await updater.codexReport()) }
        func find(_ s: Snapshot, _ n: String) throws -> Skill { try #require(s.skills.first { $0.name == n }) }

        var now = try await load()
        #expect(now.state(of: try find(now, "zebra"), in: .codex) == .off)
        #expect(!now.report!.loads(try find(now, "zebra")))
        try now.set(try find(now, "zebra"), in: .codex, enabled: true)
        try now.set(try find(now, "inner-zebra"), in: .codex, enabled: false)
        now = try await load()
        #expect(now.report!.loads(try find(now, "zebra")))
        #expect(now.state(of: try find(now, "zebra"), in: .codex) == .on)
        #expect(!now.report!.loads(try find(now, "inner-zebra")))
        #expect(now.state(of: try find(now, "inner-zebra"), in: .codex) == .off)
    }
}
