import CryptoKit
import Foundation

/// Copies one file from anywhere to anywhere. It arrives under a temporary name next to the target and takes the
/// target's place only once it is complete, so a broken connection never leaves half a file under the real name.
/// Running the same copy again goes on where the last one stopped.
public final class FileCopy: Sendable {
    public let source: any FilePlace, target: any FilePlace
    public let from: String, to: String

    /// What is on its way at once. A resumed copy sends this much again, because the end of a cut-off file can have gaps.
    static let window: UInt64 = 4 * 1024 * 1024

    public init(from: String, in source: any FilePlace, to: String, in target: any FilePlace) {
        (self.source, self.from, self.target, self.to) = (source, from, target, to)
    }

    /// The temporary name depends on the source's size and time, so a changed file is never mixed with its old part.
    private func part(_ info: FileEntry, beside path: String) -> String {
        let text = "\(source.id)\n\(from)\n\(info.size)\n\(info.modified?.timeIntervalSince1970 ?? 0)"
        let hash = SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        var name = FilePath.name(path)
        // A name may have 255 bytes.
        while name.utf8.count > 200 { name.removeLast() }
        return FilePath.join(FilePath.parent(path), ".\(name).kitbag-\(hash)")
    }

    /// `progress` gets the number of bytes that are done, including those from an earlier try.
    /// Canceling the task keeps the part for the next time; so does a lost connection.
    public func run(replacing: Bool, progress: @escaping @Sendable (UInt64) -> Void = { _ in }) async throws {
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
        guard let info = try? await source.entry(from, follow: true) else { return }
        for path in Set([to, (try? await target.resolved(to)) ?? to]) { try? await target.deleteFile(part(info, beside: path)) }
    }

    private func copy(_ reader: any FileReader, _ replacing: Bool, _ progress: @escaping @Sendable (UInt64) -> Void) async throws {
        let info = try await reader.entry()
        guard info.kind == .file else { throw FileError.failed("It isn’t a normal file.") }
        let there = try await target.entry(to, follow: false)
        guard there == nil || replacing else { throw FileError.exists }
        // A link stays, and the file it leads to is replaced.
        let old = there == nil ? nil : try await target.entry(to, follow: true)
        guard old == nil || old?.kind == .file else { throw FileError.exists }
        let path = old == nil ? to : try await target.resolved(to)
        if source.id == target.id, try await source.resolved(from) == path { throw FileError.failed("A file can’t be copied onto itself.") }

        let part = part(info, beside: path)
        guard let (writer, start) = try await open(part, info, replacing: old) else {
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

    static func canGoOn(after error: Error) -> Bool {
        if case .disconnected? = error as? FileError { return true }
        return error is CancellationError || Task.isCancelled
    }

    /// Opens the temporary file, and says how much of it is good. `nil` if the file has to be written in place.
    private func open(_ part: String, _ info: FileEntry, replacing old: FileEntry?) async throws -> (any FileWriter, UInt64)? {
        if let begun = try await target.entry(part, follow: false) {
            if begun.kind == .file, begun.size <= info.size, info.size > 0 { return (try await target.writer(part, .existing), begun.size > Self.window ? begun.size - Self.window : 0) }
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
        let chunk = min(reader.chunk, writer.chunk)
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
                while next < size, next < floor + Self.window, running.count < 64 {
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
