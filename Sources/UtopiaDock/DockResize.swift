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

// MARK: - Lines and stretches

/// A line that can be dragged: the boundary between `children[index]` and
/// `children[index + 1]` of a split.
public struct DockLine: Equatable {
    public var splitID: String
    public var index: Int

    public init(splitID: String, index: Int) {
        self.splitID = splitID
        self.index = index
    }
}

/// The part of a line between two neighbouring crossings, or between a
/// crossing and the end of the line. A line without crossings is one stretch.
public struct DockStretch: Equatable {
    public var line: DockLine
    /// Where the stretch starts and ends along its line, in the dock's
    /// coordinates: y for a line in a row, x for a line in a column.
    public var from: Double
    public var to: Double
    /// Which stretch of the line this is, counted from its start; nil when
    /// the stretch is the whole line.
    public var band: Int?

    public init(line: DockLine, from: Double, to: Double, band: Int?) {
        self.line = line
        self.from = from
        self.to = to
        self.band = band
    }
}

extension DockLayout {
    /// Boundaries on the two sides of a line that are no further apart than
    /// this, in points, are a crossing. Sizes are whole points, so two
    /// boundaries meant to be level can still be a point apart.
    public static let crossingTolerance: Double = 1

    /// The split a line belongs to, and its children either side of the line.
    private func sides(of line: DockLine) -> (split: DockNode, before: DockNode, after: DockNode)? {
        guard let split = node(id: line.splitID), split.isSplit,
              line.index >= 0, line.index + 1 < split.children.count else { return nil }
        return (split, split.children[line.index], split.children[line.index + 1])
    }

    /// One stretch of a line, with the children of each side that lie along it.
    private struct Band {
        var before: Range<Int>
        var after: Range<Int>
        var from: Double
        var to: Double
    }

    /// The stretches of a line, in order. A crossing is where a boundary
    /// between the children of one side is level with one between the children
    /// of the other. Only the two sides' own children count: a line that stops
    /// deeper inside is not a crossing, because moving a stretch there could
    /// make an arrangement that rows and columns cannot hold.
    private func bands(of line: DockLine, frames: [String: CGRect]) -> [Band]? {
        guard let (split, before, after) = sides(of: line), let whole = frames[split.id] else { return nil }
        // A line in a column runs across it, so it is measured along x.
        func start(_ r: CGRect) -> Double { Double(split.vertical ? r.minX : r.minY) }
        func end(_ r: CGRect) -> Double { Double(split.vertical ? r.maxX : r.maxY) }
        func boundaries(_ side: DockNode) -> [Double] {
            guard side.isSplit, side.vertical != split.vertical else { return [] }
            return side.children.dropLast().map { frames[$0.id].map(end) ?? .infinity }
        }
        let first = boundaries(before), second = boundaries(after)
        var out: [Band] = []
        var from = start(whole)
        var firstStart = 0, secondStart = 0
        var j = 0
        for (i, boundary) in first.enumerated() {
            while j < second.count, second[j] < boundary - DockLayout.crossingTolerance { j += 1 }
            guard j < second.count, abs(second[j] - boundary) <= DockLayout.crossingTolerance else { continue }
            out.append(Band(before: firstStart..<(i + 1), after: secondStart..<(j + 1), from: from, to: boundary))
            firstStart = i + 1
            secondStart = j + 1
            from = boundary + DockLayout.gap
            j += 1
        }
        out.append(Band(before: firstStart..<before.children.count, after: secondStart..<after.children.count,
                        from: from, to: end(whole)))
        return out
    }

    /// The stretch of a line that a drag at `point` would move by itself.
    /// Nil when there is no such line. Changes nothing.
    public func stretch(of line: DockLine, at point: CGPoint, in size: CGSize) -> DockStretch? {
        guard let (split, _, _) = sides(of: line), let bands = bands(of: line, frames: frames(in: size)) else { return nil }
        guard bands.count > 1 else {
            return DockStretch(line: line, from: bands[0].from, to: bands[0].to, band: nil)
        }
        let along = Double(split.vertical ? point.x : point.y)
        let index = bands.firstIndex { along <= $0.to } ?? bands.count - 1
        return DockStretch(line: line, from: bands[index].from, to: bands[index].to, band: index)
    }

    /// Makes a stretch a line of its own and returns that line. The panes
    /// either side of the stretch's line are regrouped into bands, one for
    /// each stretch, so that every stretch lies between two panes of its own
    /// band. No pane moves. A stretch that is a whole line is left as it is.
    @discardableResult
    public func isolate(_ stretch: DockStretch, in size: CGSize) -> DockLine {
        let old = frames(in: size)
        guard let index = stretch.band, let (split, before, after) = sides(of: stretch.line),
              let bands = bands(of: stretch.line, frames: old), bands.indices.contains(index), bands.count > 1 else {
            return stretch.line
        }
        var fresh: Set<String> = []
        func part(_ side: DockNode, _ range: Range<Int>) -> DockNode {
            if range.count == 1 { return side.children[range.lowerBound] }
            let several = DockNode(split: Array(side.children[range]), vertical: side.vertical, fractions: Array(side.fractions[range]))
            fresh.insert(several.id)
            return several
        }
        var bandNodes: [DockNode] = []
        var right: DockNode?
        for (i, band) in bands.enumerated() {
            let first = part(before, band.before), second = part(after, band.after)
            // Tidying merges a part that lies the same way into its band, so
            // the pane just after the stretch is then that part's first child.
            if i == index { right = second.isSplit && second.vertical == split.vertical ? second.children.first : second }
            let node = DockNode(split: [first, second], vertical: split.vertical, fractions: [0.5, 0.5])
            fresh.insert(node.id)
            bandNodes.append(node)
        }
        let even = Array(repeating: 1 / Double(bandNodes.count), count: bandNodes.count)
        let holder = DockNode(split: bandNodes, vertical: !split.vertical, fractions: even)
        fresh.insert(holder.id)
        let at = stretch.line.index
        let share = split.fractions[at] + split.fractions[at + 1]
        split.children.replaceSubrange(at...(at + 1), with: [holder])
        split.fractions.replaceSubrange(at...(at + 1), with: [share])
        holder.parent = split
        tidy()

        // Tidying shares out fractions without regard to the points the lines
        // themselves take up, so every split that is new, and the one that
        // holds them, gets its fractions from where its panes were.
        func extent(_ node: DockNode) -> CGRect? {
            guard node.isSplit else { return old[node.id] }
            return node.children.compactMap(extent).reduce(nil) { $0?.union($1) ?? $1 }
        }
        func fit(_ node: DockNode) {
            guard node.isSplit else { return }
            node.fractions = DockLayout.fractions(sizes: node.children.map { child in
                extent(child).map { Double(node.vertical ? $0.height : $0.width) } ?? 0
            })
            for child in node.children where fresh.contains(child.id) { fit(child) }
        }
        if let top = node(id: split.id) ?? bandNodes[0].parent { fit(top) }

        guard let right, let own = right.parent, let place = own.children.firstIndex(where: { $0 === right }), place > 0 else {
            return stretch.line
        }
        return DockLine(splitID: own.id, index: place - 1)
    }
}
