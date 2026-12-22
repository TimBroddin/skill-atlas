import Foundation

/// Rewrites a config file without ever leaving it damaged.
public enum SafeFile {
    /// Reads `url`, applies `transform`, checks the result, backs up the original, then swaps the file in one step.
    /// Follows symlinks and keeps permissions. Throws, leaving the file alone, if anything looks wrong.
    public static func edit(
        _ url: URL, backups: URL,
        validate: (Data) throws -> Void,
        transform: (String) throws -> String
    ) throws {
        let manager = FileManager.default
        let exists = manager.fileExists(atPath: url.path)
        if !exists, SkillScanner.linkTarget(url) != nil {
            throw AtlasError("\(url.lastPathComponent) is a link to a missing file, so it was not changed.")
        }
        let target = exists ? URL(fileURLWithPath: SkillScanner.realFolder(url).path) : url
        let original = exists ? try Data(contentsOf: target) : nil
        guard let text = String(data: original ?? Data(), encoding: .utf8) else {
            throw AtlasError("\(url.lastPathComponent) is not plain text, so it was not changed.")
        }

        // Work with plain newlines, and put Windows ones back afterwards.
        let windows = text.contains("\r\n")
        var edited = try transform(windows ? text.replacingOccurrences(of: "\r\n", with: "\n") : text)
        if windows { edited = edited.replacingOccurrences(of: "\n", with: "\r\n") }
        guard edited != text else { return }
        let result = Data(edited.utf8)
        try validate(result)

        if let original { try backUp(original, named: url.lastPathComponent, in: backups) }

        let folder = target.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".\(target.lastPathComponent).atlas-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: temporary) }
        let mode = exists ? try manager.attributesOfItem(atPath: target.path)[.posixPermissions] ?? 0o600 : 0o600
        guard manager.createFile(atPath: temporary.path, contents: result, attributes: [.posixPermissions: mode]) else {
            throw AtlasError("Could not write next to \(target.path).")
        }

        let current = manager.fileExists(atPath: target.path) ? try Data(contentsOf: target) : nil
        guard current == original else {
            throw AtlasError("\(url.lastPathComponent) was changed by another program just now. Nothing was written, so try again.")
        }
        guard rename(temporary.path, target.path) == 0 else {
            throw AtlasError("Could not replace \(target.path): \(String(cString: strerror(errno)))")
        }
    }

    private static func backUp(_ data: Data, named name: String, in folder: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("\(stamp())-\(name)")
        guard manager.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw AtlasError("Could not make a backup in \(folder.path), so nothing was changed.")
        }
    }

    /// Sortable and unique, so two backups never share a name.
    static func stamp() -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return "\(format.string(from: Date()))-\(UUID().uuidString.prefix(4))"
    }
}
