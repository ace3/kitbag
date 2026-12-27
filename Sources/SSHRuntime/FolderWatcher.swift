import CoreServices
import Foundation

/// Calls back when something directly inside one of the folders changes.
public final class FolderWatcher {
    private final class Context {
        let folders: Set<String>
        let onChange: @Sendable () -> Void
        init(_ folders: Set<String>, _ onChange: @escaping @Sendable () -> Void) {
            self.folders = folders
            self.onChange = onChange
        }
    }

    private var stream: FSEventStreamRef?

    public init(_ folders: Set<String>, onChange: @escaping @Sendable () -> Void) {
        // Events name the real path.
        let real = Set(folders.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }.map { $0.hasPrefix("/private/") ? $0 : (realpath($0, nil).map { p in defer { free(p) }; return String(cString: p) } ?? $0) })
        let box = Context(real, onChange)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(box).toOpaque(), retain: nil,
            release: { $0.map { Unmanaged<Context>.fromOpaque($0).release() } }, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        stream = FSEventStreamCreate(nil, { _, info, _, paths, _, _ in
            guard let info else { return }
            let context = Unmanaged<Context>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            if paths.contains(where: { context.folders.contains($0) || context.folders.contains(($0 as NSString).deletingLastPathComponent) }) { context.onChange() }
        }, &context, Array(real) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, FSEventStreamCreateFlags(flags))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .global(qos: .utility))
            FSEventStreamStart(stream)
        }
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
