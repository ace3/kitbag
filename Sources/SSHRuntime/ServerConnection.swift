import Foundation

/// Why a connection to a server didn't open, or ended.
public struct ServerFailure: Error, Equatable, LocalizedError {
    public let message: String
    /// Trying again later may help, without anybody changing something.
    public let isTemporary: Bool
    public var errorDescription: String? { message }

    public init(message: String, isTemporary: Bool) { (self.message, self.isTemporary) = (message, isTemporary) }

    /// The part of what ssh said that matters.
    public static func reason(_ text: String) -> String { ServerFailure(text).message }

    /// From what ssh said.
    init(_ text: String) {
        let lines = Secrets.removed(from: text).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        func says(_ words: String...) -> Bool { words.contains(where: text.localizedCaseInsensitiveContains) }
        if says("REMOTE HOST IDENTIFICATION HAS CHANGED") { self.init(message: "The server’s key is not the one in known_hosts. It was reinstalled, or this is another server.", isTemporary: false); return }
        if says("Host key verification failed") { self.init(message: "This server’s key isn’t in known_hosts yet. Connect once in the terminal and check it.", isTemporary: false); return }
        // The last thing it said, apart from good-byes that follow the reason.
        let line = lines.last { !$0.isEmpty && !$0.hasPrefix("@") && !$0.contains(" INF ") && !$0.hasPrefix("Connection closed by UNKNOWN") && !$0.hasPrefix("kex_exchange_identification") } ?? lines.last { !$0.isEmpty }
        self.init(message: line.map { $0.hasPrefix("Connection closed by UNKNOWN") || $0.hasPrefix("client_loop:") ? "The way to the server was cut." : $0.hasPrefix("ssh: connect to ") ? "Can’t \($0.dropFirst(5))" : $0 } ?? "The connection ended.", isTemporary: !says("Permission denied", "Too many authentication failures", "Bad configuration option", "no matching", "command not found", "No such file"))
    }
}

/// One `ssh` in the background. Ports are opened and commands run through it, without signing in again.
///
/// The forwards in the user's config stay out of it: ssh would open all of them or none. So it starts without any, and
/// each one is then sent through a private control socket.
public final class ServerConnection: @unchecked Sendable {
    private let process = Process(), guardian = Process()
    private let folder: URL
    private let socket: String
    /// Closes when this app is gone, however it ended.
    private let line: FileHandle
    private let lock = NSLock()
    private var said = ""
    private var end: String?
    private var waiting: [CheckedContinuation<String, Never>] = []

    /// `onTrouble` gets a sentence when a program used a port and the server couldn't reach where it leads.
    public static func open(_ target: RemoteTarget, agent: String? = nil, timeout: Duration = .seconds(45), onTrouble: @escaping @Sendable (String) -> Void = { _ in }) async throws -> ServerConnection {
        let connection = try ServerConnection(target, agent: agent, onTrouble: onTrouble), start = ContinuousClock.now
        // The socket appears once ssh is signed in.
        while !FileManager.default.fileExists(atPath: connection.socket) {
            if let reason = connection.reason { throw ServerFailure(reason) }
            if Task.isCancelled || ContinuousClock.now - start > timeout {
                await connection.close()
                throw ServerFailure(message: "The server didn’t answer in time.", isTemporary: true)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return connection
    }

    private init(_ target: RemoteTarget, agent: String?, onTrouble: @escaping @Sendable (String) -> Void) throws {
        // Short, because macOS allows a socket's path only 104 bytes.
        folder = FileManager.default.temporaryDirectory.appending(path: "kitbag-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        socket = folder.appending(path: "ssh").path
        // Two answers that don't come mean that the connection is dead, after at most half a minute.
        let words = target.sshArguments(["ControlMaster=yes", "ControlPath=\(socket)", "ControlPersist=no", "SessionType=none", "StdinNull=yes", "ServerAliveInterval=10", "ServerAliveCountMax=2", "LogLevel=INFO"], command: nil, agent: agent)
        let errors = Pipe(), pipe = Pipe()
        line = pipe.fileHandleForWriting
        _ = fcntl(line.fileDescriptor, F_SETFD, FD_CLOEXEC)
        process.executableURL = URL(fileURLWithPath: words[0])
        process.arguments = Array(words.dropFirst())
        (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, errors)

        let isRead = DispatchSemaphore(value: 0)
        process.terminationHandler = { [weak self] _ in
            Thread.detachNewThread { [weak self] in
                // A program that ssh left in the background may hold on to the pipe.
                _ = isRead.wait(timeout: .now() + 1)
                self?.finish()
            }
        }
        do { try process.run() } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        Thread.detachNewThread { [weak self] in
            var rest = Data()
            while case let data = errors.fileHandleForReading.availableData, !data.isEmpty {
                rest += data
                while let index = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                    let text = String(decoding: rest[..<index], as: UTF8.self)
                    rest = Data(rest[(index + 1)...])
                    if let trouble = Self.trouble(text) { onTrouble(trouble) } else { self?.heard(text) }
                }
                rest = rest.suffix(4096)
            }
            self?.heard(String(decoding: rest, as: UTF8.self))
            isRead.signal()
        }

        // ssh would go on without this app, after a crash for example. The process keeps its number through each `exec`.
        guardian.executableURL = URL(fileURLWithPath: "/bin/sh")
        guardian.arguments = ["-c", "read -r _; kill \"$0\"; rm -f \"$1\"; rmdir \"${1%/*}\"", "\(process.processIdentifier)", socket]
        (guardian.standardInput, guardian.standardOutput, guardian.standardError) = (pipe, FileHandle.nullDevice, FileHandle.nullDevice)
        do { try guardian.run() } catch {
            process.terminate()
            throw error
        }
    }

    deinit { stop() }

    /// ssh's words about a use of a port that failed.
    static func trouble(_ line: String) -> String? {
        guard let range = line.range(of: "open failed: ") else { return nil }
        let reason = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        if line.contains("administratively prohibited") { return "The server doesn’t allow this tunnel." }
        return "The server couldn’t get there: \(Secrets.removed(from: reason.replacingOccurrences(of: "connect failed: ", with: "")))"
    }

    private func heard(_ text: String) { if !text.isEmpty { lock.withLock { said = String((said + text + "\n").suffix(4096)) } } }

    var processID: Int32 { process.processIdentifier }

    private var reason: String? { lock.withLock { end } }

    private func finish() {
        // Its number may soon belong to another program.
        if guardian.isRunning { guardian.terminate() }
        try? line.close()
        try? FileManager.default.removeItem(at: folder)
        let (text, waiting) = lock.withLock { () -> (String, [CheckedContinuation<String, Never>]) in
            defer { self.waiting = [] }
            end = end ?? said
            return (end!, self.waiting)
        }
        waiting.forEach { $0.resume(returning: text) }
    }

    /// Returns when the connection is gone, with the reason.
    public func waitUntilEnded() async -> ServerFailure {
        ServerFailure(await ended())
    }

    private func ended() async -> String {
        await withCheckedContinuation { continuation in
            let text = lock.withLock { () -> String? in
                if end == nil { waiting.append(continuation) }
                return end
            }
            if let text { continuation.resume(returning: text) }
        }
    }

    /// Ends it without waiting, such as when the app quits.
    public func stop() { if process.isRunning { process.terminate() } }

    /// Ends it, and returns once its ports are free again.
    public func close() async {
        stop()
        let late = Task { [process] in
            try await Task.sleep(for: .seconds(3))
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        _ = await ended()
        late.cancel()
    }

    public func add(_ forward: PortForward) async throws {
        let result = try await ask("forward", forward)
        guard result.status == 0 else {
            if forward.kind != .remote, forward.port < 1024 { throw ServerFailure(message: "macOS only gives ports below 1024 to administrators.", isTemporary: false) }
            throw ServerFailure(message: forward.kind == .remote ? "The server didn’t open port \(forward.port). It may be in use there, or the server doesn’t allow it." : "ssh couldn’t open port \(forward.port) on this Mac.", isTemporary: false)
        }
    }

    public func remove(_ forward: PortForward) async throws {
        let result = try await ask("cancel", forward)
        guard result.status == 0 else { throw ServerFailure(message: "ssh couldn’t close port \(forward.port).", isTemporary: false) }
    }

    /// Runs a command on the server, through its shell. `input` is what the command reads.
    public func run(_ command: String, input: Data? = nil, timeout: Duration = .seconds(30), limit: Int? = nil) async throws -> CommandResult {
        // If the connection is gone, ssh would look for a server called “kitbag”. The proxy that fails stops that.
        let options = ["ControlMaster=no", "ProxyCommand=/usr/bin/false", "BatchMode=yes", "LogLevel=ERROR", "RequestTTY=no"].flatMap { ["-o", $0] }
        let result: CommandResult
        do { result = try await CommandRunner.run("/usr/bin/ssh", ["-F", "/dev/null", "-S", socket] + options + ["--", "kitbag", command], timeout: timeout, input: input, stopsWhenCanceled: true, limit: limit) } catch CommandError.timedOut { throw ServerFailure(message: "The server didn’t answer in time.", isTemporary: true) }
        // The command may end with this code too, but then the connection is still there.
        if result.status == 255, reason != nil || !FileManager.default.fileExists(atPath: socket) { throw ServerFailure(message: "The way to the server was cut.", isTemporary: true) }
        return result
    }

    /// Without the user's config, whose own forwards ssh would send along.
    private func ask(_ request: String, _ forward: PortForward) async throws -> CommandResult {
        try await CommandRunner.run("/usr/bin/ssh", ["-F", "/dev/null", "-S", socket, "-O", request] + forward.arguments + ["--", "tunnel"], timeout: .seconds(20))
    }
}

/// How long to wait before each new try.
public struct Retries: Sendable {
    private var count = 0
    public init() {}
    public mutating func next() -> Duration {
        defer { count += 1 }
        return .seconds([2, 5, 10, 20, 40][safe: count] ?? 60)
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
