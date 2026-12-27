import Foundation
import SSHRuntime

/// What agents asked for on this Mac and what became of it. Never a value, and never what a command printed.
public struct AgentLog: Sendable {
    public enum Outcome: String, Codable, Sendable {
        case approved, remembered, denied, unanswered, locked, refused, answered
    }

    public struct Entry: Codable, Sendable, Identifiable, Equatable {
        public var id = UUID()
        public var date = Date()
        /// What the program calls itself.
        public var client: String
        public var tool: String
        public var command: String?
        public var folder: String?
        /// The server it ran on.
        public var host: String?
        public var secrets: [String] = []
        public var outcome: Outcome
        /// How the command ended, or why it was refused.
        public var detail: String?
    }

    public static let days = 90
    private let file: URL

    public init(file: URL) { self.file = file }

    /// The latest first. A command is written when it starts and again when it ends; the later one counts.
    public func entries(now: Date = Date()) -> [Entry] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder(), oldest = now.addingTimeInterval(-Double(Self.days) * 86400)
        var known: Set<UUID> = []
        return text.split(separator: "\n").reversed().compactMap { try? decoder.decode(Entry.self, from: Data($0.utf8)) }.filter { $0.date >= oldest && known.insert($0.id).inserted }
    }

    public func add(_ entry: Entry) throws {
        var entry = entry
        // An agent may have typed a password into the command itself.
        entry.command = entry.command.map(Secrets.removed)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let line = try JSONEncoder().encode(entry) + Data("\n".utf8)
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: line)
    }

    /// Removes what is older than `days`.
    public func prune(now: Date = Date()) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let encoder = JSONEncoder(), kept = try entries(now: now).reversed().map { try encoder.encode($0) + Data("\n".utf8) }.reduce(Data(), +)
        guard try kept != Data(contentsOf: file) else { return }
        try kept.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public func clear() throws { if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) } }
}
