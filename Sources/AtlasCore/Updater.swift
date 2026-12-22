import Foundation

public enum UpdateStatus: Sendable, Hashable {
    case outdated, upToDate
    /// No update, but the files were changed locally.
    case edited
    /// Couldn't be checked, and why.
    case unknown(String)
}

public struct Updater: Sendable {
    let home: AtlasHome
    let runner: CommandRunner

    public init(home: AtlasHome, runner: CommandRunner) {
        self.home = home
        self.runner = runner
    }

    /// In older releases `skills check` could install updates instead of listing them, and npx picks an old release
    /// by itself when Node is old. So ask for a known-good version and make sure that is what runs.
    private static let package = "skills@^1.12.2"
    private static let minimum = [1, 12, 2]

    private func verifySkillsTool() async throws {
        let result = try await runner.run("npx", ["--yes", Self.package, "--version"], timeout: 180)
        guard result.status == 0 else { throw CommandRunner.failure("npx skills", result) }
        let parts = result.output.firstMatch(of: /(\d+)\.(\d+)\.(\d+)/).map { [$0.1, $0.2, $0.3].compactMap { Int($0) } } ?? []
        guard parts.count == 3, !parts.lexicographicallyPrecedes(Self.minimum) else {
            throw AtlasError("The skills tool is too old to use safely (needs 1.12.2). Updating Node.js usually fixes this.")
        }
    }

    /// The state of every tracked shared skill, by lock-file name. Changes nothing.
    public func check() async throws -> [String: UpdateStatus] {
        try await verifySkillsTool()
        let result = try await runner.run("npx", ["--yes", Self.package, "check", "-g", "--json"], timeout: 300)
        // Progress lines come first. It also exits 1 when updates exist, so go by the list.
        guard let list = Self.trailingList(result.output) else { throw CommandRunner.failure("skills check", result) }
        return list.reduce(into: [:]) { statuses, item in
            guard let name = item["name"]?.string else { return }
            statuses[name] = switch item["status"]?.string {
            case "outdated": .outdated
            case "up_to_date": .upToDate
            case "modified": .edited
            default: .unknown((item["error"] ?? item["reason"])?.string ?? item["status"]?.string ?? "Unknown")
            }
        }
    }

    private static func trailingList(_ output: String) -> [Value]? {
        let lines = output.components(separatedBy: "\n")
        for index in lines.indices where lines[index].hasPrefix("[") {
            if let list = try? Value.json(Data(lines[index...].joined(separator: "\n").utf8)).array { return list }
        }
        return nil
    }

    /// Updates one shared skill, keeping a copy of the old version. `folder` is only needed when it differs from the lock name.
    /// Runs without `-y`, so a skill that fails the tool's security audit is refused rather than installed.
    public func updateSkill(_ name: String, folder: String? = nil) async throws {
        try Self.verify(name)
        let folder = folder ?? name
        try Self.verify(folder)
        let location = home.sharedSkills.appendingPathComponent(folder)
        guard SkillScanner.isFolder(location) else { throw AtlasError("\(folder) isn't in \(home.display(home.sharedSkills)).") }
        try await verifySkillsTool()
        try home.prepareBackups()
        try FileManager.default.copyItem(at: SkillScanner.realFolder(location),
                                         to: home.backups.appendingPathComponent("\(SafeFile.stamp())-\(folder)"))
        let before = lockEntry(name)
        let result = try await runner.check("npx", ["--yes", Self.package, "update", name, "-g"], timeout: 300)
        // It exits 0 even when it finds nothing to do, so check that it recorded a change.
        guard lockEntry(name) != before else { throw CommandRunner.failure("skills update", result) }
    }

    private func lockEntry(_ name: String) -> Value? { PluginScanner.json(home.skillLock)?["skills"]?[name] }

    public func updatePlugin(_ id: String) async throws {
        try Self.verify(id)
        try await runner.check("claude", ["plugin", "update", id])
    }

    public func setPlugin(_ id: String, enabled: Bool) async throws {
        try Self.verify(id)
        try await runner.check("claude", ["plugin", enabled ? "enable" : "disable", id])
    }

    public func codexReport(in folder: URL? = nil) async throws -> CodexReport {
        let result = try await runner.run("codex", ["debug", "prompt-input", "x"], in: folder, timeout: 60)
        guard result.status == 0 else { throw CommandRunner.failure("codex", result) }
        return try CodexReport.parse(Data(result.output.utf8))
    }

    /// Names come from files on disk, so don't let one pass as an option or a path.
    private static func verify(_ name: String) throws {
        guard name.wholeMatch(of: /[\w@.][\w@.\- ]*/) != nil, !name.contains("..") else {
            throw AtlasError("“\(name)” isn't a name this app will pass to a command.")
        }
    }
}
