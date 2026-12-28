import Foundation
import SSHRuntime

/// A Google Drive or Dropbox that is set up in the user's `rclone`.
public struct CloudDrive: Sendable, Hashable, Identifiable {
    /// By the names that `rclone` has for them.
    public enum Kind: String, Sendable, CaseIterable {
        case google = "drive", dropbox
        public var title: String { switch self { case .google: "Google Drive"; case .dropbox: "Dropbox" } }
    }

    public let name: String, kind: Kind
    public var id: String { name }
    public init(name: String, kind: Kind) { (self.name, self.kind) = (name, kind) }
}

/// Runs the user's `rclone` command. It signs in, and keeps the sign-in in its own settings.
public struct Rclone: Sendable {
    public static var program: String? {
        #if DEBUG
        if let other = ProcessInfo.processInfo.environment["KITBAG_RCLONE"] { return other }
        #endif
        return ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone"].first(where: FileManager.default.isExecutableFile)
    }

    private let program: String
    private let environment: [String: String]
    /// The services slow down those who ask too much at once.
    private let slots = Slots(4)
    /// How long to wait each time a service refuses a request because it gets too many.
    private let waits: [Duration]

    public init(program: String, environment: [String: String] = [:], waits: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(15)]) {
        (self.program, self.waits) = (program, waits)
        // Nobody can answer a question here. And what is deleted has to end up in Google's trash, as the window says.
        self.environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "RCLONE_ASK_PASSWORD": "false", "RCLONE_DRIVE_USE_TRASH": "true"].merging(environment) { $1 }
    }

    // MARK: Drives

    public func drives() async throws -> [CloudDrive] {
        struct Remote: Decodable { let name: String, type: String }
        let remotes = try await JSONDecoder().decode([Remote].self, from: run(["listremotes", "--json"]))
        return remotes.compactMap { remote in CloudDrive.Kind(rawValue: remote.type).map { CloudDrive(name: remote.name, kind: $0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// What `rclone` takes for a name.
    public static func isValidName(_ name: String) -> Bool { name.wholeMatch(of: #/[\p{L}\p{N}_.+@][\p{L}\p{N}_.+@ -]*/#) != nil && !name.hasSuffix(" ") }

    /// Opens the browser and waits until the user has signed in. Leaves nothing behind if they don't.
    public func add(_ drive: CloudDrive, clientID: String = "", clientSecret: String = "") async throws {
        // rclone would write over a drive of any kind.
        try await checkFree(drive.name)
        var options = drive.kind == .google ? ["scope=drive"] : []
        if !clientID.isEmpty { options += ["client_id=\(clientID)", "client_secret=\(clientSecret)"] }
        do { try await signIn(["config", "create", drive.name, drive.kind.rawValue] + options + ["--no-output"]) } catch {
            // In a task of its own, because this one may be canceled.
            await Task { _ = try? await run(["config", "delete", drive.name]) }.value
            throw error
        }
    }

    /// With the client ID that the drive has already.
    public func signInAgain(_ drive: CloudDrive) async throws { try await signIn(["config", "reconnect", "\(drive.name):", "--auto-confirm"]) }

    /// Everything in rclone's settings, also what Kitbag doesn't show.
    private func names() async throws -> [String] {
        struct Remote: Decodable { let name: String }
        return try await JSONDecoder().decode([Remote].self, from: run(["listremotes", "--json"])).map(\.name)
    }

    private func checkFree(_ name: String) async throws {
        guard Self.isValidName(name) else { throw FileError.badName(name) }
        guard try await !names().contains(name) else { throw FileError.failed("rclone already has something with the name “\(name)”.") }
    }

    // MARK: Changing a drive

    /// Whether requests are made with a client ID of the user's own. rclone hides the ID itself in this answer, and the sign-in.
    public func hasOwnID(_ drive: CloudDrive) async throws -> Bool {
        String(decoding: try await run(["config", "redacted", drive.name]), as: UTF8.self).split(separator: "\n").contains { $0.wholeMatch(of: #/client_id = .*\S.*/#) != nil }
    }

    public func rename(_ drive: CloudDrive, to name: String) async throws {
        try await checkFree(name)
        try await askMenu("r", drive.name, name)
        let now = try await names()
        guard now.contains(name), !now.contains(drive.name) else { throw FileError.failed("rclone didn’t change the name.") }
    }

    /// Only takes it out of rclone's settings. The files stay.
    public func remove(_ drive: CloudDrive) async throws {
        try await run(["config", "delete", drive.name])
        guard try await !names().contains(drive.name) else { throw FileError.failed("rclone didn’t remove the drive.") }
    }

    /// Needs a new sign-in, because the old one belongs to the old ID. Until that worked, the drive stays as it is.
    public func use(clientID: String, clientSecret: String, for drive: CloudDrive) async throws {
        let taken = try await names()
        guard let name = (1...99).lazy.map({ "\(drive.name) new\($0 == 1 ? "" : " \($0)")" }).first(where: { !taken.contains($0) }) else { throw FileError.exists }
        let copy = CloudDrive(name: name, kind: drive.kind)
        do {
            try await askMenu("c", drive.name, name)
            guard try await names().contains(name) else { throw FileError.failed("rclone couldn’t copy its settings for the drive.") }
            try await signIn(["config", "update", name, "client_id=\(clientID)", "client_secret=\(clientSecret)", "--no-output"])
        } catch {
            await Task { _ = try? await run(["config", "delete", name]) }.value
            throw error
        }
        // From here on it has to be finished, even if the window is closed.
        try await Task {
            try await remove(drive)
            try await rename(copy, to: drive.name)
        }.value
    }

    /// Renaming and copying are only in rclone's menu. This way the sign-in never leaves rclone.
    private func askMenu(_ letter: String, _ name: String, _ new: String) async throws {
        // The menu takes a number for the position in its list.
        guard Int(name) == nil else { throw FileError.failed("rclone can’t change a drive whose name is a number. Use: rclone config") }
        // Nothing may follow. If the new name is refused, rclone would take the next line for it. So it ends with an error either way.
        _ = try await CommandRunner.run(program, ["config"], timeout: .seconds(30), keepsOutput: false, input: Data("\(letter)\n\(name)\n\(new)\n".utf8), environment: environment)
    }

    private func signIn(_ words: [String]) async throws {
        // Its output could have the sign-in in it.
        let result = try await CommandRunner.run(program, words, timeout: .seconds(600), keepsOutput: false, environment: environment, stopsWhenCanceled: true)
        try Task.checkCancellation()
        guard result.status == 0 else { throw Self.problem(result.errorOutput, result.status) }
    }

    // MARK: Running

    /// `tries` is how often one request is sent before giving up. Without a network, each takes about five seconds.
    @discardableResult
    func run(_ words: [String], timeout: Duration = .seconds(120), tries: Int = 3) async throws -> Data {
        // With ten tries, rclone waits long enough itself.
        var waits = tries < 10 ? waits[...] : []
        while true {
            let result = try await start(words + ["--retries", "1", "--low-level-retries", "\(tries)"], timeout: timeout)
            if result.status == 0 { return result.data }
            guard Self.wantsFewer(result.errorOutput), let wait = waits.popFirst() else { throw Self.problem(result.errorOutput, result.status) }
            try await Task.sleep(for: wait)
        }
    }

    /// Nothing was done then, so it can be asked for again.
    private static func wantsFewer(_ text: String) -> Bool { ["RateLimitExceeded", "too_many_requests", "too_many_write_operations"].contains { text.localizedCaseInsensitiveContains($0) } }

    private func start(_ words: [String], timeout: Duration, errors: (@Sendable (Data) -> Void)? = nil) async throws -> CommandResult {
        await slots.take()
        do {
            try Task.checkCancellation()
            let result = try await CommandRunner.run(program, words, timeout: timeout, isText: false, environment: environment, stopsWhenCanceled: true, errors: errors)
            await slots.give()
            try Task.checkCancellation()
            return result
        } catch {
            await slots.give()
            if case CommandError.timedOut = error { throw FileError.disconnected("The cloud drive didn’t answer in time.") }
            throw error
        }
    }

    /// What a copy says while it runs. Files are named by their path below the folder.
    enum Event: Sendable {
        case bytes(String, UInt64)
        case done(String)
        case failed(String, FileError)
    }

    /// Copies, and returns when the program ended. `event` is called in order, from another thread.
    func copy(_ words: [String], event: @escaping @Sendable (Event) -> Void) async throws {
        let log = Log(event)
        let result = try await start(words + ["--copy-links", "--no-update-dir-modtime", "--use-json-log", "--log-level", "INFO", "--stats", "500ms"], timeout: .seconds(7 * 86400)) { log.take($0) }
        guard result.status == 0 else { throw Self.problem(log.last, result.status) }
    }

    private final class Log: @unchecked Sendable {
        private struct Line: Decodable {
            struct Stats: Decodable { let transferring: [Transfer]? }
            struct Transfer: Decodable { let name: String?, bytes: Int64? }
            let level: String?, msg: String?, object: String?, stats: Stats?
        }
        private let lock = NSLock()
        private let event: @Sendable (Event) -> Void
        private var rest = Data(), said = ""
        init(_ event: @escaping @Sendable (Event) -> Void) { self.event = event }

        /// The last thing that went wrong.
        var last: String { lock.withLock { said } }

        /// Comes in pieces that end anywhere.
        func take(_ data: Data) {
            rest += data
            while let end = rest.firstIndex(of: 10) {
                let text = rest[rest.startIndex..<end]
                rest = Data(rest[rest.index(after: end)...])
                guard let line = try? JSONDecoder().decode(Line.self, from: text) else { lock.withLock { said = String(decoding: text, as: UTF8.self) }; continue }
                for file in line.stats?.transferring ?? [] { if let name = file.name { event(.bytes(name, UInt64(max(0, file.bytes ?? 0)))) } }
                guard line.stats == nil, let message = line.msg else { continue }
                if ["error", "critical", "notice"].contains(line.level) {
                    lock.withLock { said = message }
                    if line.level == "error", let name = line.object { event(.failed(name, Rclone.problem(message, 1))) }
                } else if let name = line.object, message.contains("Copied (") { event(.done(name)) }
            }
        }
    }

    // MARK: Problems

    static func problem(_ text: String, _ status: Int32) -> FileError {
        func has(_ parts: String...) -> Bool { parts.contains { text.localizedCaseInsensitiveContains($0) } }
        if has("unable to decrypt configuration") { return .failed("rclone’s settings are protected with a password. Kitbag can’t open them.") }
        if has("didn't find section in config file") { return .failed("rclone no longer has this drive in its settings.") }
        if has("access_denied") { return .failed("The access wasn’t allowed in the browser.") }
        if has("address already in use") { return .failed("Another sign-in of rclone is still waiting. Finish or cancel that one first.") }
        // The reason is somewhere in the middle.
        if let match = text.firstMatch(of: #/Auth Error[\s\S]*?Description: (.+)/#) { return .failed(Secrets.removed(from: String(match.1))) }
        if has("empty token found", "invalid_grant", "expired_access_token", "invalid_access_token", "token expired and there's no refresh token") { return .failed("The sign-in has ended. Sign in again.") }
        if has("source file is being updated") { return .changedMeanwhile }
        if has("can't update google document type") { return .failed("A Google document has this name, and a file can’t replace it.") }
        if has("storageQuotaExceeded", "insufficient_space") { return .failed("The drive is full.") }
        if has("RateLimitExceeded") { return .disconnected("Google refuses requests for now, because it gets too many. Try again in a few minutes.\n\nThis mostly happens with the client ID that rclone shares with everybody. Give the drive one of your own on the Connections page.") }
        if wantsFewer(text) { return .disconnected("The service wants fewer requests for now. Try again in a few minutes.") }
        if has("insufficientFilePermissions", "no_write_permission", "permission denied") { return .denied }
        if status == 3 || status == 4 || has("object not found", "directory not found") { return .notFound }

        var line = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty } ?? "rclone stopped with code \(status)."
        // “2026/12/28 19:03:40 NOTICE: Failed to purge with 4 errors: last error was: What went wrong”
        for start in [#/^\d{4}/\d\d/\d\d \d\d:\d\d:\d\d [A-Z]+ *: /#, #/^Failed to create file system for ".*?": /#, #/^Failed to \w+(?: with \d+ errors)?: (?:last error was: )?/#] { line = line.replacing(start, with: "", maxReplacements: 1) }
        let reason = Secrets.removed(from: line)
        // 5 is for errors that may pass.
        if status == 5 || has("dial tcp", "no such host", "connection refused", "connection reset", "i/o timeout", "TLS handshake", "network is", "unexpected EOF") { return .disconnected("The drive can’t be reached: \(reason)") }
        return .failed(reason)
    }
}
