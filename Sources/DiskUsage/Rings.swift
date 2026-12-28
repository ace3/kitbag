import Foundation

/// A folder as rings: each one holds what is in the ring inside it.
public struct Rings {
    public struct Segment: Identifiable {
        public let id: Int
        /// 0 is the innermost ring.
        public let level: Int
        /// Parts of the full circle, clockwise from the top.
        public let start: Double
        public let end: Double
        /// The folder it is in.
        public let parent: Folder
        /// `nil` for everything that is too thin to draw on its own.
        public let item: Folder.Item?
        public let size: Int64
        /// Which item of the shown folder it belongs to, for its color. The largest is 0.
        public let branch: Int?
    }

    public let segments: [Segment]
    public let levels: Int

    /// `thinnest` is a part of the full circle.
    public init(_ folder: Folder?, levels: Int = 5, thinnest: Double = 0.004) {
        self.levels = levels
        var result: [Segment] = []
        func add(_ folder: Folder, _ level: Int, _ start: Double, _ end: Double, _ branch: Int?) {
            guard level < levels, folder.total.size > 0, end - start >= thinnest else { return }
            var at = start
            let scale = (end - start) / Double(folder.total.size)
            for (index, item) in folder.items.enumerated() {
                let width = Double(item.size) * scale
                guard width >= thinnest else { break }
                let own = branch ?? index
                result.append(Segment(id: result.count, level: level, start: at, end: at + width, parent: folder, item: item, size: item.size, branch: own))
                if let child = item.folder { add(child, level + 1, at, at + width, own) }
                at += width
            }
            if end - at > thinnest / 4 {
                result.append(Segment(id: result.count, level: level, start: at, end: end, parent: folder, item: nil, size: Int64(((end - at) / scale).rounded()), branch: nil))
            }
        }
        if let folder { add(folder, 0, 0, 1, nil) }
        segments = result
    }

    /// What is at a place, given as a part of the circle and a ring.
    public func segment(at angle: Double, level: Int) -> Segment? { segments.first { $0.level == level && $0.start <= angle && angle < $0.end } }
}
