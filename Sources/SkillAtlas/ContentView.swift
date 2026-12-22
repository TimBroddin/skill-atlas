import AtlasCore
import SwiftUI

enum Section: String, CaseIterable, Identifiable {
    case skills = "Skills", instructions = "Instructions", servers = "MCP servers"
    var id: Self { self }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var section = Section.skills

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            ProjectSidebar()
                .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            Group {
                switch section {
                case .skills: SkillsView()
                case .instructions: InstructionsView()
                case .servers: ServersView()
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar() }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $section) {
                        ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                ToolbarItem {
                    Button("Reload", systemImage: "arrow.clockwise") { Task { await model.reload() } }
                        .help("Read all files again")
                        .disabled(model.isLoading)
                }
            }
            .navigationTitle(model.project?.name ?? "Everywhere")
        }
        .task { await model.start() }
        .alert("Something needs your attention", isPresented: Binding(
            get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(model.alert ?? "")
        }
    }
}

private struct ProjectSidebar: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var showsAll = false

    private var visible: [Project] {
        model.projects.filter {
            (showsAll || $0.hasOwnSetup || $0 == model.project)
                && (search.isEmpty || $0.path.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        let selection = Binding<String?>(
            get: { model.project?.id ?? "" },
            set: { id in
                model.selection = nil
                model.project = model.projects.first { $0.id == id }
            })
        List(selection: selection) {
            Label("Everywhere", systemImage: "globe").tag("")
            SwiftUI.Section("Projects") {
                ForEach(visible) { project in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(project.name).lineLimit(1)
                        Text(model.home.display(project.folder.deletingLastPathComponent()))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .help(project.path)
                    .tag(project.id)
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Find a project")
        .safeAreaInset(edge: .bottom) {
            Toggle("Show projects without their own setup", isOn: $showsAll)
                .font(.caption)
                .padding(10)
        }
    }
}

private struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            if let progress = model.updateProgress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))).frame(width: 140)
                Text("Updated \(progress.done) of \(progress.total)")
                Button(model.isStopping ? "Stopping…" : "Stop") { model.stopUpdating() }.controlSize(.small).disabled(model.isStopping)
                    .help("Finishes the current skill first")
            } else if model.isLoading || model.isChecking || model.isAskingCodex {
                ProgressView().controlSize(.small)
                Text(model.isChecking ? "Checking for updates…" : model.isAskingCodex ? "Asking Codex what it loads…" : "Reading files…")
            } else if let notice = model.notice {
                Text(notice).lineLimit(1)
            } else {
                Text("Changes apply to new sessions.")
            }
            Spacer()
            if let problem = model.codexProblem {
                Label("Codex didn't answer, so its plugins are a guess", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).help(problem)
            }
            Button("Backups") { model.openBackups() }.buttonStyle(.link)
                .help("Copies made before each change")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}
