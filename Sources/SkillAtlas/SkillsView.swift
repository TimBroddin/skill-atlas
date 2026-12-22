import AtlasCore
import SwiftUI

struct SkillsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsUpdateAll = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack {
                ViewThatFits(in: .horizontal) {
                    filterPicker.pickerStyle(.segmented).labelsHidden().fixedSize()
                    filterPicker.pickerStyle(.menu).fixedSize()
                }
                Spacer()
                Group {
                    if !model.updatable.isEmpty {
                        Button("Update all \(model.updatable.count)…") { confirmsUpdateAll = true }
                            .fixedSize()
                            .disabled(model.updateProgress != nil)
                    }
                    Button("Check for updates") { Task { await model.checkForUpdates() } }
                        .fixedSize()
                        .disabled(model.isChecking || model.updateProgress != nil)
                }
            }
            .padding(10)
            Divider()
            table
        }
        .searchable(text: $model.search, prompt: "Find a skill")
        .inspector(isPresented: .constant(true)) {
            SkillInspector().inspectorColumnWidth(min: 280, ideal: 320, max: 560)
        }
        .confirmationDialog("Update \(model.updatable.count) \(model.updatable.count == 1 ? "skill" : "skills")?", isPresented: $confirmsUpdateAll) {
            Button("Update all") { model.updateAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each skill is copied to Backups first. Any edits you made yourself will be replaced.")
        }
    }

    private var filterPicker: some View {
        @Bindable var model = model
        return Picker("Show", selection: $model.filter) {
            ForEach(SkillFilter.allCases) { Text(label($0)).tag($0) }
        }
    }

    private func label(_ filter: SkillFilter) -> String {
        if filter == .updates, model.updates == nil { return filter.rawValue }
        return "\(filter.rawValue) \(model.counts[filter] ?? 0)"
    }

    private var table: some View {
        @Bindable var model = model
        return Table(of: SkillRow.self, selection: $model.selection) {
            TableColumn("Skill") { NameCell(model: model, row: $0) }.width(min: 150, ideal: 210)
            TableColumn("Where it comes from") { SourceCell(model: model, row: $0) }.width(min: 110, ideal: 170)
            TableColumn("Claude") { SwitchCell(model: model, row: $0, tool: .claude) }.width(56)
            TableColumn("Codex") { SwitchCell(model: model, row: $0, tool: .codex) }.width(64)
            TableColumn("Antigravity") { SwitchCell(model: model, row: $0, tool: .antigravity) }.width(72)
            TableColumn("") { UpdateCell(model: model, row: $0) }.width(60)
        } rows: {
            if let project = model.project {
                SwiftUI.Section("\(project.name) · \(skillCount(model.rows))") { SkillRows(rows: model.rows) }
                SwiftUI.Section("Inherited from Everywhere · \(skillCount(model.inheritedRows)). Switches change every project. Right-click to change only this one.") {
                    SkillRows(rows: model.inheritedRows)
                }
            } else {
                SkillRows(rows: model.rows)
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if ids.count == 1, let row = ids.first.flatMap(model.row) {
                ProjectChoicePicker(model: model, content: row.content).pickerStyle(.inline)
                if case .skill(let skill) = row.content {
                    Button("Reveal in Finder") { if let copy = skill.copies.first { model.reveal(copy.links.first?.folder ?? copy.realFolder) } }
                } else if case .plugin(let plugin) = row.content, let folder = plugin.folder {
                    Button("Reveal in Finder") { model.reveal(folder) }
                }
            }
        }
        .overlay {
            if model.rows.isEmpty, model.inheritedRows.isEmpty, !model.isLoading {
                ContentUnavailableView(emptyTitle, systemImage: "square.stack.3d.up.slash",
                                       description: Text(emptyText))
            }
        }
    }

    private var emptyTitle: String { model.search.isEmpty ? "Nothing here" : "No matches" }
    private var emptyText: String {
        if !model.search.isEmpty { return "No skill matches “\(model.search)” in this view." }
        if model.filter == .updates, model.updates == nil { return "Choose “Check for updates” first." }
        return "No skills match this filter."
    }
}

/// "12 skills", counting those inside plugins.
private func skillCount(_ rows: [SkillRow]) -> String {
    let count = rows.reduce(0) { total, row in
        if case .plugin = row.content { total + row.children.count } else { total + 1 }
    }
    return count == 1 ? "1 skill" : "\(count) skills"
}

private struct SkillRows: TableRowContent {
    let rows: [SkillRow]

    var tableRowBody: some TableRowContent<SkillRow> {
        ForEach(rows) { row in
            if row.children.isEmpty {
                TableRow(row)
            } else {
                DisclosureTableRow(row) { ForEach(row.children) { TableRow($0) } }
            }
        }
    }
}

private struct NameCell: View {
    let model: AppModel // table cells don't inherit the environment
    let row: SkillRow

    var body: some View {
        switch row.content {
        case .plugin(let plugin):
            HStack(spacing: 6) {
                Image(systemName: "shippingbox").foregroundStyle(.secondary)
                Text(plugin.shortName).fontWeight(.semibold)
                if plugin.injectsItself, plugin.enabled {
                    Image(systemName: "bolt.fill").foregroundStyle(.orange)
                        .help("Adds text to your sessions without being asked")
                        .accessibilityLabel("Injects itself")
                }
            }
        case .skill(let skill):
            HStack(spacing: 6) {
                Text(skill.name).foregroundStyle(skill.isBroken ? .secondary : .primary).help(skill.summary)
                if skill.isBroken {
                    Image(systemName: "link.badge.plus").symbolRenderingMode(.multicolor)
                        .help(skill.copies.first?.problem ?? "").accessibilityLabel("Broken")
                } else if !model.snapshot.overlappingTools(skill).isEmpty {
                    Image(systemName: "square.on.square").foregroundStyle(.orange)
                        .help("The same name is loaded from more than one place")
                        .accessibilityLabel("Duplicate")
                }
            }
        }
    }
}

private struct SourceCell: View {
    let model: AppModel // table cells don't inherit the environment
    let row: SkillRow

    var body: some View {
        Text(text).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(text)
    }

    private var text: String {
        switch row.content {
        case .plugin(let plugin):
            "\(plugin.tool.label) plugin · \(plugin.skills.count) \(plugin.skills.count == 1 ? "skill" : "skills")"
        case .skill(let skill):
            switch skill.origin {
            case .plugin(_, let id): id
            case .codexBuiltIn: "Built into Codex"
            case .standalone, .project:
                skill.source ?? skill.copies.first.map { model.home.display($0.realFolder.deletingLastPathComponent()) } ?? ""
            }
        }
    }
}

struct SwitchCell: View {
    let model: AppModel // table cells don't inherit the environment
    let row: SkillRow
    let tool: Tool

    var body: some View {
        switch row.content {
        case .plugin(let plugin):
            if plugin.tool == tool {
                if tool == .claude, plugin.isSetByProject {
                    LockedLabel(isOn: plugin.enabled, reason: Snapshot.projectDecides)
                } else if tool == .claude {
                    toggle(isOn: plugin.enabled, name: plugin.shortName, busy: model.busy.contains(plugin.id)) {
                        await model.set(plugin, enabled: $0)
                    }
                } else {
                    let on = plugin.skills.count { model.snapshot.state(of: $0, in: tool) == .on }
                    Text("\(on) of \(plugin.skills.count)").foregroundStyle(.secondary).monospacedDigit()
                        .help("Open the plugin to switch its skills")
                }
            }
        case .skill(let skill):
            switch model.snapshot.state(of: skill, in: tool) {
            case .notLoaded:
                Text("–").foregroundStyle(.tertiary).accessibilityLabel("Not loaded")
            case .locked(let isOn, let reason):
                LockedLabel(isOn: isOn, reason: reason)
            case .mixed:
                Button("Partly") { Task { await model.set(skill, in: tool, enabled: false) } }
                    .controlSize(.small).tint(.orange)
                    .help("\(tool.label) still loads at least one copy. Click to switch all of them off.")
                    .disabled(model.busy.contains(skill.id))
            case .on, .off:
                toggle(isOn: model.snapshot.state(of: skill, in: tool) == .on, name: skill.name,
                       busy: model.busy.contains(skill.id)) { await model.set(skill, in: tool, enabled: $0) }
            }
        }
    }

    private func toggle(isOn: Bool, name: String, busy: Bool, change: @escaping (Bool) async -> Void) -> some View {
        Toggle("\(name) in \(tool.label)", isOn: Binding(get: { isOn }, set: { value in Task { await change(value) } }))
            .toggleStyle(.switch).controlSize(.mini).labelsHidden().disabled(busy)
    }
}

private struct LockedLabel: View {
    let isOn: Bool
    let reason: String

    var body: some View {
        if reason == Snapshot.projectDecides {
            Text(isOn ? "On here" : "Off here").font(.caption).foregroundStyle(isOn ? .secondary : .primary)
                .help("\(reason). Right-click to change it.")
        } else {
            Label(isOn ? "On" : "Off", systemImage: "lock.fill")
                .labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.secondary).help(reason)
        }
    }
}

private struct UpdateCell: View {
    let model: AppModel // table cells don't inherit the environment
    let row: SkillRow

    var body: some View {
        if case .skill(let skill) = row.content, model.hasUpdate(skill) {
            if model.busy.contains(skill.id) {
                ProgressView().controlSize(.small)
            } else {
                Button("Update") { Task { await model.update(skill) } }
                    .controlSize(.small).disabled(model.updateProgress != nil)
            }
        }
    }
}
