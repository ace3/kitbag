import Foundation

/// How a host's section looked at some earlier save.
public struct HostVersion: Identifiable, Hashable, Sendable {
    public let id: String
    /// When it was replaced by the next version.
    public let date: Date
    /// Its lines, or `nil` while the host didn't exist.
    public let text: String?
}

extension ConfigStore {
    /// The different versions of a host found in the backups, newest first, without the current one.
    public func history(of alias: String, in path: String, current: String) throws -> [HostVersion] {
        var versions: [HostVersion] = [], newer: String? = current
        for backup in try listBackups() where backup.paths.contains(path) {
            // A damaged backup hides only itself.
            guard let document = try? documents(of: backup)[path] else { continue }
            let text = document.blocks.first { $0.kind == .host && $0.aliases.contains(alias) }.map(document.text(of:))
            guard text?.trimmingCharacters(in: .newlines) != newer?.trimmingCharacters(in: .newlines) else { continue }
            versions.append(HostVersion(id: backup.id, date: backup.date, text: text))
            newer = text
        }
        return versions
    }
}
