import Foundation
import SSHRuntime

/// Lends keys to macOS's ssh-agent, which every program that uses ssh already asks.
public struct KeyAgent: Sendable {
    private let environment: [String: String]

    /// Without a socket, the agent macOS runs for the user.
    public init(socket: String? = nil) { environment = socket.map { ["SSH_AUTH_SOCK": $0] } ?? [:] }

    /// The agent forgets the key by itself after `lifetime`, even if this app is gone by then.
    public func add(_ item: VaultItem, lifetime: Duration?) async throws {
        let arguments = (lifetime.map { ["-t", "\($0.components.seconds)"] } ?? []) + ["-q", "-"], input = Data(item.privateKey.utf8)
        let result = if let passphrase = item.passphrase {
            try await Askpass.answering(passphrase) { try await CommandRunner.run("/usr/bin/ssh-add", arguments, input: input, environment: environment.merging($0) { $1 }) }
        } else {
            try await CommandRunner.run("/usr/bin/ssh-add", arguments, input: input, environment: environment)
        }
        guard result.status == 0 else { throw KeyError.agent(Self.reason(result)) }
    }

    public func remove(_ publicKey: String) async throws {
        let result = try await CommandRunner.run("/usr/bin/ssh-add", ["-q", "-d", "-"], input: Data((publicKey + "\n").utf8), environment: environment)
        if result.status == 0 { return }
        // It may have expired already.
        guard let fingerprint = VaultItem.fingerprint(of: publicKey), await fingerprints()?.contains(fingerprint) == false else { throw KeyError.agent(Self.reason(result)) }
    }

    /// `nil` if no agent answers.
    public func fingerprints() async -> Set<String>? {
        guard let result = try? await CommandRunner.run("/usr/bin/ssh-add", ["-l"], timeout: .seconds(3), environment: environment), result.status != 2 else { return nil }
        return Set(result.output.split(separator: "\n").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) }.filter { $0.hasPrefix("SHA256:") })
    }

    private static func reason(_ result: CommandResult) -> String {
        Secrets.removed(from: result.errorOutput.split(separator: "\n").last.map(String.init) ?? "ssh-add stopped with code \(result.status).")
    }
}

/// An ssh-agent for one use, with only the keys that use needs. It ends with `stop`, or by itself soon after the app is gone.
public final class PrivateAgent: Sendable {
    public let socket: String
    private let folder: URL
    /// The agent lives as long as the program it started, and that one as long as this stays open.
    private let line: FileHandle

    public init(with keys: [VaultItem], lifetime: Duration) async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ssheditor-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        socket = folder.appending(path: "agent").path
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-agent")
        process.arguments = ["-a", socket, "/bin/cat"]
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        line = pipe.fileHandleForWriting
        _ = fcntl(line.fileDescriptor, F_SETFD, FD_CLOEXEC)
        do {
            try process.run()
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: socket) { try await Task.sleep(for: .milliseconds(20)) }
            for key in keys { try await KeyAgent(socket: socket).add(key, lifetime: lifetime) }
        } catch {
            await stop()
            throw error
        }
    }

    public func stop() async {
        // At once, because the agent itself takes some seconds to notice.
        _ = try? await CommandRunner.run("/usr/bin/ssh-add", ["-q", "-D"], timeout: .seconds(3), environment: ["SSH_AUTH_SOCK": socket])
        try? line.close()
        try? FileManager.default.removeItem(at: folder)
    }
}

/// The public keys, as files a `Host` can name. ssh reads one to know which key to ask the agent for.
public enum PublicKeyFiles {
    public static func write(_ items: [VaultItem], to folder: URL) throws {
        let files = FileManager.default
        if items.isEmpty, !files.fileExists(atPath: folder.path) { return }
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let wanted = Dictionary(uniqueKeysWithValues: items.map { ("\($0.name).pub", Data(($0.publicKey + "\n").utf8)) })
        for (name, data) in wanted {
            let url = folder.appending(path: name)
            if (try? Data(contentsOf: url)) == data { continue }
            try data.write(to: url, options: .atomic)
            // ssh complains about a file named as a key that others can read, public or not.
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        // This folder is the app's own. Anything that isn't a public key stays.
        for name in try files.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".pub") && wanted[name] == nil {
            try files.removeItem(at: folder.appending(path: name))
        }
    }
}
