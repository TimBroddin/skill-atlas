import Foundation

public enum SwitchState: Sendable, Hashable {
    case notLoaded, on, off
    /// Codex loads some copies and not others.
    case mixed
    case locked(isOn: Bool, reason: String)
}

/// Everything on disk at one moment, plus the rules for reading and changing switches.
public struct Snapshot: Sendable {
    public let home: AtlasHome
    public let project: URL?
    public var skills: [Skill] = []
    public var projectSkills: [Skill] = []
    public var plugins: [Plugin] = []
    public var instructions: [InstructionFile] = []
    public var servers = MCPScan()
    /// With a project selected: what it gets from outside its own folder.
    public var inheritedInstructions: [InstructionFile] = []
    public var inheritedServers = MCPScan()
    /// Skill names a tool finds in more than one folder, with the tools affected.
    public var overlaps: [String: Set<Tool>] = [:]
    var claudeOff: Set<String> = []
    var claudeOffInProject: Set<String> = []
    var claudeLayers = ClaudeSettings.Layers()
    var codex: CodexConfig?
    /// What Codex itself last said it loads.
    public private(set) var report: CodexReport?

    public static func empty(home: AtlasHome) -> Snapshot { Snapshot(home: home, project: nil) }

    /// `guessCodexPlugins` looks through Codex's plugin cache when there is no report. That can list plugins Codex doesn't load.
    public static func load(home: AtlasHome, project: URL?, report: CodexReport?, guessCodexPlugins: Bool = false) -> Snapshot {
        var snapshot = Snapshot(home: home, project: project)
        let plugins = PluginScanner(home: home)
        snapshot.report = report
        let config = CodexConfig(home: home)
        snapshot.codex = config
        let scanner = SkillScanner(home: home)
        snapshot.skills = scanner.standalone()
        snapshot.projectSkills = project.map { scanner.project($0) } ?? []
        let extras = snapshot.unknownToScanner(config: config)
        if !extras.global.isEmpty { snapshot.skills = scanner.standalone(extras: extras.global) }
        if let project, !extras.project.isEmpty { snapshot.projectSkills = scanner.project(project, extras: extras.project) }
        snapshot.plugins = plugins.claude(project: project) + (report != nil || guessCodexPlugins ? plugins.codex(report: report) : [])
        snapshot.instructions = project.map(InstructionScanner(home: home).project) ?? InstructionScanner(home: home).global()
        snapshot.servers = project.map(MCPScanner(home: home).project) ?? MCPScanner(home: home).global(plugins: snapshot.plugins)
        if let project {
            snapshot.inheritedInstructions = InstructionScanner(home: home).inherited(by: project)
            snapshot.inheritedServers = MCPScanner(home: home).global(plugins: snapshot.plugins)
        }
        snapshot.claudeOff = ClaudeSettings(home: home).disabledSkills()
        snapshot.claudeOffInProject = ClaudeSettings(home: home, project: project).disabledSkills()
        snapshot.claudeLayers = ClaudeSettings(home: home, project: project).layers()
        snapshot.overlaps = snapshot.findOverlaps()
        return snapshot
    }

    /// Skill folders Codex loads, or has switched off, that the scan missed.
    private func unknownToScanner(config: CodexConfig) -> (global: [URL], project: [URL]) {
        let known = Set((skills + projectSkills).flatMap(\.copies).flatMap(Self.files))
        let reported = Set(report?.skillFiles ?? [])
        let own = [home.path(".codex").path + "/", home.sharedSkills.path + "/"]
        let cache = home.path(".codex/plugins/cache").path + "/"
        let projectPath = project.map { $0.path + "/" }
        var result: (global: [URL], project: [URL]) = ([], [])
        for path in reported.union(config.disabledPaths).sorted() where !known.contains(path) && !path.hasPrefix(cache) {
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
            guard SkillScanner.exists(URL(fileURLWithPath: path)),
                  !known.contains(SkillScanner.realFolder(folder).appendingPathComponent("SKILL.md").path) else { continue }
            if let projectPath, path.hasPrefix(projectPath) {
                result.project.append(folder)
            } else if reported.contains(path) || own.contains(where: path.hasPrefix) {
                result.global.append(folder)
            }
        }
        return result
    }

    private func findOverlaps() -> [String: Set<Tool>] {
        var folders: [Tool: [String: Set<String>]] = [:]
        for skill in skills + projectSkills + plugins.filter(\.enabled).flatMap(\.skills) {
            for copy in skill.copies {
                for tool in copy.tools where !isOff(copy, of: skill, in: tool) { folders[tool, default: [:]][skill.name, default: []].insert(copy.id) }
            }
        }
        var result: [String: Set<Tool>] = [:]
        for (tool, names) in folders {
            for (name, places) in names where places.count > 1 { result[name, default: []].insert(tool) }
        }
        return result
    }

    public static let projectDecides = "This project's own settings decide this"

    public func overlappingTools(_ skill: Skill) -> Set<Tool> { (overlaps[skill.name] ?? []).intersection(skill.tools) }

    public func state(of skill: Skill, in tool: Tool) -> SwitchState {
        guard skill.tools.contains(tool) else { return .notLoaded }
        switch tool {
        case .antigravity:
            return .locked(isOn: true, reason: "Antigravity has no per-skill switch")
        case .claude:
            if case .plugin(_, let id) = skill.origin {
                return .locked(isOn: plugins.first { $0.id == id && $0.tool == .claude }?.enabled ?? false,
                               reason: "Claude can only switch the whole plugin")
            }
            if case .project = skill.origin { return claudeOffInProject.contains(skill.name) ? .off : .on }
            let isOff = claudeOff.contains(skill.name), isOffHere = claudeOffInProject.contains(skill.name)
            if isOff != isOffHere { return .locked(isOn: !isOffHere, reason: Self.projectDecides) }
            return isOff ? .off : .on
        case .codex:
            let copies = codexCopies(skill)
            let off = copies.filter { isOff($0, of: skill, in: .codex) }
            let loaded = Set(report?.skillFiles ?? [])
            // Believe Codex over its config: a copy it still loads isn't off.
            let reallyOff = off.count { loaded.isDisjoint(with: Self.files($0)) }
            return off.isEmpty ? .on : reallyOff == copies.count ? .off : .mixed
        }
    }

    /// Writes the switch to the tool's own config. Load a new snapshot afterwards.
    public func set(_ skill: Skill, in tool: Tool, enabled: Bool) throws {
        switch state(of: skill, in: tool) {
        case .notLoaded: throw AtlasError("\(tool.label) doesn't load \(skill.name).")
        case .locked(_, let reason): throw AtlasError("\(reason).")
        case .on, .off, .mixed: break
        }
        if tool == .claude {
            var folder: URL?
            if case .project = skill.origin { folder = project }
            try ClaudeSettings(home: home, project: folder).setSkill(skill.name, enabled: enabled)
        } else {
            try CodexConfig(home: home).setSkills(codexCopies(skill).map { Self.target($0, of: skill) }, enabled: enabled)
        }
    }

    // MARK: Only in this project

    /// What the selected project does with an inherited skill. nil where that can't be chosen:
    /// Codex ignores skill switches in project settings, and Claude only switches whole plugins.
    public func choice(for skill: Skill) -> ProjectChoice? {
        guard project != nil, skill.origin == .standalone, skill.tools.contains(.claude) else { return nil }
        return claudeLayers.choice(.skill(skill.name))
    }

    public func choice(for plugin: Plugin) -> ProjectChoice? {
        guard project != nil, plugin.tool == .claude else { return nil }
        return claudeLayers.choice(.plugin(plugin.id))
    }

    /// Switches an inherited skill for this project only. nil goes back to following the other settings.
    public func setHere(_ skill: Skill, to enabled: Bool?) throws {
        guard choice(for: skill) != nil else { throw AtlasError("\(skill.name) can't be switched for one project.") }
        try ClaudeSettings(home: home, project: project).setHere(.skill(skill.name), to: enabled)
    }

    public func setHere(_ plugin: Plugin, to enabled: Bool?) throws {
        guard choice(for: plugin) != nil else { throw AtlasError("\(plugin.shortName) can't be switched for one project.") }
        try ClaudeSettings(home: home, project: project).setHere(.plugin(plugin.id), to: enabled)
    }

    private func isOff(_ copy: SkillCopy, of skill: Skill, in tool: Tool) -> Bool {
        switch tool {
        case .antigravity: false
        case .claude:
            switch state(of: skill, in: .claude) {
            case .off, .locked(isOn: false, _): true
            default: false
            }
        case .codex: codex?.isOff(Self.target(copy, of: skill)) ?? false
        }
    }

    private static func target(_ copy: SkillCopy, of skill: Skill) -> CodexConfig.Target {
        let name = copy.declaredName ?? skill.name
        if case .plugin(_, let id) = skill.origin {
            return .init(paths: files(copy), names: ["\(id.split(separator: "@").first ?? ""):\(name)"])
        }
        return .init(paths: files(copy), names: [name])
    }

    private func codexCopies(_ skill: Skill) -> [SkillCopy] { skill.copies.filter { $0.tools.contains(.codex) } }

    /// Every path that leads to this copy's SKILL.md.
    static func files(_ copy: SkillCopy) -> [String] {
        var seen = Set<String>()
        return ([copy.skillFile.path] + copy.links.map { $0.folder.appendingPathComponent("SKILL.md").path })
            .filter { seen.insert($0).inserted }
    }
}

extension CodexReport {
    /// Whether Codex still loads any copy of this skill.
    public func loads(_ skill: Skill) -> Bool {
        !Set(skillFiles).isDisjoint(with: skill.copies.flatMap(Snapshot.files))
    }
}
