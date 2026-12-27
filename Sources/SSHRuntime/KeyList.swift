import Foundation
import SSHConfigKit

/// A private key on this Mac. The private part is never read by the app; `ssh-keygen` answers for it.
public struct SSHKey: Identifiable, Hashable, Sendable {
    public let path: String
    /// Such as `ED25519`.
    public let type: String?
    public let bits: Int?
    public let fingerprint: String?
    public let comment: String?
    public let hasPassphrase: Bool?
    public let isInAgent: Bool
    /// The names of the hosts that use it.
    public let hosts: [String]
    public let problems: [String]

    public var id: String { path }
}

public enum KeyList {
    /// `also` names files outside ~/.ssh that no host may name any more. They are listed while they exist.
    public static func find(_ inventory: HostInventory, also: [String] = []) async -> [SSHKey] {
        let home = inventory.config.home, folder = home + "/.ssh"
        var hosts: [String: [String]] = [:]
        for host in inventory.hosts where !host.isDisabled {
            for file in host.keyFiles where !file.contains("%") && file.lowercased() != "none" {
                let path = file.hasPrefix("~/") ? home + file.dropFirst() : file
                // Public halves of the vault's keys.
                if path.hasPrefix(folder + "/vault/") { continue }
                if hosts[path]?.contains(host.alias) != true { hosts[path, default: []].append(host.alias) }
            }
        }
        var paths = hosts.keys.filter { $0.hasPrefix("/") }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where isPrivateKey("\(folder)/\(name)") { paths.append("\(folder)/\(name)") }

        paths += also.filter { FileManager.default.fileExists(atPath: $0) }

        let agent = await agentFingerprints(), users = hosts
        return await withTaskGroup(of: SSHKey.self) { group in
            for path in Set(paths) { group.addTask { await read(path, home: home, hosts: users[path] ?? [], agent: agent) } }
            return await group.reduce(into: []) { $0.append($1) }.sorted { $0.path < $1.path }
        }
    }

    /// Only the first line, which names the format.
    private static func isPrivateKey(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 40) else { return false }
        let text = String(decoding: start, as: UTF8.self)
        return text.hasPrefix("-----BEGIN ") && text.contains("PRIVATE KEY")
    }

    private static func read(_ path: String, home: String, hosts: [String], agent: Set<String>) async -> SSHKey {
        var problems: [String] = []
        func key(_ type: String? = nil, _ bits: Int? = nil, _ fingerprint: String? = nil, _ comment: String? = nil, _ hasPassphrase: Bool? = nil) -> SSHKey {
            SSHKey(path: path, type: type, bits: bits, fingerprint: fingerprint, comment: comment, hasPassphrase: hasPassphrase,
                   isInAgent: fingerprint.map(agent.contains) ?? false, hosts: hosts, problems: problems)
        }
        // macOS asks for permission before an app may look into these folders.
        if let name = ["Downloads", "Desktop"].first(where: { path.hasPrefix("\(home)/\($0)/") }) {
            problems.append("It is in \(name), where it is easy to delete or share by accident. Move it to ~/.ssh.")
            return key()
        }
        if path.hasPrefix("\(home)/Documents/") { return key() }
        var info = stat()
        guard stat(path, &info) == 0 else {
            problems.append("The file doesn’t exist.")
            return key()
        }
        if info.st_mode & 0o077 != 0 { problems.append("Others can read it (permissions \(String(info.st_mode & 0o777, radix: 8))), so ssh refuses it.") }
        // "256 SHA256:… me@mac (ED25519)"
        let words = (try? await CommandRunner.run("/usr/bin/ssh-keygen", ["-lf", path]))?.output.split(whereSeparator: \.isWhitespace).map(String.init) ?? []
        guard words.count >= 3, let bits = Int(words[0]) else { return key() }
        let type = words.last!.trimmingCharacters(in: CharacterSet(charactersIn: "()")), comment = words[2..<(words.count - 1)].joined(separator: " ")
        // Works only without a passphrase. It prints the public key, which isn't needed here.
        let opened = try? await CommandRunner.run("/usr/bin/ssh-keygen", ["-y", "-P", "", "-f", path], keepsOutput: false).status == 0
        if type == "DSA" { problems.append("DSA keys no longer work with current servers. Make a new ED25519 key.") }
        if type == "RSA", bits < 2048 { problems.append("\(bits)-bit RSA is too weak. Make a new ED25519 key.") }
        return key(type, bits, words[1], comment.isEmpty || comment == "no comment" ? nil : comment, info.st_mode & 0o077 == 0 ? opened.map(!) : nil)
    }

    private static func agentFingerprints() async -> Set<String> {
        let output = (try? await CommandRunner.run("/usr/bin/ssh-add", ["-l"], timeout: .seconds(3)))?.output ?? ""
        return Set(output.split(separator: "\n").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) }.filter { $0.hasPrefix("SHA256:") })
    }

    /// The public key as one line, from the file next to it or from the key itself.
    public static func publicKey(of path: String) async -> String? {
        if let text = try? String(contentsOfFile: path + ".pub", encoding: .utf8), text.hasPrefix("ssh-") || text.hasPrefix("ecdsa-") || text.hasPrefix("sk-") {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let result = try? await CommandRunner.run("/usr/bin/ssh-keygen", ["-y", "-P", "", "-f", path]), result.status == 0 else { return nil }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
