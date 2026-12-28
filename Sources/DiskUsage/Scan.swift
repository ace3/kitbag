import Foundation

/// Adds up what every folder below a path takes on the disk. Only reads names and sizes, never contents.
///
/// - The size is the space taken, not the length: a sparse disk image counts with what it really uses.
/// - A file with several names (hard links) counts once.
/// - Other disks below the path are left out.
/// - Files and folders that are only in iCloud are not downloaded.
public final class Scan: @unchecked Sendable {
    public struct Progress: Sendable, Equatable {
        public var items = 0
        public var size: Int64 = 0
        /// Where it is looking at the moment.
        public var path = ""
        public init() {}
    }

    public enum Failure: Error, Equatable { case notAFolder, notAllowed }

    /// Smaller files are only counted.
    public static let smallest: Int64 = 64 * 1024

    private let root: String
    /// What the disk says is used, for a whole disk.
    private let used: Int64?
    private let lock = NSCondition()
    // All below are guarded by the lock.
    private var waiting: [(Folder, String)] = []
    private var busy = 0
    private var isCancelled = false
    private var isOver = false
    private var now = Progress()
    /// Files with several names that were counted already.
    private var linked: Set<UInt64> = []

    public init(_ root: String, used: Int64? = nil) { (self.root, self.used) = (root, used) }

    public var progress: Progress { lock.withLock { now } }

    public func cancel() {
        lock.withLock {
            isCancelled = true
            lock.broadcast()
        }
    }

    /// Everything below the root. `nil` when it was cancelled.
    public func run(name: String) async throws -> Folder? {
        let top = Folder(name, in: nil)
        var info = stat()
        guard stat(root, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Failure.notAFolder }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Folder?, any Error>) in
                waiting = [(top, root)]
                for _ in 0..<min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 8) {
                    let thread = Thread { [self] in work(top, done) }
                    // Adding up goes as deep as the folders do.
                    thread.stackSize = 8 << 20
                    thread.qualityOfService = .userInitiated
                    thread.start()
                }
            }
        } onCancel: { cancel() }
    }

    private func work(_ top: Folder, _ done: CheckedContinuation<Folder?, any Error>) {
        // For this thread only: macOS then reports what is only online instead of fetching it.
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 256 * 1024, alignment: 8)
        defer { buffer.deallocate() }
        while true {
            lock.lock()
            while waiting.isEmpty, busy > 0, !isCancelled { lock.wait() }
            guard !isCancelled, let (folder, path) = waiting.popLast() else {
                // The last one out finishes the job.
                let isLast = busy == 0 && !isOver, isCancelled = isCancelled
                if isLast { isOver = true }
                lock.broadcast()
                lock.unlock()
                if isLast { finish(top, isCancelled, done) }
                return
            }
            busy += 1
            now.path = path
            lock.unlock()

            let found = read(folder, path, buffer)

            lock.lock()
            busy -= 1
            now += found
            waiting += folder.folders.lazy.filter { !$0.isOnlineOnly }.map { ($0, path == "/" ? "/\($0.name)" : "\(path)/\($0.name)") }
            lock.broadcast()
            lock.unlock()
        }
    }

    private func finish(_ top: Folder, _ isCancelled: Bool, _ done: CheckedContinuation<Folder?, any Error>) {
        if isCancelled { return done.resume(returning: nil) }
        if top.isUnreadable { return done.resume(throwing: Failure.notAllowed) }
        top.addUp()
        if let used, used > top.total.size {
            top.hidden = used - top.total.size
            top.total.size = used
        }
        done.resume(returning: top)
    }

    /// Whether this is the first of the names of a file.
    private func isFirst(_ file: UInt64) -> Bool { lock.withLock { linked.insert(file).inserted } }

    /// One folder, without those in it.
    private func read(_ folder: Folder, _ path: String, _ buffer: UnsafeMutableRawBufferPointer) -> Folder.Count {
        var count = Folder.Count()
        // Never through a link, which could lead out of the folder. The first one may be one that the user chose.
        let handle = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (folder.parent == nil ? 0 : O_NOFOLLOW))
        guard handle >= 0 else { folder.isUnreadable = true; return count }
        defer { close(handle) }
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(bitPattern: ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_FLAGS | ATTR_CMN_FILEID | ATTR_CMN_ERROR) | attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        wanted.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        wanted.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
        while true {
            let entries = getattrlistbulk(handle, &wanted, buffer.baseAddress!, buffer.count, 0)
            guard entries > 0 else {
                if entries < 0 { folder.isUnreadable = true }
                return count
            }
            var entry = UnsafeRawPointer(buffer.baseAddress!)
            for _ in 0..<entries {
                defer { entry += Int(entry.loadUnaligned(as: UInt32.self)) }
                guard let found = Entry(entry) else { continue }
                count.items += 1
                if found.isFolder {
                    // Another disk, or a place where one appears when it is opened.
                    guard found.mountStatus == 0 else { count.items -= 1; continue }
                    let child = Folder(found.name, in: folder)
                    child.isOnlineOnly = found.flags & UInt32(SF_DATALESS) != 0
                    folder.folders.append(child)
                    continue
                }
                let size = found.links > 1 && !isFirst(found.id) ? 0 : found.size
                count.size += size
                if size >= Self.smallest { folder.files.append(.init(name: found.name, size: size)) } else { folder.small += .init(items: 1, size: size) }
            }
        }
    }

    /// One entry as `getattrlistbulk` packs it: a length, the attributes that follow, and then those, in the order of their bits.
    private struct Entry {
        var name = ""
        var isFolder = false
        var flags: UInt32 = 0
        var id: UInt64 = 0
        var mountStatus: UInt32 = 0
        var links: UInt32 = 1
        var size: Int64 = 0

        init?(_ start: UnsafeRawPointer) {
            var at = start + 4
            func next<T: BitwiseCopyable>(_ type: T.Type) -> T {
                defer { at += MemoryLayout<T>.size }
                return at.loadUnaligned(as: type)
            }
            let given = next(attribute_set_t.self)
            func has(_ bit: some BinaryInteger, _ group: attrgroup_t) -> Bool { group & attrgroup_t(truncatingIfNeeded: bit) != 0 }
            if has(ATTR_CMN_ERROR, given.commonattr), next(UInt32.self) != 0 { return nil }
            guard has(ATTR_CMN_NAME, given.commonattr) else { return nil }
            let place = at, reference = next(attrreference_t.self)
            name = String(cString: (place + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
            if has(ATTR_CMN_OBJTYPE, given.commonattr) { isFolder = next(fsobj_type_t.self) == VDIR.rawValue }
            if has(ATTR_CMN_FLAGS, given.commonattr) { flags = next(UInt32.self) }
            if has(ATTR_CMN_FILEID, given.commonattr) { id = next(UInt64.self) }
            if has(ATTR_DIR_MOUNTSTATUS, given.dirattr) { mountStatus = next(UInt32.self) }
            if has(ATTR_FILE_LINKCOUNT, given.fileattr) { links = next(UInt32.self) }
            if has(ATTR_FILE_ALLOCSIZE, given.fileattr) { size = max(next(Int64.self), 0) }
        }
    }
}

private func += (a: inout Scan.Progress, b: Folder.Count) { a.items += b.items; a.size += b.size }
