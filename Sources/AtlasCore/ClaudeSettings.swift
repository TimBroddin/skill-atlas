import Foundation

/// What one project does with something it inherits.
public struct ProjectChoice: Sendable, Hashable {
    /// Set in this project's personal settings. nil follows `fallback`.
    public let own: Bool?
    /// What applies when the project makes no choice of its own.
    public let fallback: Bool
    /// Whether `fallback` comes from the settings the project shares with others, not from the global ones.
    public let fallbackIsShared: Bool
}

/// Reads and writes Claude's switches for skills (`skillOverrides`) and plugins (`enabledPlugins`).
/// With a project, writes go to that project's personal settings file.
public struct ClaudeSettings: Sendable {
    let home: AtlasHome
    let project: URL?

    public init(home: AtlasHome, project: URL? = nil) {
        self.home = home
        self.project = project
    }

    private var localFile: URL? { project?.appendingPathComponent(".claude/settings.local.json") }
    /// Most specific first: the first file that mentions a skill decides.
    private var files: [URL] {
        [localFile, project?.appendingPathComponent(".claude/settings.json"), home.claudeSettings].compactMap { $0 }
    }

    /// The names that are switched off, after applying every settings file.
    public func disabledSkills() -> Set<String> {
        var merged: [String: Value] = [:]
        for file in files.reversed() {
            merged.merge(PluginScanner.json(file)?["skillOverrides"]?.object ?? [:]) { $1 }
        }
        return Set(merged.filter { $0.value.string == "off" }.keys)
    }

    public func isSkillOn(_ name: String) -> Bool { !disabledSkills().contains(name) }

    public func setSkill(_ name: String, enabled: Bool) throws {
        let file = localFile ?? home.claudeSettings
        try write(file, .skill(name), enabled: enabled ? nil : false)
        // A broader file may still switch it off, so say "on" out loud here.
        if enabled, !isSkillOn(name) { try write(file, .skill(name), enabled: true) }
    }

    // MARK: One project

    enum Item {
        case skill(String), plugin(String)

        var path: [String] {
            switch self {
            case .skill(let name): ["skillOverrides", name]
            case .plugin(let id): ["enabledPlugins", id]
            }
        }
        func value(_ enabled: Bool) -> Value {
            if case .skill = self { .string(enabled ? "on" : "off") } else { .bool(enabled) }
        }
        func isOn(_ value: Value) -> Bool {
            if case .skill = self { value.string != "off" } else { value.bool ?? false }
        }
        /// Unlisted skills are on; unlisted plugins are off.
        var isOnByDefault: Bool { if case .skill = self { true } else { false } }
    }

    /// The three settings files, read once.
    struct Layers: Sendable {
        var personal: Value?, shared: Value?, global: Value?

        func choice(_ item: Item) -> ProjectChoice {
            func look(_ file: Value?) -> Bool? { file?[item.path[0]]?[item.path[1]].map(item.isOn) }
            let inShared = look(shared)
            return ProjectChoice(own: look(personal), fallback: inShared ?? look(global) ?? item.isOnByDefault,
                                 fallbackIsShared: inShared != nil)
        }
    }

    func layers() -> Layers {
        Layers(personal: localFile.flatMap(PluginScanner.json),
               shared: project.flatMap { PluginScanner.json($0.appendingPathComponent(".claude/settings.json")) },
               global: PluginScanner.json(home.claudeSettings))
    }

    /// Writes the choice exactly as made, even if it matches the global switch today. nil removes it.
    func setHere(_ item: Item, to enabled: Bool?) throws {
        guard let localFile else { throw AtlasError("Choose a project first.") }
        try write(localFile, item, enabled: enabled)
    }

    // MARK: Writing

    /// Everything except the one switch being changed.
    private static func without(_ path: [String], _ settings: [String: Value]) -> [String: Value] {
        var settings = settings
        var switches = settings[path[0]]?.object ?? [:]
        switches[path[1]] = nil
        settings[path[0]] = switches.isEmpty ? nil : .object(switches)
        return settings
    }

    private func write(_ file: URL, _ item: Item, enabled: Bool?) throws {
        let path = item.path, value = enabled.map(item.value)
        var before: [String: Value] = [:]
        try SafeFile.edit(file, backups: home.backups, validate: { data in
            let after = try Value.json(data).object ?? [:]
            guard after[path[0]]?[path[1]] == value else {
                throw AtlasError("The edit to \(file.lastPathComponent) didn't come out right, so it was not saved.")
            }
            guard Self.without(path, before) == Self.without(path, after) else {
                throw AtlasError("The edit would have changed other settings, so it was not saved.")
            }
        }, transform: { text in
            if !text.allSatisfy(\.isWhitespace) {
                guard let value = try? Value.json(Data(text.utf8)), let object = value.object else {
                    throw AtlasError("\(home.display(file)) isn't valid JSON, so it was not changed.")
                }
                before = object
            }
            return try JSONEditor.set(text, path: path, toLiteral: value.map { $0.bool.map { "\($0)" } ?? quoted($0.string ?? "") })
        })
    }
}
