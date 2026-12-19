import CoreGraphics
import Foundation

// The sizes of panes in points, and resizing one pane at a time: finding the
// stretch of a line a drag would move, making that stretch a line of its own,
// and moving a line while the panes beyond it keep their size.

extension DockLayout {
    /// The width of the line between two panes, in points.
    public static let gap: Double = 1

    /// The lengths a split of `length` gives its children, in order. This is
    /// the one place it is worked out, for drawing and for deciding alike:
    /// every child but the last gets a whole number of points, and the last
    /// gets what is left.
    public static func sizes(length: Double, fractions: [Double]) -> [Double] {
        let count = fractions.count
        guard count > 0 else { return [] }
        let usable = max(0, length - gap * Double(count - 1))
        let total = fractions.reduce(0, +)
        var out: [Double] = []
        var position = 0.0
        for (i, fraction) in fractions.enumerated() {
            let share = total > 0 ? fraction / total : 1 / Double(count)
            let size = i == count - 1 ? max(0, length - position) : (usable * share).rounded()
            out.append(size)
            position += size + gap
        }
        return out
    }

    /// Fractions that give children exactly these sizes. A size of nothing
    /// still gets a sliver, because a saved fraction must be above zero.
    public static func fractions(sizes: [Double]) -> [Double] {
        let floored = sizes.map { max($0, 0.01) }
        let total = floored.reduce(0, +)
        return floored.map { $0 / total }
    }

    /// Where every node of the tree lies in a dock of this size, by node id,
    /// measured from the top left.
    public func frames(in size: CGSize) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        func place(_ node: DockNode, _ rect: CGRect) {
            out[node.id] = rect
            guard node.isSplit else { return }
            let length = Double(node.vertical ? rect.height : rect.width)
            var position = Double(node.vertical ? rect.minY : rect.minX)
            for (child, size) in zip(node.children, DockLayout.sizes(length: length, fractions: node.fractions)) {
                place(child, node.vertical
                    ? CGRect(x: rect.minX, y: position, width: rect.width, height: size)
                    : CGRect(x: position, y: rect.minY, width: size, height: rect.height))
                position += size + DockLayout.gap
            }
        }
        place(root, CGRect(origin: .zero, size: size))
        return out
    }

    /// Any node of the tree, a split or a group.
    public func node(id: String) -> DockNode? {
        func find(_ node: DockNode) -> DockNode? {
            if node.id == id { return node }
            for child in node.children {
                if let found = find(child) { return found }
            }
            return nil
        }
        return find(root)
    }
}
