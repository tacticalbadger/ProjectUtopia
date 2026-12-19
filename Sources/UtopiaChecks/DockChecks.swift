// Tests for UtopiaDock: the pane layout, and the rules for rearranging and
// resizing it. `swift run UtopiaChecks` runs them with the other checks.
import CoreGraphics
import Foundation
import UtopiaDock

/// The tree in words: `row(column(explorer, gitGraph), webview)`.
func shape(_ node: DockNode) -> String { node.outline }

/// Fractions in thousandths. Tidying divides fractions by their sum, so they
/// are not compared exactly.
func thousandths(_ fractions: [Double]) -> [Double] {
    fractions.map { ($0 * 1000).rounded() }
}

func pane(_ kind: PaneKind) -> DockNode { DockNode(group: [.tool(kind)]) }

/// The layout these rules were written for, as its owner uses it:
///
///     row [0.2, 0.54, 0.26]
///       column [0.5, 0.5]    explorer / gitGraph
///       column [0.7, 0.3]    row [0.5, 0.5] editor a | editor b
///                            row [0.5, 0.5] terminal | claude
///       webview
func ownerLayout(firstEditor: DockNode = DockNode(group: [.editor("a")], editorHome: true)) -> DockLayout {
    let left = DockNode(split: [pane(.explorer), pane(.gitGraph)], vertical: true, fractions: [0.5, 0.5])
    let editors = DockNode(split: [firstEditor, DockNode(group: [.editor("b")])], vertical: false, fractions: [0.5, 0.5])
    let lower = DockNode(split: [pane(.terminal), pane(.claude)], vertical: false, fractions: [0.5, 0.5])
    let middle = DockNode(split: [editors, lower], vertical: true, fractions: [0.7, 0.3])
    return DockLayout(root: DockNode(split: [left, middle, pane(.webview)], vertical: false, fractions: [0.2, 0.54, 0.26]))
}

/// The size of the dock the checks lay the layout out in.
let dockSize = CGSize(width: 1400, height: 848)

/// Where the group holding a pane lies, in a dock of `dockSize`.
func frame(_ kind: PaneKind, _ id: String? = nil, in layout: DockLayout, size: CGSize = dockSize) throws -> CGRect {
    let group = try unwrap(layout.groups.first { $0.tabs.contains { $0.kind == kind && (id == nil || $0.id == id) } })
    return try unwrap(layout.frames(in: size)[group.id])
}

/// Where every group lies, by its id.
func groupFrames(_ layout: DockLayout, size: CGSize = dockSize) -> [String: CGRect] {
    let all = layout.frames(in: size)
    return Dictionary(uniqueKeysWithValues: layout.groups.map { ($0.id, all[$0.id] ?? .zero) })
}

/// The most any edge of any group differs between two sets of frames.
func furthest(_ a: [String: CGRect], _ b: [String: CGRect]) -> Double {
    var most = a.count == b.count ? 0.0 : Double.infinity
    for (id, was) in a {
        guard let now = b[id] else { return .infinity }
        most = max(most, abs(was.minX - now.minX), abs(was.maxX - now.maxX), abs(was.minY - now.minY), abs(was.maxY - now.maxY))
    }
    return most
}

/// The line just before the group holding a pane: above it when `above` is
/// true, to its left otherwise. It may belong to a split further up.
func line(above: Bool, _ kind: PaneKind, _ id: String? = nil, in layout: DockLayout) throws -> DockLine {
    var node = try unwrap(layout.groups.first { $0.tabs.contains { $0.kind == kind && (id == nil || $0.id == id) } })
    while let parent = node.parent {
        if parent.vertical == above, let i = parent.children.firstIndex(where: { $0 === node }), i > 0 {
            return DockLine(splitID: parent.id, index: i - 1)
        }
        node = parent
    }
    throw Failed(description: "no line \(above ? "above" : "left of") \(kind.rawValue)")
}

func dockChecks() {
    group("The pane layout")

    check("a new workspace starts with the standard layout") {
        let layout = DockLayout(root: DockLayout.standard(isRepo: true))
        try expectEqual(shape(layout.root), "row(explorer+search+sourceControl, column(gitGraph, terminal), claude)")
        try expectEqual(thousandths(layout.root.fractions), [200, 540, 260])
    }

    check("splitting a group along its row halves its share") {
        let layout = DockLayout(root: DockLayout.standard(isRepo: true))
        let side = try unwrap(layout.group(containing: .tool(.explorer)))
        layout.split(groupID: side.id, edge: .right, with: .tool(.search))
        try expectEqual(shape(layout.root), "row(explorer+sourceControl, search, column(gitGraph, terminal), claude)")
        try expectEqual(thousandths(layout.root.fractions), [100, 100, 540, 260])
    }

    check("a split lying the same way as its parent is merged into it") {
        let inner = DockNode(split: [pane(.search), pane(.problems)], vertical: false, fractions: [0.25, 0.75])
        let layout = DockLayout(root: DockNode(split: [pane(.explorer), inner], vertical: false, fractions: [0.6, 0.4]))
        try expectEqual(shape(layout.root), "row(explorer, search, problems)")
        try expectEqual(thousandths(layout.root.fractions), [600, 100, 300])
    }

    check("a layout is read back as it was saved") {
        let layout = ownerLayout()
        try expectEqual(shape(layout.root.copy()), shape(layout.root))
        try expectEqual(shape(layout.root), "row(column(explorer, gitGraph), column(row(editor:a, editor:b), row(terminal, claude)), webview)")
    }

    group("The sizes of panes")

    check("a split's sizes are whole points and fill its length") {
        try expectEqual(DockLayout.sizes(length: 1400, fractions: [0.2, 0.54, 0.26]), [280, 755, 363])
        try expectEqual(DockLayout.sizes(length: 848, fractions: [0.5, 0.5]), [424, 423])
        try expectEqual(DockLayout.sizes(length: 1, fractions: [0.5, 0.5, 0.5]), [0, 0, 0])
        try expectEqual(DockLayout.sizes(length: 100, fractions: []), [])
    }

    check("fractions made from sizes give those sizes back") {
        for sizes in [[280.0, 755, 363], [320, 337], [70, 1, 900], [0, 500]] {
            let length = sizes.reduce(0, +) + Double(sizes.count - 1)
            try expectEqual(DockLayout.sizes(length: length, fractions: DockLayout.fractions(sizes: sizes)), sizes)
        }
        try expect(DockLayout.fractions(sizes: [0, 0]).allSatisfy { $0 > 0 && $0.isFinite })
    }

    check("every pane has its place") {
        let layout = ownerLayout()
        try expectEqual(try frame(.explorer, in: layout), CGRect(x: 0, y: 0, width: 280, height: 424))
        try expectEqual(try frame(.gitGraph, in: layout), CGRect(x: 0, y: 425, width: 280, height: 423))
        try expectEqual(try frame(.editor, "a", in: layout), CGRect(x: 281, y: 0, width: 377, height: 593))
        try expectEqual(try frame(.editor, "b", in: layout), CGRect(x: 659, y: 0, width: 377, height: 593))
        try expectEqual(try frame(.terminal, in: layout), CGRect(x: 281, y: 594, width: 377, height: 254))
        try expectEqual(try frame(.claude, in: layout), CGRect(x: 659, y: 594, width: 377, height: 254))
        try expectEqual(try frame(.webview, in: layout), CGRect(x: 1037, y: 0, width: 363, height: 848))
    }

    check("a node is found by its id, whether a split or a group") {
        let layout = ownerLayout()
        let editors = try unwrap(layout.group(containing: .editor("a"))?.parent)
        try expect(layout.node(id: editors.id) === editors)
        try expect(layout.node(id: layout.root.id) === layout.root)
        try expect(layout.node(id: "no such node") == nil)
    }

    group("Stretches of a line")

    check("a line with no crossing is one stretch") {
        let layout = ownerLayout()
        let beside = try line(above: false, .editor, "a", in: layout)
        try expectEqual(layout.stretch(of: beside, at: CGPoint(x: 280, y: 100), in: dockSize),
                        DockStretch(line: beside, from: 0, to: 848, band: nil))
    }

    check("a crossing divides a line into stretches") {
        let layout = ownerLayout()
        let before = shape(layout.root)
        let under = try line(above: true, .terminal, in: layout)
        try expectEqual(layout.stretch(of: under, at: CGPoint(x: 400, y: 593), in: dockSize),
                        DockStretch(line: under, from: 281, to: 658, band: 0))
        try expectEqual(layout.stretch(of: under, at: CGPoint(x: 900, y: 593), in: dockSize),
                        DockStretch(line: under, from: 659, to: 1036, band: 1))
        try expectEqual(shape(layout.root), before)
    }

    check("there is no stretch of a line that is not there") {
        let layout = ownerLayout()
        try expectEqual(layout.stretch(of: DockLine(splitID: "no such split", index: 0), at: .zero, in: dockSize), nil)
        try expectEqual(layout.stretch(of: DockLine(splitID: layout.root.id, index: 2), at: .zero, in: dockSize), nil)
        try expectEqual(layout.stretch(of: DockLine(splitID: layout.root.id, index: -1), at: .zero, in: dockSize), nil)
    }

    check("making a stretch a line of its own moves no pane") {
        let layout = ownerLayout()
        let before = groupFrames(layout)
        let under = try line(above: true, .terminal, in: layout)
        let stretch = try unwrap(layout.stretch(of: under, at: CGPoint(x: 900, y: 593), in: dockSize))
        let own = layout.isolate(stretch, in: dockSize)
        try expectEqual(shape(layout.root), "row(column(explorer, gitGraph), column(editor:a, terminal), column(editor:b, claude), webview)")
        try expectEqual(furthest(before, groupFrames(layout)), 0)
        let split = try unwrap(layout.node(id: own.splitID))
        try expectEqual(shape(split), "column(editor:b, claude)")
        try expectEqual(own.index, 0)
    }

    check("a whole line is left as it is") {
        let layout = ownerLayout()
        let before = shape(layout.root)
        let beside = try line(above: false, .editor, "a", in: layout)
        let stretch = try unwrap(layout.stretch(of: beside, at: CGPoint(x: 280, y: 100), in: dockSize))
        try expectEqual(layout.isolate(stretch, in: dockSize), beside)
        try expectEqual(shape(layout.root), before)
    }

    check("boundaries a point apart are a crossing, two points apart are not") {
        let layout = ownerLayout()
        let under = try line(above: true, .terminal, in: layout)
        let lower = try unwrap(layout.group(containing: .tool(.terminal))?.parent)
        lower.fractions = DockLayout.fractions(sizes: [378, 376])
        let before = groupFrames(layout)
        let stretch = try unwrap(layout.stretch(of: under, at: CGPoint(x: 900, y: 593), in: dockSize))
        try expectEqual(stretch.band, 1)
        layout.isolate(stretch, in: dockSize)
        try expectEqual(shape(layout.root), "row(column(explorer, gitGraph), column(editor:a, terminal), column(editor:b, claude), webview)")
        try expect(furthest(before, groupFrames(layout)) <= 1, "a pane moved by \(furthest(before, groupFrames(layout)))")

        let apart = ownerLayout()
        let line = try line(above: true, .terminal, in: apart)
        try unwrap(apart.group(containing: .tool(.terminal))?.parent).fractions = DockLayout.fractions(sizes: [379, 375])
        try expectEqual(apart.stretch(of: line, at: CGPoint(x: 900, y: 593), in: dockSize)?.band, nil)
    }

    check("two crossings each a point out of true move no pane more than a point") {
        let left = DockNode(split: [pane(.explorer), pane(.search), pane(.gitGraph)], vertical: true,
                            fractions: DockLayout.fractions(sizes: [151, 148, 547]))
        let right = DockNode(split: [pane(.terminal), pane(.claude), pane(.output)], vertical: true,
                             fractions: DockLayout.fractions(sizes: [150, 150, 546]))
        let layout = DockLayout(root: DockNode(split: [left, right], vertical: false, fractions: [0.5, 0.5]))
        let before = groupFrames(layout)
        let between = DockLine(splitID: layout.root.id, index: 0)
        let lowest = try unwrap(layout.stretch(of: between, at: CGPoint(x: 699, y: 700), in: dockSize))
        try expectEqual(lowest, DockStretch(line: between, from: 301, to: 848, band: 2))
        layout.isolate(lowest, in: dockSize)
        try expectEqual(shape(layout.root), "column(row(explorer, terminal), row(search, claude), row(gitGraph, output))")
        let after = groupFrames(layout)
        try expect(furthest(before, after) <= 1, "a pane moved by \(furthest(before, after))")
        // The side the stretches are measured from does not move at all.
        for kind in [PaneKind.explorer, .search, .gitGraph] {
            let id = try unwrap(layout.group(containing: .tool(kind))).id
            try expectEqual(after[id], before[id])
        }
    }

    check("a line that stops deeper inside is not a crossing") {
        // row(column(g1, row(x, column(y1, y2))), column(r1, r2)), with the
        // line between r1 and r2 level with the one between y1 and y2.
        let ys = DockNode(split: [pane(.search), pane(.problems)], vertical: true, fractions: [0.5, 0.5])
        let inner = DockNode(split: [pane(.output), ys], vertical: false, fractions: [0.5, 0.5])
        let left = DockNode(split: [pane(.explorer), inner], vertical: true, fractions: [0.3, 0.7])
        let right = DockNode(split: [pane(.terminal), pane(.claude)], vertical: true, fractions: DockLayout.fractions(sizes: [551, 296]))
        let layout = DockLayout(root: DockNode(split: [left, right], vertical: false, fractions: [0.5, 0.5]))
        try expectEqual(try frame(.search, in: layout).maxY, 551)
        try expectEqual(try frame(.terminal, in: layout).maxY, 551)
        let between = DockLine(splitID: layout.root.id, index: 0)
        try expectEqual(layout.stretch(of: between, at: CGPoint(x: 699, y: 700), in: dockSize)?.band, nil)
    }

    check("three panes against two: a band keeps the line between its own") {
        let left = DockNode(split: [pane(.explorer), pane(.search), pane(.gitGraph)], vertical: true, fractions: [0.25, 0.25, 0.5])
        let right = DockNode(split: [pane(.terminal), pane(.claude)], vertical: true, fractions: DockLayout.fractions(sizes: [425, 422]))
        let layout = DockLayout(root: DockNode(split: [left, right], vertical: false, fractions: [0.5, 0.5]))
        let before = groupFrames(layout)
        let between = DockLine(splitID: layout.root.id, index: 0)
        let upper = try unwrap(layout.stretch(of: between, at: CGPoint(x: 699, y: 100), in: dockSize))
        try expectEqual(upper, DockStretch(line: between, from: 0, to: 425, band: 0))
        let lower = try unwrap(layout.stretch(of: between, at: CGPoint(x: 699, y: 700), in: dockSize))
        try expectEqual(lower, DockStretch(line: between, from: 426, to: 848, band: 1))
        let own = layout.isolate(lower, in: dockSize)
        try expectEqual(shape(layout.root), "column(row(column(explorer, search), terminal), row(gitGraph, claude))")
        try expectEqual(furthest(before, groupFrames(layout)), 0)
        try expectEqual(shape(try unwrap(layout.node(id: own.splitID))), "row(gitGraph, claude)")
        try expectEqual(own.index, 0)
    }

    check("an empty group for files counts as a pane") {
        let layout = ownerLayout(firstEditor: DockNode(group: [], editorHome: true))
        let before = groupFrames(layout)
        let under = try line(above: true, .terminal, in: layout)
        let stretch = try unwrap(layout.stretch(of: under, at: CGPoint(x: 400, y: 593), in: dockSize))
        try expectEqual(stretch, DockStretch(line: under, from: 281, to: 658, band: 0))
        let own = layout.isolate(stretch, in: dockSize)
        try expectEqual(shape(layout.root), "row(column(explorer, gitGraph), column(empty, terminal), column(editor:b, claude), webview)")
        try expectEqual(furthest(before, groupFrames(layout)), 0)
        try expectEqual(shape(try unwrap(layout.node(id: own.splitID))), "column(empty, terminal)")
    }

    check("a stretch between rows that hold rows: the parts join their band") {
        // Level lines either side of the line beside the Explorer.
        let layout = ownerLayout()
        try unwrap(layout.group(containing: .tool(.explorer))?.parent).fractions = DockLayout.fractions(sizes: [593, 254])
        let before = groupFrames(layout)
        let beside = try line(above: false, .editor, "a", in: layout)
        let stretch = try unwrap(layout.stretch(of: beside, at: CGPoint(x: 280, y: 100), in: dockSize))
        try expectEqual(stretch, DockStretch(line: beside, from: 0, to: 593, band: 0))
        let own = layout.isolate(stretch, in: dockSize)
        try expectEqual(shape(layout.root), "row(column(row(explorer, editor:a, editor:b), row(gitGraph, terminal, claude)), webview)")
        try expectEqual(furthest(before, groupFrames(layout)), 0)
        try expectEqual(shape(try unwrap(layout.node(id: own.splitID))), "row(explorer, editor:a, editor:b)")
        try expectEqual(own.index, 0)
    }

    group("Moving a line")

    check("only the panes at the line change") {
        let layout = ownerLayout()
        let before = ownerLayout()
        let beside = try line(above: false, .editor, "a", in: layout)
        try expectEqual(layout.position(of: beside, in: dockSize), 280)
        layout.move(beside, to: 320, in: dockSize)
        try expectEqual(try frame(.explorer, in: layout), CGRect(x: 0, y: 0, width: 320, height: 424))
        try expectEqual(try frame(.gitGraph, in: layout), CGRect(x: 0, y: 425, width: 320, height: 423))
        try expectEqual(try frame(.editor, "a", in: layout), CGRect(x: 321, y: 0, width: 337, height: 593))
        try expectEqual(try frame(.terminal, in: layout), CGRect(x: 321, y: 594, width: 337, height: 254))
        for (kind, id) in [(PaneKind.editor, "b" as String?), (.claude, nil), (.webview, nil)] {
            try expectEqual(try frame(kind, id, in: layout), try frame(kind, id, in: before))
        }
    }

    check("the line stops when a pane at it is at its smallest") {
        let layout = ownerLayout()
        let beside = try line(above: false, .editor, "a", in: layout)
        try expectEqual(layout.limits(of: beside, in: dockSize), 70...587)
        try expectEqual(layout.settle(beside, at: 10, in: dockSize), 70)
        try expectEqual(layout.settle(beside, at: 900, in: dockSize), 587)
        try expectEqual(layout.settle(beside, at: 300.4, in: dockSize), 300)
    }

    check("a pane already too small is not made smaller") {
        let narrow = CGSize(width: 300, height: 848)
        let layout = ownerLayout()
        let beside = try line(above: false, .editor, "a", in: layout)
        try expectEqual(try frame(.explorer, in: layout, size: narrow).width, 60)
        try expectEqual(try frame(.editor, "a", in: layout, size: narrow).width, 80)
        try expectEqual(layout.limits(of: beside, in: narrow), 60...70)
        layout.move(beside, to: try unwrap(layout.settle(beside, at: 200, in: narrow)), in: narrow)
        try expectEqual(try frame(.editor, "a", in: layout, size: narrow).width, 70)
        func fractions(_ node: DockNode) -> [Double] { node.fractions + node.children.flatMap(fractions) }
        try expect(fractions(layout.root).allSatisfy { $0 > 0 && $0.isFinite }, "\(fractions(layout.root))")
    }

    check("a line snaps level with the line across") {
        let layout = ownerLayout()
        let under = try line(above: true, .gitGraph, in: layout)
        try expectEqual(layout.position(of: under, in: dockSize), 424)
        try expectEqual(layout.snaps(for: under, in: dockSize), [593])
        try expectEqual(layout.settle(under, at: 589, in: dockSize), 593)
        try expectEqual(layout.settle(under, at: 599, in: dockSize), 593)
        try expectEqual(layout.settle(under, at: 586, in: dockSize), 586)
    }

    check("level lines make a crossing, and each stretch then moves alone") {
        let layout = ownerLayout()
        layout.move(try line(above: true, .gitGraph, in: layout), to: 593, in: dockSize)
        try expectEqual(try frame(.gitGraph, in: layout), CGRect(x: 0, y: 594, width: 280, height: 254))
        let beside = try line(above: false, .editor, "a", in: layout)
        let stretch = try unwrap(layout.stretch(of: beside, at: CGPoint(x: 280, y: 100), in: dockSize))
        try expectEqual(stretch, DockStretch(line: beside, from: 0, to: 593, band: 0))
        let own = layout.isolate(stretch, in: dockSize)
        layout.move(own, to: 240, in: dockSize)
        try expectEqual(try frame(.explorer, in: layout), CGRect(x: 0, y: 0, width: 240, height: 593))
        try expectEqual(try frame(.editor, "a", in: layout), CGRect(x: 241, y: 0, width: 417, height: 593))
        try expectEqual(try frame(.editor, "b", in: layout), CGRect(x: 659, y: 0, width: 377, height: 593))
        try expectEqual(try frame(.gitGraph, in: layout), CGRect(x: 0, y: 594, width: 280, height: 254))
        try expectEqual(try frame(.terminal, in: layout), CGRect(x: 281, y: 594, width: 377, height: 254))
    }

    check("a staggered stretch snaps back level") {
        let layout = ownerLayout()
        let under = try line(above: true, .terminal, in: layout)
        let own = layout.isolate(try unwrap(layout.stretch(of: under, at: CGPoint(x: 900, y: 593), in: dockSize)), in: dockSize)
        layout.move(own, to: 500, in: dockSize)
        try expectEqual(try frame(.editor, "b", in: layout), CGRect(x: 659, y: 0, width: 377, height: 500))
        try expectEqual(try frame(.claude, in: layout), CGRect(x: 659, y: 501, width: 377, height: 347))
        try expectEqual(try frame(.terminal, in: layout), CGRect(x: 281, y: 594, width: 377, height: 254))
        try expect(layout.snaps(for: own, in: dockSize).contains(593))
        try expectEqual(layout.settle(own, at: 590, in: dockSize), 593)
    }

    check("a line that is not there does not move") {
        let layout = ownerLayout()
        let before = groupFrames(layout)
        let none = DockLine(splitID: "no such split", index: 0)
        try expectEqual(layout.position(of: none, in: dockSize), nil)
        try expectEqual(layout.limits(of: none, in: dockSize), nil)
        try expectEqual(layout.settle(none, at: 100, in: dockSize), nil)
        try expectEqual(layout.snaps(for: none, in: dockSize), [])
        layout.move(none, to: 100, in: dockSize)
        try expectEqual(furthest(before, groupFrames(layout)), 0)
    }

    check("a resized layout is read back as it was saved") {
        let layout = ownerLayout()
        layout.move(try line(above: true, .gitGraph, in: layout), to: 593, in: dockSize)
        let beside = try line(above: false, .editor, "a", in: layout)
        let own = layout.isolate(try unwrap(layout.stretch(of: beside, at: CGPoint(x: 280, y: 100), in: dockSize)), in: dockSize)
        layout.move(own, to: 240, in: dockSize)
        let again = DockLayout(root: layout.root.copy())
        try expectEqual(shape(again.root), shape(layout.root))
        try expectEqual(furthest(groupFrames(layout), groupFrames(again)), 0)
    }
}
