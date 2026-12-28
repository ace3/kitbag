import CommonCrypto
import CryptoKit
import Foundation

public enum VaultError: Error, Equatable {
    case wrongPassword
    /// Shorter than `Vault.minimumPasswordLength`.
    case weakPassword
    /// Not a vault, changed by someone without the password, or cut off.
    case damaged
    /// Made by a newer version of the app.
    case tooNew
    /// The other file belongs to another vault. Its password is needed to combine them.
    case otherVault
    /// The password was changed on another Mac.
    case passwordChanged
    case keyExists(String)
    case invalidName(String)
    case locked
    case invalidPath
    case pathExists(String)
    /// It was deleted meanwhile.
    case noSecret
    /// A secret is a JSON object, not a list or a single value.
    case notAnObject
    /// More than `Secret.maximumSize`.
    case tooLarge
}

/// What is stored on disk and in the cloud. Everything but the numbers needed to open it is encrypted.
///
/// The password is stretched with PBKDF2 to unwrap a random vault key; the vault key encrypts the items.
/// Both use AES-256-GCM, which also refuses a file that was tampered with.
struct VaultFile: Codable, Equatable, Sendable {
    /// The first one that can hold secrets.
    static let secretsFormat = 2
    static let loginsFormat = 3
    static let currentFormat = 3
    static let iterations = 1_000_000

    /// New vaults stay readable for version 1.1 until they get a secret.
    var format = 1
    var vault: UUID
    var kdf = "PBKDF2-HMAC-SHA256"
    var iterations: Int
    var salt: Data
    /// Milliseconds since 1970; the later password wins.
    var passwordChanged: Int64
    var wrappedKey: Data
    var sealed: Data

    /// Tied to the encrypted parts, so nobody can swap these values without the vault key.
    /// It starts with the app's old name for good: with another one, no vault would open any more.
    private var openHeader: String { "SSHEditorVault|\(format)|\(vault.uuidString)|\(kdf)|\(iterations)|\(salt.base64EncodedString())|\(passwordChanged)" }
    var keyHeader: Data { Data("key|\(openHeader)".utf8) }
    var itemsHeader: Data { Data("items|\(openHeader)|\(wrappedKey.base64EncodedString())".utf8) }

    init(data: Data) throws {
        struct Format: Decodable { let format: Int }
        guard let format = try? JSONDecoder().decode(Format.self, from: data).format else { throw VaultError.damaged }
        guard format <= Self.currentFormat else { throw VaultError.tooNew }
        guard let file = try? JSONDecoder().decode(VaultFile.self, from: data), file.kdf == "PBKDF2-HMAC-SHA256", file.salt.count >= 16,
              // Neither weakened, nor so high that opening it would take forever.
              (600_000...20_000_000).contains(file.iterations) else { throw VaultError.damaged }
        self = file
    }

    init(vault: UUID, iterations: Int, salt: Data, passwordChanged: Int64) {
        self.vault = vault
        self.iterations = iterations
        self.salt = salt
        self.passwordChanged = passwordChanged
        wrappedKey = Data()
        sealed = Data()
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// The key that opens `wrappedKey`. Slow on purpose.
    static func stretch(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        // The same letters can be typed in two ways on different keyboards.
        let password = Array(password.precomposedStringWithCompatibilityMapping.utf8)
        var key = [UInt8](repeating: 0, count: 32)
        let status = password.withUnsafeBufferPointer { password in
            password.withMemoryRebound(to: CChar.self) { password in
                salt.withUnsafeBytes { salt in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password.baseAddress, password.count, salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &key, key.count)
                }
            }
        }
        guard status == kCCSuccess else { throw VaultError.damaged }
        defer { memset_s(&key, key.count, 0, key.count) }
        return SymmetricKey(data: key)
    }

    static func seal(_ data: Data, _ key: SymmetricKey, _ header: Data) throws -> Data { try AES.GCM.seal(data, using: key, authenticating: header).combined! }

    static func open(_ data: Data, _ key: SymmetricKey, _ header: Data) -> Data? {
        (try? AES.GCM.SealedBox(combined: data)).flatMap { try? AES.GCM.open($0, using: key, authenticating: header) }
    }

    static func random(_ count: Int) -> Data { SymmetricKey(size: .init(bitCount: count * 8)).withUnsafeBytes { Data($0) } }
}
