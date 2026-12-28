import Foundation

/// A server's files, over one connection that stays open. Safe to use from many tasks at once: requests carry a
/// number, so a slow answer holds up nothing else.
public final class SFTPPlace: FilePlace, @unchecked Sendable {
    public let id: String
    private struct Answer { let type: SFTPType; var body: SFTPReader }

    private let lock = NSLock()
    private var process: StreamProcess?
    private var waiting: [UInt32: CheckedContinuation<Answer, Error>] = [:]
    private var greeting: CheckedContinuation<Void, Error>?
    private var next: UInt32 = 0
    private var received = Data()
    private var extensions: Set<String> = []
    /// Why nothing works any more.
    private var end: FileError?
    private var onEnd: (@Sendable (String) -> Void)?
    /// Every server takes this much.
    private var chunk = 32 * 1024
    /// Larger than any answer to what this app asks for.
    private static let maximumPacket = 1024 * 1024

    private init(_ id: String) { self.id = id }

    /// Starts `arguments`, which has to end up as an SFTP server's input and output.
    /// `id` names the server, such as its alias.
    public static func connect(_ id: String, _ arguments: [String], environment: [String: String] = [:], timeout: Duration = .seconds(45)) async throws -> SFTPPlace {
        let place = SFTPPlace(id)
        let late = Task {
            try await Task.sleep(for: timeout)
            place.finish("The server didn’t answer in time.")
        }
        defer { late.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                place.lock.withLock { place.greeting = continuation }
                do {
                    let process = try StreamProcess(arguments, environment: environment) { [weak place] in place?.take($0) } ended: { [weak place] in place?.finish($0) }
                    let isOver = place.lock.withLock { place.process = process; return place.end != nil }
                    if isOver { return process.stop() }
                    var hello = SFTPWriter()
                    hello.add(SFTPType.start.rawValue)
                    hello.add(UInt32(3))
                    process.send(Self.packet(hello.data))
                } catch { place.finish(error.localizedDescription) }
            }
        } onCancel: { place.finish("Canceled.") }
        await place.askForLimits()
        return place
    }

    deinit { process?.stop() }

    /// Called once when the connection ends, with ssh's words. Right away if it already has.
    public func whenEnded(_ body: @escaping @Sendable (String) -> Void) {
        let end = lock.withLock { () -> FileError? in
            onEnd = body
            return self.end
        }
        if case .disconnected(let reason)? = end { body(reason) }
    }

    public func disconnect() { finish("Closed.") }

    // MARK: Packets

    private static func packet(_ body: Data) -> Data {
        var packet = SFTPWriter()
        packet.add(body)
        return packet.data
    }

    /// On the reading thread.
    private func take(_ data: Data) {
        received.append(data)
        while received.count >= 4 {
            let length = Int(received.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            // Text here means that something other than an SFTP server is talking.
            guard (1...Self.maximumPacket).contains(length) else { return finish("The server doesn’t offer SFTP, or prints text when you sign in.") }
            guard received.count >= 4 + length else { break }
            handle(received.dropFirst(4).prefix(length))
            received = Data(received.dropFirst(4 + length))
        }
    }

    private func handle(_ packet: Data) {
        var body = SFTPReader(packet)
        do {
            guard let type = SFTPType(rawValue: try body.byte()) else { throw SFTPReader.Malformed() }
            if type == .version {
                guard try body.number() >= 3 else { return finish("The server’s SFTP version is too old.") }
                var names: Set<String> = []
                while !body.isAtEnd { names.insert(String(decoding: try body.bytes(), as: UTF8.self)); _ = try body.bytes() }
                let greeting = lock.withLock {
                    extensions = names
                    defer { self.greeting = nil }
                    return self.greeting
                }
                greeting?.resume()
                return
            }
            let number = try body.number()
            lock.withLock { waiting.removeValue(forKey: number) }?.resume(returning: Answer(type: type, body: body))
        } catch { finish("The server sent something that isn’t SFTP.") }
    }

    private func finish(_ reason: String) {
        let (greeting, waiting, process, onEnd) = lock.withLock {
            defer { (self.greeting, self.waiting, self.onEnd) = (nil, [:], nil) }
            guard end == nil else { return (nil as CheckedContinuation<Void, Error>?, [:] as [UInt32: CheckedContinuation<Answer, Error>], nil as StreamProcess?, nil as (@Sendable (String) -> Void)?) }
            end = .disconnected(reason.trimmingCharacters(in: .whitespacesAndNewlines))
            return (self.greeting, self.waiting, self.process, self.onEnd)
        }
        let error = FileError.disconnected(reason.trimmingCharacters(in: .whitespacesAndNewlines))
        greeting?.resume(throwing: error)
        waiting.values.forEach { $0.resume(throwing: error) }
        process?.stop()
        onEnd?(reason)
    }

    private func ask(_ type: SFTPType, _ fill: (inout SFTPWriter) -> Void) async throws -> Answer {
        var content = SFTPWriter()
        fill(&content)
        return try await withCheckedThrowingContinuation { continuation in
            // Numbered and sent under one lock, so requests leave in the order of their numbers.
            let isOver = lock.withLock { () -> FileError? in
                if let end { return end }
                next &+= 1
                waiting[next] = continuation
                var body = SFTPWriter()
                body.add(type.rawValue)
                body.add(next)
                process?.send(Self.packet(body.data + content.data))
                return nil
            }
            if let isOver { continuation.resume(throwing: isOver) }
        }
    }

    // MARK: Answers

    private static func problem(_ answer: inout Answer) -> Error {
        guard answer.type == .status, let code = try? answer.body.number() else { return FileError.failed("The server gave an unexpected answer.") }
        let text = (try? answer.body.bytes()).map { String(decoding: $0.prefix(300), as: UTF8.self) } ?? ""
        return switch code {
        case 2: FileError.notFound
        case 3: FileError.denied
        case 8: FileError.failed("The server can’t do that.")
        // “Failure” is all that OpenSSH says about most things.
        default: FileError.failed(text.isEmpty || text == "Failure" ? "The server refused. The disk may be full, or something is already there." : text)
        }
    }

    private func done(_ type: SFTPType, _ fill: (inout SFTPWriter) -> Void) async throws {
        var answer = try await ask(type, fill)
        guard answer.type == .status, var body = Optional(answer.body), try body.number() == 0 else { throw Self.problem(&answer) }
    }

    fileprivate func handle(_ type: SFTPType, _ fill: (inout SFTPWriter) -> Void) async throws -> Data {
        var answer = try await ask(type, fill)
        guard answer.type == .handle else { throw Self.problem(&answer) }
        return try answer.body.bytes()
    }

    private func attributes(_ type: SFTPType, _ name: String, _ target: Data) async throws -> FileEntry {
        var answer = try await ask(type) { $0.add(target) }
        guard answer.type == .attributes else { throw Self.problem(&answer) }
        return try answer.body.entry(named: name)
    }

    private func has(_ name: String) -> Bool { lock.withLock { extensions.contains(name) } }

    /// OpenSSH says how much it takes at once. More means fewer round trips.
    private func askForLimits() async {
        guard has("limits@openssh.com"), var answer = try? await ask(.extended, { $0.add("limits@openssh.com") }), answer.type == .extendedReply,
              let packet = try? answer.body.long(), let read = try? answer.body.long(), let write = try? answer.body.long() else { return }
        let sizes: [UInt64] = [packet > 1024 ? packet - 1024 : 0, read, write]
        let most = sizes.filter { $0 > 0 }.min() ?? 0
        lock.withLock { chunk = max(chunk, min(256 * 1024 - 1024, Int(clamping: most))) }
    }

    // MARK: FilePlace

    public func home() async throws -> String { try await resolved(".") }

    public func resolved(_ path: String) async throws -> String {
        var answer = try await ask(.realpath) { $0.add(path) }
        guard answer.type == .name, try answer.body.number() >= 1 else { throw Self.problem(&answer) }
        guard let text = String(data: try answer.body.bytes(), encoding: .utf8), text.hasPrefix("/") else { throw FileError.failed("The server gave an unexpected answer.") }
        return text
    }

    public func list(_ folder: String) async throws -> [FileEntry] {
        let handle = try await handle(.opendir) { $0.add(folder) }
        var entries: [FileEntry] = []
        do {
            while true {
                try Task.checkCancellation()
                var answer = try await ask(.readdir) { $0.add(handle) }
                if answer.type == .status, var body = Optional(answer.body), try body.number() == 1 { break }
                guard answer.type == .name else { throw Self.problem(&answer) }
                for _ in 0..<(try answer.body.number()) {
                    let bytes = try answer.body.bytes()
                    _ = try answer.body.bytes()
                    let name = String(data: bytes, encoding: .utf8)
                    var entry = try answer.body.entry(named: name ?? String(decoding: bytes, as: UTF8.self))
                    entry.isUnreadable = name == nil
                    if FilePath.isSafe(entry.name) { entries.append(entry) }
                }
            }
        } catch {
            await close(handle)
            throw error
        }
        await close(handle)
        // The listing doesn't say where links lead. A few at a time, because a folder can be full of them.
        let links = entries.indices.filter { entries[$0].kind == .link && !entries[$0].isUnreadable }.prefix(2000)
        await withTaskGroup(of: (Int, Bool).self) { group in
            var rest = links.makeIterator()
            func add() { if let index = rest.next() { let path = FilePath.join(folder, entries[index].name); group.addTask { (index, (try? await self.entry(path, follow: true))??.kind == .folder) } } }
            for _ in 0..<32 { add() }
            for await (index, isFolder) in group { entries[index].leadsToFolder = isFolder; add() }
        }
        return entries
    }

    public func entry(_ path: String, follow: Bool) async throws -> FileEntry? {
        do { return try await attributes(follow ? .stat : .lstat, FilePath.name(path), Data(path.utf8)) } catch FileError.notFound { return nil }
    }

    public func makeFolder(_ path: String) async throws { try await done(.mkdir) { $0.add(path); $0.add(UInt32(0)) } }
    public func deleteFile(_ path: String) async throws { try await done(.remove) { $0.add(path) } }
    public func deleteFolder(_ path: String) async throws { try await done(.rmdir) { $0.add(path) } }

    public func move(_ path: String, to new: String, replacing: Bool) async throws {
        if replacing, has("posix-rename@openssh.com") { return try await done(.extended) { $0.add("posix-rename@openssh.com"); $0.add(path); $0.add(new) } }
        // Version 3 refuses to rename onto something, but not every server keeps to that.
        if try await entry(new, follow: false) != nil {
            guard replacing else { throw FileError.exists }
            try await deleteFile(new)
        }
        try await done(.rename) { $0.add(path); $0.add(new) }
    }

    public func setMode(_ path: String, _ mode: UInt16) async throws { try await done(.setstat) { $0.add(path); $0.add(UInt32(4)); $0.add(UInt32(mode & 0o7777)) } }
    public func setOwner(_ path: String, owner: UInt32, group: UInt32) async throws { try await done(.setstat) { $0.add(path); $0.add(UInt32(2)); $0.add(owner); $0.add(group) } }
    public func setModified(_ path: String, _ date: Date) async throws {
        let time = UInt32(clamping: Int64(date.timeIntervalSince1970))
        try await done(.setstat) { $0.add(path); $0.add(UInt32(8)); $0.add(time); $0.add(time) }
    }

    public func reader(_ path: String) async throws -> any FileReader { try await open(path, 0x01) }
    public func writer(_ path: String, _ start: FileStart) async throws -> any FileWriter {
        try await open(path, 0x02 | (start == .new ? 0x08 | 0x20 : start == .emptied ? 0x10 : 0))
    }

    private func open(_ path: String, _ flags: UInt32) async throws -> RemoteFile {
        // A new file is only for the user until it is complete.
        RemoteFile(place: self, handle: try await handle(.open) { $0.add(path); $0.add(flags); $0.add(UInt32(flags & 0x08 != 0 ? 4 : 0)); if flags & 0x08 != 0 { $0.add(UInt32(0o600)) } }, name: FilePath.name(path), chunk: lock.withLock { chunk })
    }

    private func close(_ handle: Data) async { try? await done(.close) { $0.add(handle) } }

    private struct RemoteFile: FileReader, FileWriter {
        let place: SFTPPlace
        let handle: Data
        let name: String
        let chunk: Int

        func read(at offset: UInt64, count: Int) async throws -> Data {
            var data = Data()
            // A server may send less than it was asked for.
            while data.count < count {
                let (start, missing) = (offset + UInt64(data.count), UInt32(min(chunk, count - data.count)))
                var answer = try await place.ask(.read) { $0.add(handle); $0.add(start); $0.add(missing) }
                if answer.type == .status, var body = Optional(answer.body), try body.number() == 1 { break }
                guard answer.type == .data else { throw SFTPPlace.problem(&answer) }
                let part = try answer.body.bytes()
                guard !part.isEmpty, part.count <= Int(missing) else { throw FileError.failed("The server gave an unexpected answer.") }
                data.append(part)
            }
            return data
        }

        func write(_ data: Data, at offset: UInt64) async throws {
            guard data.count > chunk else { return try await place.done(.write) { $0.add(handle); $0.add(offset); $0.add(data) } }
            // Larger pieces come from places that work in larger ones.
            try await withThrowingTaskGroup(of: Void.self) { group in
                for start in stride(from: 0, to: data.count, by: chunk) {
                    let piece = Data(data.dropFirst(start).prefix(chunk))
                    group.addTask { try await write(piece, at: offset + UInt64(start)) }
                }
                try await group.waitForAll()
            }
        }
        func entry() async throws -> FileEntry { try await place.attributes(.fstat, name, handle) }
        func finish() async throws {
            guard place.has("fsync@openssh.com") else { return }
            // Some disks can't. The size is still checked afterwards.
            do { try await place.done(.extended) { $0.add("fsync@openssh.com"); $0.add(handle) } } catch let error as FileError { if case .disconnected = error { throw error } }
        }
        func close() async { await place.close(handle) }
    }
}
