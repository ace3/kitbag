import Darwin
import Foundation

/// This Mac's own files.
public struct LocalPlace: FilePlace {
    public let id = "This Mac"
    /// As most Macs do.
    public let ignoresCase = true
    private let homeFolder: String
    public init(home: String = NSHomeDirectory()) { homeFolder = home }

    private static func error() -> FileError {
        switch errno {
        case ENOENT, ENOTDIR: .notFound
        case EACCES, EPERM: .denied
        case EEXIST, ENOTEMPTY: .exists
        default: .failed(String(cString: strerror(errno)))
        }
    }
    private static func check(_ result: Int32) throws { if result != 0 { throw error() } }

    /// Disk work, away from the threads that Swift's tasks share.
    static func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result(catching: body)) } }
    }

    static func entry(_ name: String, _ info: stat) -> FileEntry {
        let kind: FileEntry.Kind = switch info.st_mode & S_IFMT { case S_IFREG: .file; case S_IFDIR: .folder; case S_IFLNK: .link; default: .other }
        return FileEntry(name: name, kind: kind, size: UInt64(max(0, info.st_size)), modified: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)), mode: info.st_mode & 0o7777, owner: info.st_uid, group: info.st_gid)
    }

    public func home() async throws -> String { homeFolder }

    public func list(_ folder: String) async throws -> [FileEntry] {
        try await Self.run {
            guard let stream = opendir(folder) else { throw Self.error() }
            defer { closedir(stream) }
            var entries: [FileEntry] = []
            while let found = readdir(stream) {
                let name = withUnsafePointer(to: &found.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(found.pointee.d_namlen) + 1) { String(cString: $0) } }
                guard name != ".", name != ".." else { continue }
                var info = stat()
                guard lstat(FilePath.join(folder, name), &info) == 0 else { continue }
                var entry = Self.entry(name, info)
                if entry.kind == .link, stat(FilePath.join(folder, name), &info) == 0 { entry.leadsToFolder = info.st_mode & S_IFMT == S_IFDIR }
                entries.append(entry)
            }
            return entries
        }
    }

    public func entry(_ path: String, follow: Bool) async throws -> FileEntry? {
        try await Self.run {
            var info = stat()
            if (follow ? stat(path, &info) : lstat(path, &info)) != 0 {
                if errno == ENOENT || errno == ENOTDIR { return nil }
                throw Self.error()
            }
            return Self.entry(FilePath.name(path), info)
        }
    }

    public func resolved(_ path: String) async throws -> String {
        try await Self.run {
            guard let text = realpath(path, nil) else { throw Self.error() }
            defer { free(text) }
            return String(cString: text)
        }
    }

    public func makeFolder(_ path: String) async throws { try await Self.run { try Self.check(mkdir(path, 0o777)) } }
    /// For what this app made itself. What the user deletes goes to the Trash instead.
    public func deleteFile(_ path: String) async throws { try await Self.run { try Self.check(unlink(path)) } }
    public func trash(_ path: String) async throws { try await Self.run { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) } }
    public func deleteFolder(_ path: String) async throws { try await Self.run { try Self.check(rmdir(path)) } }
    public func move(_ path: String, to new: String, replacing: Bool) async throws { try await Self.run { try Self.check(replacing ? rename(path, new) : renamex_np(path, new, UInt32(RENAME_EXCL))) } }
    public func setMode(_ path: String, _ mode: UInt16) async throws { try await Self.run { try Self.check(chmod(path, mode)) } }
    public func setOwner(_ path: String, owner: UInt32, group: UInt32) async throws { try await Self.run { try Self.check(chown(path, owner, group)) } }
    public func setModified(_ path: String, _ date: Date) async throws {
        try await Self.run {
            let time = timeval(tv_sec: Int(date.timeIntervalSince1970), tv_usec: 0)
            try Self.check(utimes(path, [time, time]))
        }
    }

    public func reader(_ path: String) async throws -> any FileReader { try await Self.run { try LocalFile(path, O_RDONLY) } }
    public func writer(_ path: String, _ start: FileStart) async throws -> any FileWriter {
        try await Self.run { try LocalFile(path, O_WRONLY | (start == .new ? O_CREAT | O_EXCL : start == .emptied ? O_TRUNC : O_NOFOLLOW)) }
    }

    private final class LocalFile: FileReader, FileWriter, @unchecked Sendable {
        let chunk = 256 * 1024
        private let descriptor: Int32
        private let name: String

        init(_ path: String, _ flags: Int32) throws {
            // A pipe would block forever. A new file is only for the user until it is complete.
            descriptor = open(path, flags | O_CLOEXEC | O_NONBLOCK, 0o600)
            name = FilePath.name(path)
            guard descriptor >= 0 else { throw LocalPlace.error() }
        }
        /// The last one that uses it is gone, so no read can hit another file's descriptor.
        deinit { Darwin.close(descriptor) }

        func read(at offset: UInt64, count: Int) async throws -> Data {
            try await LocalPlace.run { [self] in
                var data = Data(count: count), done = 0
                while done < count {
                    let got = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress! + done, count - done, off_t(offset) + off_t(done)) }
                    if got < 0 { if errno == EINTR { continue }; throw LocalPlace.error() }
                    if got == 0 { break }
                    done += got
                }
                return data.prefix(done)
            }
        }

        func write(_ data: Data, at offset: UInt64) async throws {
            try await LocalPlace.run { [self] in
                var done = 0
                while done < data.count {
                    let put = data.withUnsafeBytes { pwrite(descriptor, $0.baseAddress! + done, data.count - done, off_t(offset) + off_t(done)) }
                    if put < 0 { if errno == EINTR { continue }; throw LocalPlace.error() }
                    done += put
                }
            }
        }

        func entry() async throws -> FileEntry {
            try await LocalPlace.run { [self] in
                var info = stat()
                try LocalPlace.check(fstat(descriptor, &info))
                return LocalPlace.entry(name, info)
            }
        }

        func finish() async throws { try await LocalPlace.run { [self] in try LocalPlace.check(fsync(descriptor)) } }
        func close() async {}
    }
}
