import Foundation

/// A JSON object kept at a path such as `myapp/staging/db`, with its latest versions.
public struct Secret: Codable, Hashable, Sendable, Identifiable {
    public static let keptVersions = 10
    /// Bytes of JSON in one version.
    public static let maximumSize = 256 * 1024

    public struct Version: Codable, Hashable, Sendable, Identifiable {
        public let id: UUID
        let saved: Int64
        /// On one line.
        let json: String

        public var date: Date { Date(timeIntervalSince1970: Double(saved) / 1000) }
        public var value: JSONValue { (try? JSONValue(parsing: json)) ?? .object([]) }
    }

    public let id: UUID
    /// Empty once deleted.
    public internal(set) var path: String
    let created: Int64
    /// When it got its path, apart from `changed`: moving it on one Mac and editing it on another keeps both.
    var moved: Int64
    /// The last edit or the deletion.
    var changed: Int64
    /// Kept so that other Macs delete it too.
    var isDeleted = false
    /// Oldest first. Empty once deleted.
    var versions: [Version]
    /// Whether an agent may be given the value itself, and when that was decided.
    var mayBeRead: Bool?
    var mayBeReadSince: Int64?

    public var isReadableByAgents: Bool { mayBeRead == true }
    /// The latest first.
    public var history: [Version] { versions.reversed() }
    public var value: JSONValue { versions.last?.value ?? .object([]) }
    public var folder: String { path.split(separator: "/").dropLast().joined(separator: "/") }
    public var name: String { path.split(separator: "/").last.map(String.init) ?? "" }

    /// Parts of letters, numbers and `.` `_` `-` `@` `+`, with a slash between them. `#` is kept free: it will
    /// separate a path from a field.
    public static func isValidPath(_ path: String) -> Bool {
        path.utf8.count <= 200 && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && part.utf8.allSatisfy {
                ($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x7A || (0x30...0x39).contains($0) || "._-@+".utf8.contains($0)
            }
        }
    }

    // MARK: Combining

    /// The same whichever side it starts from. Versions of both are kept, so an edit made meanwhile on another Mac
    /// is still in the history.
    func merged(with other: Secret) -> Secret {
        var result = self
        // A deleted one has no path to offer, however late it was moved.
        if (other.path.isEmpty ? 0 : 1, other.moved, other.path) > (path.isEmpty ? 0 : 1, moved, path) { (result.moved, result.path) = (other.moved, other.path) }
        if (other.changed, other.isDeleted ? 1 : 0) > (changed, isDeleted ? 1 : 0) { (result.changed, result.isDeleted) = (other.changed, other.isDeleted) }
        // Of two decisions at the same moment, the stricter one.
        if (other.mayBeReadSince ?? 0, other.mayBeRead == true ? 0 : 1) > (mayBeReadSince ?? 0, mayBeRead == true ? 0 : 1) {
            (result.mayBeRead, result.mayBeReadSince) = (other.mayBeRead, other.mayBeReadSince)
        }
        if result.isDeleted {
            result.erase()
        } else {
            result.versions = Dictionary((versions + other.versions).map { ($0.id, $0) }) { first, _ in first }.values.sorted { ($0.saved, $0.id.uuidString) < ($1.saved, $1.id.uuidString) }
            result.trim()
        }
        return result
    }

    mutating func trim() { versions = versions.suffix(Self.keptVersions) }

    mutating func erase() {
        isDeleted = true
        path = ""
        versions = []
    }
}

extension Vault {
    /// Sorted by path.
    public var secrets: [Secret] { allSecrets.filter { !$0.isDeleted }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending } }

    @discardableResult
    public mutating func addSecret(at path: String, _ value: JSONValue) throws -> UUID {
        try check(path)
        let now = Self.now(), json = try Self.json(value)
        let secret = Secret(id: UUID(), path: path, created: now, moved: now, changed: now, versions: [.init(id: UUID(), saved: now, json: json)])
        try setSecrets(allSecrets + [secret])
        return secret.id
    }

    /// Adds a version, unless nothing is different.
    public mutating func setSecret(_ id: UUID, to value: JSONValue) throws {
        let json = try Self.json(value)
        try changeSecret(id) { secret in
            guard secret.versions.last?.json != json else { return }
            let now = max(Self.now(), secret.changed + 1, (secret.versions.last?.saved ?? 0) + 1)
            secret.changed = now
            secret.versions.append(.init(id: UUID(), saved: now, json: json))
            secret.trim()
        }
    }

    public mutating func moveSecret(_ id: UUID, to path: String) throws {
        try check(path, except: id)
        try changeSecret(id) { secret in
            guard secret.path != path else { return }
            secret.moved = max(Self.now(), secret.moved + 1)
            secret.path = path
        }
    }

    public mutating func setReadableByAgents(_ id: UUID, _ isReadable: Bool) throws {
        try changeSecret(id) { secret in
            guard secret.isReadableByAgents != isReadable else { return }
            secret.mayBeRead = isReadable
            secret.mayBeReadSince = max(Self.now(), (secret.mayBeReadSince ?? 0) + 1)
        }
    }

    /// With all its versions.
    public mutating func deleteSecret(_ id: UUID) throws {
        try changeSecret(id) { secret in
            secret.changed = max(Self.now(), secret.changed + 1)
            secret.erase()
        }
    }

    private mutating func changeSecret(_ id: UUID, _ edit: (inout Secret) -> Void) throws {
        var all = allSecrets
        guard let index = all.firstIndex(where: { $0.id == id && !$0.isDeleted }) else { throw VaultError.noSecret }
        edit(&all[index])
        if all != allSecrets { try setSecrets(all) }
    }

    private func check(_ path: String, except id: UUID? = nil) throws {
        guard Secret.isValidPath(path) else { throw VaultError.invalidPath }
        guard !secrets.contains(where: { $0.path == path && $0.id != id }) else { throw VaultError.pathExists(path) }
    }

    private static func json(_ value: JSONValue) throws -> String {
        guard value.fields != nil else { throw VaultError.notAnObject }
        let json = value.compact
        guard json.utf8.count <= Secret.maximumSize else { throw VaultError.tooLarge }
        return json
    }

    static func merged(_ mine: [Secret], _ theirs: [Secret]) -> [Secret] {
        var byID: [UUID: Secret] = [:]
        for secret in mine + theirs { byID[secret.id] = byID[secret.id]?.merged(with: secret) ?? secret }
        var all = byID.values.sorted { ($0.created, $0.id.uuidString) < ($1.created, $1.id.uuidString) }
        // Two Macs may have used one path for different secrets. The later one gets a number.
        var paths: Set<String> = []
        for index in all.indices where !all[index].isDeleted {
            let path = all[index].path
            var number = 2
            while !paths.insert(all[index].path).inserted {
                all[index].path = "\(path)-\(number)"
                number += 1
            }
        }
        return all
    }
}
