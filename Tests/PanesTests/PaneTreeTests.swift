import CoreGraphics
import Panes
import Testing

private let space = CGRect(x: 0, y: 0, width: 1001, height: 601)

@Suite struct PaneTrees {
    /// `a` on the left; `b` over `c` on the right.
    private func three() -> PaneTree<String> {
        var tree = PaneTree("a")
        tree.split("a", .across, with: "b")
        tree.split("b", .down, with: "c")
        return tree
    }

    @Test func splitting() {
        var tree = three()
        #expect(tree.ids == ["a", "b", "c"])
        let refusals = [tree.split("nobody", .down, with: "x"), tree.split("a", .down, with: "c")]
        #expect(refusals == [false, false] && tree == three())
        let (panes, dividers) = tree.layout(in: space, gap: 1)
        #expect(panes.map(\.frame) == [CGRect(x: 0, y: 0, width: 500, height: 601), CGRect(x: 501, y: 0, width: 500, height: 300), CGRect(x: 501, y: 301, width: 500, height: 300)])
        #expect(dividers.map(\.frame) == [CGRect(x: 500, y: 0, width: 1, height: 601), CGRect(x: 501, y: 300, width: 500, height: 1)])
    }

    @Test func removingGivesTheSpaceBack() {
        var tree = three()
        let afterB = tree.remove("b")
        #expect(afterB == "c" && tree.ids == ["a", "c"])
        #expect(tree.layout(in: space).panes[1].frame.height == 601)
        let afterC = tree.remove("c"), last = tree.remove("a")
        #expect(afterC == "a" && last == nil && tree.ids == ["a"] && tree == PaneTree("a"))
        #expect(tree.layout(in: space).panes.map(\.frame) == [space])
    }

    @Test func movingALine() throws {
        var tree = three()
        let inner = try #require(tree.layout(in: space, gap: 1).dividers.last)
        tree.move(inner, to: CGPoint(x: 0, y: 150))
        let frames = tree.layout(in: space, gap: 1).panes.map(\.frame)
        #expect(abs(frames[1].height - 150) <= 1 && frames[0].width == 500)
        // Never so far that a pane is gone.
        tree.move(inner, to: CGPoint(x: 0, y: -900))
        #expect(tree.layout(in: space, gap: 1).panes[1].frame.height == 60)
        tree.even(inner)
        #expect(tree == three())
    }

    @Test func goingToTheNextOne() {
        let tree = three()
        #expect(tree.neighbor(of: "a", .right) == "b" && tree.neighbor(of: "c", .left) == "a" && tree.neighbor(of: "c", .up) == "b" && tree.neighbor(of: "b", .down) == "c")
        #expect(tree.neighbor(of: "a", .left) == nil && tree.neighbor(of: "a", .down) == nil && tree.neighbor(of: "b", .up) == nil)
        #expect(tree.next(after: "c") == "a" && tree.next(after: "a", by: -1) == "c" && tree.next(after: "x") == nil)
    }

    @Test func theLongestCommonEdgeWins() throws {
        var tree = three()
        let inner = try #require(tree.layout(in: space).dividers.last)
        tree.move(inner, to: CGPoint(x: 0, y: 100))
        #expect(tree.neighbor(of: "a", .right) == "c")
    }

    @Test func aSpaceThatIsTooSmall() {
        let places = three().layout(in: CGRect(x: 0, y: 0, width: 0, height: 0), gap: 1).panes
        #expect(places.count == 3 && places.allSatisfy { $0.frame.width >= 0 && $0.frame.height >= 0 })
    }
}
