import CryptoKit
import Foundation

/// The files as they were just before a save.
public struct Backup: Codable, Hashable, Sendable, Identifiable {
    struct Entry: Codable, Hashable, Sendable {
        let path: String
        let name: String
        let sha256: String
    }

    public let id: String
    public let date: Date
    let entries: [Entry]

    public var paths: [String] { entries.map(\.path) }
}

public enum BackupError: Error, Equatable {
    /// The stored copy no longer matches what was saved.
    case damaged(String)
}

/// One folder per save, readable only by the user.
struct BackupStore: Sendable {
    let folder: URL

    func add(_ files: [(path: String, data: Data)]) throws -> Backup? {
        guard !files.isEmpty else { return nil }
        let date = Date.now
        let stamp = date.formatted(.iso8601.year().month().day().dateSeparator(.omitted).time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let id = "\(stamp)-\(UUID().uuidString.prefix(8))"
        let target = folder.appending(path: id)
        let manager = FileManager.default
        try manager.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var entries: [Backup.Entry] = []
        for (index, file) in files.enumerated() {
            let name = "\(index)-\((file.path as NSString).lastPathComponent)"
            try write(file.data, to: target.appending(path: name))
            entries.append(.init(path: file.path, name: name, sha256: Self.digest(file.data)))
        }
        let backup = Backup(id: id, date: date, entries: entries)
        // Last, so a folder without it is a backup that never finished.
        try write(JSONEncoder().encode(backup), to: target.appending(path: "backup.json"))
        return backup
    }

    func all() throws -> [Backup] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .compactMap { try? JSONDecoder().decode(Backup.self, from: Data(contentsOf: $0.appending(path: "backup.json"))) }
            .sorted { $0.date > $1.date }
    }

    func contents(of backup: Backup) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for entry in backup.entries {
            let data = try Data(contentsOf: folder.appending(path: backup.id).appending(path: entry.name))
            guard Self.digest(data) == entry.sha256 else { throw BackupError.damaged(entry.path) }
            result[entry.path] = data
        }
        return result
    }

    private func write(_ data: Data, to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
