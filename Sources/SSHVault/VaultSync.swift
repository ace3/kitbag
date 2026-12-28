import CryptoKit
import Foundation
import SSHRuntime

public enum SyncError: Error, Equatable {
    /// Someone else wrote in between.
    case changedMeanwhile
    /// The folder isn't there, for example because Dropbox isn't running.
    case missingFolder(String)
    case missingProgram
    case failed(String)
    case tooBusy
}

public struct RemoteVault: Sendable {
    public let data: Data
    /// `nil` if the vault is only there under its old name, so it still has to be written.
    let version: String?
    /// Copies that Dropbox made when two Macs saved at once.
    var others: [Data] = []
}

/// A place for one encrypted file. Whoever runs it sees nothing but that file.
public protocol VaultStore: Sendable {
    /// `nil` if there is no vault yet.
    func read() async throws -> RemoteVault?
    /// Refused with `changedMeanwhile` unless the file is still the version given (`nil`: still missing).
    func write(_ data: Data, replacing version: String?) async throws
}

/// A folder that something else keeps in sync: Dropbox, iCloud Drive, a network disk.
public struct FolderStore: VaultStore {
    public static let fileName = "Kitbag Vault.json"
    /// From when the app was called SSH Editor. Only read, for Macs that still have that version.
    static let oldFileName = "SSH Editor Vault.json"
    let folder: URL
    public init(folder: URL) { self.folder = folder }
    private var url: URL { folder.appending(path: Self.fileName) }

    private func check() throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { throw SyncError.missingFolder(folder.path) }
    }

    private static func version(_ data: Data) -> String { Data(SHA256.hash(data: data)).base64EncodedString() }

    /// Coordinated, so a file that is only in the cloud is fetched first.
    private static func contents(_ url: URL) throws -> Data {
        var outcome: Result<Data, Error>?, problem: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { url in outcome = Result { try Data(contentsOf: url) } }
        guard let outcome else { throw SyncError.failed(problem?.localizedDescription ?? "The file can’t be read.") }
        return try outcome.get()
    }

    public func read() async throws -> RemoteVault? {
        try check()
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        var copies = names.filter { name in name.hasSuffix(".json") && ["Kitbag Vault (", "SSH Editor Vault ("].contains(where: name.hasPrefix) }.compactMap { try? Self.contents(folder.appending(path: $0)) }
        // A cloud-only file may show up as a hidden placeholder.
        func isThere(_ name: String) -> Bool { names.contains(name) || names.contains(".\(name).icloud") }
        let old = folder.appending(path: Self.oldFileName)
        guard isThere(Self.fileName) else { return isThere(Self.oldFileName) ? RemoteVault(data: try Self.contents(old), version: nil, others: copies) : nil }
        if isThere(Self.oldFileName), let data = try? Self.contents(old) { copies.append(data) }
        let data = try Self.contents(url)
        return RemoteVault(data: data, version: Self.version(data), others: copies)
    }

    public func write(_ data: Data, replacing version: String?) async throws {
        try check()
        var outcome: Result<Void, Error>?, problem: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &problem) { url in
            outcome = Result {
                guard (try? Data(contentsOf: url)).map(Self.version) == version else { throw SyncError.changedMeanwhile }
                try data.write(to: url, options: .atomic)
            }
        }
        guard let outcome else { throw SyncError.failed(problem?.localizedDescription ?? "The file can’t be written.") }
        try outcome.get()
    }
}

/// One object in an S3 bucket, or in a service that works like S3. The `aws` command signs in with its own
/// profile, so this app never has the credentials.
public struct S3Store: VaultStore, Codable, Hashable {
    public var bucket: String
    public var key: String
    public var profile: String
    public var region: String
    /// For services other than Amazon's.
    public var endpoint: String

    public init(bucket: String, key: String = "kitbag/vault.json", profile: String = "", region: String = "", endpoint: String = "") {
        self.bucket = bucket
        self.key = key
        self.profile = profile
        self.region = region
        self.endpoint = endpoint
    }

    public static var program: String? { ["/opt/homebrew/bin/aws", "/usr/local/bin/aws"].first(where: FileManager.default.isExecutableFile) }

    public static func profiles() async -> [String] {
        guard let program else { return [] }
        return (try? await run(program, ["configure", "list-profiles"]).output.split(separator: "\n").map(String.init)) ?? []
    }

    private static func run(_ program: String, _ arguments: [String], timeout: Duration = .seconds(30)) async throws -> CommandResult {
        // Apps started from the Dock have a short PATH; a profile may name a helper program.
        try await CommandRunner.run(program, arguments, timeout: timeout, environment: ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "AWS_PAGER": ""])
    }

    /// `--name=value` keeps a value that starts with a dash from being read as an option.
    func arguments(_ command: String) -> [String] {
        ["s3api", command, "--bucket=\(bucket)", "--key=\(key)", "--output=json"]
            + [("profile", profile), ("region", region), ("endpoint-url", endpoint)].filter { !$0.1.isEmpty }.map { "--\($0.0)=\($0.1)" }
    }

    private func call(_ command: String, _ more: [String]) async throws -> CommandResult {
        guard let program = Self.program else { throw SyncError.missingProgram }
        guard endpoint.isEmpty || endpoint.hasPrefix("https://") || endpoint.hasPrefix("http://127.0.0.1") || endpoint.hasPrefix("http://localhost") else { throw SyncError.failed("The address has to start with https://.") }
        do { return try await Self.run(program, arguments(command) + more) } catch CommandError.timedOut { throw SyncError.failed("The bucket didn’t answer in time.") }
    }

    private static func failure(_ result: CommandResult) -> SyncError {
        let text = result.errorOutput.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
        return .failed(Secrets.removed(from: text ?? "aws stopped with code \(result.status)."))
    }

    public func read() async throws -> RemoteVault? {
        let file = FileManager.default.temporaryDirectory.appending(path: "kitbag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try await call("get-object", [file.path])
        if result.errorOutput.contains("(NoSuchKey)") { return nil }
        struct Answer: Decodable { let ETag: String }
        guard result.status == 0, let tag = try? JSONDecoder().decode(Answer.self, from: Data(result.output.utf8)).ETag else { throw Self.failure(result) }
        return RemoteVault(data: try Data(contentsOf: file), version: tag)
    }

    public func write(_ data: Data, replacing version: String?) async throws {
        // It is encrypted, so a file is fine.
        let file = FileManager.default.temporaryDirectory.appending(path: "kitbag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        let result = try await call("put-object", ["--body=\(file.path)", "--content-type=application/json", version.map { "--if-match=\($0)" } ?? "--if-none-match=*"])
        if ["(PreconditionFailed)", "(ConditionalRequestConflict)", "(412)", "(409)"].contains(where: result.errorOutput.contains) { throw SyncError.changedMeanwhile }
        guard result.status == 0 else { throw Self.failure(result) }
    }
}

extension Vault {
    /// Combines this vault with the stored one and stores the result if it adds something.
    public mutating func sync(with store: some VaultStore) async throws {
        for _ in 0..<5 {
            guard let remote = try await store.read() else {
                do { try await store.write(data(), replacing: nil) } catch SyncError.changedMeanwhile { continue }
                return try forgetPreviousKey()
            }
            var isNews = try merge(remote.data)
            for copy in remote.others {
                // A copy from another vault, or a broken one, is not this vault's business.
                let before = (items, secrets, sharedFolders + sharedHosts, logins)
                _ = try? merge(copy)
                if (items, secrets, sharedFolders + sharedHosts, logins) != before { isNews = true }
            }
            if isNews || remote.version == nil {
                do { try await store.write(data(), replacing: remote.version) } catch SyncError.changedMeanwhile { continue }
            }
            return try forgetPreviousKey()
        }
        throw SyncError.tooBusy
    }

    /// Combines with a stored vault that has another password, or that is another vault.
    public mutating func join(_ store: some VaultStore, password: String) async throws {
        guard let remote = try await store.read() else { throw SyncError.failed("The vault is no longer there.") }
        try join(remote.data, password: password)
        try await sync(with: store)
    }
}
