import AtlasCore
import SwiftUI

struct InstructionsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: String?

    private var files: [InstructionFile] { model.snapshot.instructions }
    private var inherited: [InstructionFile] { model.snapshot.inheritedInstructions }
    private var current: InstructionFile? { (files + inherited).first { $0.id == selection } ?? (files + inherited).first }

    var body: some View {
        if files.isEmpty, inherited.isEmpty {
            ContentUnavailableView("No instruction files", systemImage: "doc.text",
                                   description: Text("No CLAUDE.md, AGENTS.md or GEMINI.md here."))
        } else {
            VStack(spacing: 0) {
                if let relation = InstructionFile.relation(files) {
                    RelationBanner(relation: relation)
                    Divider()
                }
                HSplitView {
                    List(selection: $selection) {
                        if let project = model.project {
                            SwiftUI.Section(project.name) {
                                if files.isEmpty { Text("No files of its own").foregroundStyle(.secondary) }
                                ForEach(files) { FileRow(file: $0) }
                            }
                            SwiftUI.Section("Inherited") { ForEach(inherited) { FileRow(file: $0) } }
                        } else {
                            ForEach(files) { FileRow(file: $0) }
                        }
                    }
                        .frame(minWidth: 200, idealWidth: 260, maxWidth: 380)
                    if let current {
                        FileDetail(file: current).frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }
}

private struct RelationBanner: View {
    let relation: InstructionFile.Relation

    var body: some View {
        Label(text, systemImage: relation == .differ ? "exclamationmark.triangle.fill" : "checkmark.circle")
            .foregroundStyle(relation == .differ ? .orange : .secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
    }

    private var text: String {
        switch relation {
        case .same: "CLAUDE.md and AGENTS.md have the same contents."
        case .imported: "One file imports the other, so both tools get shared instructions."
        case .differ: "CLAUDE.md and AGENTS.md differ, so Claude and Codex get different instructions."
        }
    }
}

private struct FileRow: View {
    @Environment(AppModel.self) private var model
    let file: InstructionFile

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(file.name).fontWeight(.medium)
                Spacer()
                Text(file.isEmpty ? "Empty" : file.tool).font(.caption).foregroundStyle(.secondary)
            }
            Text(model.home.display(file.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if !file.imports.isEmpty {
                Text("Imports \(file.imports.formatted())").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct FileDetail: View {
    @Environment(AppModel.self) private var model
    let file: InstructionFile

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(file.tool == "Unknown" ? "No tool here is known to read AGENT.md. Codex uses AGENTS.md." : "Read by \(file.tool)")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reveal in Finder") { model.reveal(file.url) }
                Button("Open") { model.open(file.url) }
            }
            .padding(10)
            Divider()
            if file.isEmpty {
                ContentUnavailableView("This file is empty", systemImage: "doc")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    Text(file.text).font(.body.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
            }
        }
    }
}
