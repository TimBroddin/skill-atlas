import Foundation
import Testing
@testable import AtlasCore

@Suite struct UpdaterTests {
    /// A stand-in CLI that records how it was called.
    func fakeCLI(_ f: Fixture, _ name: String, _ body: String) throws {
        let file = try f.write("bin/\(name)", "#!/bin/sh\necho \"$@\" >> \"\(f.url("calls").path)\"\n\(body)\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    /// A stand-in `npx skills` that reports a version, then runs `body` for any other command.
    func fakeSkills(_ f: Fixture, version: String = "1.12.2", _ body: String) throws {
        try fakeCLI(f, "npx", "case \"$*\" in *--version) echo \(version); exit 0;; esac\n\(body)")
    }
    func calls(_ f: Fixture) throws -> [String] {
        try f.read("calls").split(separator: "\n").map(String.init).filter { !$0.hasSuffix("--version") }
    }
    func runner(_ f: Fixture) -> CommandRunner { CommandRunner(searchPath: f.url("bin").path + ":/usr/bin:/bin", home: f.home) }

    @Test func checkReadsEachSkillsStatus() async throws {
        let f = try Fixture()
        try f.write("answer.json", """
        Fetching 2 sources…
        [
          {"name": "ads", "status": "outdated"},
          {"name": "Expo UI", "status": "up_to_date"},
          {"name": "clerk", "status": "failed", "error": "No network"},
          {"name": "old", "status": "skipped", "reason": "Deleted upstream"},
          {"name": "mine", "status": "modified"}
        ]
        """)
        try fakeSkills(f, "cat '\(f.url("answer.json").path)'; exit 1")
        #expect(try await Updater(home: f.home, runner: runner(f)).check() == [
            "ads": .outdated, "Expo UI": .upToDate, "clerk": .unknown("No network"),
            "old": .unknown("Deleted upstream"), "mine": .edited,
        ])
        #expect(try calls(f) == ["--yes skills@^1.12.2 check -g --json"])
    }

    @Test func stoppingWhileACommandRunsWaitsForIt() async throws {
        let f = try Fixture()
        try fakeCLI(f, "slow", "sleep 1; echo finished > \"\(f.url("done").path)\"")
        let runner = runner(f)
        let task = Task { try await runner.run("slow", []) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        #expect(try await task.value.status == 0)
        #expect(try f.read("done") == "finished\n")
    }

    @Test func aTimeoutStopsGrandchildrenToo() async throws {
        let f = try Fixture()
        try fakeCLI(f, "slow", "(sleep 2; echo late > \"\(f.url("late").path)\") & wait")
        await #expect(throws: AtlasError.self) { try await runner(f).run("slow", [], timeout: 0.5) }
        try await Task.sleep(for: .seconds(3))
        #expect(!SkillScanner.exists(f.url("late")))
    }

    @Test func anUpdateThatChangedNothingIsAnError() async throws {
        let f = try Fixture()
        try f.skill(".agents/skills/ads")
        try f.write(".agents/.skill-lock.json", #"{"skills":{"ads":{"source":"a/b","updatedAt":"1"}}}"#)
        try fakeSkills(f, "echo 'No installed skills found matching: ads'")
        let error = await #expect(throws: AtlasError.self) { try await Updater(home: f.home, runner: runner(f)).updateSkill("ads") }
        #expect(error?.message.contains("No installed skills") == true)
    }

    @Test func lockNamesMayDifferFromFolderNames() async throws {
        let f = try Fixture()
        try f.skill(".agents/skills/expo-ui-swiftui")
        try f.write(".agents/.skill-lock.json", #"{"skills":{"Expo UI SwiftUI":{"source":"expo/skills","updatedAt":"1"}}}"#)
        let skill = try #require(SkillScanner(home: f.home).standalone().first)
        #expect(skill.source == "expo/skills")
        #expect(skill.lockName == "Expo UI SwiftUI")
        try fakeSkills(f, "echo '{\"skills\":{\"Expo UI SwiftUI\":{\"updatedAt\":\"2\"}}}' > '\(f.home.skillLock.path)'")
        try await Updater(home: f.home, runner: runner(f)).updateSkill("Expo UI SwiftUI", folder: "expo-ui-swiftui")
        #expect(try calls(f) == ["--yes skills@^1.12.2 update Expo UI SwiftUI -g"])
    }

    @Test func failedCheckIsAnErrorNotAnEmptyList() async throws {
        let f = try Fixture()
        try fakeSkills(f, "echo 'network down' >&2; exit 1")
        let error = await #expect(throws: AtlasError.self) { try await Updater(home: f.home, runner: runner(f)).check() }
        #expect(error?.message.contains("network down") == true)
    }

    /// In old releases `check` installs updates instead of listing them.
    @Test(arguments: ["1.5.18", "1.12.1", "garbage"]) func oldSkillsToolIsRefused(version: String) async throws {
        let f = try Fixture()
        try f.skill(".agents/skills/ads")
        try fakeSkills(f, version: version, "")
        let updater = Updater(home: f.home, runner: runner(f))
        await #expect(throws: AtlasError.self) { try await updater.check() }
        await #expect(throws: AtlasError.self) { try await updater.updateSkill("ads") }
        #expect(try calls(f).isEmpty)
    }

    @Test(arguments: ["1.12.2", "1.13.0"]) func newerSkillsToolIsAccepted(version: String) async throws {
        let f = try Fixture()
        try fakeSkills(f, version: version, "echo '[]'")
        #expect(try await Updater(home: f.home, runner: runner(f)).check().isEmpty)
    }

    @Test func missingToolHasAReadableError() async throws {
        let f = try Fixture()
        let error = await #expect(throws: AtlasError.self) { try await runner(f).run("codex-nope", []) }
        #expect(error?.message == "Couldn't find “codex-nope”. Is it installed?")
    }

    @Test func aHangingToolIsStopped() async throws {
        let f = try Fixture()
        try fakeCLI(f, "slow", "sleep 30")
        let start = Date()
        await #expect(throws: AtlasError.self) { try await runner(f).run("slow", [], timeout: 0.5) }
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func largeOutputDoesNotDeadlock() async throws {
        let f = try Fixture()
        try fakeCLI(f, "big", "head -c 400000 /dev/zero | tr '\\0' x; head -c 400000 /dev/zero | tr '\\0' y >&2")
        let result = try await runner(f).run("big", [])
        #expect(result.output.count == 400_000)
        #expect(result.errors.count == 400_000)
    }

    @Test func updatingBacksUpFirst() async throws {
        let f = try Fixture()
        try f.skill(".agents/skills/ads")
        try fakeSkills(f, "echo changed > \"\(f.url(".agents/skills/ads/SKILL.md").path)\"; echo '{\"skills\":{\"ads\":{\"updatedAt\":\"2\"}}}' > '\(f.home.skillLock.path)'")
        try await Updater(home: f.home, runner: runner(f)).updateSkill("ads")
        #expect(try calls(f) == ["--yes skills@^1.12.2 update ads -g"])
        let backups = try FileManager.default.contentsOfDirectory(at: f.home.backups, includingPropertiesForKeys: nil)
        #expect(backups.count == 1)
        #expect(try String(contentsOf: backups[0].appendingPathComponent("SKILL.md"), encoding: .utf8).contains("Does things"))
    }

    @Test(arguments: ["-rf", "", "a/../b"])
    func suspiciousNamesAreRefused(name: String) async throws {
        let f = try Fixture()
        try fakeSkills(f, "")
        await #expect(throws: AtlasError.self) { try await Updater(home: f.home, runner: runner(f)).updateSkill(name) }
        #expect(!FileManager.default.fileExists(atPath: f.url("calls").path))
    }

    @Test func pluginCommands() async throws {
        let f = try Fixture()
        try fakeCLI(f, "claude", "")
        let updater = Updater(home: f.home, runner: runner(f))
        try await updater.setPlugin("a@b", enabled: false)
        try await updater.setPlugin("a@b", enabled: true)
        try await updater.updatePlugin("a@b")
        #expect(try f.read("calls") == "plugin disable a@b\nplugin enable a@b\nplugin update a@b\n")
    }
}
