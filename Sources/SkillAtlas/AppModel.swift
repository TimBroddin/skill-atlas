import AppKit
import AtlasCore
import Observation

enum SkillFilter: String, CaseIterable, Identifiable {
    case all = "All", injects = "Injects itself", duplicates = "Duplicates", updates = "Updates", off = "Off", broken = "Broken"
    var id: Self { self }
}

/// One table row: a skill, or a plugin with its skills underneath.
struct SkillRow: Identifiable, Hashable {
    enum Content: Hashable { case skill(Skill), plugin(Plugin) }
    let content: Content
    var children: [SkillRow] = []

    var id: String {
        switch content {
        case .skill(let skill): skill.id
        case .plugin(let plugin): "group|\(plugin.tool.rawValue)|\(plugin.id)"
        }
    }
}

@Observable @MainActor
final class AppModel {
    let home: AtlasHome
    private(set) var snapshot: Snapshot
    private(set) var projects: [Project] = []
    /// The selected project's own rows, or everything global when no project is selected.
    private(set) var rows: [SkillRow] = []
    /// Global rows that also apply to the selected project.
    private(set) var inheritedRows: [SkillRow] = []
    private(set) var counts: [SkillFilter: Int] = [:]
    private(set) var isLoading = false
    /// Skill or plugin ids with a command running.
    private(set) var busy: Set<String> = []
    /// nil until the first check.
    private(set) var updates: [String: UpdateStatus]?
    private(set) var isChecking = false
    private(set) var updateProgress: (done: Int, total: Int)?
    /// Why Codex couldn't confirm what it loads.
    private(set) var codexProblem: String?
    private(set) var isAskingCodex = true

    var project: Project? { didSet { if project != oldValue { Task { await reload() } } } }
    var filter = SkillFilter.all { didSet { rebuildRows() } }
    var search = "" { didSet { rebuildRows() } }
    var selection: String?
    var alert: String?
    var notice: String?

    private var report: CodexReport?
    private var runner: CommandRunner?
    private var updateTask: Task<Void, Never>?
    private var generation = 0

    init() {
        // ATLAS_HOME points the app at another home folder, for trying it out safely.
        let other = ProcessInfo.processInfo.environment["ATLAS_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        home = other.map(AtlasHome.init) ?? .current
        snapshot = .empty(home: home)
    }

    // MARK: Loading

    func start() async {
        guard runner == nil else { return }
        await rescan()
        runner = await CommandRunner.loginShell(home: home)
        await askCodex()
        await rescan()
    }

    func reload() async {
        await rescan()
        guard runner != nil else { return }
        await askCodex()
        await rescan()
    }

    private func rescan() async {
        generation += 1
        let mine = generation
        isLoading = true
        let (home, folder, report, guess) = (home, project?.folder, report, codexProblem != nil)
        let (loaded, found) = await Task.detached(priority: .userInitiated) {
            (Snapshot.load(home: home, project: folder, report: report, guessCodexPlugins: guess), ProjectScanner(home: home).projects())
        }.value
        guard mine == generation else { return } // a newer scan is on its way
        snapshot = loaded
        projects = found
        isLoading = false
        rebuildRows()
    }

    private func askCodex() async {
        guard let updater else { return }
        isAskingCodex = true
        defer { isAskingCodex = false }
        do {
            let answer = try await updater.codexReport(in: project?.folder)
            report = answer
            codexProblem = nil
        } catch {
            report = nil
            codexProblem = error.localizedDescription
        }
    }

    private var updater: Updater? { runner.map { Updater(home: home, runner: $0) } }

    // MARK: Rows

    private func rebuildRows() {
        let all = allRows()
        counts = Dictionary(uniqueKeysWithValues: SkillFilter.allCases.map { filter in
            (filter, all.reduce(0) { $0 + matchCount($1, filter) })
        })
        rows = visible(project == nil ? globalRows() : projectRows())
        inheritedRows = project == nil ? [] : visible(globalRows())
    }

    private func visible(_ all: [SkillRow]) -> [SkillRow] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return all.compactMap { row in
            guard case .plugin(let plugin) = row.content else {
                return matches(row, filter) && found(row, query) ? row : nil
            }
            // A matching plugin keeps all its skills; otherwise only matching skills stay.
            let wholeGroup = matches(row, filter) && (query.isEmpty || plugin.id.localizedCaseInsensitiveContains(query))
            if filter == .all || filter == .injects, wholeGroup { return row }
            if filter == .injects, !matches(row, filter) { return nil }
            var copy = row
            copy.children = row.children.filter { (filter == .injects || matches($0, filter)) && found($0, query) }
            return copy.children.isEmpty && !wholeGroup ? nil : copy
        }
    }

    private func allRows() -> [SkillRow] { projectRows() + globalRows() }
    private func projectRows() -> [SkillRow] { snapshot.projectSkills.map { SkillRow(content: .skill($0)) } }

    private func globalRows() -> [SkillRow] {
        let plugins = snapshot.plugins
            .filter { !$0.skills.isEmpty || !$0.hooks.isEmpty }
            .sorted { ($0.injectsItself ? 0 : 1, $0.id) < ($1.injectsItself ? 0 : 1, $1.id) }
            .map { SkillRow(content: .plugin($0), children: $0.skills.map { SkillRow(content: .skill($0)) }) }
        return plugins + snapshot.skills.map { SkillRow(content: .skill($0)) }
    }

    private func found(_ row: SkillRow, _ query: String) -> Bool {
        guard !query.isEmpty, case .skill(let skill) = row.content else { return true }
        return [skill.name, skill.summary, skill.source ?? ""].contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private func matchCount(_ row: SkillRow, _ filter: SkillFilter) -> Int {
        switch (row.content, filter) {
        case (.plugin, .injects), (.skill, _): matches(row, filter) ? 1 : 0
        case (.plugin, .off): row.children.count { matches($0, filter) } + (matches(row, filter) && row.children.isEmpty ? 1 : 0)
        case (.plugin, _): row.children.count { matches($0, filter) }
        }
    }

    private func matches(_ row: SkillRow, _ filter: SkillFilter) -> Bool {
        switch (row.content, filter) {
        case (_, .all): true
        case (.plugin(let plugin), .injects): plugin.injectsItself && plugin.enabled
        case (.plugin(let plugin), .off): !plugin.enabled
        case (.plugin, _), (.skill, .injects): false
        case (.skill(let skill), .duplicates): !snapshot.overlappingTools(skill).isEmpty
        case (.skill(let skill), .updates): hasUpdate(skill)
        case (.skill(let skill), .broken): skill.isBroken
        case (.skill(let skill), .off):
            Tool.allCases.contains {
                switch snapshot.state(of: skill, in: $0) {
                case .off, .mixed, .locked(isOn: false, _): true
                default: false
                }
            }
        }
    }

    var selectedRow: SkillRow? {
        selection.flatMap(row)
    }

    func plugin(of skill: Skill) -> Plugin? {
        guard case .plugin(let tool, let id) = skill.origin else { return nil }
        return snapshot.plugins.first { $0.id == id && $0.tool == tool }
    }

    /// Other rows with the same name, for "also provided by".
    func namesakes(of skill: Skill) -> [Skill] {
        (snapshot.skills + snapshot.projectSkills + snapshot.plugins.filter(\.enabled).flatMap(\.skills))
            .filter { $0.name == skill.name && $0.id != skill.id && !$0.tools.isDisjoint(with: skill.tools) }
    }

    // MARK: Switching

    func set(_ skill: Skill, in tool: Tool, enabled: Bool) async {
        await work(on: skill.id) {
            let snapshot = self.snapshot
            try await Task.detached { try snapshot.set(skill, in: tool, enabled: enabled) }.value
            if tool == .codex {
                await self.askCodex()
                guard let report = self.report else {
                    self.notice = "Saved, but Codex couldn't confirm that \(skill.name) is \(enabled ? "on" : "off")."
                    return
                }
                if report.loads(skill) != enabled {
                    self.notice = nil
                    self.alert = enabled
                        ? "The switch was saved, but Codex doesn't list \(skill.name)."
                        : "The switch was saved, but Codex says it still loads \(skill.name)."
                    return
                }
            }
            self.notice = "\(skill.name) is \(enabled ? "on" : "off") in \(tool.label). New sessions will pick this up."
        }
    }

    func set(_ plugin: Plugin, enabled: Bool) async {
        await work(on: plugin.id) {
            try await self.needUpdater().setPlugin(plugin.id, enabled: enabled)
            self.notice = "\(plugin.shortName) is \(enabled ? "on" : "off") in Claude. New sessions will pick this up."
        }
    }

    // MARK: Only in the selected project

    /// The project the shown data belongs to. It can trail `project` while loading.
    var loadedProjectName: String? { snapshot.project?.lastPathComponent }

    func row(_ id: String) -> SkillRow? {
        allRows().lazy.flatMap { [$0] + $0.children }.first { $0.id == id }
    }

    func choice(for content: SkillRow.Content) -> ProjectChoice? {
        switch content {
        case .skill(let skill): skill.isBroken ? nil : snapshot.choice(for: skill)
        case .plugin(let plugin): snapshot.choice(for: plugin)
        }
    }

    func isBusy(_ content: SkillRow.Content) -> Bool {
        switch content {
        case .skill(let skill): busy.contains(skill.id)
        case .plugin(let plugin): busy.contains(plugin.id)
        }
    }

    func setHere(_ content: SkillRow.Content, to enabled: Bool?) async {
        let snapshot = snapshot
        let id: String, name: String
        switch content {
        case .skill(let skill): (id, name) = (skill.id, skill.name)
        case .plugin(let plugin): (id, name) = (plugin.id, plugin.shortName)
        }
        await work(on: id) {
            try await Task.detached {
                switch content {
                case .skill(let skill): try snapshot.setHere(skill, to: enabled)
                case .plugin(let plugin): try snapshot.setHere(plugin, to: enabled)
                }
            }.value
            let project = snapshot.project?.lastPathComponent ?? "this project"
            let outcome = enabled.map { "is \($0 ? "on" : "off") in \(project)" } ?? "has no switch of its own in \(project) any more"
            self.notice = "\(name) \(outcome). New Claude sessions there will pick this up."
        }
    }

    // MARK: Updating

    func status(of skill: Skill) -> UpdateStatus? { skill.lockName.flatMap { updates?[$0] } }

    func hasUpdate(_ skill: Skill) -> Bool {
        skill.origin == .standalone && status(of: skill) == .outdated
    }

    func checkForUpdates() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let result = try await needUpdater().check()
            updates = result
            let ready = result.values.count { $0 == .outdated }
            let unknown = result.values.count { if case .unknown = $0 { true } else { false } }
            notice = (ready == 0 ? "No updates found." : "\(ready) \(ready == 1 ? "update" : "updates") available.")
                + (unknown == 0 ? "" : " \(unknown) couldn't be checked.")
        } catch {
            alert = error.localizedDescription
        }
        rebuildRows()
    }

    func update(_ skill: Skill) async {
        await work(on: skill.id) {
            try await self.runUpdate(skill)
            self.notice = "\(skill.name) was updated. The old version is in Backups."
        }
    }

    private func runUpdate(_ skill: Skill) async throws {
        guard let name = skill.lockName else { throw AtlasError("\(skill.name) has no known source.") }
        try await needUpdater().updateSkill(name, folder: skill.name)
        updates?[name] = .upToDate
    }

    func update(_ plugin: Plugin) async {
        await work(on: plugin.id) {
            try await self.needUpdater().updatePlugin(plugin.id)
            self.notice = "\(plugin.shortName) is on the latest version. New sessions will pick this up."
        }
    }

    var updatable: [Skill] { snapshot.skills.filter(hasUpdate) }

    func updateAll() {
        guard updateTask == nil else { return }
        let skills = updatable
        updateTask = Task {
            var failures: [String] = []
            updateProgress = (0, skills.count)
            for (index, skill) in skills.enumerated() where !Task.isCancelled {
                busy.insert(skill.id)
                do {
                    try await runUpdate(skill)
                } catch {
                    failures.append("\(skill.name): \(error.localizedDescription)")
                }
                busy.remove(skill.id)
                updateProgress = (index + 1, skills.count)
            }
            let stopped = Task.isCancelled
            updateProgress = nil
            updateTask = nil
            isStopping = false
            if failures.isEmpty {
                notice = "Updates \(stopped ? "stopped" : "finished"). Old versions are in Backups."
            } else {
                alert = "\(failures.count) didn't update.\n\n" + failures.prefix(5).joined(separator: "\n")
            }
            Task { await self.reload() }
        }
    }

    private(set) var isStopping = false
    /// Finishes the current skill first, so none is left half-updated.
    func stopUpdating() { isStopping = true; updateTask?.cancel() }

    private func needUpdater() throws -> Updater {
        guard let updater else { throw AtlasError("Still getting ready. Try again in a moment.") }
        return updater
    }

    private func work(on id: String, _ action: @escaping () async throws -> Void) async {
        guard !busy.contains(id) else { return }
        busy.insert(id)
        do { try await action() } catch { alert = error.localizedDescription }
        await rescan()
        busy.remove(id)
    }

    // MARK: Finder

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func open(_ url: URL) { if !NSWorkspace.shared.open(url) { reveal(url) } }
    func openBackups() {
        try? home.prepareBackups()
        NSWorkspace.shared.open(home.backups)
    }
}
