import CoreGraphics

/// How the panes of a tab share its space: each split divides one place into two.
public struct PaneTree<ID: Hashable & Sendable>: Equatable, Sendable {
    public enum Axis: Sendable { case across, down }
    public enum Direction: Sendable { case left, right, up, down }

    private indirect enum Node: Equatable, Sendable {
        case pane(ID)
        /// The share of the first one, left or on top.
        case split(Axis, Double, Node, Node)
    }

    public struct Place: Identifiable, Equatable, Sendable {
        public let id: ID
        public let frame: CGRect
    }

    /// The line between two places.
    public struct Divider: Identifiable, Equatable, Sendable {
        /// The way to it from the top: `0` is the first half and `1` the second.
        public let id: String
        public let axis: Axis
        public let frame: CGRect
        /// What the two share.
        public let area: CGRect
    }

    private var root: Node
    /// No pane gets smaller than this part of what it shares.
    public static var smallest: Double { 0.1 }

    public init(_ id: ID) { root = .pane(id) }

    /// From left to right and from top to bottom.
    public var ids: [ID] { Self.ids(root) }

    private static func ids(_ node: Node) -> [ID] {
        switch node {
        case .pane(let id): [id]
        case .split(_, _, let first, let second): ids(first) + ids(second)
        }
    }

    // MARK: Changing

    /// Puts `new` to the right of `id` or below it, each with half of the space.
    @discardableResult public mutating func split(_ id: ID, _ axis: Axis, with new: ID) -> Bool {
        let all = ids
        guard all.contains(id), !all.contains(new) else { return false }
        func change(_ node: Node) -> Node {
            switch node {
            case .pane(id): .split(axis, 0.5, node, .pane(new))
            case .pane: node
            case .split(let axis, let share, let first, let second): .split(axis, share, change(first), change(second))
            }
        }
        root = change(root)
        return true
    }

    /// Returns the pane that is now in its place. `nil` if it was the last one, which stays.
    public mutating func remove(_ id: ID) -> ID? {
        var next: ID?
        func change(_ node: Node) -> Node {
            guard case .split(let axis, let share, let first, let second) = node else { return node }
            if first == .pane(id) { next = Self.ids(second).first; return second }
            if second == .pane(id) { next = Self.ids(first).last; return first }
            return .split(axis, share, change(first), change(second))
        }
        root = change(root)
        return next
    }

    /// Moves a line to a point of the space that `layout` was asked for.
    public mutating func move(_ divider: Divider, to point: CGPoint) {
        let area = divider.area
        let share = divider.axis == .across ? (point.x - area.minX) / max(area.width, 1) : (point.y - area.minY) / max(area.height, 1)
        set(divider, Double(share))
    }

    public mutating func even(_ divider: Divider) { set(divider, 0.5) }

    private mutating func set(_ divider: Divider, _ share: Double) {
        func change(_ node: Node, _ way: Substring) -> Node {
            guard case .split(let axis, let old, let first, let second) = node else { return node }
            switch way.first {
            case nil: return .split(axis, min(max(share, Self.smallest), 1 - Self.smallest), first, second)
            case "0": return .split(axis, old, change(first, way.dropFirst()), second)
            default: return .split(axis, old, first, change(second, way.dropFirst()))
            }
        }
        root = change(root, divider.id[...])
    }

    // MARK: Looking

    /// Where everything goes. `gap` is the width of the lines.
    public func layout(in space: CGRect, gap: CGFloat = 0) -> (panes: [Place], dividers: [Divider]) {
        var panes: [Place] = [], dividers: [Divider] = []
        func add(_ node: Node, _ area: CGRect, _ way: String) {
            switch node {
            case .pane(let id): panes.append(Place(id: id, frame: area))
            case .split(let axis, let share, let first, let second):
                let length = axis == .across ? area.width : area.height
                // Whole points, so text stays sharp.
                let before = min(max(((length - gap) * share).rounded(), 0), max(length - gap, 0))
                let edge: CGRectEdge = axis == .across ? .minXEdge : .minYEdge
                let (one, rest) = area.divided(atDistance: before, from: edge), (line, two) = rest.divided(atDistance: gap, from: edge)
                dividers.append(Divider(id: way, axis: axis, frame: line, area: area))
                add(first, one, way + "0")
                add(second, two, way + "1")
            }
        }
        add(root, space, "")
        return (panes, dividers)
    }

    /// The closest pane on that side, and of those the one with the longest common edge.
    public func neighbor(of id: ID, _ direction: Direction) -> ID? {
        let places = layout(in: CGRect(x: 0, y: 0, width: 10_000, height: 10_000)).panes
        guard let own = places.first(where: { $0.id == id })?.frame else { return nil }
        func distance(_ other: CGRect) -> CGFloat {
            switch direction {
            case .left: own.minX - other.maxX
            case .right: other.minX - own.maxX
            case .up: own.minY - other.maxY
            case .down: other.minY - own.maxY
            }
        }
        func common(_ other: CGRect) -> CGFloat {
            switch direction {
            case .left, .right: min(own.maxY, other.maxY) - max(own.minY, other.minY)
            case .up, .down: min(own.maxX, other.maxX) - max(own.minX, other.minX)
            }
        }
        return places.filter { $0.id != id && distance($0.frame) >= 0 && common($0.frame) > 0 }
            .min { (distance($0.frame), -common($0.frame)) < (distance($1.frame), -common($1.frame)) }?.id
    }

    /// Goes around at the end.
    public func next(after id: ID, by step: Int = 1) -> ID? {
        let all = ids
        guard let index = all.firstIndex(of: id) else { return nil }
        return all[((index + step) % all.count + all.count) % all.count]
    }
}
