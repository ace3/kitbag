import Foundation
import SSHVault

/// How the helper that an agent starts reaches the app: one connection for each call, one line each way.
/// Only this user can open the socket, and closing the connection cancels the call.
public enum AgentSocket {
    static let maximumLine = 1024 * 1024

    public static func path(home: String) -> String { "\(home)/Library/Application Support/SSH Editor/Agents/app.sock" }

    static func withAddress<Result>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result) throws -> Result {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }

    static func make() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        prepare(descriptor)
        return descriptor
    }

    static func prepare(_ descriptor: Int32) {
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    }

    /// Without the line's end. `nil` when the other side stops early, sends too much, or `isOver` says so.
    static func readLine(_ descriptor: Int32, isOver: () -> Bool = { false }) -> String? {
        var line = Data(), buffer = [UInt8](repeating: 0, count: 65536)
        while !isOver() {
            var wait = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&wait, 1, 100)
            if ready < 0, errno != EINTR { return nil }
            guard ready > 0 else { continue }
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { return nil }
            if let end = buffer[..<count].firstIndex(of: 0x0A) { return String(data: line + buffer[..<end], encoding: .utf8) }
            line.append(contentsOf: buffer[..<count])
            guard line.count <= maximumLine else { return nil }
        }
        return nil
    }

    static func write(_ line: String, to descriptor: Int32) {
        var rest = Data((line + "\n").utf8)[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Foundation.write(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            rest = rest.dropFirst(count)
        }
    }

    // MARK: The helper's side

    public static func isAnswered(_ path: String) -> Bool {
        guard let descriptor = try? make() else { return false }
        defer { close(descriptor) }
        return (try? withAddress(path) { connect(descriptor, $0, $1) }) == 0
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var isRaised = false
        var value: Bool { lock.withLock { isRaised } }
        func raise() { lock.withLock { isRaised = true } }
    }

    /// Also when the app doesn't accept the caller.
    public static let noAnswer = "SSH Editor stopped before it answered."

    public static func call(_ path: String, client: String, tool: String, arguments: JSONValue) async -> AgentService.Answer {
        let isCancelled = Flag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Thread.detachNewThread { continuation.resume(returning: callBlocking(path, client, tool, arguments, isCancelled)) }
            }
        } onCancel: { isCancelled.raise() }
    }

    private static func callBlocking(_ path: String, _ client: String, _ tool: String, _ arguments: JSONValue, _ isCancelled: Flag) -> AgentService.Answer {
        func problem(_ text: String) -> AgentService.Answer { .init(text: text, isError: true) }
        let closed = "SSH Editor isn’t running, or agent access is off. Ask the user to open SSH Editor and check its Agents page."
        guard let descriptor = try? make() else { return problem(closed) }
        defer { close(descriptor) }
        guard (try? withAddress(path) { connect(descriptor, $0, $1) }) == 0 else { return problem(closed) }
        write(JSONValue.object([.init("client", .string(client)), .init("tool", .string(tool)), .init("arguments", arguments)]).compact, to: descriptor)
        guard let line = readLine(descriptor, isOver: { isCancelled.value }), let answer = try? JSONValue(parsing: line),
              case .string(let text)? = answer["text"], case .bool(let isError)? = answer["isError"] else { return problem(noAnswer) }
        return .init(text: text, isError: isError)
    }
}

/// The app's side of the socket.
public final class AgentListener: Sendable {
    private let listening: Int32
    private let waking: (read: Int32, write: Int32)
    private let path: String

    /// Replaces a socket left behind by an app that is gone.
    /// `accepts` can look closer at who is calling than whether it is this user.
    public init(path: String, accepts: @escaping @Sendable (Int32) -> Bool = { _ in true }, answer: @escaping MCPServer.Call) throws {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        let probe = try AgentSocket.make(), isTaken = try AgentSocket.withAddress(path) { connect(probe, $0, $1) } == 0
        close(probe)
        guard !isTaken else { throw AgentError("Another copy of SSH Editor is already running.") }
        unlink(path)

        let descriptor = try AgentSocket.make()
        let isBound = try AgentSocket.withAddress(path) { bind(descriptor, $0, $1) } == 0
        guard isBound, chmod(path, 0o600) == 0, listen(descriptor, 16) == 0 else {
            let problem = errno
            close(descriptor)
            throw POSIXError(.init(rawValue: problem) ?? .EIO)
        }
        var pipes: [Int32] = [0, 0]
        guard pipe(&pipes) == 0 else { close(descriptor); throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        pipes.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        self.path = path
        listening = descriptor
        waking = (pipes[0], pipes[1])
        let stop = pipes[0]
        Thread.detachNewThread {
            while true {
                var waits = [pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0), pollfd(fd: stop, events: Int16(POLLIN), revents: 0)]
                if poll(&waits, 2, -1) < 0, errno != EINTR { break }
                if waits[1].revents != 0 { break }
                guard waits[0].revents != 0 else { continue }
                let connection = accept(descriptor, nil, nil)
                guard connection >= 0 else { continue }
                Thread.detachNewThread { Self.serve(connection, accepts, answer) }
            }
            close(descriptor)
            close(stop)
        }
    }

    /// Calls that are being answered go on.
    public func stop() {
        unlink(path)
        close(waking.write)
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: AgentService.Answer?
        var answer: AgentService.Answer? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    private static func serve(_ connection: Int32, _ accepts: (Int32) -> Bool, _ answer: @escaping MCPServer.Call) {
        defer { close(connection) }
        AgentSocket.prepare(connection)
        var user = uid_t.max, group = gid_t.max
        guard getpeereid(connection, &user, &group) == 0, user == getuid(), accepts(connection) else { return }
        let limit = ContinuousClock.now + .seconds(10)
        guard let line = AgentSocket.readLine(connection, isOver: { ContinuousClock.now > limit }), let request = try? JSONValue(parsing: line),
              case .string(let client)? = request["client"], case .string(let tool)? = request["tool"], let arguments = request["arguments"] else { return }
        let box = Box(), task = Task { box.answer = await answer(client, tool, arguments) }
        while true {
            if let answer = box.answer {
                AgentSocket.write(JSONValue.object([.init("text", .string(answer.text)), .init("isError", .bool(answer.isError))]).compact, to: connection)
                return
            }
            var wait = pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
            guard poll(&wait, 1, 50) > 0 else { continue }
            var byte: UInt8 = 0
            // Nothing more is expected, so this is the end: the agent gave up.
            if read(connection, &byte, 1) <= 0 { return task.cancel() }
        }
    }
}
