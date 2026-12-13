import AppKit
import SwiftUI

/// The app's window. Clicks on the tabs and buttons in the title bar strip
/// are handed straight to them; everywhere else the strip drags the window.
final class UtopiaWindow: NSWindow {
    weak var topBar: TopBarView?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown,
           let topBar, let content = contentView, topBar.superview === content {
            let point = content.convert(event.locationInWindow, from: nil)
            if topBar.frame.contains(point), var view = topBar.hitTest(point) {
                while view !== topBar {
                    if view is TitlebarInteractive {
                        if !isKeyWindow { makeKeyAndOrderFront(nil) }
                        if event.type == .leftMouseDown { view.mouseDown(with: event) } else { view.rightMouseDown(with: event) }
                        return
                    }
                    guard let parent = view.superview else { break }
                    view = parent
                }
            }
        }
        super.sendEvent(event)
    }
}

final class MainWindowController: NSObject, NSWindowDelegate {
    let window: UtopiaWindow
    private let root = FlippedView()
    private lazy var topBar = TopBarView(controller: self)
    private let sideBar = WorkspaceBarView()
    private let dockHolder = FlippedView()
    private let statusBar = StatusBarView()
    private lazy var welcome = WelcomeView(controller: self)
    private let palette = PaletteController()

    private var loaded: [String: WorkspaceController] = [:]
    private(set) var current: WorkspaceController?
    private var branchInfo: [String: (branch: String, changes: Int)] = [:]
    private var statusMessage: String?
    private var discovered: [(name: String, path: String, repo: Bool)] = []
    private var pollTimer: Timer?
    private var chromePending = false
    private var settingsWindow: NSWindow?
    private var monitor: Any?

    private var state: AppState { .shared }
    private var records: [WorkspaceRecord] {
        get { state.file.workspaces }
        set { state.file.workspaces = newValue }
    }
    private var openRecords: [WorkspaceRecord] { records.filter(\.isOpen) }

    override init() {
        window = UtopiaWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 680, height: 420)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        window.title = "Utopia"
        if let saved = state.file.windowFrame {
            window.setFrame(NSRectFromString(saved), display: false)
        } else {
            window.center()
        }
        window.contentView = root
        window.topBar = topBar
        sideBar.vertical = true
        sideBar.controller = self
        [dockHolder, sideBar, statusBar, topBar].forEach(root.addSubview)
        root.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(layout), name: NSView.frameDidChangeNotification, object: root)
        center.addObserver(self, selector: #selector(themeChanged), name: .themeChanged, object: nil)
        center.addObserver(self, selector: #selector(settingsChanged), name: .settingsChanged, object: nil)

        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            if let self, event.window === self.window, let content = self.window.contentView, let frame = content.superview {
                self.current?.dock.noteClick(in: content.hitTest(frame.convert(event.locationInWindow, from: nil)))
            }
            return event
        }

        scanProjects()
        themeChanged()
        layout()
        restore()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.pollBackground() }
        pollBackground()
    }

    // MARK: Layout and chrome

    @objc private func layout() {
        let b = root.bounds
        let titleHeight = max(30, window.frame.height - window.contentLayoutRect.height)
        let mode = state.settings.workspaceBar
        topBar.frame = NSRect(x: 0, y: 0, width: b.width, height: titleHeight)
        topBar.showsWorkspaces = mode == "top"
        topBar.leadingInset = window.styleMask.contains(.fullScreen) ? 12 : 82
        let statusHeight: CGFloat = 24
        var area = NSRect(x: 0, y: titleHeight, width: b.width, height: max(0, b.height - titleHeight - statusHeight))
        let side: CGFloat = 210
        sideBar.isHidden = !(mode == "left" || mode == "right")
        if mode == "left" {
            sideBar.frame = NSRect(x: 0, y: area.minY, width: side, height: area.height)
            area.origin.x += side + 1
            area.size.width -= side + 1
        } else if mode == "right" {
            sideBar.frame = NSRect(x: b.width - side, y: area.minY, width: side, height: area.height)
            area.size.width -= side + 1
        }
        dockHolder.frame = area
        statusBar.frame = NSRect(x: 0, y: b.height - statusHeight, width: b.width, height: statusHeight)
    }

    @objc private func themeChanged() {
        root.fill = T[.border]
        dockHolder.fill = T[.bg]
        window.backgroundColor = T[.bg]
        topBar.applyTheme()
        welcome.applyTheme()
        loaded.values.forEach { $0.applyTheme() }
        refreshChrome()
    }

    @objc private func settingsChanged() {
        loaded.values.forEach { $0.settingsChanged() }
        scanProjects()
        layout()
        refreshChrome()
    }

    private func tabInfos() -> [WorkspaceTabInfo] {
        openRecords.enumerated().map { index, record in
            let ws = loaded[record.id]
            let cached = branchInfo[record.id]
            return WorkspaceTabInfo(
                id: record.id, name: record.name, path: record.path,
                branch: ws.map { $0.git.branchLabel } ?? cached?.branch ?? "",
                changes: ws.map { $0.git.changed.count } ?? cached?.changes ?? 0,
                unsaved: ws?.hasUnsavedChanges ?? false,
                active: record.id == current?.id, index: index)
        }
    }

    /// Redraws the bars once, however many things asked for it this turn.
    func refreshChrome() {
        guard !chromePending else { return }
        chromePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.chromePending = false
            let infos = self.tabInfos()
            self.topBar.workspaceBar.reload(infos)
            self.sideBar.reload(infos)
            self.topBar.title = self.current?.name ?? "Utopia"
            self.window.title = self.current.map { "\($0.name) — Utopia" } ?? "Utopia"
            self.refreshStatus()
        }
    }

    private func refreshStatus() {
        var left: [StatusBarView.Segment] = []
        var right: [StatusBarView.Segment] = []
        if let ws = current {
            let git = ws.git
            if git.repo {
                var label = git.branchLabel
                if let a = git.ahead, a > 0 { label += " ↑\(a)" }
                if let b = git.behind, b > 0 { label += " ↓\(b)" }
                left.append(.init(text: label, symbol: "arrow.triangle.branch") { [weak self] in self?.showPane(.gitGraph) })
                let n = git.changed.count
                left.append(.init(text: n == 0 ? "Clean" : "\(n) change\(n == 1 ? "" : "s")", symbol: n == 0 ? "checkmark.circle" : "pencil.circle") { [weak self] in
                    self?.showPane(.sourceControl)
                })
            } else {
                left.append(.init(text: "No repository", symbol: "folder", action: nil))
            }
            if let editor = ws.activeEditor {
                let p = editor.cursorPosition
                right.append(.init(text: "Ln \(p.line), Col \(p.column)", symbol: nil) { [weak editor] in editor?.promptGoToLine() })
                let s = state.settings
                right.append(.init(text: s.insertSpaces ? "Spaces: \(s.tabWidth)" : "Tabs: \(s.tabWidth)", symbol: nil, action: nil))
                right.append(.init(text: editor.encodingName, symbol: nil, action: nil))
                right.append(.init(text: editor.language, symbol: nil, action: nil))
            }
        }
        if let statusMessage { left.append(.init(text: statusMessage, symbol: "hourglass", action: nil)) }
        right.append(.init(text: T.name, symbol: "paintpalette") { [weak self] in self?.showThemePicker() })
        statusBar.left = left
        statusBar.right = right
    }

    // MARK: Called by workspaces

    func workspaceUpdated(_ ws: WorkspaceController) {
        branchInfo[ws.id] = (ws.git.branchLabel, ws.git.changed.count)
        refreshChrome()
    }

    func layoutChanged(in ws: WorkspaceController) {
        guard let i = records.firstIndex(where: { $0.id == ws.id }) else { return }
        records[i].layout = ws.snapshot()
        state.save()
    }

    func cursorMoved(in editor: EditorPane) {
        if current?.activeEditor === editor { refreshStatus() }
    }

    func setStatus(_ message: String?, busy: Bool = false) {
        statusMessage = message
        refreshStatus()
    }

    // MARK: Workspaces

    private func restore() {
        let wanted = state.file.active
        if let id = wanted, records.contains(where: { $0.id == id && $0.isOpen }) {
            switchTo(id)
        } else if let first = openRecords.first {
            switchTo(first.id)
        } else {
            showWelcome()
        }
    }

    private func showWelcome() {
        current = nil
        dockHolder.removeAllSubviews()
        let recent = records.sorted { $0.lastUsed > $1.lastUsed }.map { (name: $0.name, path: $0.path) }
        let known = Set(records.map(\.path))
        let nearby = discovered.filter { !known.contains($0.path) }.map { (name: $0.name, path: $0.path) }
        welcome.reload(recent + nearby)
        welcome.pin(to: dockHolder)
        state.file.active = nil
        state.save()
        refreshChrome()
    }

    /// Opens a folder as a workspace, or switches to it if it is already known.
    func openWorkspace(path: String) {
        let full = canonicalPath(path)
        guard isDirectory(full) else {
            Dialog.error("That folder could not be found", full.abbreviatingTilde, in: window)
            return
        }
        if let existing = records.first(where: { $0.path == full }) {
            switchTo(existing.id)
            return
        }
        let record = WorkspaceRecord(path: full)
        records.append(record)
        switchTo(record.id)
    }

    /// Brings a workspace into the window. Everything in the one being left
    /// keeps running, and is exactly as it was on return.
    func switchTo(_ id: String) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        if current?.id == id { return }
        guard isDirectory(records[index].path) else {
            let name = records[index].name
            if Dialog.confirm("“\(name)” is no longer at \(records[index].path.abbreviatingTilde)", "Remove it from Utopia?", button: "Remove") {
                forgetWorkspace(id)
            }
            return
        }
        palette.dismiss(cancelled: false)
        if let leaving = current {
            leaving.deactivate()
            if let i = records.firstIndex(where: { $0.id == leaving.id }) { records[i].layout = leaving.snapshot() }
        }
        let ws: WorkspaceController
        if let existing = loaded[id] {
            ws = existing
        } else {
            ws = WorkspaceController(record: records[index])
            ws.window = self
            loaded[id] = ws
        }
        records[index].isOpen = true
        records[index].lastUsed = Date().timeIntervalSince1970
        current = ws
        dockHolder.removeAllSubviews()
        ws.dock.pin(to: dockHolder)
        ws.activate()
        state.file.active = id
        state.save()
        refreshChrome()
    }

    func closeWorkspace(_ id: String) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let position = openRecords.firstIndex { $0.id == id } ?? 0
        if let ws = loaded[id] {
            records[index].layout = ws.snapshot()
            guard ws.shutdown(force: false) else { return }
            loaded[id] = nil
        }
        records[index].isOpen = false
        if current?.id == id {
            current = nil
            dockHolder.removeAllSubviews()
            let remaining = openRecords
            if remaining.isEmpty {
                showWelcome()
            } else {
                switchTo(remaining[min(position, remaining.count - 1)].id)
            }
        }
        state.save()
        refreshChrome()
    }

    func forgetWorkspace(_ id: String) {
        closeWorkspace(id)
        guard loaded[id] == nil else { return }
        records.removeAll { $0.id == id }
        state.save()
        if current == nil { showWelcome() }
        refreshChrome()
    }

    func closeCurrentWorkspace() {
        if let id = current?.id { closeWorkspace(id) }
    }

    func switchToIndex(_ index: Int) {
        let open = openRecords
        if open.indices.contains(index) { switchTo(open[index].id) }
    }

    func cycleWorkspace(_ delta: Int) {
        let open = openRecords
        guard open.count > 1, let i = open.firstIndex(where: { $0.id == current?.id }) else { return }
        switchTo(open[(i + delta + open.count) % open.count].id)
    }

    func addFolder() {
        if let url = Dialog.chooseFolder(title: "Choose a folder or repository to open", button: "Open") {
            openWorkspace(path: url.path)
        }
    }

    func addProjectsRoot() {
        guard let url = Dialog.chooseFolder(title: "Choose a folder that holds your projects. Each folder inside it will be offered in the workspace switcher.", button: "Add") else { return }
        state.update { if !$0.projectRoots.contains(url.path) { $0.projectRoots.append(url.path) } }
        showWorkspaceSwitcher()
    }

    func cloneRepository(url given: String? = nil) {
        guard let url = given ?? Dialog.prompt("Clone Repository", detail: "Paste the repository's address. You choose where it goes next.",
                                               placeholder: "https://github.com/owner/repository.git", button: "Continue") else { return }
        guard let parent = Dialog.chooseFolder(title: "Choose the folder to clone into", button: "Clone Here") else { return }
        var name = url.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lastPathComponent
        if let colon = name.lastIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
        if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
        if name.isEmpty { name = "repository" }
        let destination = parent.path.appendingPath(name)
        guard !FileManager.default.fileExists(atPath: destination) else {
            Dialog.error("\(name) already exists there", "Choose another folder, or open the existing one.", in: window)
            return
        }
        setStatus("Cloning \(name)…", busy: true)
        Git.run(parent.path, ["clone", "--", url, destination]) { [weak self] result in
            guard let self else { return }
            self.setStatus(nil)
            if result.ok {
                self.openWorkspace(path: destination)
            } else {
                Dialog.error("The repository could not be cloned", result.message, in: self.window)
            }
        }
    }

    private func scanProjects() {
        var found: [(name: String, path: String, repo: Bool)] = []
        for root in state.settings.projectRoots {
            let entries = (try? Core.call([DirEntry].self, "fs.list_dir", ["path": root, "show_hidden": false])) ?? []
            for entry in entries where entry.dir {
                found.append((entry.name, entry.path, FileManager.default.fileExists(atPath: entry.path.appendingPath(".git"))))
            }
        }
        discovered = found
    }

    /// Keeps the branch and change count on the tabs of workspaces that are
    /// open but not on screen.
    private func pollBackground() {
        for record in openRecords where record.id != current?.id {
            let id = record.id
            Core.async(GitStatus.self, "git.status", ["root": record.path]) { [weak self] result in
                guard let self, let status = try? result.get() else { return }
                let next = (status.branchLabel, status.changed.count)
                if self.branchInfo[id]?.branch != next.0 || self.branchInfo[id]?.changes != next.1 {
                    self.branchInfo[id] = next
                    self.refreshChrome()
                }
            }
        }
    }

    func showAddMenu(from view: NSView) {
        scanProjects()
        let menu = NSMenu()
        menu.add("Open Folder…", symbol: "folder") { [weak self] in self?.addFolder() }
        menu.add("Clone Repository…", symbol: "arrow.down.circle") { [weak self] in self?.cloneRepository() }
        menu.add("Add Projects Folder…", symbol: "folder.badge.plus") { [weak self] in self?.addProjectsRoot() }
        let closed = records.filter { !$0.isOpen }.sorted { $0.lastUsed > $1.lastUsed }.prefix(10)
        if !closed.isEmpty {
            menu.addSeparator()
            menu.addHeader("Recent")
            for record in closed {
                menu.add(record.name, symbol: "clock") { [weak self] in self?.switchTo(record.id) }
            }
        }
        let known = Set(records.map(\.path))
        let nearby = discovered.filter { !known.contains($0.path) }.prefix(30)
        if !nearby.isEmpty {
            menu.addSeparator()
            menu.addHeader("In your projects folders")
            for project in nearby {
                menu.add(project.name, symbol: project.repo ? "arrow.triangle.branch" : "folder") { [weak self] in
                    self?.openWorkspace(path: project.path)
                }
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    // MARK: Panes and files

    func showPane(_ kind: PaneKind) {
        if let ws = current {
            ws.showTool(kind)
        } else if kind == .settings {
            showSettingsWindow()
        } else {
            NSSound.beep()
        }
    }

    /// With no workspace open there is no dock to hold the settings pane.
    private func showSettingsWindow() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 640),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "Settings"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(model: SettingsModel()))
            w.center()
            settingsWindow = w
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func openPath(_ path: String) {
        let full = canonicalPath(path)
        if isDirectory(full) {
            openWorkspace(path: full)
            return
        }
        guard FileManager.default.fileExists(atPath: full) else { return }
        // A file opens in the open workspace that holds it, else in the current one.
        if let owner = openRecords.filter({ full.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) {
            switchTo(owner.id)
        } else if current == nil {
            openWorkspace(path: full.deletingLastPathComponent)
        }
        current?.openFile(full)
    }

    func newFile() {
        guard let ws = current else {
            NSSound.beep()
            return
        }
        guard let name = Dialog.prompt("New File", detail: "The path is relative to \(ws.name).", placeholder: "folder/name.ext", button: "Create") else { return }
        let target = ws.path.appendingPath(name)
        if !FileManager.default.fileExists(atPath: target) {
            try? FileManager.default.createDirectory(atPath: target.deletingLastPathComponent, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: target, contents: Data())
        }
        ws.openFile(target)
    }

    func closeActiveTab() {
        if palette.isVisible {
            palette.dismiss(cancelled: true)
            return
        }
        guard window.isKeyWindow else {
            NSApp.keyWindow?.performClose(nil)
            return
        }
        guard let ws = current, let ref = ws.dock.activePane else { return }
        ws.requestClose([ref])
    }

    func findInFiles() {
        guard let ws = current else { return }
        var seed: String?
        if let editor = ws.activeEditor {
            let range = editor.textView.selectedRange()
            if range.length > 0, range.length < 200 {
                seed = (editor.textView.string as NSString).substring(with: range)
            }
        }
        ws.showTool(.search)
        if let seed, !seed.contains("\n") {
            (ws.pane(for: .tool(.search)) as? SearchPane)?.search(for: seed)
        }
    }

    func sendSelectionToClaude() {
        guard let ws = current else { return }
        if let editor = ws.activeEditor {
            ws.sendToClaude(editor.claudeReference)
        } else {
            ws.showTool(.claude)
        }
    }

    func saveLayoutAsDefault() {
        guard let ws = current else { return }
        state.file.defaultLayout = ws.snapshot()
        state.save()
        setStatus("New workspaces will start with this layout")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.setStatus(nil) }
    }

    func resetLayout() {
        guard let ws = current else { return }
        let keep = ws.dock.model.allTabs.filter { $0.kind == .editor || $0.kind == .diff }
        let fresh = DockLayout.standard(isRepo: ws.isRepo)
        let model = ws.dock.model
        // Terminals already running are reused instead of starting new ones.
        let terminals = model.allTabs.filter { $0.kind == .terminal }
        model.root = fresh
        model.tidy()
        if let first = terminals.first, let group = model.groups.first(where: { g in g.tabs.contains { $0.kind == .terminal } }) {
            group.tabs = [first] + terminals.dropFirst()
        }
        let home = model.editorHome()
        keep.forEach { model.add($0, to: home) }
        ws.dock.activeGroupID = home.id
        ws.dock.rebuild()
        layoutChanged(in: ws)
    }

    // MARK: Palettes

    func showQuickOpen() {
        guard let ws = current else {
            showWorkspaceSwitcher()
            return
        }
        palette.show(in: root, placeholder: "Open a file by name  (add :42 to go to a line)") { [weak ws] query in
            guard let ws else { return [] }
            var text = query
            var line: Int?
            if let colon = query.lastIndex(of: ":"), let n = Int(query[query.index(after: colon)...]) {
                line = n
                text = String(query[..<colon])
            }
            if text.isEmpty {
                return ws.dock.model.allTabs.filter { $0.kind == .editor }.map { ref in
                    PaletteItem(title: ref.id.lastPathComponent, subtitle: ref.id.relative(to: ws.path).deletingLastPathComponent,
                                symbol: FileIcon.symbol(for: ref.id, isDir: false), hint: "open") {
                        ws.openFile(ref.id, line: line)
                    }
                }
            }
            let hits = (try? Core.call([FileHit].self, "files.query", ["root": ws.path, "query": text, "limit": 60])) ?? []
            return hits.map { hit in
                PaletteItem(title: hit.path.lastPathComponent, subtitle: hit.path.deletingLastPathComponent,
                            symbol: FileIcon.symbol(for: hit.path, isDir: false)) {
                    ws.openFile(ws.path.appendingPath(hit.path), line: line)
                }
            }
        }
    }

    func showWorkspaceSwitcher() {
        scanProjects()
        let currentID = current?.id
        palette.show(in: root, placeholder: "Switch workspace, or type a folder path or a repository address") { [weak self] query in
            guard let self else { return [] }
            var items: [(Int, PaletteItem)] = []
            let open = self.openRecords
            // Most recently used first, with the one on screen last: ⌃R then
            // Return flips between the two you are working in.
            let ordered = open.sorted { a, b in
                if (a.id == currentID) != (b.id == currentID) { return b.id == currentID }
                return a.lastUsed > b.lastUsed
            }
            for record in ordered where fuzzyMatches(query, record.name) {
                let number = open.firstIndex { $0.id == record.id }.map { $0 < 9 ? "⌘\($0 + 1)" : "" } ?? ""
                let branch = self.loaded[record.id]?.git.branchLabel ?? self.branchInfo[record.id]?.branch ?? ""
                let detail = record.path.deletingLastPathComponent.abbreviatingTilde + (branch.isEmpty ? "" : "  ·  \(branch)")
                items.append((fuzzyRank(query, record.name), PaletteItem(
                    title: record.name, subtitle: detail, symbol: record.id == currentID ? "checkmark.circle" : "rectangle.stack",
                    hint: record.id == currentID ? "current" : number) { self.switchTo(record.id) }))
            }
            for record in self.records.filter({ !$0.isOpen }).sorted(by: { $0.lastUsed > $1.lastUsed }) where fuzzyMatches(query, record.name) {
                items.append((10 + fuzzyRank(query, record.name), PaletteItem(
                    title: record.name, subtitle: record.path.deletingLastPathComponent.abbreviatingTilde, symbol: "clock", hint: "recent") {
                        self.switchTo(record.id)
                    }))
            }
            let known = Set(self.records.map(\.path))
            for project in self.discovered where !known.contains(project.path) && fuzzyMatches(query, project.name) {
                items.append((20 + fuzzyRank(query, project.name), PaletteItem(
                    title: project.name, subtitle: project.path.deletingLastPathComponent.abbreviatingTilde,
                    symbol: project.repo ? "arrow.triangle.branch" : "folder") { self.openWorkspace(path: project.path) }))
            }
            var out = items.sorted { $0.0 < $1.0 }.map(\.1)
            let typed = query.trimmingCharacters(in: .whitespaces)
            if typed.hasPrefix("/") || typed.hasPrefix("~"), isDirectory(typed.expandingTilde) {
                out.insert(PaletteItem(title: "Open \(typed)", symbol: "folder", hint: "folder") { self.openWorkspace(path: typed) }, at: 0)
            }
            if typed.contains("://") || typed.hasPrefix("git@") {
                out.insert(PaletteItem(title: "Clone \(typed)", symbol: "arrow.down.circle", hint: "clone") { self.cloneRepository(url: typed) }, at: 0)
            }
            if typed.isEmpty || out.isEmpty {
                out.append(PaletteItem(title: "Open Folder…", symbol: "folder") { self.addFolder() })
                out.append(PaletteItem(title: "Clone Repository…", symbol: "arrow.down.circle") { self.cloneRepository() })
                out.append(PaletteItem(title: "Add Projects Folder…", subtitle: "offer every folder inside it here", symbol: "folder.badge.plus") { self.addProjectsRoot() })
            }
            return out
        }
    }

    func showCommandPalette() {
        var commands: [PaletteItem] = []
        func collect(_ menu: NSMenu, _ path: String) {
            for item in menu.items {
                if let sub = item.submenu {
                    collect(sub, path.isEmpty ? item.title : "\(path) › \(item.title)")
                } else if let block = item as? BlockMenuItem, block.isEnabled, !path.isEmpty {
                    commands.append(PaletteItem(title: item.title, subtitle: path, hint: block.shortcutText) { block.perform() })
                }
            }
        }
        if let main = NSApp.mainMenu { collect(main, "") }
        palette.show(in: root, placeholder: "Run a command") { query in
            commands.filter { fuzzyMatches(query, $0.title) }
                .enumerated()
                .sorted { a, b in
                    let (ra, rb) = (fuzzyRank(query, a.element.title), fuzzyRank(query, b.element.title))
                    return ra != rb ? ra < rb : a.offset < b.offset
                }
                .map(\.element)
        }
    }

    func showThemePicker() {
        ThemeManager.shared.reloadCatalog()
        let themes = ThemeManager.shared.catalog
        let currentID = state.settings.themeID
        palette.show(in: root, placeholder: "Choose a theme  (↑ ↓ to preview)", onCancel: { ThemeManager.shared.apply() }) { query in
            themes.filter { fuzzyMatches(query, $0.name) }.map { theme in
                PaletteItem(title: theme.name, subtitle: theme.source, symbol: theme.kind == "light" ? "sun.max" : "moon",
                            hint: theme.id == currentID ? "current" : "",
                            preview: { ThemeManager.shared.preview(theme) }) {
                    ThemeManager.shared.select(theme)
                }
            }
        }
    }

    // MARK: Window

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidResize(_ notification: Notification) { rememberFrame() }
    func windowDidMove(_ notification: Notification) { rememberFrame() }
    func windowDidEnterFullScreen(_ notification: Notification) { layout() }
    func windowDidExitFullScreen(_ notification: Notification) { layout() }

    private func rememberFrame() {
        guard !window.styleMask.contains(.fullScreen) else { return }
        state.file.windowFrame = NSStringFromRect(window.frame)
        state.save()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    /// Asks about unsaved files in every workspace. False means stay open.
    func confirmQuit() -> Bool {
        for (id, ws) in loaded where ws.hasUnsavedChanges {
            if current?.id != id { switchTo(id) }
            if !ws.confirmUnsaved() { return false }
        }
        return true
    }

    func shutdown() {
        pollTimer?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
        for (id, ws) in loaded {
            if let i = records.firstIndex(where: { $0.id == id }) { records[i].layout = ws.snapshot() }
            _ = ws.shutdown(force: true)
        }
        state.saveNow()
    }

    // MARK: Automation

    /// Runs a short script of steps after launch, from the UTOPIA_RUN
    /// environment variable. It exists so a build can be checked end to end
    /// without a person at the keyboard: steps are separated by ";".
    func runScript(_ script: String) {
        var steps = script.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func next() {
            guard !steps.isEmpty else { return }
            let step = steps.removeFirst()
            let name = step.split(separator: ":", maxSplits: 1).first.map(String.init) ?? step
            let arg = step.contains(":") ? String(step[step.index(after: step.firstIndex(of: ":")!)...]) : ""
            var delay = 0.7
            switch name {
            case "open": openPath(arg)
            case "file": if let ws = current { ws.openFile(ws.path.appendingPath(arg)) }
            case "pane": if let kind = PaneKind(rawValue: arg) { showPane(kind) }
            case "theme":
                if let theme = ThemeManager.shared.catalog.first(where: { $0.id == arg || $0.name == arg }) { ThemeManager.shared.select(theme) }
            case "colors": state.update { $0.overrides.enabled = arg == "on" }
            case "bar": state.update { $0.workspaceBar = arg }
            case "palette":
                switch arg {
                case "files": showQuickOpen()
                case "commands": showCommandPalette()
                case "themes": showThemePicker()
                default: showWorkspaceSwitcher()
                }
            case "dismiss": palette.dismiss(cancelled: true)
            case "type": palette.setQuery(arg)
            case "insert":
                if let editor = current?.activeEditor {
                    editor.textView.insertText(arg.replacingOccurrences(of: "\\n", with: "\n"), replacementRange: editor.textView.selectedRange())
                }
            case "save": current?.activeEditor?.save()
            case "key":
                // A menu shortcut, for example "key:p,cmd" or "key:r,ctrl".
                let parts = arg.split(separator: ",").map(String.init)
                var flags: NSEvent.ModifierFlags = []
                for m in parts.dropFirst() {
                    switch m {
                    case "cmd": flags.insert(.command)
                    case "shift": flags.insert(.shift)
                    case "ctrl": flags.insert(.control)
                    case "opt": flags.insert(.option)
                    default: break
                    }
                }
                if let chars = parts.first,
                   let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: chars,
                                                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: 0) {
                    let handled = NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
                    NSLog("Utopia: key \(arg) handled=\(handled)")
                }
            case "selectall": current?.activeEditor?.textView.selectAll(nil)
            case "comment": current?.activeEditor?.toggleComment()
            case "indent": current?.activeEditor?.shiftLines(indent: arg != "out")
            case "newline": current?.activeEditor?.textView.insertNewline(nil)
            case "search":
                if let ws = current {
                    ws.showTool(.search)
                    (ws.pane(for: .tool(.search)) as? SearchPane)?.search(for: arg)
                }
            case "commit":
                if let ws = current { (ws.pane(for: .tool(.gitGraph)) as? GitGraphPane)?.select(row: Int(arg) ?? 0) }
            case "diff":
                current?.openDiff(.diff(mode: "work", path: arg))
            case "startclaude":
                if let ws = current {
                    ws.showTool(.claude)
                    (ws.pane(for: .tool(.claude)) as? ClaudePane)?.start()
                }
            case "newterminal": current?.newTerminal()
            case "installext":
                if let ws = current, let pane = ws.pane(for: .tool(.extensions)) as? ExtensionsPane,
                   let ext = pane.model.results.first(where: { $0.title == arg || $0.id == arg }) {
                    pane.model.install(ext)
                } else {
                    NSLog("Utopia: no extension named \(arg) in the results")
                }
            case "click":
                // A click delivered to the window as the system would deliver it,
                // without touching the real pointer. x,y are from the top left.
                let p = arg.split(separator: ",").compactMap { Double($0) }
                if p.count == 2, let content = window.contentView {
                    let point = NSPoint(x: p[0], y: Double(content.bounds.height) - p[1])
                    func event(_ type: NSEvent.EventType) -> NSEvent? {
                        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                    }
                    if let down = event(.leftMouseDown), let up = event(.leftMouseUp) {
                        NSApp.postEvent(up, atStart: false)
                        window.sendEvent(down)
                    }
                }
            case "dragdrop":
                // The drop half of dragging a pane: where a pane dropped at x,y
                // (from the dock's top left) would land, and the move itself.
                let parts = arg.split(separator: ",").map(String.init)
                if parts.count == 3, let kind = PaneKind(rawValue: parts[0]), let x = Double(parts[1]), let y = Double(parts[2]), let ws = current {
                    let ref = ws.dock.model.allTabs.first { $0.kind == kind } ?? .tool(kind)
                    DockDrag.ref = ref
                    DockDrag.sourceGroupID = ws.dock.model.group(containing: ref)?.id
                    DockDrag.dock = ws.dock
                    ws.dock.beginDrag()
                    if let (target, rect) = ws.dock.dropTarget(at: NSPoint(x: x, y: y)) {
                        NSLog("Utopia: drop of \(kind.rawValue) lands on \(String(describing: target)) in \(NSStringFromRect(rect))")
                        ws.dock.performDrop(target)
                    } else {
                        NSLog("Utopia: no drop target at \(x),\(y)")
                    }
                    ws.dock.endDrag()
                }
            case "dock":
                let parts = arg.split(separator: ",").map(String.init)
                if parts.count == 2, let kind = PaneKind(rawValue: parts[0]), let ws = current {
                    let edge: DockEdge = ["left": .left, "right": .right, "top": .top, "bottom": .bottom][parts[1]] ?? .right
                    ws.showTool(kind)
                    ws.dock.model.dockAtRoot(edge: edge, with: .tool(kind))
                    ws.dock.rebuild()
                    ws.dockChanged()
                }
            case "split": current?.dock.splitActive(arg == "down" ? .bottom : .right)
            case "claude": sendSelectionToClaude()
            case "switch": if let i = Int(arg) { switchToIndex(i - 1) }
            case "close": closeActiveTab()
            case "tree":
                func dump(_ v: NSView, _ depth: Int) {
                    guard depth < 7 else { return }
                    NSLog("%@%@ frame=%@ hidden=%d", String(repeating: "  ", count: depth), String(describing: type(of: v)), NSStringFromRect(v.frame), v.isHidden ? 1 : 0)
                    v.subviews.forEach { dump($0, depth + 1) }
                }
                if let dock = current?.dock { dump(dock, 0) }
            case "capture":
                // A picture of this window alone, exactly as it is on screen.
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", arg]
                try? task.run()
                task.waitUntilExit()
            case "wait": delay = Double(arg) ?? 1
            case "snapshot": snapshot(to: arg)
            case "quit":
                NSApp.terminate(nil)
                return
            default: NSLog("Utopia: unknown script step \(step)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { next() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { next() }
    }

    /// Writes a picture of the window's contents to a PNG file.
    private func snapshot(to path: String) {
        guard let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
