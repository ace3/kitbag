import CryptoKit
import Foundation

/// Copies one file from anywhere to anywhere. It arrives under a temporary name next to the target and takes the
/// target's place only once it is complete, so a broken connection never leaves half a file under the real name.
/// Running the same copy again goes on where the last one stopped.
public final class FileCopy: Sendable {
    public let source: any FilePlace, target: any FilePlace
    public let from: String, to: String

    /// What is on its way at once. A resumed copy sends this much again, because the end of a cut-off file can have gaps.
    private static func window(_ reader: any FileReader) -> UInt64 { UInt64(max(4 * 1024 * 1024, 4 * reader.chunk)) }

    public init(from: String, in source: any FilePlace, to: String, in target: any FilePlace) {
        (self.source, self.from, self.target, self.to) = (source, from, target, to)
    }

    /// Depends on the source's size and time, so a changed file is never mixed with its old part.
    private func tag(_ info: FileEntry, _ more: String = "") -> String {
        let text = "\(source.id)\n\(from)\n\(info.size)\n\(info.modified?.timeIntervalSince1970 ?? 0)\(more)"
        return SHA256.hash(data: Data(text.utf8)).prefix(more.isEmpty ? 8 : 16).map { String(format: "%02x", $0) }.joined()
    }

    private func part(_ info: FileEntry, beside path: String) -> String {
        let hash = tag(info)
        var name = FilePath.name(path)
        // A name may have 255 bytes.
        while name.utf8.count > 200 { name.removeLast() }
        return FilePath.join(FilePath.parent(path), ".\(name).kitbag-\(hash)")
    }

    /// `progress` gets the number of bytes that are done, including those from an earlier try.
    /// Canceling the task keeps the part for the next time; so does a lost connection.
    public func run(replacing: Bool, progress: @escaping @Sendable (UInt64) -> Void = { _ in }) async throws {
        if source.id == target.id, let place = target as? any CopyingPlace {
            guard from != to else { throw FileError.failed("A file can’t be copied onto itself.") }
            return try await place.copyInside(from: from, to: to, replacing: replacing)
        }
        let reader = try await source.reader(from)
        do {
            try await copy(reader, replacing, progress)
        } catch {
            await reader.close()
            throw error
        }
        await reader.close()
    }

    /// Removes what an unfinished copy left behind.
    public func discard() async {
        // rclone cleans up itself.
        guard !(target is CloudPlace), let info = try? await source.entry(from, follow: true) else { return }
        if let target = target as? any ObjectPlace { return await target.discardUpload(to: to, tag: tag(info, "\n\(target.id)\n\(to)")) }
        for path in Set([to, (try? await target.resolved(to)) ?? to]) { try? await target.deleteFile(part(info, beside: path)) }
    }

    private func copy(_ reader: any FileReader, _ replacing: Bool, _ progress: @escaping @Sendable (UInt64) -> Void) async throws {
        let info = try await reader.entry()
        guard info.kind == .file else { throw FileError.failed("It isn’t a normal file.") }
        if let target = target as? any ObjectPlace { return try await send(reader, info, to: target, replacing, progress) }
        if let target = target as? CloudPlace { return try await send(reader, info, to: target, replacing, progress) }
        let there = try await target.entry(to, follow: false)
        guard there == nil || replacing else { throw FileError.exists }
        // A link stays, and the file it leads to is replaced.
        let old = there == nil ? nil : try await target.entry(to, follow: true)
        guard old == nil || old?.kind == .file else { throw FileError.exists }
        let path = old == nil ? to : try await target.resolved(to)
        if source.id == target.id, try await source.resolved(from) == path { throw FileError.failed("A file can’t be copied onto itself.") }

        let part = part(info, beside: path)
        guard let (writer, start) = try await open(part, info, replacing: old, window: Self.window(reader)) else {
            // Replacing the file would take it from its owner, or the folder can't be written to. The file itself can.
            let writer = try await target.writer(path, .emptied)
            do {
                try await pump(reader, writer, 0, info.size, progress)
                try await check(reader, info)
                try await writer.finish()
            } catch {
                await writer.close()
                throw error
            }
            await writer.close()
            return try await target.setModified(path, info.modified ?? .now)
        }
        do {
            try await pump(reader, writer, start, info.size, progress)
            try await check(reader, info)
            try await writer.finish()
            await writer.close()
            guard try await target.entry(part, follow: false)?.size == info.size || info.size == 0 else { throw FileError.failed("Not everything arrived.") }
            // Never more than others usually get for a new file.
            try await target.setMode(part, old?.mode ?? (info.mode ?? 0o644) & 0o755)
            if let modified = info.modified { try await target.setModified(part, modified) }
            try await target.move(part, to: path, replacing: replacing)
        } catch {
            await writer.close()
            if !Self.canGoOn(after: error) { try? await target.deleteFile(part) }
            throw error
        }
    }

    /// rclone only takes files of this Mac, so others make a stop here.
    private func send(_ reader: any FileReader, _ info: FileEntry, to target: CloudPlace, _ replacing: Bool, _ progress: @escaping @Sendable (UInt64) -> Void) async throws {
        if source is LocalPlace { try await target.send(source.resolved(from), to: to, replacing: replacing, progress: progress) } else {
            let stop = try TemporaryFile(), mac = LocalPlace(), writer = try await mac.writer(stop.path, .emptied)
            try await pump(reader, writer, 0, info.size) { progress($0 / 2) }
            try await check(reader, info)
            if let modified = info.modified { try await mac.setModified(stop.path, modified) }
            try await target.send(stop.path, to: to, replacing: replacing) { progress((info.size + $0) / 2) }
        }
        progress(info.size)
    }

    /// Into a place that puts the pieces together itself.
    private func send(_ reader: any FileReader, _ info: FileEntry, to target: any ObjectPlace, _ replacing: Bool, _ progress: @escaping @Sendable (UInt64) -> Void) async throws {
        let tag = tag(info, "\n\(target.id)\n\(to)")
        let upload = try await target.upload(to: to, size: info.size, tag: tag, replacing: replacing)
        let chunk = upload.chunk, pieces = Int((info.size + UInt64(chunk) - 1) / UInt64(chunk)), there = await upload.finished
        func size(_ piece: Int) -> Int { Int(min(UInt64(chunk), info.size - UInt64(piece) * UInt64(chunk))) }
        do {
            try await withThrowingTaskGroup(of: Int.self) { group in
                var rest = (0..<pieces).filter { !there.contains($0) }.makeIterator(), done = there.reduce(UInt64(0)) { $0 + UInt64(size($1)) }
                progress(done)
                func add() {
                    guard let piece = rest.next() else { return }
                    let count = size(piece)
                    group.addTask {
                        let data = try await reader.read(at: UInt64(piece) * UInt64(chunk), count: count)
                        guard data.count == count else { throw FileError.changedMeanwhile }
                        try Task.checkCancellation()
                        try await upload.write(data, piece: piece)
                        return count
                    }
                }
                for _ in 0..<4 { add() }
                while let count = try await group.next() {
                    done += UInt64(count)
                    progress(done)
                    add()
                }
            }
            try await check(reader, info)
            try await upload.finish()
        } catch {
            if !Self.canGoOn(after: error) { await target.discardUpload(to: to, tag: tag) }
            throw error
        }
    }

    /// Whether a name is one of these temporary ones.
    static func isPart(_ name: String) -> Bool { name.hasPrefix(".") && name.wholeMatch(of: #/.*\.kitbag-[0-9a-f]{16}/#) != nil }

    static func canGoOn(after error: Error) -> Bool {
        if case .disconnected? = error as? FileError { return true }
        return error is CancellationError || Task.isCancelled
    }

    /// Opens the temporary file, and says how much of it is good. `nil` if the file has to be written in place.
    private func open(_ part: String, _ info: FileEntry, replacing old: FileEntry?, window: UInt64) async throws -> (any FileWriter, UInt64)? {
        if let begun = try await target.entry(part, follow: false) {
            if begun.kind == .file, begun.size <= info.size, info.size > 0 { return (try await target.writer(part, .existing), begun.size > window ? begun.size - window : 0) }
            try await target.deleteFile(part)
        }
        let writer: any FileWriter
        do { writer = try await target.writer(part, .new) } catch FileError.denied where old != nil { return nil }
        guard let old, let owner = old.owner, let group = old.group, let new = try await target.entry(part, follow: false), (new.owner, new.group) != (owner, group) else { return (writer, 0) }
        do { try await target.setOwner(part, owner: owner, group: group) } catch {
            await writer.close()
            try? await target.deleteFile(part)
            if case .disconnected? = error as? FileError { throw error }
            return nil
        }
        return (writer, 0)
    }

    private func check(_ reader: any FileReader, _ info: FileEntry) async throws {
        let now = try await reader.entry()
        guard now.size == info.size, now.modified == info.modified else { throw FileError.changedMeanwhile }
    }

    private func pump(_ reader: any FileReader, _ writer: any FileWriter, _ start: UInt64, _ size: UInt64, _ progress: @escaping @Sendable (UInt64) -> Void) async throws {
        // A place that only works in large pieces decides for both.
        let chunk = reader.chunk > 1 << 20 ? reader.chunk : min(reader.chunk, writer.chunk), window = Self.window(reader)
        progress(start)
        if size == 0 {
            // Files the system makes up, such as those in /proc, say that they are empty.
            var offset: UInt64 = 0
            while case let data = try await reader.read(at: offset, count: chunk), !data.isEmpty {
                try Task.checkCancellation()
                try await writer.write(data, at: offset)
                offset += UInt64(data.count)
                progress(offset)
            }
            return
        }
        try await withThrowingTaskGroup(of: UInt64.self) { group in
            /// Everything before `floor` is written.
            var next = start, floor = start, running: Set<UInt64> = [], done = start
            func fill() {
                while next < size, next < floor + window, running.count < 64 {
                    let offset = next, count = Int(min(UInt64(chunk), size - next))
                    running.insert(offset)
                    next += UInt64(count)
                    group.addTask {
                        let data = try await reader.read(at: offset, count: count)
                        guard data.count == count else { throw FileError.changedMeanwhile }
                        try Task.checkCancellation()
                        try await writer.write(data, at: offset)
                        return offset
                    }
                }
            }
            fill()
            while let offset = try await group.next() {
                running.remove(offset)
                floor = running.min() ?? next
                done += min(UInt64(chunk), size - offset)
                progress(done)
                fill()
            }
        }
    }
}
