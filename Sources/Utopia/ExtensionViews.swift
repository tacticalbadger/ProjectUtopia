import AppKit

extension Notification.Name {
    /// What a workspace's extensions offer to open changed. The object is the workspace.
    static let extensionMenusChanged = Notification.Name("utopia.extensionMenusChanged")
}

/// What one extension offers in a pane's menu.
struct ExtensionMenu {
    struct Item {
        let id: String
        let title: String
    }

    let id: String
    let name: String
    /// Commands that open the extension's own pages, or act on what is on show.
    let openers: [Item]
    /// The pages it declares for a side bar.
    let views: [Item]
    let commands: [Item]

    init?(_ wire: [String: Any]) {
        guard let id = wire["id"] as? String else { return nil }
        let items = { (key: String) in
            (wire[key] as? [[String: Any]] ?? []).compactMap { entry -> Item? in
                guard let id = entry["id"] as? String, let title = entry["title"] as? String else { return nil }
                return Item(id: id, title: title)
            }
        }
        self.id = id
        name = wire["name"] as? String ?? id
        openers = items("openers")
        views = items("views")
        commands = items("commands")
    }
}

/// The panes a workspace's extensions fill, and the menu that opens them. It
/// carries what `views.js` in the extension host says to those panes, and
/// tells it in return which panes are where.
final class ExtensionViews {
    private unowned let workspace: WorkspaceController
    private unowned let host: ExtensionHost
    private(set) var menus: [ExtensionMenu] = []
    /// The menu the Extensions menu was last added to, for checking a build.
    fileprivate static weak var latest: NSMenu?
    /// The group whose menu was used last, where what it opens will go.
    private var chosen: (group: String, until: Date)?
    private var reportedTabs = ""
    private var refreshPending = false

    init(workspace: WorkspaceController, host: ExtensionHost) {
        self.workspace = workspace
        self.host = host
    }

    func send(_ method: String, _ params: [String: Any]) { host.notifyHost(method, params) }

    // MARK: Lifecycle

    /// The panes that ask the host for a page, by id, so it keeps what they need.
    var waitingIDs: [String] { workspace.allTabs.filter { $0.kind == .webview || $0.kind == .extensionView }.map(\.id) }

    /// The host is up: every pane on screen gets its page. The others get theirs when shown.
    func hostReady() {
        refreshNow()
        workspace.webviews.filter(\.isOnScreen).forEach(attach)
    }

    func hostStopped() {
        menus = []
        reportedTabs = ""
        workspace.webviews.forEach { pane in
            pane.detach()
            if pane.isOnScreen { attach(pane) }
        }
        // A diff is between documents the host held.
        let diffs = workspace.allTabs.filter { $0.kind == .extensionDiff }
        if !diffs.isEmpty { workspace.requestClose(diffs) }
        NotificationCenter.default.post(name: .extensionMenusChanged, object: workspace)
    }

    /// Asks the host to fill a pane that has no page yet.
    func attach(_ pane: WebviewPane) {
        guard !pane.attached else { return }
        guard host.isReady else {
            if let problem = host.problem {
                pane.showNotice(problem, button: "Manage Extensions…") { [weak self] in self?.workspace.showTool(.extensions) }
            } else {
                pane.showNotice("Waiting for the extension to start…")
            }
            return
        }
        pane.attached = true
        var params: [String: Any] = ["id": pane.ref.id]
        if pane.ref.kind == .extensionView { params["view"] = pane.ref.id }
        host.ask("webview.attach", params) { [weak self, weak pane] result in
            guard let self, let pane, pane.attached else { return }
            switch result {
            case .success(let answer):
                guard (answer as? [String: Any])?["gone"] as? Bool == true else { return }
                if pane.ref.kind == .webview {
                    self.workspace.requestClose([pane.ref])
                } else {
                    pane.attached = false
                    pane.showNotice("The extension that shows this is not installed, or is switched off.", button: "Manage Extensions…") { [weak self] in
                        self?.workspace.showTool(.extensions)
                    }
                }
            case .failure(let failure):
                // The host stopping is dealt with in hostStopped.
                guard self.host.isReady else { return }
                pane.attached = false
                pane.showNotice("The extension could not show this: \(failure.message)", button: "Try Again") { [weak self, weak pane] in
                    if let pane { self?.attach(pane) }
                }
            }
        }
    }

    func closed(_ pane: WebviewPane) {
        if pane.attached { send("webview.disposed", ["id": pane.ref.id]) }
    }

    // MARK: From the host

    private func pane(_ params: [String: Any]) -> WebviewPane? {
        guard let id = params["id"] as? String else { return nil }
        // A tab that has not been shown since it was restored has no pane until now.
        let refs = [PaneKind.webview, .extensionView].map { PaneRef(kind: $0, id: id) }
        return refs.first { workspace.existingPane($0) != nil || workspace.contains($0) }.flatMap { workspace.pane(for: $0) as? WebviewPane }
    }

    private func setOptions(_ pane: WebviewPane?, _ p: [String: Any]) {
        pane?.setOptions(scripts: p["scripts"] as? Bool ?? false, roots: p["roots"] as? [String] ?? [])
    }

    /// Takes a notification that is about views. False means it is not.
    func notified(_ method: String, _ p: [String: Any]) -> Bool {
        switch method {
        case "extensions.menu":
            menus = (p["extensions"] as? [[String: Any]] ?? []).compactMap(ExtensionMenu.init)
            NotificationCenter.default.post(name: .extensionMenusChanged, object: workspace)
        case "webview.create":
            guard let id = p["id"] as? String else { break }
            let ref = PaneRef(kind: .webview, id: id)
            let pane = workspace.pane(for: ref) as? WebviewPane
            pane?.attached = true
            setOptions(pane, p)
            pane?.setTitle(p["title"] as? String ?? "")
            place(ref, column: p["column"] as? Int, focus: !(p["preserveFocus"] as? Bool ?? false))
        case "webview.html":
            pane(p)?.setPage(p["html"] as? String ?? "", origin: p["origin"] as? String ?? "extension", state: p["state"] as? String)
        case "webview.options": setOptions(pane(p), p)
        case "webview.title": pane(p)?.setTitle(p["title"] as? String ?? "")
        case "webview.icon": pane(p)?.setIcon(path: p["path"] as? String)
        case "webview.reveal":
            if let pane = pane(p) { workspace.activate(pane.ref, focus: !(p["preserveFocus"] as? Bool ?? false)) }
        case "webview.dispose":
            if let pane = pane(p) {
                pane.attached = false
                workspace.requestClose([pane.ref])
            }
        default:
            return false
        }
        return true
    }

    /// Answers a request that is about views. False means it is not.
    func requested(_ method: String, _ p: [String: Any], _ reply: @escaping (Result<Any?, RPCFailure>) -> Void) -> Bool {
        switch method {
        case "webview.post":
            let pane = pane(p)
            pane?.post(p["message"] as? String ?? "null")
            reply(.success(pane != nil))
        case "view.show":
            if let id = p["id"] as? String { show(view: id, focus: !(p["preserveFocus"] as? Bool ?? false)) }
            reply(.success(true))
        case "diff.show":
            guard let id = p["id"] as? String else { return false }
            let ref = PaneRef(kind: .extensionDiff, id: id)
            let opening = p["open"] as? Bool ?? false
            if opening || workspace.contains(ref), let pane = workspace.pane(for: ref) as? ExtensionDiffPane {
                pane.show(title: p["title"] as? String ?? "", name: p["name"] as? String ?? "file",
                          before: p["before"] as? String ?? "", after: p["after"] as? String ?? "")
                if opening {
                    place(ref, column: p["column"] as? Int, focus: !(p["preserveFocus"] as? Bool ?? false), behind: p["background"] as? Bool ?? false)
                }
            }
            // The extension looks for the tab as soon as it has this answer.
            refreshNow()
            reply(.success(true))
        case "tabs.close":
            let refs = (p["tabs"] as? [[String: Any]] ?? []).compactMap { tab -> PaneRef? in
                guard let kind = (tab["kind"] as? String).flatMap(PaneKind.init(rawValue:)), let id = tab["id"] as? String else { return nil }
                return PaneRef(kind: kind, id: id)
            }
            workspace.requestClose(refs)
            refreshNow()
            reply(.success(!refs.contains(where: workspace.contains)))
        default:
            return false
        }
        return true
    }

    // MARK: Where things open

    /// The groups an extension knows as editor groups, left to right: those that show documents or pages.
    private var editorGroups: [(dock: DockView, group: DockNode)] {
        let shown: Set<PaneKind> = [.editor, .diff, .webview, .extensionView, .extensionDiff]
        return workspace.docks.flatMap { dock in
            dock.model.groups.filter { g in g.isEditorHome || g.tabs.contains { shown.contains($0.kind) } }.map { (dock, $0) }
        }
    }

    /// Where the user last asked for something from a pane's menu, if that was just now.
    private func takeChosen() -> (dock: DockView, group: DockNode)? {
        defer { chosen = nil }
        guard let chosen, chosen.until > Date() else { return nil }
        for dock in workspace.docks {
            if let group = dock.model.group(id: chosen.group) { return (dock, group) }
        }
        return nil
    }

    /// Opens a pane in the column an extension asked for: a number from 1, or
    /// -1 for the group in use and -2 for one beside it.
    private func place(_ ref: PaneRef, column: Int?, focus: Bool, behind: Bool = false) {
        if workspace.contains(ref) {
            if !behind { workspace.activate(ref, focus: focus) }
            return
        }
        let columns = editorGroups
        let active = workspace.activeDock
        let home = columns.first { $0.group.id == active.activeGroupID } ?? (active, active.model.editorHome())
        let wanted = column ?? -1
        if wanted == -2 || wanted > columns.count {
            let beside = wanted == -2 ? home : (columns.last ?? home)
            if !beside.group.tabs.isEmpty {
                beside.dock.openBeside(ref, beside.group, focus: focus)
                return
            }
            beside.dock.open(ref, in: beside.group, focus: focus)
            return
        }
        let target = wanted > 0 ? columns[wanted - 1] : (takeChosen() ?? home)
        let before = target.group.activeTab
        target.dock.open(ref, in: target.group, focus: focus)
        if behind, let before { target.dock.activate(before, focus: false) }
    }

    private func show(view id: String, focus: Bool) {
        let ref = PaneRef(kind: .extensionView, id: id)
        if !workspace.contains(ref), let target = takeChosen() {
            target.dock.open(ref, in: target.group, focus: focus)
        } else {
            workspace.show(ref, focus: focus)
        }
    }

    // MARK: What the host is told

    /// Panes were opened, closed, moved or chosen. The host hears of it once, however many changes there were.
    func refresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshPending = false
            self?.refreshNow()
        }
    }

    /// The tabs in the editor groups, as the host is told of them.
    var openTabs: [[String: Any]] {
        let activeDock = workspace.activeDock
        return editorGroups.map { dock, group in
            let tabs: [[String: Any]] = group.tabs.enumerated().map { index, ref in
                ["kind": ref.kind.rawValue, "id": ref.id, "label": workspace.paneTitle(for: ref), "active": index == group.active, "dirty": workspace.paneIsDirty(ref)]
            }
            return ["active": dock === activeDock && dock.activeGroupID == group.id, "tabs": tabs]
        }
    }

    func refreshNow() {
        guard host.isReady else { return }
        let columns = editorGroups
        let activeDock = workspace.activeDock
        let groups = openTabs
        let text = WebviewPane.json(groups)
        if text != reportedTabs {
            reportedTabs = text
            send("tabs.update", ["groups": groups])
        }
        for pane in workspace.webviews where pane.attached {
            let visible = pane.isOnScreen && workspace.isActive
            let active = visible && activeDock.activePane == pane.ref
            let column = (columns.firstIndex { $0.group.tabs.contains(pane.ref) } ?? 0) + 1
            let report = "\(visible) \(active) \(column)"
            guard report != pane.reported else { continue }
            pane.reported = report
            send("webview.state", ["id": pane.ref.id, "visible": visible, "active": active, "column": column])
        }
    }

    // MARK: Menu

    /// Opens what an extension is for: the command it puts at the top of an
    /// editor in VS Code, or else its first view. False when it has neither.
    @discardableResult
    func open(extension id: String) -> Bool {
        guard let menu = menus.first(where: { $0.id == id }) else { return false }
        if let opener = menu.openers.first {
            host.run(command: opener.id, fromMenu: true)
        } else if let view = menu.views.first {
            show(view: view.id, focus: true)
        } else {
            return false
        }
        return true
    }

    /// Adds the Extensions menu: what each extension opens, then its other commands.
    func addItems(to menu: NSMenu, dock: DockView, group: DockNode) {
        ExtensionViews.latest = menu
        if !menu.items.isEmpty, menu.items.last?.isSeparatorItem == false { menu.addSeparator() }
        let here = { [weak self, weak dock] in
            dock?.activeGroupID = group.id
            self?.chosen = (group.id, Date().addingTimeInterval(20))
        }
        menu.addSubmenu("Extensions") { sub in
            let offered = menus.filter { !($0.openers.isEmpty && $0.views.isEmpty && $0.commands.isEmpty) }
            for entry in offered {
                let commands = entry.commands.filter { c in !entry.openers.contains { $0.id == c.id } }
                let addCommands = { [weak self] (list: NSMenu) in
                    for command in commands {
                        list.add(command.title) {
                            here()
                            self?.host.run(command: command.id)
                        }
                    }
                }
                guard !(entry.openers.isEmpty && entry.views.isEmpty) else {
                    sub.addSubmenu(entry.name, addCommands)
                    sub.addSeparator()
                    continue
                }
                sub.addHeader(entry.name)
                for opener in entry.openers {
                    sub.add(opener.title, symbol: "puzzlepiece.extension") { [weak self] in
                        here()
                        self?.host.run(command: opener.id, fromMenu: true)
                    }
                }
                for view in entry.views {
                    sub.add("Show \(view.title)", symbol: "sidebar.squares.right") { [weak self] in
                        here()
                        self?.show(view: view.id, focus: true)
                    }
                }
                if !commands.isEmpty { sub.addSubmenu("More Commands", addCommands) }
                sub.addSeparator()
            }
            if offered.isEmpty {
                sub.addHeader(host.problem ?? (host.isRunning ? "Nothing to open" : "The extensions are starting…"))
                sub.addSeparator()
            }
            sub.add("Manage Extensions…") { [weak self] in self?.workspace.showTool(.extensions) }
        }
    }
}

// MARK: - Menus in panes

extension NSView {
    /// The group of panes this view is in, if any.
    var enclosingGroup: DockGroupView? {
        var view: NSView? = self
        while let current = view {
            if let group = current as? DockGroupView { return group }
            view = current.superview
        }
        return nil
    }

    /// A view's own menu with the Extensions menu added, or the pane's menu where it has none.
    func paneMenu(adding own: NSMenu?) -> NSMenu? {
        guard let group = enclosingGroup else { return own }
        guard let own else { return group.makeMenu() }
        group.addExtensionItems(to: own)
        return own
    }
}

/// Text in a pane: the system’s text menu, with the Extensions menu added.
final class PaneTextView: NSTextView {
    override func menu(for event: NSEvent) -> NSMenu? { paneMenu(adding: super.menu(for: event)) }
}

// MARK: - Diffs an extension shows

/// The difference between two documents that an extension supplied, such as an edit it proposes.
final class ExtensionDiffPane: Pane {
    private let scroll: NSScrollView
    private let text: NSTextView
    private var label = ""
    private var raw = ""
    private var revision = 0

    override init(workspace: WorkspaceController, ref: PaneRef) {
        (scroll, text) = DiffRenderer.makeView()
        super.init(workspace: workspace, ref: ref)
    }

    override var view: NSView { scroll }
    override var title: String { label.isEmpty ? ref.defaultTitle : label }
    override func focus() { view.window?.makeFirstResponder(text) }

    override func applyTheme() {
        DiffRenderer.style(scroll, text)
        render()
    }

    private func render() {
        text.textStorage?.setAttributedString(DiffRenderer.render(raw, font: ThemeManager.shared.editorFont))
    }

    func show(title: String, name: String, before: String, after: String) {
        label = title
        revision += 1
        let current = revision
        // git compares files, so the two texts are put in a folder of their own for it.
        let folder = NSTemporaryDirectory().appendingPath("utopia-diff-\(UUID().uuidString)")
        let file = name.replacingOccurrences(of: "/", with: "_")
        do {
            for (side, body) in [("before", before), ("after", after)] {
                let directory = folder.appendingPath(side)
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try body.write(toFile: directory.appendingPath(file), atomically: true, encoding: .utf8)
            }
        } catch {
            raw = "The two texts could not be compared: \(error.localizedDescription)\n"
            render()
            return
        }
        Git.run(folder, ["diff", "--no-index", "--no-color", "--no-ext-diff", "--", "before/\(file)", "after/\(file)"]) { [weak self] result in
            try? FileManager.default.removeItem(atPath: folder)
            guard let self, current == self.revision else { return }
            // Only the changes are of interest, not the names of the two temporary files.
            let lines = result.out.components(separatedBy: "\n")
            let hunks = lines.firstIndex { $0.hasPrefix("@@") }.map { lines[$0...].joined(separator: "\n") } ?? ""
            self.raw = hunks.isEmpty ? (result.code > 1 ? result.message + "\n" : "The two are the same.\n") : hunks
            self.render()
        }
    }
}

// MARK: - Checking a build

extension MainWindowController {
    /// Steps of a UTOPIA_RUN script that are about extensions: `extension:menu`
    /// logs what is offered, `extension:page <script>` runs a script in the first
    /// page on screen and logs its result (`@file` reads the script from a file),
    /// `extension:state` logs the panes, `extension:close` closes the pane in use,
    /// and `extension:restart` restarts the extensions.
    func extensionStep(_ arg: String) {
        guard let ws = current else { return }
        let views = ws.extensionHost.views
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first {
        case "menu":
            for m in views.menus { NSLog("%@", "Utopia: menu \(m.name): open=\(m.openers.map(\.title)) views=\(m.views.map(\.title)) commands=\(m.commands.count)") }
        case "page":
            guard let pane = ws.webviews.first(where: \.isOnScreen), parts.count == 2 else {
                NSLog("Utopia: page: none on screen")
                return
            }
            let script = parts[1].hasPrefix("@") ? (try? String(contentsOfFile: String(parts[1].dropFirst()), encoding: .utf8)) ?? "" : parts[1]
            pane.evaluate(script) { NSLog("%@", "Utopia: page[\(pane.title)] \($0)") }
        case "close": ws.activeDock.activePane.map { ws.requestClose([$0]) }
        case "restart": ws.extensionHost.restart()
        case "state":
            NSLog("%@", "Utopia: panes \(ws.docks.flatMap(\.model.groups).map { g in g.tabs.map { "\($0.kind.rawValue)\(g.activeTab == $0 ? "*" : "")=\(ws.paneTitle(for: $0))" } })")
        default:
            NSLog("%@", "Utopia: unknown extension step \(arg)")
        }
    }

    /// "rightclick:x,y" or "rightclick:x,y,Extensions>Open Fixture": a right click
    /// from the top left of the window, as the system would deliver it. The menu that
    /// opens is logged and closed, and the item named, if any, is chosen.
    func rightClickStep(_ arg: String) {
        let parts = arg.split(separator: ",", maxSplits: 2).map(String.init)
        guard parts.count >= 2, let x = Double(parts[0]), let y = Double(parts[1]), let content = window.contentView else { return }
        let wanted = parts.count == 3 ? parts[2].components(separatedBy: ">") : []
        var token: NSObjectProtocol?
        func titles(_ m: NSMenu) -> [String] {
            m.items.filter { !$0.isSeparatorItem }.map { item in item.submenu.map { "\(item.title) ▸ [\(titles($0).prefix(8).joined(separator: " | "))]" } ?? item.title }
        }
        func read(_ menu: NSMenu) {
            NSLog("%@", "Utopia: menu at \(parts[0]),\(parts[1]): \(titles(menu).joined(separator: " | "))")
            var found: NSMenuItem?
            var list: NSMenu? = menu
            for title in wanted {
                found = list?.items.first { $0.title == title }
                list = found?.submenu
            }
            if !wanted.isEmpty, found == nil { NSLog("%@", "Utopia: the menu has no \(wanted.joined(separator: ">"))") }
            menu.cancelTrackingWithoutAnimation()
            if let chosen = found as? BlockMenuItem { DispatchQueue.main.async { chosen.perform() } }
        }
        token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            // Newer systems open a menu of their own around the one asked for, and speak only of that.
            guard let opened = note.object as? NSMenu, opened.supermenu == nil else { return }
            token.map(NotificationCenter.default.removeObserver)
            token = nil
            // The menu can be read and closed once it is up, which is a moment after it says so.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                read(ExtensionViews.latest ?? opened)
                opened.cancelTrackingWithoutAnimation()
            }
        }
        ExtensionViews.latest = nil
        let point = NSPoint(x: x, y: Double(content.bounds.height) - y)
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard let left = token else { return }
            NotificationCenter.default.removeObserver(left)
            NSLog("%@", "Utopia: no menu at \(parts[0]),\(parts[1])")
        }
    }
}
