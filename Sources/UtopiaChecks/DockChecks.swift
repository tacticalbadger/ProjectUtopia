// Tests for UtopiaDock: the pane layout, and the rules for rearranging and
// resizing it. `swift run UtopiaChecks` runs them with the other checks.
import CoreGraphics
import Foundation
import UtopiaDock

/// The tree in words: `row(column(explorer, gitGraph), webview)`. A group is
/// its tabs' kinds joined by "+", a file is `editor:<id>`, a group with no
/// tabs is `empty`.
func shape(_ node: DockNode) -> String {
    guard node.isSplit else {
        if node.tabs.isEmpty { return "empty" }
        return node.tabs.map { $0.kind == .editor ? "editor:\($0.id)" : $0.kind.rawValue }.joined(separator: "+")
    }
    return (node.vertical ? "column" : "row") + "(" + node.children.map(shape).joined(separator: ", ") + ")"
}

/// Fractions in thousandths. Tidying divides fractions by their sum, so they
/// are not compared exactly.
func thousandths(_ fractions: [Double]) -> [Double] {
    fractions.map { ($0 * 1000).rounded() }
}

private func pane(_ kind: PaneKind) -> DockNode { DockNode(group: [.tool(kind)]) }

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
}
