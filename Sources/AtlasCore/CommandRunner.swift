import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let output: String
    public let errors: String
}

/// Runs the tools' own command lines.
public struct CommandRunner: Sendable {
    let searchPath: String
    let home: AtlasHome

    public init(searchPath: String, home: AtlasHome) {
        self.searchPath = searchPath
        self.home = home
    }

    /// Apps opened from Finder don't get the shell's PATH, so ask a login shell for it.
    public static func loginShell(home: AtlasHome) async -> CommandRunner {
        let extras = ["/opt/homebrew/bin", "/usr/local/bin", home.path(".local/bin").path, home.path(".bun/bin").path,
                      "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let basic = CommandRunner(searchPath: extras.joined(separator: ":"), home: home)
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let marker = "__ATLAS_PATH__"
        let result = try? await basic.run(shell, ["-ilc", "printf '\\n\(marker)%s\\n' \"$PATH\""], timeout: 10)
        let line = result?.output.components(separatedBy: "\n").last { $0.hasPrefix(marker) }
        let found = line.map { String($0.dropFirst(marker.count)) } ?? ""
        let folders = found.split(separator: ":").map(String.init)
        return CommandRunner(searchPath: (folders + extras.filter { !folders.contains($0) }).joined(separator: ":"), home: home)
    }

    public func locate(_ tool: String) -> URL? {
        if tool.hasPrefix("/") { return URL(fileURLWithPath: tool) }
        return searchPath.split(separator: ":").map { URL(fileURLWithPath: String($0)).appendingPathComponent(tool) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) && !SkillScanner.isFolder($0) }
    }

    public func run(_ tool: String, _ arguments: [String], in folder: URL? = nil, timeout: TimeInterval = 120) async throws -> CommandResult {
        guard let executable = locate(tool) else { throw AtlasError("Couldn't find “\(tool)”. Is it installed?") }

        // Files instead of pipes: a full pipe, or a child that keeps one open, would hang us.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let outputFile = scratch.appendingPathComponent("out"), errorFile = scratch.appendingPathComponent("err")
        for file in [outputFile, errorFile] { FileManager.default.createFile(atPath: file.path, contents: nil) }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = folder ?? home.url
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = searchPath
        environment["HOME"] = home.url.path
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = try FileHandle(forWritingTo: outputFile)
        process.standardError = try FileHandle(forWritingTo: errorFile)

        // Waits for the real exit even if the surrounding task is cancelled: stopping halfway could leave a skill half-written.
        let timedOut = Flag()
        var watchdog: Task<Void, Error>?
        let failure: Error? = await withCheckedContinuation { done in
            process.terminationHandler = { _ in done.resume(returning: nil) }
            do {
                try process.run()
                let pid = process.processIdentifier
                watchdog = Task.detached {
                    try await Task.sleep(for: .seconds(timeout))
                    timedOut.set()
                    let family = Self.descendants(of: pid) + [pid]
                    for member in family { kill(member, SIGTERM) }
                    try await Task.sleep(for: .seconds(2))
                    for member in family { kill(member, SIGKILL) }
                }
            } catch {
                done.resume(returning: error)
            }
        }
        if let failure { throw AtlasError("Couldn't start “\(tool)”: \(failure.localizedDescription)") }
        if timedOut.isSet {
            _ = try? await watchdog?.value // lets it finish off anything that ignored the first signal
            throw AtlasError("“\(tool)” took longer than \(Int(timeout.rounded(.up))) seconds and was stopped.")
        }
        watchdog?.cancel()
        return CommandResult(status: process.terminationStatus,
                             output: Self.plain(outputFile), errors: Self.plain(errorFile))
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    /// Everything the process started, deepest first.
    private static func descendants(of pid: pid_t) -> [pid_t] {
        var children = [pid_t](repeating: 0, count: 512)
        let count = Int(proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.size)))
        return children.prefix(max(0, min(count, children.count))).filter { $0 > 0 }.flatMap { descendants(of: $0) + [$0] }
    }

    /// Runs a command that must succeed.
    @discardableResult
    func check(_ tool: String, _ arguments: [String], timeout: TimeInterval = 180) async throws -> CommandResult {
        let result = try await run(tool, arguments, timeout: timeout)
        guard result.status == 0 else { throw Self.failure(tool, result) }
        return result
    }

    static func failure(_ tool: String, _ result: CommandResult) -> AtlasError {
        // npm puts warnings on one stream and the real reason on the other, so show both.
        let tail = [result.output, result.errors].flatMap { $0.split(whereSeparator: \.isNewline).suffix(4) }.joined(separator: "\n")
        return AtlasError("“\(tool)” failed.\n\(tail)")
    }

    private static func plain(_ file: URL) -> String {
        String(decoding: (try? Data(contentsOf: file)) ?? Data(), as: UTF8.self)
            .replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "")
    }
}
