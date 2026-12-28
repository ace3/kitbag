import Foundation

/// A program that keeps running while bytes go in and out, such as `ssh` with an SFTP session.
final class StreamProcess: @unchecked Sendable {
    private let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    private let writing = DispatchQueue(label: "kitbag.stream.write")
    private let lock = NSLock()
    private var said = Data()
    private var isClosed = false

    /// Calls `received` with each piece of output, in order on one thread, and `ended` once after the last.
    init(_ arguments: [String], environment: [String: String], received: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable (String) -> Void) throws {
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        if !environment.isEmpty { process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, errors)
        // A program that is gone must not take the app down with a broken pipe.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()

        let isRead = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            // The end of it, which is where the reason is.
            while let data = try? errors.fileHandleForReading.read(upToCount: 4096), !data.isEmpty { lock.withLock { said = (said + data).suffix(8192) } }
            isRead.signal()
        }
        Thread.detachNewThread { [self] in
            let descriptor = output.fileHandleForReading.fileDescriptor
            var buffer = [UInt8](repeating: 0, count: 256 * 1024)
            while true {
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                received(Data(buffer[..<count]))
            }
            // A program that ssh left in the background may hold on to the error pipe.
            _ = isRead.wait(timeout: .now() + 1)
            ended(lock.withLock { String(decoding: said, as: UTF8.self) })
            stop()
        }
    }

    func send(_ data: Data) {
        writing.async { [self] in
            guard !lock.withLock({ isClosed }) else { return }
            // Failing means that the program ended, which the reading thread reports.
            try? input.fileHandleForWriting.write(contentsOf: data)
        }
    }

    /// ssh ends by itself when its input closes; a signal helps one that is still connecting.
    func stop() {
        guard !lock.withLock({ defer { isClosed = true }; return isClosed }) else { return }
        if process.isRunning { process.terminate() }
        writing.async { [self] in try? input.fileHandleForWriting.close() }
    }
}
