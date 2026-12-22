import Foundation
@testable import AtlasCore

/// A throwaway home folder. Tests never touch the real one.
final class Fixture {
    let root: URL
    var home: AtlasHome { AtlasHome(root) }

    init() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        let folder = base.appendingPathComponent("atlas-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = SkillScanner.realFolder(folder)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    @discardableResult
    func write(_ path: String, _ text: String) throws -> URL {
        let target = url(path)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: target)
        return target
    }

    @discardableResult
    func skill(_ folder: String, name: String? = nil, description: String = "Does things") throws -> URL {
        let id = name ?? (folder as NSString).lastPathComponent
        return try write("\(folder)/SKILL.md", "---\nname: \(id)\ndescription: \(description)\n---\n\n# \(id)\n")
    }

    func link(_ path: String, to target: String) throws {
        let from = url(path)
        try FileManager.default.createDirectory(
            at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: from.path, withDestinationPath: target.hasPrefix("/") ? target : url(target).path)
    }

    func read(_ path: String) throws -> String { try String(contentsOf: url(path), encoding: .utf8) }
}
