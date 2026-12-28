import Foundation

/// Copies one file or folder, several files at a time. After a pause or a lost connection, running it again goes on
/// with what is missing. The places are given to each run, because a new connection is a new place.
public actor TreeCopy {
    public typealias Places = (source: any FilePlace, target: any FilePlace)

    public nonisolated let from: String, to: String
    public nonisolated let progress = CopyProgress()
    private var plan: FileTree.Plan?
    /// The targets that are there already.
    private var existing: Set<String> = []
    private var finished: Set<String> = []
    /// Files that couldn't be copied, with the reason. The rest was copied anyway.
    public private(set) var problems: [(path: String, reason: String)] = []

    /// How many files were there already and stay as they are.
    public private(set) var skipped = 0

    /// What a sync deletes once everything is copied.
    private var removals: [FileSync.Item] = []
    /// How many were deleted.
    public private(set) var removed = 0

    public init(from: String, to: String) { (self.from, self.to) = (from, to) }

    /// With a plan that the user has agreed to.
    init(from: String, to: String, plan: FileTree.Plan, replacing: Set<String>, removals: [FileSync.Item]) {
        (self.from, self.to, self.plan, existing, self.removals) = (from, to, plan, replacing, removals)
        progress.start(size: plan.size, files: plan.files.count)
    }

    /// Finds out what there is to do. Returns the files that would be replaced.
    public func prepare(_ places: Places) async throws -> [String] {
        if plan != nil { return existing.sorted() }
        let new = try await FileTree.plan(from: from, in: places.source, to: to, in: places.target)
        if let target = places.target as? CloudPlace, !new.folders.isEmpty { return try await prepare(new, target) }
        // Only folders that are there already can have something in them.
        var there: Set<String> = [FilePath.parent(to)]
        for folder in new.folders where there.contains(FilePath.parent(folder)) {
            if try await places.target.entry(folder, follow: true) != nil { there.insert(folder) }
        }
        var found: [String] = []
        for (folder, files) in Dictionary(grouping: new.files.filter({ there.contains(FilePath.parent($0.to)) }), by: { FilePath.parent($0.to) }) {
            if files.count > 4, !(places.target is LocalPlace) {
                // One list instead of many questions.
                let names = Set(try await places.target.list(folder).map(\.name))
                found += files.map(\.to).filter { names.contains(FilePath.name($0)) }
            } else {
                found += try await Self.each(files, atOnce: 16) { file in try await places.target.entry(file.to, follow: false) == nil ? nil : file.to }
            }
        }
        return keep(new, found)
    }

    private func keep(_ new: FileTree.Plan, _ found: [String]) -> [String] {
        (plan, existing, problems) = (new, Set(found), new.skipped)
        progress.start(size: new.size, files: new.files.count)
        return found.sorted()
    }

    /// One look at everything, because each question to a drive takes about a second.
    private func prepare(_ new: FileTree.Plan, _ target: CloudPlace) async throws -> [String] {
        guard let there = try await target.entry(to, follow: true) else { return keep(new, []) }
        guard there.kind == .folder else { throw FileError.exists }
        func key(_ path: String) -> String { target.ignoresCase ? FileTree.macName(path) : path }
        let start = FilePath.join(to, ""), old = try await target.tree(to)?.entries ?? [:]
        let kinds = Dictionary(old.map { (key(FilePath.join(to, $0)), $1.kind) }) { first, _ in first }
        // rclone would put a folder next to a file with its name, or the other way round.
        if let bad = new.folders.first(where: { $0.hasPrefix(start) && kinds[key($0)] == .file }) ?? new.files.map(\.to).first(where: { kinds[key($0)] == .folder }) {
            throw FileError.failed("“\(FilePath.name(bad))” is a file on one side and a folder on the other.")
        }
        return keep(new, new.files.map(\.to).filter { kinds[key($0)] != nil })
    }

    /// Copies everything that isn't done. Throws when it can't go on, such as without a connection.
    public func run(_ places: Places, replacing: Bool) async throws {
        _ = try await prepare(places)
        guard let plan else { return }
        try await FileTree.makeFolders(plan.folders, in: places.target)
        if !replacing {
            for file in plan.files where existing.contains(file.to) && !finished.contains(file.to) {
                finish(file)
                skipped += 1
            }
        }
        try await copyTogether(places)
        let missing = plan.files.filter { !finished.contains($0.to) }
        _ = try await Self.each(missing, atOnce: 4) { file -> String? in
            let copy = FileCopy(from: file.from, in: places.source, to: file.to, in: places.target)
            let mayReplace = await self.existing.contains(file.to)
            do {
                try await copy.run(replacing: mayReplace) { [progress = self.progress] in progress.set(file.to, $0) }
                await self.finish(file)
            } catch {
                if FileCopy.canGoOn(after: error) { throw error }
                // The connection may have ended right after the last step of an earlier try.
                if error as? FileError == .exists, !mayReplace, await Self.isSame(file, places) { await self.finish(file) } else { await self.finish(file, FileError.explain(error)) }
            }
            return nil
        }
        if !removals.isEmpty { try await remove(in: places.target) }
    }

    /// Larger downloads go one by one, so they can go on after a break.
    static let largestTogether: UInt64 = 32 * 1024 * 1024

    /// Between this Mac and a cloud drive, one program for many files. What it can't do is left for later.
    private func copyTogether(_ places: Places) async throws {
        let isUpload = places.source is LocalPlace
        guard let drive = (isUpload ? places.target : places.source) as? CloudPlace, isUpload || places.target is LocalPlace, CloudPlace.isPlain(isUpload ? from : to), let plan else { return }
        func below(_ path: String, _ folder: String) -> String? {
            let start = FilePath.join(folder, "")
            return path.hasPrefix(start) ? String(path.dropFirst(start.count)) : nil
        }
        var files: [String: FileTree.File] = [:]
        for file in plan.files where !finished.contains(file.to) {
            // A file that is replaced on this Mac keeps its permissions, which only a copy of its own sees to.
            guard isUpload || (file.size <= Self.largestTogether && !existing.contains(file.to)), let path = below(file.from, from), path == below(file.to, to), CloudPlace.isPlain(path) else { continue }
            files[path] = file
        }
        for replacing in [false, true] {
            let part = files.filter { existing.contains($0.value.to) == replacing }
            // Not worth it for one.
            if part.count > 1 { try await copyTogether(part, drive, isUpload: isUpload, replacing: replacing) }
        }
    }

    private func copyTogether(_ files: [String: FileTree.File], _ drive: CloudPlace, isUpload: Bool, replacing: Bool) async throws {
        let (events, feed) = AsyncStream.makeStream(of: Rclone.Event.self, bufferingPolicy: .unbounded)
        let seen = Seen(), names = files.keys.sorted(), (from, to) = (from, to)
        async let end: Error? = {
            defer { feed.finish() }
            do {
                try await drive.copyMany(names, from: from, to: to, isUpload: isUpload, replacing: replacing) { seen.add($0); feed.yield($0) }
                return nil
            } catch { return error }
        }()
        for await event in events {
            switch event {
            case .bytes(let path, let count): if let file = files[path], !finished.contains(file.to) { progress.set(file.to, count) }
            case .done(let path): if let file = files[path], !finished.contains(file.to) { finish(file) }
            case .failed: break
            }
        }
        // Waits for the program. A pause ends the loop above early.
        let problem = await end, (done, failed) = seen.all
        for path in done { if let file = files[path], !finished.contains(file.to) { finish(file) } }
        if let problem, FileCopy.canGoOn(after: problem) || (done.isEmpty && failed.isEmpty) { throw problem }
        if let lost = failed.first(where: { !done.contains($0.key) && FileCopy.canGoOn(after: $0.value) }) { throw lost.value }
        for (path, problem) in failed { if let file = files[path], !finished.contains(file.to) { finish(file, FileError.explain(problem)) } }
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var done: Set<String> = [], failed: [String: FileError] = [:]
        func add(_ event: Rclone.Event) {
            lock.withLock {
                switch event { case .done(let path): done.insert(path); case .failed(let path, let problem): failed[path] = problem; case .bytes: break }
            }
        }
        var all: (Set<String>, [String: FileError]) { lock.withLock { (done, failed) } }
    }

    private func remove(in target: any FilePlace) async throws {
        // Something may be missing that only the files to delete still have.
        guard problems.isEmpty else { return problems.append((to, "Nothing was deleted, because not everything was copied.")) }
        if let target = target as? any SweepingPlace {
            // One look at everything and a request for many files, instead of two for each.
            let now = try await target.tree(to)?.entries ?? [:]
            let good = removals.filter { item in
                guard !item.isFolder, let entry = now[item.path] else { return item.isFolder }
                if entry.size == item.size, entry.modified == item.targetDate { return true }
                problems.append((item.path, "It changed since the preview, so it wasn’t deleted."))
                return false
            }
            let failed = try await target.delete(good.map { ($0.target, $0.isFolder) })
            problems += good.compactMap { item in failed[item.target].map { (item.path, $0) } }
            removed += good.count - failed.count
            return removals = []
        }
        while let item = removals.first {
            try Task.checkCancellation()
            do {
                if let now = try await target.entry(item.target, follow: true) {
                    // Only what the user saw in the preview.
                    if !item.isFolder, now.size != item.size || now.modified != item.targetDate { problems.append((item.path, "It changed since the preview, so it wasn’t deleted.")) } else {
                        if let mac = target as? LocalPlace { try await mac.trash(item.target) } else if item.isFolder { try await target.deleteFolder(item.target) } else { try await target.deleteFile(item.target) }
                        removed += 1
                    }
                }
            } catch {
                if FileCopy.canGoOn(after: error) { throw error }
                problems.append((item.path, FileError.explain(error)))
            }
            removals.removeFirst()
        }
    }

    /// Removes the parts of files that aren't complete. Complete ones stay.
    public func discard(_ places: Places) async {
        for file in plan?.files ?? [] where !finished.contains(file.to) && progress.hasStarted(file.to) {
            await FileCopy(from: file.from, in: places.source, to: file.to, in: places.target).discard()
        }
    }

    private func finish(_ file: FileTree.File, _ problem: String? = nil) {
        finished.insert(file.to)
        progress.finish(file.to, size: file.size)
        if let problem { problems.append((file.from, problem)) }
    }

    private static func isSame(_ file: FileTree.File, _ places: Places) async -> Bool {
        guard let source = try? await places.source.entry(file.from, follow: true), let target = try? await places.target.entry(file.to, follow: true) else { return false }
        return source.size == target.size && source.modified == target.modified
    }

    private static func each<T: Sendable>(_ items: [T], atOnce: Int, _ body: @escaping @Sendable (T) async throws -> String?) async throws -> [String] {
        try await withThrowingTaskGroup(of: String?.self) { group in
            var rest = items.makeIterator(), results: [String] = []
            func add() { if let item = rest.next() { group.addTask { try Task.checkCancellation(); return try await body(item) } } }
            for _ in 0..<atOnce { add() }
            while let result = try await group.next() {
                if let result { results.append(result) }
                add()
            }
            return results
        }
    }
}

/// How far a copy is. Written to from many threads, read by the window.
public final class CopyProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var current: [String: UInt64] = [:], started: Set<String> = [], done: UInt64 = 0, total: UInt64 = 0, filesDone = 0, files = 0

    func start(size: UInt64, files count: Int) { lock.withLock { (total, files) = (size, count) } }
    func set(_ file: String, _ bytes: UInt64) { lock.withLock { current[file] = bytes; _ = started.insert(file) } }
    func finish(_ file: String, size: UInt64) { lock.withLock { current[file] = nil; done += size; filesDone += 1 } }
    func hasStarted(_ file: String) -> Bool { lock.withLock { started.contains(file) } }

    public var now: (bytes: UInt64, size: UInt64, filesDone: Int, files: Int) { lock.withLock { (min(total, done + current.values.reduce(0, +)), total, filesDone, files) } }
}

extension FileError {
    /// A sentence for the user.
    public static func explain(_ error: Error) -> String {
        guard let error = error as? FileError else { return error.localizedDescription }
        return switch error {
        case .notFound: "It isn’t there any more."
        case .denied: "You have no permission to do that."
        case .exists: "Something with that name is there already."
        case .failed(let text): text
        case .disconnected(let text): text.isEmpty ? "The connection ended." : text
        case .changedMeanwhile: "The file changed while it was being copied. Try again."
        case .badName(let name): "The name “\(name)” can’t be used here."
        }
    }
}
