import CryptoKit
import Darwin
import Foundation

/// A `known_hosts` file as its lines. Removing an entry leaves every other line as it is.
public struct KnownHostsFile: Sendable {
    public struct Entry: Hashable, Sendable, Identifiable {
        /// Counted from 0.
        public let line: Int
        /// The names and patterns, or one hashed name.
        public let names: [String]
        public let keyType: String
        /// The way ssh prints it: `SHA256:…`.
        public let fingerprint: String
        /// `@cert-authority` or `@revoked`.
        public let marker: String?

        public var id: Int { line }
        public var isHashed: Bool { names.first?.hasPrefix("|1|") == true }

        /// Whether ssh uses this entry for a name, written as in the file: `[name]:port` for other ports.
        public func matches(_ name: String) -> Bool {
            let name = name.lowercased()
            if isHashed {
                let parts = names[0].split(separator: "|").map(String.init)
                guard parts.count == 3, let salt = Data(base64Encoded: parts[1]), let hash = Data(base64Encoded: parts[2]) else { return false }
                return Data(HMAC<Insecure.SHA1>.authenticationCode(for: Data(name.utf8), using: SymmetricKey(data: salt))) == hash
            }
            var found = false
            for pattern in names.map({ $0.lowercased() }) {
                if pattern.hasPrefix("!") {
                    if Self.matches(name, String(pattern.dropFirst())) { return false }
                } else if Self.matches(name, pattern) {
                    found = true
                }
            }
            return found
        }

        /// `*` and `?` as ssh reads them; brackets are plain characters.
        private static func matches(_ name: String, _ pattern: String) -> Bool {
            guard pattern.contains(where: { "*?".contains($0) }) else { return name == pattern }
            let expression = NSRegularExpression.escapedPattern(for: pattern).replacingOccurrences(of: "\\*", with: ".*").replacingOccurrences(of: "\\?", with: ".")
            return name.range(of: "^\(expression)$", options: .regularExpression) != nil
        }
    }

    public let path: String
    public let entries: [Entry]
    private let lines: [ConfigLine]
    private let digest: SHA256.Digest

    /// `nil` if there is no such file.
    public init?(path: String) throws {
        guard let data = try ConfigSet.readFile(path) else { return nil }
        self.path = path
        digest = SHA256.hash(data: data)
        lines = ConfigDocument(data: data).lines
        entries = lines.enumerated().compactMap { index, line in
            var words = line.text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let first = words.first, !first.hasPrefix("#") else { return nil }
            let marker = first.hasPrefix("@") ? words.removeFirst() : nil
            guard words.count >= 3, let key = Data(base64Encoded: words[2]) else { return nil }
            let fingerprint = "SHA256:" + Data(SHA256.hash(data: key)).base64EncodedString().replacingOccurrences(of: "=", with: "")
            return Entry(line: index, names: words[0].split(separator: ",").map(String.init), keyType: words[1], fingerprint: fingerprint, marker: marker)
        }
    }

    /// The name ssh looks up for a host.
    public static func lookupName(alias: String?, address: String, port: String?) -> String {
        if let alias { return alias }
        return port == nil || port == "22" ? address : "[\(address)]:\(port!)"
    }

    /// Takes the entries out of the file, after putting a copy of it in the backup folder. Refused if the
    /// file is no longer as it was read.
    public func remove(_ removed: [Entry], backupFolder: URL) throws {
        let numbers = Set(removed.map(\.line))
        let rest = lines.enumerated().filter { !numbers.contains($0.offset) }.map(\.element)
        guard rest.count < lines.count else { return }
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let temporary = try ConfigStore.writeTemporary(ConfigDocument(lines: rest).data, beside: target)
        defer { unlink(temporary) }
        guard let now = try ConfigSet.readFile(path), SHA256.hash(data: now) == digest else { throw ConfigSaveError.changedOnDisk([path]) }
        _ = try BackupStore(folder: backupFolder).add([(path, now)])
        guard rename(temporary, target) == 0 else { throw ConfigSaveError.writeFailed(path: path, reason: String(cString: strerror(errno))) }
    }
}
