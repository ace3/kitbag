import CryptoKit
import Foundation

/// One key in the vault.
public struct VaultItem: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    /// Also the name of its public key file, so only letters, numbers, `.`, `_` and `-`.
    public internal(set) var name: String
    /// The file as ssh knows it. Empty once deleted.
    public internal(set) var privateKey: String
    /// Of the private key itself, if it has one.
    public internal(set) var passphrase: String?
    /// One line: type, key and comment.
    public internal(set) var publicKey: String
    let created: Int64
    /// The later version wins when two Macs changed the same key.
    var modified: Int64
    /// Kept so that other Macs delete it too.
    var isDeleted = false
    var isGuarded: Bool?
    /// Only used after the user approved it, one time each. Such a key never goes to the Mac's ssh-agent.
    public var asksFirst: Bool { isGuarded == true }

    public var type: String {
        switch publicKey.split(separator: " ").first ?? "" {
        case "ssh-ed25519": "ED25519"
        case "ssh-rsa": "RSA"
        case let type where type.hasPrefix("ecdsa-"): "ECDSA"
        case let type: String(type)
        }
    }

    public var comment: String { publicKey.split(separator: " ", maxSplits: 2).dropFirst(2).first.map(String.init) ?? "" }

    /// As ssh prints it.
    public var fingerprint: String { Self.fingerprint(of: publicKey) ?? "" }

    public static func fingerprint(ofPublicKey publicKey: String) -> String? { fingerprint(of: publicKey) }

    static func fingerprint(of publicKey: String) -> String? {
        let words = publicKey.split(separator: " ")
        guard words.count > 1, let key = Data(base64Encoded: String(words[1])) else { return nil }
        return "SHA256:" + Data(SHA256.hash(data: key)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

/// An unlocked vault. Every change makes a new encrypted file; nothing readable is written.
public struct Vault: Sendable {
    public static let minimumPasswordLength = 12

    private struct Contents: Codable, Equatable {
        var items: [VaultItem]
        /// Missing in format 1, which can't have any.
        var secrets: [Secret]?
        /// Folders agents may see. In here, because a program running as the user can edit the app's settings.
        var shares: [Share]?
        /// Hosts agents may ask to use, by the name in the config.
        var hosts: [Share]?
        var logins: [Login]?
        /// The vault key from before the last password change, until the change has reached the cloud.
        var previousKey: Data?

        /// Combines what both have.
        mutating func take(_ other: Contents) {
            items = Vault.merged(items, other.items)
            if secrets != nil || other.secrets != nil { secrets = Vault.merged(secrets ?? [], other.secrets ?? []) }
            if shares != nil || other.shares != nil { shares = Share.merged(shares ?? [], other.shares ?? []) }
            if hosts != nil || other.hosts != nil { hosts = Share.merged(hosts ?? [], other.hosts ?? []) }
            if logins != nil || other.logins != nil { logins = Vault.merged(logins ?? [], other.logins ?? []) }
        }
    }

    private(set) var file: VaultFile
    private var key: SymmetricKey
    /// Wraps `key`. It opens nothing else, so keeping it gives away no more than `key` does.
    private var passwordKey: SymmetricKey
    private var contents: Contents

    public var id: UUID { file.vault }
    public var items: [VaultItem] { contents.items.filter { !$0.isDeleted }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    /// The encrypted file.
    public func data() throws -> Data { try file.encoded() }

    // MARK: Opening

    public init(newWithPassword password: String) throws { try self.init(newWithPassword: password, iterations: VaultFile.iterations) }

    init(newWithPassword password: String, iterations: Int) throws {
        file = VaultFile(vault: UUID(), iterations: iterations, salt: Data(), passwordChanged: 0)
        key = SymmetricKey(size: .bits256)
        passwordKey = key
        contents = Contents(items: [])
        try setPassword(password)
        contents.previousKey = nil
        try seal()
    }

    public init(data: Data, password: String) throws {
        file = try VaultFile(data: data)
        passwordKey = try VaultFile.stretch(password, salt: file.salt, iterations: file.iterations)
        guard let raw = VaultFile.open(file.wrappedKey, passwordKey, file.keyHeader) else { throw VaultError.wrongPassword }
        key = SymmetricKey(data: raw)
        contents = try Self.contents(of: file, key)
    }

    private static func contents(of file: VaultFile, _ key: SymmetricKey) throws -> Contents {
        guard let data = VaultFile.open(file.sealed, key, file.itemsHeader), let contents = try? JSONDecoder().decode(Contents.self, from: data) else { throw VaultError.damaged }
        return contents
    }

    private mutating func seal() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        file.sealed = try VaultFile.seal(encoder.encode(contents), key, file.itemsHeader)
    }

    private mutating func wrapKey() throws { file.wrappedKey = try VaultFile.seal(key.withUnsafeBytes { Data($0) }, passwordKey, file.keyHeader) }

    // MARK: Secrets

    /// Whether the file has the format for secrets. Adding the first one changes it, and then versions of the app
    /// before 1.2 refuse the file. They would drop the secrets without a word if they didn't.
    public var holdsSecrets: Bool { file.format >= VaultFile.secretsFormat }

    var allSecrets: [Secret] { contents.secrets ?? [] }

    mutating func setSecrets(_ secrets: [Secret]) throws {
        try raiseFormat(to: VaultFile.secretsFormat)
        contents.secrets = secrets
        try seal()
    }

    var allShares: [Share] { contents.shares ?? [] }

    mutating func setShares(_ shares: [Share]) throws {
        try raiseFormat(to: VaultFile.secretsFormat)
        contents.shares = shares
        try seal()
    }

    var allHostShares: [Share] { contents.hosts ?? [] }

    mutating func setHostShares(_ hosts: [Share]) throws {
        try raiseFormat(to: VaultFile.secretsFormat)
        contents.hosts = hosts
        try seal()
    }

    /// The same for logins, which versions before 1.6 would drop.
    public var holdsLogins: Bool { file.format >= VaultFile.loginsFormat }

    var allLogins: [Login] { contents.logins ?? [] }

    mutating func setLogins(_ logins: [Login]) throws {
        try raiseFormat(to: VaultFile.loginsFormat)
        contents.logins = logins
        try seal()
    }

    private mutating func raiseFormat(to format: Int) throws {
        guard file.format < format else { return }
        file.format = format
        // The format is part of what protects the key.
        try wrapKey()
    }

    static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    // MARK: Changing

    /// Also makes a new vault key, so an old copy of the file with the old password opens nothing newer.
    public mutating func setPassword(_ password: String) throws {
        guard password.count >= Self.minimumPasswordLength else { throw VaultError.weakPassword }
        let old = key
        key = SymmetricKey(size: .bits256)
        file.salt = VaultFile.random(32)
        file.passwordChanged = max(Self.now(), file.passwordChanged + 1)
        passwordKey = try VaultFile.stretch(password, salt: file.salt, iterations: file.iterations)
        try wrapKey()
        // Two changes without a sync in between: the cloud still has the first key.
        contents.previousKey = contents.previousKey ?? old.withUnsafeBytes { Data($0) }
        try seal()
    }

    /// Whether a password is the vault's. Slow, like opening it.
    public func isPassword(_ password: String) -> Bool {
        (try? VaultFile.stretch(password, salt: file.salt, iterations: file.iterations)).flatMap { VaultFile.open(file.wrappedKey, $0, file.keyHeader) } != nil
    }

    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 100 && !name.hasPrefix(".") && !name.hasPrefix("-")
            && name.utf8.allSatisfy { ($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x7A || (0x30...0x39).contains($0) || [0x2D, 0x2E, 0x5F].contains($0) }
    }

    /// Two files whose names differ only in case are one file on a Mac.
    private func isTaken(_ name: String, except id: UUID? = nil) -> Bool { items.contains { $0.id != id && $0.name.lowercased() == name.lowercased() } }

    @discardableResult
    public mutating func add(name: String, _ pair: KeyPair) throws -> VaultItem {
        guard Self.isValidName(name) else { throw VaultError.invalidName(name) }
        if let same = items.first(where: { $0.fingerprint == VaultItem.fingerprint(of: pair.publicKey) }) { throw VaultError.keyExists(same.name) }
        guard !isTaken(name) else { throw VaultError.keyExists(name) }
        let now = Self.now()
        let item = VaultItem(id: UUID(), name: name, privateKey: pair.privateKey, passphrase: pair.passphrase, publicKey: pair.publicKey, created: now, modified: now)
        contents.items.append(item)
        try seal()
        return item
    }

    public mutating func rename(_ id: UUID, to name: String) throws {
        guard Self.isValidName(name) else { throw VaultError.invalidName(name) }
        guard !isTaken(name, except: id) else { throw VaultError.keyExists(name) }
        try change(id) { $0.name = name }
    }

    public mutating func delete(_ id: UUID) throws {
        try change(id) {
            $0.isDeleted = true
            $0.privateKey = ""
            $0.passphrase = nil
        }
    }

    /// In the newer format, because the app before 1.2 would drop the mark and hand the key to ssh-agent.
    public mutating func setAsksFirst(_ id: UUID, _ asksFirst: Bool) throws {
        guard let item = items.first(where: { $0.id == id }), item.asksFirst != asksFirst else { return }
        try raiseFormat(to: VaultFile.secretsFormat)
        try change(id) { $0.isGuarded = asksFirst }
    }

    private mutating func change(_ id: UUID, _ edit: (inout VaultItem) -> Void) throws {
        guard let index = contents.items.firstIndex(where: { $0.id == id }) else { return }
        edit(&contents.items[index])
        contents.items[index].modified = max(Self.now(), contents.items[index].modified + 1)
        try seal()
    }

    // MARK: Combining

    /// Takes in what another copy of this vault has. Returns whether the other copy lacks something.
    mutating func merge(_ data: Data) throws -> Bool {
        let other = try VaultFile(data: data)
        guard other.vault == file.vault else { throw VaultError.otherVault }
        if other == file { return false }
        let theirs: Contents
        var hasNewHeader = false
        if VaultFile.open(other.sealed, key, other.itemsHeader) != nil {
            theirs = try Self.contents(of: other, key)
            // Two Macs that raised the format wrapped the same key twice. Taking theirs ends the difference.
            if other.format >= file.format, other.wrappedKey != file.wrappedKey, (other.salt, other.iterations, other.passwordChanged) == (file.salt, file.iterations, file.passwordChanged) {
                file = other
                hasNewHeader = true
            }
        } else if other.passwordChanged < file.passwordChanged, let previous = contents.previousKey, let old = try? Self.contents(of: other, SymmetricKey(data: previous)) {
            // Still from before the password was changed here.
            theirs = old
            if other.format > file.format {
                try raiseFormat(to: other.format)
                hasNewHeader = true
            }
        } else {
            throw other.passwordChanged > file.passwordChanged ? VaultError.passwordChanged : VaultError.damaged
        }
        let before = contents
        contents.take(theirs)
        if contents != before || hasNewHeader { try seal() }
        var same = theirs
        same.take(Contents(items: []))
        return contents.items != same.items || allSecrets != same.secrets ?? [] || allShares != same.shares ?? [] || allHostShares != same.hosts ?? [] || allLogins != same.logins ?? [] || other.wrappedKey != file.wrappedKey
    }

    /// Moves everything here into another copy or another vault, which stays what it is.
    mutating func join(_ data: Data, password: String) throws {
        var other = try Vault(data: data, password: password)
        try other.raiseFormat(to: file.format)
        other.contents.take(contents)
        try other.seal()
        self = other
    }

    /// The cloud has the new vault key, so the old one is of no more use.
    mutating func forgetPreviousKey() throws {
        guard contents.previousKey != nil else { return }
        contents.previousKey = nil
        try seal()
    }

    /// The same result on every Mac, whichever side it starts from.
    private static func merged(_ mine: [VaultItem], _ theirs: [VaultItem]) -> [VaultItem] {
        var byID: [UUID: VaultItem] = [:]
        for item in mine + theirs {
            if let known = byID[item.id], !isLater(item, known) { continue }
            byID[item.id] = item
        }
        var items = byID.values.sorted { ($0.created, $0.id.uuidString) < ($1.created, $1.id.uuidString) }
        // Two Macs may have used one name for different keys. The later one gets a number.
        var names: Set<String> = []
        for index in items.indices where !items[index].isDeleted {
            let name = items[index].name
            var number = 2
            while names.contains(items[index].name.lowercased()) {
                items[index].name = "\(name)-\(number)"
                number += 1
            }
            names.insert(items[index].name.lowercased())
        }
        return items
    }

    private static func isLater(_ a: VaultItem, _ b: VaultItem) -> Bool {
        if a.modified != b.modified { return a.modified > b.modified }
        if a.isDeleted != b.isDeleted { return a.isDeleted }
        return (a.name, a.publicKey) > (b.name, b.publicKey)
    }
}
