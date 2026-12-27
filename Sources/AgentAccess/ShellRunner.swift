import Foundation
import os

/// Runs a shell line with its own environment, and ends everything it started when it is done, too slow or cancelled.
public enum ShellRunner {
    public struct Result: Sendable {
        public enum End: Sendable, Equatable { case exited(Int32), signal(Int32), timedOut, cancelled }
        public let end: End
        /// What it printed to both outputs, in order.
        public let output: Data
        /// There was more than `maximumOutput`.
        public let isCut: Bool
    }

    static let maximumOutput = 8 * 1024 * 1024

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var isRaised = false
        var value: Bool { lock.withLock { isRaised } }
        func raise() { lock.withLock { isRaised = true } }
    }

    /// The commands running now, by their session.
    private static let running = OSAllocatedUnfairLock(initialState: Set<pid_t>())
    public static var runningCount: Int { running.withLock { $0.count } }

    /// When the app quits, nothing may go on with the secrets it got.
    public static func endAll() { running.withLock { $0.forEach { kill(-$0, SIGKILL) } } }

    public static func run(_ line: String, in folder: String, environment: [String: String], timeout: Duration) async throws -> Result {
        try await run(["/bin/zsh", "-l", "-c", line], in: folder, environment: environment, timeout: timeout)
    }

    /// The same for a program with its arguments, without a shell.
    public static func run(_ arguments: [String], in folder: String, environment: [String: String], timeout: Duration) async throws -> Result {
        let isCancelled = Flag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Thread.detachNewThread { continuation.resume(with: Swift.Result { try runBlocking(arguments, folder, environment, timeout, isCancelled) }) }
            }
        } onCancel: { isCancelled.raise() }
    }

    /// What a command gets besides its secrets. The login shell adds the user's own PATH.
    public static func baseEnvironment(home: String) -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        var result = ["HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(), "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "TERM": "dumb"]
        for name in ["TMPDIR", "SSH_AUTH_SOCK"] { result[name] = own[name] }
        return result
    }

    private static func runBlocking(_ command: [String], _ folder: String, _ environment: [String: String], _ timeout: Duration, _ isCancelled: Flag) throws -> Result {
        var pipes: [Int32] = [0, 0]
        guard pipe(&pipes) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let (reading, writing) = (pipes[0], pipes[1])
        defer { close(reading) }
        // Nothing else the app starts meanwhile may hold them open.
        for descriptor in pipes { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, writing, 1)
        posix_spawn_file_actions_adddup2(&actions, writing, 2)
        posix_spawn_file_actions_addchdir_np(&actions, folder)
        // Its own session, so that all of it can be ended together, and none of the app's open files.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var signals = sigset_t(), none = sigset_t()
        sigfillset(&signals)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &signals)
        posix_spawnattr_setsigmask(&attributes, &none)

        var spawned: pid_t = 0
        func copied(_ texts: [String]) -> [UnsafeMutablePointer<CChar>?] {
            var pointers = texts.map { text -> UnsafeMutablePointer<CChar>? in strdup(text) }
            pointers.append(nil)
            return pointers
        }
        let arguments = copied(command), variables = copied(environment.map { "\($0.key)=\($0.value)" })
        let status = posix_spawn(&spawned, command[0], &actions, &attributes, arguments, variables)
        for pointer in variables { if let pointer { memset(pointer, 0, strlen(pointer)); free(pointer) } }
        arguments.forEach { free($0) }
        close(writing)
        guard status == 0 else { throw POSIXError(.init(rawValue: status) ?? .EIO) }

        let pid = spawned
        running.withLock { _ = $0.insert(pid) }
        // Until it is collected below, its number can't belong to another program.
        func collect() -> Int32 {
            running.withLock { sessions in
                sessions.remove(pid)
                kill(-pid, SIGKILL)
                var code: Int32 = 0
                while waitpid(pid, &code, 0) == -1, errno == EINTR {}
                return code
            }
        }

        var output = Data(), isCut = false, isOpen = true, buffer = [UInt8](repeating: 0, count: 65536)
        _ = fcntl(reading, F_SETFL, O_NONBLOCK)
        /// Returns whether anything came.
        func drain(waiting milliseconds: Int32) -> Bool {
            guard isOpen else { usleep(UInt32(milliseconds) * 1000); return false }
            var wait = pollfd(fd: reading, events: Int16(POLLIN), revents: 0)
            guard poll(&wait, 1, milliseconds) > 0 else { return false }
            let count = read(reading, &buffer, buffer.count)
            guard count > 0 else {
                if count == 0 || errno != EAGAIN && errno != EINTR { isOpen = false }
                return false
            }
            let room = maximumOutput - output.count
            if count > room { isCut = true }
            output.append(contentsOf: buffer.prefix(min(count, room)))
            return true
        }
        /// Without collecting it, so its number can't belong to another program yet.
        func hasEnded() -> Bool {
            var info = siginfo_t()
            return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
        }

        let clock = ContinuousClock(), limit = clock.now + timeout
        var early: Result.End?
        while !hasEnded() {
            if isCancelled.value { early = .cancelled } else if clock.now >= limit { early = .timedOut }
            if early != nil { break }
            _ = drain(waiting: 25)
        }
        if early != nil {
            kill(-pid, SIGTERM)
            let patience = clock.now + .seconds(2)
            while !hasEnded(), clock.now < patience { _ = drain(waiting: 25) }
        }
        // What was printed before the end is still in the pipe.
        let rest = clock.now + .milliseconds(500)
        while drain(waiting: 20), clock.now < rest {}
        // The approval was for this command, not for something it leaves running with the secrets.
        let code = collect()
        let end: Result.End = early ?? (code & 0x7F == 0 ? .exited((code >> 8) & 0xFF) : .signal(code & 0x7F))
        return Result(end: end, output: output, isCut: isCut)
    }
}
