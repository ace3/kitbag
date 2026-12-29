import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let output: String
    public let errorOutput: String
    /// The output of a program that doesn't write text.
    public var data = Data()
    /// There was more output than the limit.
    public var isCut = false
}

public enum CommandError: Error, Equatable {
    case timedOut(String)
}

/// Runs a program with a list of arguments. Never through a shell.
public enum CommandRunner {
    /// `keepsOutput: false` throws the program's output away unread, for programs that may print secrets.
    /// `isText: false` puts the output in `data`. `errors` gets the error output while the program runs, and only its end is kept.
    /// `limit` is how many bytes of each output are kept; the rest is read and thrown away.
    /// `input` reaches the program through a pipe, never through a file. `environment` adds to the app's own.
    public static func run(_ path: String, _ arguments: [String], timeout: Duration = .seconds(10), keepsOutput: Bool = true, isText: Bool = true, input: Data? = nil, environment: [String: String] = [:], stopsWhenCanceled: Bool = false, limit: Int? = nil, errors: (@Sendable (Data) -> Void)? = nil) async throws -> CommandResult {
        let stopper = Stopper()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // A thread of its own, because it waits for the whole run and the shared ones are few.
                Thread.detachNewThread {
                    continuation.resume(with: Result { try runBlocking(path, arguments, timeout, keepsOutput, isText, input, environment, stopper, limit, errors) })
                }
            }
        } onCancel: { if stopsWhenCanceled { stopper.stop() } }
    }

    /// Ends a program that nobody waits for any more.
    private final class Stopper: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var isStopped = false
        func started(_ process: Process) { lock.withLock { self.process = process; if isStopped { process.terminate() } } }
        func ended() { lock.withLock { process = nil } }
        func stop() { lock.withLock { isStopped = true; process?.terminate() } }
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = Data()
        var data: Data {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    private static func runBlocking(_ path: String, _ arguments: [String], _ timeout: Duration, _ keepsOutput: Bool, _ isText: Bool, _ input: Data?, _ environment: [String: String], _ stopper: Stopper, _ limit: Int?, _ listener: (@Sendable (Data) -> Void)?) throws -> CommandResult {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice
        if !environment.isEmpty { process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
        process.standardOutput = keepsOutput ? output : FileHandle.nullDevice
        process.standardError = errors
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        stopper.started(process)
        defer { stopper.ended() }
        if let input, let handle = stdin?.fileHandleForWriting {
            // A program that stops early must not take the app down with a broken pipe.
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
            Thread.detachNewThread {
                try? handle.write(contentsOf: input)
                try? handle.close()
            }
        }

        // Both are drained while the program runs, so a full pipe can't block it.
        let out = Box(), err = Box(), group = DispatchGroup()
        for (pipe, box) in keepsOutput ? [(output, out), (errors, err)] : [(errors, err)] {
            let handle = pipe.fileHandleForReading
            group.enter()
            Thread.detachNewThread { [group] in
                if box === err, let listener {
                    while case let part = handle.availableData, !part.isEmpty {
                        listener(part)
                        box.data = (box.data + part).suffix(16384)
                    }
                } else if let limit {
                    while case let part = handle.availableData, !part.isEmpty { if box.data.count <= limit { box.data += part.prefix(limit + 1 - box.data.count) } }
                } else { box.data = handle.readDataToEndOfFile() }
                group.leave()
            }
        }
        if done.wait(timeout: .now() + .milliseconds(Int(timeout / .milliseconds(1)))) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw CommandError.timedOut(path)
        }
        // A program it started may still hold the pipe open; don't wait for that one.
        _ = group.wait(timeout: .now() + 2)
        let isCut = limit.map { max(out.data.count, err.data.count) > $0 } ?? false, outData = limit.map { out.data.prefix($0) } ?? out.data, errData = limit.map { err.data.prefix($0) } ?? err.data
        return CommandResult(status: process.terminationStatus, output: isText ? String(decoding: outData, as: UTF8.self) : "",
                             errorOutput: String(decoding: errData, as: UTF8.self), data: isText ? Data() : outData, isCut: isCut)
    }
}
