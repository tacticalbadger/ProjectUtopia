// Tests for UtopiaDock: the pane layout, and the rules for rearranging and
// resizing it. `swift run UtopiaChecks` runs them with the other checks.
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
}
