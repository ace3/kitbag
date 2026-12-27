import CryptoKit
import Foundation
import SSHRuntime

public enum KeyError: Error, Equatable {
    case needsPassphrase
    case wrongPassphrase
    case notAKey
    case unreadable(String)
    case agent(String)
}

/// A private key as text, with its public key.
public struct KeyPair: Sendable, Equatable {
    public let privateKey: String
    public let passphrase: String?
    public let publicKey: String

    /// Reads a key file. `ssh-keygen` works out the public key, which also proves that the passphrase is right.
    public static func read(_ path: String, passphrase: String? = nil) async throws -> KeyPair {
        guard let data = FileManager.default.contents(atPath: path) else { throw KeyError.unreadable(path) }
        guard data.count < 100_000, let text = String(data: data, encoding: .utf8), text.contains("PRIVATE KEY-----") else { throw KeyError.notAKey }
        let arguments = ["-y", "-f", path]
        let result = if let passphrase {
            try await Askpass.answering(passphrase) { try await CommandRunner.run("/usr/bin/ssh-keygen", arguments, environment: $0) }
        } else {
            try await CommandRunner.run("/usr/bin/ssh-keygen", ["-P", ""] + arguments)
        }
        guard result.status == 0, result.output.split(separator: " ").count >= 2 else {
            if result.errorOutput.contains("incorrect passphrase") { throw passphrase == nil ? KeyError.needsPassphrase : KeyError.wrongPassphrase }
            if result.errorOutput.contains("UNPROTECTED") { throw KeyError.unreadable(path) }
            throw KeyError.notAKey
        }
        return KeyPair(privateKey: text.hasSuffix("\n") ? text : text + "\n", passphrase: passphrase, publicKey: result.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A new ED25519 key in OpenSSH's format, made in memory.
    public static func generate(comment: String) -> KeyPair {
        let key = Curve25519.Signing.PrivateKey(), comment = comment.filter { !$0.isNewline }
        func string(_ data: Data) -> Data { withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data }
        func string(_ text: String) -> Data { string(Data(text.utf8)) }
        let open = key.publicKey.rawRepresentation, blob = string("ssh-ed25519") + string(open)
        let check = VaultFile.random(4)
        var secret = check + check + blob + string(key.rawRepresentation + open) + string(comment)
        var padding: UInt8 = 1
        while secret.count % 8 != 0 { secret.append(padding); padding += 1 }
        let one = Data([0, 0, 0, 1])
        let whole = Data("openssh-key-v1\0".utf8) + string("none") + string("none") + string("") + one + string(blob) + string(secret)
        let body = whole.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
        return KeyPair(privateKey: "-----BEGIN OPENSSH PRIVATE KEY-----\n\(body)\n-----END OPENSSH PRIVATE KEY-----\n", passphrase: nil,
                       publicKey: "ssh-ed25519 \(blob.base64EncodedString())" + (comment.isEmpty ? "" : " \(comment)"))
    }
}

/// Answers a program's passphrase question once, through a named pipe. The passphrase is never in a file,
/// in an argument or in the environment.
enum Askpass {
    static func answering<T: Sendable>(_ passphrase: String, _ body: ([String: String]) async throws -> T) async throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ssheditor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let pipe = folder.appending(path: "answer").path, script = folder.appending(path: "ask").path
        // Asked a second time, the pipe is gone and the answer is empty.
        try Data("#!/bin/sh\n[ -p \"$SSHEDITOR_ANSWER\" ] || exit 1\nIFS= read -r answer < \"$SSHEDITOR_ANSWER\"\n/bin/rm -f \"$SSHEDITOR_ANSWER\"\nprintf '%s\\n' \"$answer\"\n".utf8).write(to: URL(fileURLWithPath: script))
        guard chmod(script, 0o700) == 0, mkfifo(pipe, 0o600) == 0 else { throw KeyError.unreadable(folder.path) }
        // Open for both ways, so this neither waits for a reader nor for a writer.
        let descriptor = open(pipe, O_RDWR | O_NONBLOCK)
        guard descriptor >= 0 else { throw KeyError.unreadable(pipe) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: Data((passphrase + "\n").utf8))
        defer { try? handle.close() }
        return try await body(["SSH_ASKPASS": script, "SSH_ASKPASS_REQUIRE": "force", "SSHEDITOR_ANSWER": pipe])
    }
}
