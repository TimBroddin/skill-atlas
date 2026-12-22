import Foundation

public struct InstructionFile: Sendable, Hashable, Identifiable {
    public enum Relation: Sendable { case same, imported, differ }

    public let url: URL
    /// The tool that reads it.
    public let tool: String
    public let text: String
    public let isSymlink: Bool

    public var id: String { url.path }
    public var name: String { url.lastPathComponent }
    public var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
    public var imports: [String] { Self.imports(in: text) }

    /// Finds `@path` imports, skipping code blocks and inline code.
    static func imports(in text: String) -> [String] {
        text.replacing(/(?s)```.*?```/, with: "").replacing(/`[^`\n]*`/, with: "")
            .matches(of: /(?:^|\s)@([\w.~\/][^\s]*)/.anchorsMatchLineEndings())
            .map { String($0.1).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:)")) }
            .filter { !$0.isEmpty }
    }

    /// How a project's CLAUDE.md and AGENTS.md relate, or nil when it doesn't have both.
    public static func relation(_ files: [InstructionFile]) -> Relation? {
        guard let claude = files.first(where: { $0.name == "CLAUDE.md" }),
              let agents = files.first(where: { $0.name == "AGENTS.md" }) else { return nil }
        func trimmed(_ file: InstructionFile) -> String { file.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if trimmed(claude) == trimmed(agents) { return .same }
        func names(_ file: InstructionFile) -> [String] { file.imports.map { ($0 as NSString).lastPathComponent } }
        return names(claude).contains("AGENTS.md") || names(agents).contains("CLAUDE.md") ? .imported : .differ
    }
}

public struct InstructionScanner: Sendable {
    let home: AtlasHome
    public init(home: AtlasHome) { self.home = home }

    static let globalFiles = [
        (path: ".claude/CLAUDE.md", tool: "Claude"),
        (path: ".codex/AGENTS.md", tool: "Codex"),
        (path: ".codex/AGENTS.override.md", tool: "Codex"),
        (path: ".gemini/GEMINI.md", tool: "Antigravity"),
    ]
    static let projectFiles = [
        (path: "CLAUDE.md", tool: "Claude"),
        (path: ".claude/CLAUDE.md", tool: "Claude"),
        (path: "CLAUDE.local.md", tool: "Claude"),
        (path: "AGENTS.md", tool: "Codex"),
        (path: "AGENTS.override.md", tool: "Codex"),
        (path: "AGENT.md", tool: "Unknown"),
        (path: "GEMINI.md", tool: "Antigravity"),
    ]

    public func global() -> [InstructionFile] { read(Self.globalFiles, in: home.url) }
    public func project(_ folder: URL) -> [InstructionFile] { read(Self.projectFiles, in: folder) }

    /// What a project gets from outside its own folder, broadest first.
    public func inherited(by project: URL) -> [InstructionFile] {
        var parents: [URL] = []
        var folder = project.standardizedFileURL
        while folder.path != "/" {
            folder = folder.deletingLastPathComponent()
            parents.insert(folder, at: 0)
        }
        // Claude reads CLAUDE.md in every parent folder. Codex starts at the root of the repository.
        let isRepository = { (url: URL) in SkillScanner.exists(url.appendingPathComponent(".git")) }
        let codexStart = isRepository(project) ? nil : parents.lastIndex(where: isRepository)
        let own = Set(self.project(project).map(\.id))
        return (global() + parents.enumerated().flatMap { index, parent in
            var files = [(path: "CLAUDE.md", tool: "Claude"), (path: "CLAUDE.local.md", tool: "Claude")]
            if let codexStart, index >= codexStart {
                files += [(path: "AGENTS.md", tool: "Codex"), (path: "AGENTS.override.md", tool: "Codex")]
            }
            return read(files, in: parent)
        })
        .filter { !own.contains($0.id) }
    }

    private func read(_ files: [(path: String, tool: String)], in folder: URL) -> [InstructionFile] {
        files.compactMap { file in
            let url = folder.appendingPathComponent(file.path)
            guard let data = try? Data(contentsOf: url) else { return nil }
            return InstructionFile(url: url, tool: file.tool, text: String(decoding: data, as: UTF8.self),
                                   isSymlink: SkillScanner.linkTarget(url) != nil)
        }
    }
}
