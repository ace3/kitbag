import Foundation
import SSHRuntime

/// How to reach a bucket, or all buckets of an account.
public struct S3Account: Sendable, Hashable, Codable {
    /// Empty for all buckets, which are then the folders at the top.
    public var bucket: String
    /// One of the `aws` command's own. Empty for its default, or when there are `keys`.
    public var profile: String
    public var region: String
    /// For services other than Amazon's.
    public var endpoint: String

    public init(bucket: String = "", profile: String = "", region: String = "", endpoint: String = "") {
        (self.bucket, self.profile, self.region, self.endpoint) = (bucket, profile, region, endpoint)
    }
}

/// An access key that isn't in a profile.
public struct S3Keys: Sendable, Equatable {
    public let id: String, secret: String
    public init(id: String, secret: String) { (self.id, self.secret) = (id, secret) }
}

/// Runs the user's `aws` command. Each call starts a program, so there are never many at once.
struct S3Tool: Sendable {
    let program: String
    let account: S3Account
    let keys: S3Keys?
    private let slots = Slots(8)

    private actor Slots {
        private var free: Int
        private var waiting: [CheckedContinuation<Void, Never>] = []
        init(_ count: Int) { free = count }
        func take() async { if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } } }
        func give() { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
    }

    private var environment: [String: String] {
        // Apps started from the Dock have a short PATH; a profile may name a helper program.
        var result = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "AWS_PAGER": "", "AWS_CLI_AUTO_PROMPT": "off"]
        if let keys {
            // Nothing of the user's own profiles may mix with them.
            result.merge(["AWS_ACCESS_KEY_ID": keys.id, "AWS_SECRET_ACCESS_KEY": keys.secret, "AWS_CONFIG_FILE": "/dev/null", "AWS_SHARED_CREDENTIALS_FILE": "/dev/null"]) { $1 }
        }
        // Many services don't know the newer checksums.
        if !account.endpoint.isEmpty { result.merge(["AWS_REQUEST_CHECKSUM_CALCULATION": "when_required", "AWS_RESPONSE_CHECKSUM_VALIDATION": "when_required"]) { $1 } }
        return result
    }

    /// `--name=value` keeps a value that starts with a dash from being read as an option.
    private func run(_ words: [String], _ options: [(String, String)], timeout: Duration) async throws -> CommandResult {
        let endpoint = account.endpoint
        guard endpoint.isEmpty || endpoint.hasPrefix("https://") || ["http://127.0.0.1", "http://localhost"].contains(where: { endpoint == $0 || endpoint.hasPrefix($0 + ":") }) else { throw FileError.failed("The address has to start with https://.") }
        // aws would send the contents of a file that a value names like this.
        for (name, value) in options where value.hasPrefix("file") && value.contains("://") && !["delete", "multipart-upload"].contains(name) { throw FileError.badName(value) }
        let region = account.region.isEmpty && keys != nil ? "us-east-1" : account.region
        let all = options + [("profile", keys == nil ? account.profile : ""), ("region", region), ("endpoint-url", endpoint)].filter { !$0.1.isEmpty }
        // An empty profile is not the same as none.
        let without = keys == nil ? [] : ["AWS_PROFILE", "AWS_DEFAULT_PROFILE", "AWS_SESSION_TOKEN", "AWS_ENDPOINT_URL", "AWS_ENDPOINT_URL_S3"].flatMap { ["-u", $0] }
        await slots.take()
        do {
            try Task.checkCancellation()
            let result = try await CommandRunner.run("/usr/bin/env", without + [program] + words + all.map { $0.0.isEmpty ? $0.1 : "--\($0.0)=\($0.1)" }, timeout: timeout, environment: environment, stopsWhenCanceled: true)
            await slots.give()
            try Task.checkCancellation()
            return result
        } catch {
            await slots.give()
            if case CommandError.timedOut = error { throw FileError.disconnected("The storage service didn’t answer in time.") }
            throw error
        }
    }

    /// `file` is where a download goes.
    @discardableResult
    func call<T: Decodable>(_ command: String, _ options: [(String, String)], file: String? = nil, timeout: Duration = .seconds(120), as type: T.Type = Nothing.self) async throws -> T {
        let result = try await run(["s3api", command] + (file.map { [$0] } ?? []), options + [("output", "json")], timeout: timeout)
        guard result.status == 0 else { throw Self.problem(result.errorOutput, result.status) }
        // Many answers are empty, and an empty list isn't even an empty object.
        let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let answer = try? JSONDecoder().decode(type, from: Data((text.isEmpty || text == "null" ? "{}" : text).utf8)) else { throw FileError.failed("The aws command gave an unexpected answer.") }
        return answer
    }

    struct Nothing: Decodable { init(from decoder: Decoder) {} }

    func link(_ bucket: String, _ key: String, seconds: Int) async throws -> String {
        let result = try await run(["s3", "presign", "s3://\(bucket)/\(key)"], [("expires-in", "\(seconds)")], timeout: .seconds(30))
        guard result.status == 0 else { throw Self.problem(result.errorOutput, result.status) }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func problem(_ text: String, _ status: Int32) -> FileError {
        func has(_ codes: String...) -> Bool { codes.contains { text.contains("(\($0))") } }
        if has("NoSuchKey", "404", "NoSuchUpload", "NotFound") { return .notFound }
        if has("PreconditionFailed", "ConditionalRequestConflict", "412") { return .exists }
        if has("AccessDenied", "403", "Forbidden") { return .denied }
        if has("NoSuchBucket") { return .failed("There is no bucket with this name.") }
        var line = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
        // “aws: [ERROR]: An error occurred (Code) when calling the Name operation: What went wrong”
        if let match = line?.firstMatch(of: #/An error occurred (\(\w+\)) when calling the \w+ operation.*?: (.+)/#) { line = "\(match.2) \(match.1)" }
        line = line?.replacing(#/^aws: \[ERROR\]: /#, with: "")
        let reason = Secrets.removed(from: line ?? "aws stopped with code \(status).")
        if ["Could not connect", "Connection was closed", "timeout on endpoint", "Connection reset", "(SlowDown)", "(ServiceUnavailable)", "(InternalError)", "(503)", "(500)"].contains(where: text.contains) { return .disconnected(reason) }
        return .failed(reason)
    }

    /// As the `aws` command writes them, whole seconds like everywhere else.
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let plain = text.replacing(#/\.\d+/#, with: "")
        if let date = try? Date(plain, strategy: .iso8601) { return date }
        // With `cli_timestamp_format = wire`, a header stays as the server sent it.
        let formatter = DateFormatter()
        (formatter.locale, formatter.dateFormat) = (Locale(identifier: "en_US_POSIX"), "EEE, dd MMM yyyy HH:mm:ss zzz")
        return formatter.date(from: text)
    }
}

/// Uploads that were begun, so they can go on after the app was closed. The service keeps their parts, and charges
/// for them, until somebody finishes or cancels them.
actor UploadLedger {
    struct Upload: Codable, Sendable {
        let place: String, bucket: String, key: String, id: String, chunk: Int, began: Date
    }

    private static let shared = SharedLedgers()
    private final class SharedLedgers: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String: UploadLedger] = [:]
        func ledger(_ file: String) -> UploadLedger { lock.withLock { all[file] ?? { let new = UploadLedger(file); all[file] = new; return new }() } }
    }
    /// One for each file, whoever asks.
    static func at(_ file: String) -> UploadLedger { shared.ledger(file) }

    private let file: String
    private var uploads: [String: Upload]

    private init(_ file: String) {
        self.file = file
        uploads = (try? JSONDecoder().decode([String: Upload].self, from: Data(contentsOf: URL(fileURLWithPath: file)))) ?? [:]
    }

    subscript(_ tag: String) -> Upload? { uploads[tag] }
    func set(_ tag: String, _ upload: Upload?) {
        uploads[tag] = upload
        try? FileManager.default.createDirectory(atPath: FilePath.parent(file), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(uploads).write(to: URL(fileURLWithPath: file), options: .atomic)
    }
    func old(in place: String, before date: Date) -> [String] { uploads.filter { $1.place == place && $1.began < date }.map(\.key) }
}
