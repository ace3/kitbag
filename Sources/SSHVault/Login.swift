import Foundation

/// A sign-in for a website or an app, with its latest versions.
public struct Login: Codable, Hashable, Sendable, Identifiable {
    public static let keptVersions = 10
    /// Bytes of JSON in one version.
    public static let maximumSize = 64 * 1024

    public struct Field: Codable, Hashable, Sendable {
        public var name: String
        public var value: String
        public var isHidden: Bool
        public init(name: String, value: String, isHidden: Bool) { (self.name, self.value, self.isHidden) = (name, value, isHidden) }
    }

    public struct Content: Codable, Hashable, Sendable {
        public var title: String
        public var username: String
        public var password: String
        /// As typed, such as `github.com`.
        public var websites: [String]
        /// An `otpauth:` address or only its key. Empty if there is none.
        public var codeKey: String
        public var notes: String
        public var fields: [Field]

        public init(title: String = "", username: String = "", password: String = "", websites: [String] = [], codeKey: String = "", notes: String = "", fields: [Field] = []) {
            (self.title, self.username, self.password, self.websites, self.codeKey, self.notes, self.fields) = (title, username, password, websites, codeKey, notes, fields)
        }

        public var code: OneTimeCode? { OneTimeCode(codeKey) }
    }

    public struct Version: Codable, Hashable, Sendable, Identifiable {
        public let id: UUID
        let saved: Int64
        public let content: Content
        public var date: Date { Date(timeIntervalSince1970: Double(saved) / 1000) }
    }

    /// Something the user allowed or took back. The later one counts, and of two at the same moment the stricter one.
    struct Permission: Codable, Hashable, Sendable {
        var isGiven = false
        var since: Int64 = 0

        mutating func set(_ isGiven: Bool) {
            guard self.isGiven != isGiven else { return }
            self = Permission(isGiven: isGiven, since: max(Vault.now(), since + 1))
        }

        func merged(with other: Permission) -> Permission { (other.since, other.isGiven ? 0 : 1) > (since, isGiven ? 0 : 1) ? other : self }
    }

    public let id: UUID
    let created: Int64
    /// The last edit or the deletion.
    var changed: Int64
    /// Kept so that other Macs delete it too.
    var isDeleted = false
    /// Oldest first. Empty once deleted.
    var versions: [Version]
    var agentsUse = Permission()
    var agentsRead = Permission()

    public var content: Content { versions.last?.content ?? Content() }
    /// The latest first.
    public var history: [Version] { versions.reversed() }
    /// Agents may ask to use it.
    public var isShared: Bool { agentsUse.isGiven }
    /// Agents may also ask to be given its values.
    public var isReadableByAgents: Bool { isShared && agentsRead.isGiven }

    func merged(with other: Login) -> Login {
        var result = self
        if (other.changed, other.isDeleted ? 1 : 0) > (changed, isDeleted ? 1 : 0) { (result.changed, result.isDeleted) = (other.changed, other.isDeleted) }
        result.agentsUse = agentsUse.merged(with: other.agentsUse)
        result.agentsRead = agentsRead.merged(with: other.agentsRead)
        result.versions = result.isDeleted ? [] : Dictionary((versions + other.versions).map { ($0.id, $0) }) { first, _ in first }.values
            .sorted { ($0.saved, $0.id.uuidString) < ($1.saved, $1.id.uuidString) }.suffix(Self.keptVersions)
        return result
    }

    // MARK: For agents

    /// Agents name a login like a secret. The colon keeps it apart from every path a secret can have.
    public static let agentPrefix = "login:"

    /// Such as `login:github-3f2a`: readable, and still unambiguous with two of the same title.
    public var agentName: String {
        let words = content.title.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-")
        return Self.agentPrefix + (words.isEmpty ? "login" : String(words.prefix(40))) + "-" + id.uuidString.prefix(4).lowercased()
    }

    /// As agents see it: a secret with the fields that have a value, and the code of this moment.
    public func asSecret(at date: Date = Date()) -> Secret {
        let content = content
        var fields: [JSONValue.Field] = []
        func add(_ name: String, _ value: String) {
            if !name.isEmpty, !value.isEmpty, !fields.contains(where: { $0.name == name }) { fields.append(.init(name, .string(value))) }
        }
        add("username", content.username)
        add("password", content.password)
        add("code", content.code?.code(at: date) ?? "")
        content.fields.forEach { add($0.name, $0.value) }
        return Secret(id: id, path: agentName, created: created, moved: created, changed: changed, versions: [.init(id: id, saved: changed, json: JSONValue.object(fields).compact)], mayBeRead: isReadableByAgents)
    }
}

extension Vault {
    /// Sorted by title.
    public var logins: [Login] {
        allLogins.filter { !$0.isDeleted }.sorted { ($0.content.title.localizedLowercase, $0.content.username, $0.id.uuidString) < ($1.content.title.localizedLowercase, $1.content.username, $1.id.uuidString) }
    }

    @discardableResult
    public mutating func addLogin(_ content: Login.Content) throws -> UUID { try addLogins([content])[0] }

    /// Many at once, for an import.
    @discardableResult
    public mutating func addLogins(_ contents: [Login.Content]) throws -> [UUID] {
        try contents.forEach(Self.check)
        let now = Self.now()
        let new = contents.map { Login(id: UUID(), created: now, changed: now, versions: [.init(id: UUID(), saved: now, content: $0)]) }
        if !new.isEmpty { try setLogins(allLogins + new) }
        return new.map(\.id)
    }

    /// Adds a version, unless nothing is different.
    public mutating func setLogin(_ id: UUID, to content: Login.Content) throws {
        try Self.check(content)
        try changeLogin(id) { login in
            guard login.content != content else { return }
            login.changed = max(Self.now(), login.changed + 1, (login.versions.last?.saved ?? 0) + 1)
            login.versions = (login.versions + [.init(id: UUID(), saved: login.changed, content: content)]).suffix(Login.keptVersions)
        }
    }

    /// With all its versions.
    public mutating func deleteLogin(_ id: UUID) throws {
        try changeLogin(id) { login in
            login.changed = max(Self.now(), login.changed + 1)
            (login.isDeleted, login.versions) = (true, [])
        }
    }

    public mutating func setLogin(_ id: UUID, sharedWithAgents isShared: Bool) throws {
        try changeLogin(id) { login in
            login.agentsUse.set(isShared)
            // Sharing it again later must not bring this back.
            if !isShared { login.agentsRead.set(false) }
        }
    }

    public mutating func setLogin(_ id: UUID, readableByAgents isReadable: Bool) throws { try changeLogin(id) { $0.agentsRead.set(isReadable) } }

    private mutating func changeLogin(_ id: UUID, _ edit: (inout Login) -> Void) throws {
        var all = allLogins
        guard let index = all.firstIndex(where: { $0.id == id && !$0.isDeleted }) else { throw VaultError.noSecret }
        edit(&all[index])
        if all != allLogins { try setLogins(all) }
    }

    private static func check(_ content: Login.Content) throws {
        guard try JSONEncoder().encode(content).count <= Login.maximumSize else { throw VaultError.tooLarge }
    }

    static func merged(_ mine: [Login], _ theirs: [Login]) -> [Login] {
        var byID: [UUID: Login] = [:]
        for login in mine + theirs { byID[login.id] = byID[login.id]?.merged(with: login) ?? login }
        return byID.values.sorted { ($0.created, $0.id.uuidString) < ($1.created, $1.id.uuidString) }
    }
}
