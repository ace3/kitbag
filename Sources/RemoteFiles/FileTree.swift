import Foundation

/// What copying or deleting something comes to when it is a folder.
public enum FileTree {
    public struct File: Sendable, Hashable {
        public let from: String, to: String
        public let size: UInt64
    }

    public struct Plan: Sendable {
        /// Parents come first.
        public var folders: [String] = []
        public var files: [File] = []
        /// What can't be copied, with the reason.
        public var skipped: [(path: String, reason: String)] = []
        public var size: UInt64 { files.reduce(0) { $0 + $1.size } }
        public init() {}
    }

    /// Everything under `from`, as it will be under `to`. Links to files are copied as those files. Links to folders are
    /// left out: they can lead in circles, or to the whole disk.
    public static func plan(from: String, in source: any FilePlace, to: String, in target: any FilePlace) async throws -> Plan {
        if source.id == target.id, to == from || to.hasPrefix(from.hasSuffix("/") ? from : from + "/") { throw FileError.failed("A folder can’t be copied into itself.") }
        var plan = Plan()
        guard var entry = try await source.entry(from, follow: false) else { throw FileError.notFound }
        if entry.kind == .link { entry.leadsToFolder = try await source.entry(from, follow: true)?.kind == .folder }
        try await add(entry, from, source, to, for: target, &plan)
        return plan
    }

    private static func add(_ entry: FileEntry, _ from: String, _ source: any FilePlace, _ to: String, for target: any FilePlace, _ plan: inout Plan) async throws {
        try Task.checkCancellation()
        switch entry.kind {
        case _ where entry.isUnreadable: plan.skipped.append((from, "Its name isn’t readable text."))
        case .file: plan.files.append(File(from: from, to: to, size: entry.size))
        case .link where entry.leadsToFolder: plan.skipped.append((from, "It is a link to a folder."))
        case .link:
            guard let real = try await source.entry(from, follow: true), real.kind == .file else { return plan.skipped.append((from, "It is a link that leads nowhere.")) }
            plan.files.append(File(from: from, to: to, size: real.size))
        case .other: plan.skipped.append((from, "It isn’t a file or a folder."))
        case .folder:
            plan.folders.append(to)
            if let all = try await source.tree(from) {
                plan.skipped += all.skipped
                var names: Set<String> = []
                // Sorted, so parents come first.
                for (path, entry) in all.entries.sorted(by: { $0.key < $1.key }) {
                    if target.ignoresCase, !names.insert(Self.macName(path)).inserted { plan.skipped.append((FilePath.join(from, path), Self.sameName(in: target))) } else if entry.kind == .folder {
                        plan.folders.append(FilePath.join(to, path))
                    } else { plan.files.append(File(from: FilePath.join(from, path), to: FilePath.join(to, path), size: entry.size)) }
                }
                return
            }
            let entries: [FileEntry]
            do { entries = try await source.list(from) } catch FileError.denied { return plan.skipped.append((from, "You have no permission to open it.")) }
            var names: Set<String> = []
            for entry in entries.sorted(by: { $0.name < $1.name }) {
                let path = FilePath.join(from, entry.name)
                // A Mac usually takes `Readme` and `README` for the same file.
                if target.ignoresCase, !names.insert(Self.macName(entry.name)).inserted {
                    plan.skipped.append((path, Self.sameName(in: target)))
                    continue
                }
                try await add(entry, path, source, FilePath.join(to, entry.name), for: target, &plan)
            }
        }
    }

    static func sameName(in target: any FilePlace) -> String { "\(target is LocalPlace ? "This Mac" : "Dropbox") can’t tell its name from another one in the folder." }

    /// A Mac's disk usually ignores case.
    static func macName(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    /// Makes the folders that aren't there yet. A bucket has none: they come with the files in them.
    public static func makeFolders(_ folders: [String], in place: any FilePlace) async throws {
        if place is any ObjectPlace { return }
        if let place = place as? CloudPlace { return try await place.makeFolders(folders) }
        for folder in folders {
            guard let there = try await place.entry(folder, follow: true) else { try await place.makeFolder(folder); continue }
            guard there.kind == .folder else { throw FileError.exists }
        }
    }

    /// Deletes for good. Links are removed, never followed. `removed` is called after each file and folder, or once where a place deletes a whole folder itself.
    public static func delete(_ path: String, in place: any FilePlace, removed: (@Sendable () -> Void)? = nil) async throws {
        try Task.checkCancellation()
        guard let entry = try await place.entry(path, follow: false) else { return }
        var isGone = false
        defer { if isGone { removed?() } }
        guard entry.kind == .folder else {
            try await place.deleteFile(path)
            isGone = true
            return
        }
        if try await place.deleteTree(path) {
            isGone = true
            return
        }
        for entry in try await place.list(path) {
            try Task.checkCancellation()
            guard !entry.isUnreadable else { throw FileError.badName(entry.name) }
            try await delete(FilePath.join(path, entry.name), in: place, removed: removed)
        }
        try await place.deleteFolder(path)
        isGone = true
    }

    /// How many files and folders deleting it would remove, counting itself. Stops at `limit`.
    public static func count(_ path: String, in place: any FilePlace, limit: Int = 10_000) async throws -> Int {
        var count = 0, waiting = [path]
        while let path = waiting.popLast(), count < limit {
            count += 1
            guard try await place.entry(path, follow: false)?.kind == .folder else { continue }
            for entry in try await place.list(path) {
                if entry.kind == .folder, !entry.isUnreadable { waiting.append(FilePath.join(path, entry.name)) } else { count += 1 }
            }
        }
        return min(count, limit)
    }
}
