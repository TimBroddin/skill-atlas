import AtlasCore
import SwiftUI

struct SkillInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let row = model.selectedRow {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch row.content {
                    case .skill(let skill): SkillDetail(skill: skill, row: row)
                    case .plugin(let plugin): PluginDetail(plugin: plugin, row: row)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(row.id)
        } else {
            ContentUnavailableView("Select a skill", systemImage: "sidebar.right",
                                   description: Text("See where it lives and what loads it."))
        }
    }
}

private struct Block<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ToolSwitches: View {
    @Environment(AppModel.self) private var model
    let row: SkillRow
    let tools: [Tool]

    var body: some View {
        Block(title: "Loaded by") {
            ForEach(tools) { tool in
                HStack {
                    Text(tool.label)
                    Spacer()
                    SwitchCell(model: model, row: row, tool: tool)
                }
            }
        }
    }
}

/// Claude's switch for the selected project alone.
private struct OnlyHere: View {
    @Environment(AppModel.self) private var model
    let row: SkillRow

    var body: some View {
        if model.choice(for: row.content) != nil, let name = model.loadedProjectName {
            Block(title: "Only in \(name)") {
                HStack {
                    Text("Claude")
                    Spacer()
                    ProjectChoicePicker(model: model, content: row.content).labelsHidden().fixedSize()
                }
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var note: String {
        let base = "The switches above change every project. This one is saved in .claude/settings.local.json."
        guard case .skill(let skill) = row.content, skill.tools.contains(.codex) else { return base }
        return base + " Codex has no switch per project."
    }
}

private struct SkillDetail: View {
    @Environment(AppModel.self) private var model
    let skill: Skill
    let row: SkillRow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(skill.name).font(.title2.bold()).textSelection(.enabled)
            if !skill.summary.isEmpty {
                Text(skill.summary).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        if !skill.isBroken { ToolSwitches(row: row, tools: Tool.allCases) }
        OnlyHere(row: row)
        if let plugin = model.plugin(of: skill), plugin.tool == .claude {
            Text("Comes with the \(plugin.shortName) plugin. Claude can only switch the whole plugin.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Show plugin") { model.selection = "group|claude|\(plugin.id)" }
        } else if model.plugin(of: skill)?.tool == .codex {
            Text("Codex stores this switch by version, so it may come back on when the plugin updates.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Block(title: skill.copies.count == 1 ? "Where it lives" : "Where it lives: \(skill.copies.count) separate copies") {
            ForEach(skill.copies) { CopyView(copy: $0) }
        }
        let others = model.namesakes(of: skill)
        if !others.isEmpty {
            Block(title: "Same name elsewhere") {
                ForEach(others) { other in
                    Button { model.selection = other.id } label: {
                        Text(model.plugin(of: other).map { "\($0.tool.label) plugin \($0.shortName)" } ?? "Standalone skill")
                    }
                    .buttonStyle(.link)
                }
            }
        }
        Block(title: "Updates") { updates }
        if let copy = skill.copies.first(where: { $0.problem == nil }) { FileText(url: copy.skillFile) }
    }

    private var statusText: String {
        switch model.status(of: skill) {
        case nil: model.updates == nil ? "Not checked" : "Couldn't be checked"
        case .upToDate: "Up to date"
        case .edited: "Up to date, with local edits"
        case .outdated: "Update available"
        case .unknown: "Couldn't be checked"
        }
    }

    @ViewBuilder private var updates: some View {
        if case .plugin = skill.origin {
            Text("Updates with its plugin.").foregroundStyle(.secondary)
        } else if skill.origin == .codexBuiltIn {
            Text("Updates with Codex.").foregroundStyle(.secondary)
        } else if let source = skill.source {
            HStack {
                Text(source).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                if model.hasUpdate(skill) {
                    Button("Update") { Task { await model.update(skill) } }
                        .disabled(model.busy.contains(skill.id) || model.updateProgress != nil)
                } else {
                    Text(statusText).foregroundStyle(.secondary)
                }
            }
            if case .unknown(let reason) = model.status(of: skill) {
                Text(reason).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        } else {
            Text("No known source, so it can't be updated from here.").foregroundStyle(.secondary)
        }
    }
}

private struct CopyView: View {
    @Environment(AppModel.self) private var model
    let copy: SkillCopy

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.home.display(copy.realFolder)).font(.callout.monospaced()).textSelection(.enabled)
            if let problem = copy.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
            }
            ForEach(copy.links.filter(\.isSymlink)) { link in
                Label("Linked from \(model.home.display(link.folder))", systemImage: "arrow.turn.down.right")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !copy.tools.isEmpty {
                Text("Found by " + Tool.allCases.filter(copy.tools.contains).map(\.label).formatted())
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Reveal in Finder") { model.reveal(copy.links.first?.folder ?? copy.realFolder) }
                if copy.problem == nil { Button("Open SKILL.md") { model.open(copy.skillFile) } }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }
}

private struct PluginDetail: View {
    @Environment(AppModel.self) private var model
    let plugin: Plugin
    let row: SkillRow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(plugin.shortName).font(.title2.bold())
            Text([plugin.version.map { "Version \($0)" }, plugin.marketplace.map { "from \($0)" }].compactMap { $0 }.joined(separator: " "))
                .foregroundStyle(.secondary)
        }
        if plugin.injectsItself, plugin.enabled {
            Label("Runs at session start or on every prompt, where it can add its own instructions.", systemImage: "bolt.fill")
                .foregroundStyle(.orange).font(.callout)
        }
        ToolSwitches(row: row, tools: [plugin.tool])
        OnlyHere(row: row)
        if !plugin.hooks.isEmpty {
            Block(title: "Hooks") {
                ForEach(plugin.hooks) { hook in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(hook.event).fontWeight(.medium)
                            if hook.addsContext { Image(systemName: "bolt.fill").foregroundStyle(.orange).accessibilityLabel("Can add instructions") }
                        }
                        Text(hook.command).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
        if let folder = plugin.folder {
            Block(title: "Where it lives") {
                Text(model.home.display(folder)).font(.callout.monospaced()).textSelection(.enabled)
                Button("Reveal in Finder") { model.reveal(folder) }.controlSize(.small)
            }
        }
        Block(title: "Updates") {
            if plugin.tool == .claude {
                Button("Update plugin") { Task { await model.update(plugin) } }.disabled(model.busy.contains(plugin.id))
            } else {
                Text("Update Codex plugins from Codex.").foregroundStyle(.secondary)
            }
        }
    }
}

/// Shows a text file, read off the main thread.
struct FileText: View {
    let url: URL
    @State private var text = ""

    var body: some View {
        Block(title: url.lastPathComponent) {
            Text(text).font(.caption.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: url) {
            text = await Task.detached {
                let data = (try? Data(contentsOf: url)) ?? Data()
                let limit = 60_000
                return String(decoding: data.prefix(limit), as: UTF8.self)
                    + (data.count > limit ? "\n\n… Open the file to see the rest." : "")
            }.value
        }
    }
}
