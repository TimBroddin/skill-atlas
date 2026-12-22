import AtlasCore
import SwiftUI

struct ServersView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let own = model.snapshot.servers, inherited = model.snapshot.inheritedServers
        List {
            ProblemSection(problems: own.problems + inherited.problems)
            if let project = model.project {
                SwiftUI.Section("\(project.name) · \(own.servers.count)") {
                    if own.servers.isEmpty { Text("No servers of its own").foregroundStyle(.secondary) }
                    ForEach(own.servers) { ServerRow(server: $0, showsTool: true) }
                }
            }
            ForEach(Tool.allCases) { tool in
                let servers = (model.project == nil ? own : inherited).servers.filter { $0.tool == tool }
                SwiftUI.Section("\(model.project == nil ? "" : "Inherited · ")\(tool.label) · \(servers.count)") {
                    if servers.isEmpty { Text("No servers").foregroundStyle(.secondary) }
                    ForEach(servers) { ServerRow(server: $0) }
                }
            }
        }
    }
}

private struct ProblemSection: View {
    @Environment(AppModel.self) private var model
    let problems: [ConfigProblem]

    var body: some View {
        if !problems.isEmpty {
            SwiftUI.Section("Files that can't be read") {
                ForEach(problems) { problem in
                    HStack {
                        Label(problem.reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(model.home.display(problem.file)).foregroundStyle(.secondary).textSelection(.enabled)
                        Spacer()
                        Button("Reveal in Finder") { model.reveal(problem.file) }.controlSize(.small)
                    }
                }
            }
        }
    }
}

private struct ServerRow: View {
    @Environment(AppModel.self) private var model
    let server: MCPServer
    var showsTool = false
    @State private var reveals = false

    private var hidesSomething: Bool { !server.details.isEmpty || server.maskedTarget != server.target }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(server.name).fontWeight(.medium)
                    if showsTool { Text(server.tool.label).font(.caption).foregroundStyle(.secondary) }
                    if !server.enabled { Text("Off").font(.caption).foregroundStyle(.secondary) }
                }
                Text(reveals ? server.target : server.maskedTarget)
                    .font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
                ForEach(server.details) { detail in
                    Text("\(detail.label): \(reveals || !detail.isSecret ? detail.value : Secrets.hidden)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
                }
                Text(server.plugin.map { "From the \($0) plugin" } ?? model.home.display(server.file))
                    .font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            if hidesSomething {
                Button(reveals ? "Hide values" : "Show values") { reveals.toggle() }.controlSize(.small)
            }
            Button("Reveal in Finder") { model.reveal(server.file) }.controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}
