import Foundation

enum PaneKind: String, Codable {
    case explorer, search, sourceControl, gitGraph, terminal, claude, editor, diff, settings, extensions
    case keys, problems, output, debug
    case alliance, remoteClaude
    /// What an extension shows: a page in a tab, one of its side bar views (by
    /// the view's id), and a diff between documents of its own.
    case webview, extensionView, extensionDiff
}

/// Names one pane. Tool panes have one instance per workspace; editors are
/// keyed by file path, terminals by a unique id, diffs by what they show.
struct PaneRef: Codable, Hashable {
    var kind: PaneKind
    var id: String

    static func tool(_ kind: PaneKind) -> PaneRef { PaneRef(kind: kind, id: kind.rawValue) }
    static func editor(_ path: String) -> PaneRef { PaneRef(kind: .editor, id: path) }
    static func newTerminal() -> PaneRef { PaneRef(kind: .terminal, id: UUID().uuidString) }

    /// A diff of one file. `mode` is "work" (unstaged), "staged" or "commit".
    static func diff(mode: String, commit: String = "", path: String) -> PaneRef {
        PaneRef(kind: .diff, id: [mode, commit, path].joined(separator: "\u{1f}"))
    }

    var defaultTitle: String {
        switch kind {
        case .explorer: return "Explorer"
        case .search: return "Search"
        case .sourceControl: return "Changes"
        case .gitGraph: return "Git Graph"
        case .terminal: return "Terminal"
        case .claude: return "Claude"
        case .editor: return id.lastPathComponent
        case .diff: return (id.components(separatedBy: "\u{1f}").last ?? id).lastPathComponent
        case .settings: return "Settings"
        case .extensions: return "Extensions"
        case .keys: return "Keyboard Shortcuts"
        case .problems: return "Problems"
        case .output: return "Output"
        case .debug: return "Debug"
        case .alliance: return "Alliance"
        case .remoteClaude: return "Claude on the Worker"
        case .webview, .extensionView: return "Extension"
        case .extensionDiff: return "Diff"
        }
    }

    var symbol: String {
        switch kind {
        case .explorer: return "folder"
        case .search: return "magnifyingglass"
        case .sourceControl: return "plusminus.circle"
        case .gitGraph: return "arrow.triangle.branch"
        case .terminal: return "terminal"
        case .claude: return "sparkle"
        case .editor: return "doc.text"
        case .diff: return "plusminus"
        case .settings: return "gearshape"
        case .extensions: return "puzzlepiece.extension"
        case .keys: return "keyboard"
        case .problems: return "exclamationmark.triangle"
        case .output: return "text.alignleft"
        case .debug: return "ladybug"
        case .alliance: return "link"
        case .remoteClaude: return "sparkle"
        case .webview, .extensionView: return "puzzlepiece.extension"
        case .extensionDiff: return "plusminus"
        }
    }
}

enum DockEdge {
    case left, right, top, bottom

    var isVertical: Bool { self == .top || self == .bottom }
    var isLeading: Bool { self == .left || self == .top }
}

/// One node of the layout tree: either a split holding other nodes, or a
/// group of panes shown as tabs.
final class DockNode: Codable {
    var id: String
    var isSplit: Bool
    /// For a split: true stacks the children, false puts them side by side.
    var vertical: Bool
    var children: [DockNode]
    var fractions: [Double]
    var tabs: [PaneRef]
    var active: Int
    /// The group files open in; it stays in place even when empty.
    var isEditorHome: Bool
    weak var parent: DockNode?

    enum CodingKeys: String, CodingKey {
        case id, isSplit, vertical, children, fractions, tabs, active, isEditorHome
    }

    init(group tabs: [PaneRef], editorHome: Bool = false) {
        id = UUID().uuidString
        isSplit = false
        vertical = false
        children = []
        fractions = []
        self.tabs = tabs
        active = 0
        isEditorHome = editorHome
    }

    init(split children: [DockNode], vertical: Bool, fractions: [Double]) {
        id = UUID().uuidString
        isSplit = true
        self.vertical = vertical
        self.children = children
        self.fractions = fractions
        tabs = []
        active = 0
        isEditorHome = false
        children.forEach { $0.parent = self }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        isSplit = try c.decodeIfPresent(Bool.self, forKey: .isSplit) ?? false
        vertical = try c.decodeIfPresent(Bool.self, forKey: .vertical) ?? false
        children = try c.decodeIfPresent([DockNode].self, forKey: .children) ?? []
        fractions = try c.decodeIfPresent([Double].self, forKey: .fractions) ?? []
        tabs = try c.decodeIfPresent([PaneRef].self, forKey: .tabs) ?? []
        active = try c.decodeIfPresent(Int.self, forKey: .active) ?? 0
        isEditorHome = try c.decodeIfPresent(Bool.self, forKey: .isEditorHome) ?? false
        children.forEach { $0.parent = self }
        repair()
    }

    /// Makes the numbers agree with the contents, whatever was saved.
    private func repair() {
        if isSplit {
            if fractions.count != children.count || fractions.contains(where: { !$0.isFinite || $0 <= 0 }) {
                fractions = Array(repeating: 1.0 / Double(max(children.count, 1)), count: children.count)
            }
        } else {
            active = min(max(active, 0), max(tabs.count - 1, 0))
        }
    }

    var activeTab: PaneRef? { tabs.indices.contains(active) ? tabs[active] : nil }

    func copy() -> DockNode {
        guard let data = try? JSONEncoder().encode(self),
              let node = try? JSONDecoder().decode(DockNode.self, from: data) else {
            return DockNode(group: [], editorHome: true)
        }
        return node
    }
}

/// The layout tree of one workspace, and the ways it can be rearranged.
final class DockLayout {
    var root: DockNode

    init(root: DockNode) {
        self.root = root
        root.parent = nil
        tidy()
    }

    /// The arrangement a workspace starts with.
    static func standard(isRepo: Bool) -> DockNode {
        let side = DockNode(group: [.tool(.explorer), .tool(.search), .tool(.sourceControl)])
        let center = DockNode(group: isRepo ? [.tool(.gitGraph)] : [], editorHome: true)
        let bottom = DockNode(group: [.newTerminal()])
        let middle = DockNode(split: [center, bottom], vertical: true, fractions: [0.7, 0.3])
        let right = DockNode(group: [.tool(.claude)])
        return DockNode(split: [side, middle, right], vertical: false, fractions: [0.2, 0.54, 0.26])
    }

    // MARK: Lookups

    var groups: [DockNode] {
        var out: [DockNode] = []
        func walk(_ n: DockNode) {
            if n.isSplit { n.children.forEach(walk) } else { out.append(n) }
        }
        walk(root)
        return out
    }

    var allTabs: [PaneRef] { groups.flatMap(\.tabs) }

    func group(id: String) -> DockNode? { groups.first { $0.id == id } }

    func group(containing ref: PaneRef) -> DockNode? { groups.first { $0.tabs.contains(ref) } }

    func contains(_ ref: PaneRef) -> Bool { group(containing: ref) != nil }

    /// The group new files open in: the one marked as the editors' home, or
    /// failing that one that already shows files, or the first group.
    func editorHome(preferred: String? = nil) -> DockNode {
        let all = groups
        if let preferred, let g = all.first(where: { $0.id == preferred }),
           g.isEditorHome || g.tabs.contains(where: { $0.kind == .editor || $0.kind == .diff }) {
            return g
        }
        if let g = all.first(where: { $0.isEditorHome }) { return g }
        if let g = all.first(where: { $0.tabs.contains { $0.kind == .editor } }) { return g }
        return all.first ?? root
    }

    // MARK: Changes

    /// Adds a pane as a tab and makes it the active one.
    func add(_ ref: PaneRef, to group: DockNode, at index: Int? = nil) {
        guard !group.isSplit else { return }
        let i = min(max(index ?? group.tabs.count, 0), group.tabs.count)
        group.tabs.insert(ref, at: i)
        group.active = i
    }

    /// Takes a pane out of the tree, closing its group if that leaves it empty.
    func remove(_ ref: PaneRef) {
        guard let group = group(containing: ref), let i = group.tabs.firstIndex(of: ref) else { return }
        group.tabs.remove(at: i)
        if i < group.active || group.active >= group.tabs.count {
            group.active = max(0, group.active - 1)
        }
        tidy()
    }

    /// Moves a pane into a group, at a tab position when one is given.
    func move(_ ref: PaneRef, toGroup id: String, at index: Int? = nil) {
        guard let target = group(id: id) else { return }
        var position = index
        if let source = group(containing: ref), source === target, let from = source.tabs.firstIndex(of: ref) {
            source.tabs.remove(at: from)
            if let p = position, from < p { position = p - 1 }
            add(ref, to: target, at: position)
            return
        }
        // The target is held so that tidying the source cannot drop it.
        let keep = target.isEditorHome
        target.isEditorHome = true
        remove(ref)
        target.isEditorHome = keep
        add(ref, to: target, at: position)
    }

    /// Puts a pane in a new group along one edge of an existing group.
    func split(groupID: String, edge: DockEdge, with ref: PaneRef) {
        guard let target = group(id: groupID) else { return }
        let keep = target.isEditorHome
        target.isEditorHome = true
        remove(ref)
        target.isEditorHome = keep
        let fresh = DockNode(group: [ref])
        if let parent = target.parent, parent.vertical == edge.isVertical,
           let i = parent.children.firstIndex(where: { $0 === target }) {
            let half = parent.fractions[i] / 2
            parent.fractions[i] = half
            let at = edge.isLeading ? i : i + 1
            parent.children.insert(fresh, at: at)
            parent.fractions.insert(half, at: at)
            fresh.parent = parent
        } else {
            let parent = target.parent
            let split = DockNode(split: edge.isLeading ? [fresh, target] : [target, fresh],
                                 vertical: edge.isVertical, fractions: [0.5, 0.5])
            replace(target, in: parent, with: split)
        }
        tidy()
    }

    /// Puts a pane in a new group along one edge of the whole layout.
    func dockAtRoot(edge: DockEdge, with ref: PaneRef) {
        remove(ref)
        let fresh = DockNode(group: [ref])
        if root.isSplit, root.vertical == edge.isVertical {
            let share = 0.22
            root.fractions = root.fractions.map { $0 * (1 - share) }
            let at = edge.isLeading ? 0 : root.children.count
            root.children.insert(fresh, at: at)
            root.fractions.insert(share, at: at)
            fresh.parent = root
        } else {
            let old = root
            root = DockNode(split: edge.isLeading ? [fresh, old] : [old, fresh],
                            vertical: edge.isVertical, fractions: edge.isLeading ? [0.24, 0.76] : [0.76, 0.24])
            root.parent = nil
        }
        tidy()
    }

    private func replace(_ old: DockNode, in parent: DockNode?, with new: DockNode) {
        if let parent, let i = parent.children.firstIndex(where: { $0 === old }) {
            parent.children[i] = new
            new.parent = parent
        } else {
            root = new
            new.parent = nil
        }
    }

    /// Removes empty groups, folds away splits with one child, and makes sure
    /// there is always somewhere for files to open.
    func tidy() {
        func clean(_ node: DockNode) -> DockNode? {
            guard node.isSplit else {
                return (node.tabs.isEmpty && !node.isEditorHome) ? nil : node
            }
            var kept: [DockNode] = []
            var shares: [Double] = []
            for (i, child) in node.children.enumerated() {
                guard let c = clean(child) else { continue }
                let share = node.fractions.indices.contains(i) ? node.fractions[i] : 1
                // A split lying the same way as its parent is merged into it.
                if c.isSplit, c.vertical == node.vertical {
                    for (j, grandchild) in c.children.enumerated() {
                        kept.append(grandchild)
                        shares.append(share * (c.fractions.indices.contains(j) ? c.fractions[j] : 1))
                    }
                } else {
                    kept.append(c)
                    shares.append(share)
                }
            }
            if kept.isEmpty { return nil }
            if kept.count == 1 { return kept[0] }
            let total = shares.reduce(0, +)
            node.children = kept
            node.fractions = shares.map { total > 0 ? $0 / total : 1 / Double(kept.count) }
            kept.forEach { $0.parent = node }
            return node
        }
        root = clean(root) ?? DockNode(group: [], editorHome: true)
        root.parent = nil
        if !groups.contains(where: { $0.isEditorHome }) {
            // Prefer a group already showing files, else the largest one on screen.
            let all = groups
            (all.first { $0.tabs.contains { $0.kind == .editor } } ?? all.first)?.isEditorHome = true
        }
    }
}
