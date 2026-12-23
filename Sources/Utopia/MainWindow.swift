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
    private var allianceWindow: NSWindow?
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
        center.addObserver(self, selector: #selector(extensionsChanged), name: .extensionsChanged, object: nil)
        center.addObserver(self, selector: #selector(updateChanged), name: .updateChanged, object: nil)
        center.addObserver(self, selector: #selector(updateChanged), name: .allianceChanged, object: nil)

        // A click anywhere in a dock, in this window or a pane window, tells
        // that dock which of its groups the user is working in.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let content = event.window?.contentView, let frame = content.superview {
                let hit = content.hitTest(frame.convert(event.locationInWindow, from: nil))
                var view = hit
                while let current = view {
                    if let dock = current as? DockView {
                        dock.noteClick(in: hit)
                        self?.current?.extensionHost.views.refresh()
                        break
                    }
                    view = current.superview
                }
            }
            return event
        }

        // Commands that extensions add are offered in the command palette.
        commandSources.append { [weak self] in
            guard let ws = self?.current else { return [] }
            return ws.extensionHost.commands.map { command in
                PaletteItem(title: command.title, subtitle: "Extension", symbol: "puzzlepiece.extension") {
                    ws.extensionHost.run(command: command.id)
                }
            }
        }
        // A run that starts by itself shows its pane in the workspace it is
        // for, if that workspace is open here.
        AlliancePrime.shared.paneOpener = { [weak self] path in
            guard let ws = self?.loaded.values.first(where: { $0.path == path }) else { return nil }
            ws.show(.tool(.remoteClaude), focus: false)
            return ws.pane(for: .tool(.remoteClaude)) as? RemoteClaudePane
        }
        scanProjects()
        themeChanged()
        layout()
        restore()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.pollBackground() }
        pollBackground()
    }

    // MARK: Layout and chrome

    /// The height of the strip beside the traffic lights. It comes from the
    /// window's style alone: while the window is being resized its
    /// `contentLayoutRect` still has the previous size, so measuring the
    /// title bar from that made the strip as tall as the window had grown.
    private static let titleHeight: CGFloat = {
        let content = NSRect(x: 0, y: 0, width: 800, height: 600)
        let frame = NSWindow.frameRect(forContentRect: content, styleMask: [.titled, .closable, .miniaturizable, .resizable])
        return max(30, frame.height - content.height)
    }()

    @objc private func layout() {
        let b = root.bounds
        let titleHeight = MainWindowController.titleHeight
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

    /// Extensions were installed, removed or switched: every open workspace starts afresh with the new set.
    @objc private func updateChanged() {
        refreshStatus()
    }

    @objc private func extensionsChanged() {
        loaded.values.forEach { $0.restartExtensions() }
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
            // Where this workspace's port on a worker stands.
            if let port = AlliancePrime.shared.statusSegment(for: ws.path, onClick: { [weak self] in self?.showPane(.alliance) }) {
                left.append(port)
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
        if let ws = current {
            let counts = ws.intelligence.counts
            if counts.errors + counts.warnings > 0 || !ws.intelligence.running.isEmpty {
                left.append(.init(text: "\(counts.errors)  ⚠ \(counts.warnings)", symbol: "xmark.circle") { [weak self] in
                    self?.showPane(.problems)
                })
            }
            if let progress = ws.intelligence.statusText {
                left.append(.init(text: progress, symbol: "gearshape.2", action: nil))
            }
            for item in ws.extensionHost.statusItems.values.sorted(by: { $0.priority > $1.priority }) where !item.text.isEmpty {
                let command = item.command
                right.append(.init(text: String(item.text.prefix(40)), symbol: nil, action: command == nil ? nil : { [weak ws] in
                    if let command { ws?.extensionHost.execute(command: command) }
                }))
            }
            if ws.debugger.isActive {
                left.append(.init(text: ws.debugger.state == .paused ? "Paused" : "Debugging", symbol: "ladybug") { [weak self] in
                    self?.showPane(.debug)
                })
            }
            let servers = ws.intelligence.running
            if !servers.isEmpty {
                right.append(.init(text: servers.joined(separator: " · "), symbol: "bolt.horizontal") { [weak self] in
                    self?.showPane(.output)
                })
            }
        }
        if let statusMessage { left.append(.init(text: statusMessage, symbol: "hourglass", action: nil)) }
        if let update = Updater.shared.statusSegment { right.append(update) }
        right.append(.init(text: T.name, symbol: "paintpalette") { [weak self] in self?.showThemePicker() })
        statusBar.left = left
        statusBar.right = right
    }

    // MARK: Called by workspaces

    func workspaceUpdated(_ ws: WorkspaceController) {
        branchInfo[ws.id] = (ws.git.branchLabel, ws.git.changed.count)
        refreshChrome()
        if ws === current { ws.extensionHost.activeEditorChanged(ws.activeEditor) }
    }

    func layoutChanged(in ws: WorkspaceController) {
        guard let i = records.firstIndex(where: { $0.id == ws.id }) else { return }
        remember(ws, at: i)
        state.save()
    }

    private func remember(_ ws: WorkspaceController, at i: Int) {
        records[i].layout = ws.snapshot()
        records[i].floats = ws.floatRecords()
        records[i].breakpoints = ws.breakpoints
    }

    func cursorMoved(in editor: EditorPane) {
        guard let ws = current, ws.activeEditor === editor else { return }
        refreshStatus()
        ws.extensionHost.activeEditorChanged(editor)
    }

    func setStatus(_ message: String?, busy: Bool = false) {
        statusMessage = message
        refreshStatus()
    }

    /// Clears a passing message, unless something else has replaced it since.
    func clearStatus(ifShowing message: String) {
        if statusMessage == message { setStatus(nil) }
    }

    /// Offers a list to choose from, filtered by what is typed. `onDismiss`
    /// runs when the list goes away without a choice.
    func pick(placeholder: String, items: [PaletteItem], onDismiss: (() -> Void)? = nil) {
        palette.show(in: root, placeholder: placeholder, onCancel: onDismiss) { query in
            items.filter { fuzzyMatches(query, $0.title) || fuzzyMatches(query, $0.subtitle) }
        }
    }

    /// Finds symbols anywhere in the workspace as their names are typed.
    func showWorkspaceSymbols() {
        guard let ws = current else { return }
        palette.showAsync(in: root, placeholder: "Go to a symbol in \(ws.name)") { [weak ws] query, done in
            guard let ws else {
                done([])
                return
            }
            ws.intelligence.askWorkspace(.workspaceSymbol, ["query": query]) { answers in
                var items: [PaletteItem] = []
                for answer in answers {
                    for symbol in (answer as? [[String: Any]] ?? []).prefix(200) {
                        guard let name = symbol["name"] as? String, let location = LSP.location(symbol["location"]) else { continue }
                        let path = LSP.path(location.uri) ?? ""
                        items.append(PaletteItem(title: name, subtitle: path.relative(to: ws.path),
                                                 symbol: SymbolKind.symbol(symbol["kind"] as? Int ?? 0)) {
                            ws.intelligence.open(uri: location.uri, range: location.range)
                        })
                    }
                }
                done(items)
            }
        }
    }

    /// Moves to the next or previous problem in the file being edited.
    func goToProblem(_ direction: Int) {
        guard let ws = current, let editor = ws.activeEditor else { return }
        let list = ws.intelligence.diagnostics(for: editor.uri)
        guard !list.isEmpty else {
            NSSound.beep()
            return
        }
        let here = editor.cursorPosition
        let line = here.line - 1
        let column = here.column - 1
        let target: Diagnostic
        if direction > 0 {
            target = list.first { ($0.line, $0.character) > (line, column) } ?? list[0]
        } else {
            target = list.last { ($0.line, $0.character) < (line, column) } ?? list[list.count - 1]
        }
        editor.goTo(line: target.line + 1, column: target.character)
        editor.assist.showHover(at: editor.offset(line: target.line, character: target.character))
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
            if let i = records.firstIndex(where: { $0.id == leaving.id }) { remember(leaving, at: i) }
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
            remember(ws, at: index)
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
        } else if kind == .alliance {
            showAllianceWindow()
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

    /// An alliance is this copy's, not a workspace's, so its pane can be
    /// shown with no workspace open too.
    private func showAllianceWindow() {
        if allianceWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "Alliance"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: AllianceView(alliance: .shared, pane: AlliancePaneModel()))
            w.center()
            allianceWindow = w
        }
        allianceWindow?.makeKeyAndOrderFront(nil)
    }

    /// The kind of pane in front, for checks: the active pane of the
    /// workspace, or the Alliance window when no workspace is open.
    var paneShowing: String? {
        if let ws = current { return ws.activeDock.activePane?.kind.rawValue }
        return allianceWindow?.isVisible == true ? PaneKind.alliance.rawValue : nil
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
        let inPaneWindow = current?.floats.contains { $0.window.isKeyWindow } ?? false
        guard window.isKeyWindow || inPaneWindow else {
            NSApp.keyWindow?.performClose(nil)
            return
        }
        guard let ws = current, let ref = ws.activeDock.activePane else { return }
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
        // The Alliance panes are left out. They belong to one workspace's
        // counterpart, not to every new workspace; and a Utopia from before
        // Alliance cannot read a layout that names them, and would start
        // with no settings at all if it met one here.
        let layout = DockLayout(root: ws.snapshot())
        for ref in layout.allTabs where ref.kind == .alliance || ref.kind == .remoteClaude {
            layout.remove(ref)
        }
        state.file.defaultLayout = layout.root
        state.save()
        setStatus("New workspaces will start with this layout")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.setStatus(nil) }
    }

    func resetLayout() {
        guard let ws = current else { return }
        ws.gatherFloats()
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
                return ws.allTabs.filter { $0.kind == .editor }.map { ref in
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
        // The menu bar is the list of commands; shortcuts shown are the current ones.
        var commands: [PaletteItem] = Keymap.shared.commands.map { command in
            PaletteItem(title: command.title, subtitle: command.path, hint: command.shortcut?.display ?? "") { command.perform() }
        }
        commands += extraCommands()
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

    /// Commands that are not in the menu bar, such as those extensions add.
    var commandSources: [() -> [PaletteItem]] = []

    private func extraCommands() -> [PaletteItem] {
        commandSources.flatMap { $0() }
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
        // What a worker runs for its prime ends with Utopia. A scripted run says yes.
        if AllianceWorker.shared.isBusy, ProcessInfo.processInfo.environment["UTOPIA_RUN"] == nil {
            let detail = "Claude Code is running here for the prime of this Mac's alliance. It ends when Utopia quits."
            if !Dialog.confirm("A program is running for the prime. Quit anyway?", detail, button: "Quit Anyway", destructive: true) {
                return false
            }
        }
        return true
    }

    func shutdown() {
        pollTimer?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
        for (id, ws) in loaded {
            if let i = records.firstIndex(where: { $0.id == id }) { remember(ws, at: i) }
            _ = ws.shutdown(force: true)
        }
        AllianceWorker.shared.endAll()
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
                let codes: [String: UInt16] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
                                               "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
                                               "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
                                               "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, ";": 41, "\\": 42, ",": 43,
                                               "/": 44, "n": 45, "m": 46, ".": 47, "`": 50]
                if let chars = parts.first,
                   let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: chars,
                                                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: codes[chars.lowercased()] ?? 0) {
                    let handled = NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
                    NSLog("Utopia: key \(arg) handled=\(handled)")
                }
            case "rebind":
                // "rebind:view.command-palette=cmd+shift+y"; an empty right side removes it.
                let parts = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                if parts.count == 2, Keymap.shared.command(parts[0]) != nil {
                    Keymap.shared.set(Shortcut(string: parts[1]), for: parts[0])
                    NSLog("Utopia: \(parts[0]) is now \(Keymap.shared.command(parts[0])?.shortcut?.display ?? "unbound")")
                } else {
                    NSLog("Utopia: no command \(parts.first ?? "")")
                }
            case "cursor":
                // "cursor:12,5" puts the insertion point on line 12, column 5 (both from 1).
                let p = arg.split(separator: ",").compactMap { Int($0) }
                if p.count == 2, let editor = current?.activeEditor {
                    let at = editor.offset(line: p[0] - 1, character: p[1] - 1)
                    editor.textView.setSelectedRange(NSRange(location: at, length: 0))
                    editor.textView.scrollRangeToVisible(NSRange(location: at, length: 0))
                }
            case "typechar":
                // Types text one character at a time, as the keyboard would.
                if let editor = current?.activeEditor {
                    for ch in arg { editor.textView.insertText(String(ch), replacementRange: editor.textView.selectedRange()) }
                }
            case "logline":
                if let editor = current?.activeEditor {
                    let lines = editor.text.components(separatedBy: "\n")
                    for n in arg.split(separator: ",").compactMap({ Int($0) }) where lines.indices.contains(n - 1) {
                        NSLog("%@", "Utopia: \(editor.path.lastPathComponent) line \(n): [\(lines[n - 1])]")
                    }
                }
            case "suggest": current?.activeEditor?.assist.requestCompletion(trigger: nil)
            case "accept": current?.activeEditor?.assist.accept()
            case "hover":
                if let editor = current?.activeEditor { editor.assist.showHover(at: editor.textView.selectedRange().location) }
            case "definition": current?.activeEditor?.assist.goTo(.definition)
            case "references": current?.activeEditor?.assist.findReferences()
            case "renameto": current?.activeEditor?.assist.rename(to: arg)
            case "format": current?.activeEditor?.assist.format()
            case "symbols": current?.activeEditor?.assist.showSymbols()
            case "wsymbols": showWorkspaceSymbols()
            case "actions":
                current?.activeEditor?.assist.codeActions { actions in
                    NSLog("Utopia: code actions: \(actions.map(\.0))")
                    if let n = Int(arg), actions.indices.contains(n) { actions[n].1() }
                }
            case "where":
                if let editor = current?.activeEditor {
                    let p = editor.cursorPosition
                    NSLog("Utopia: at \(editor.path.lastPathComponent):\(p.line):\(p.column) completing=\(editor.assist.isCompleting)")
                }
            case "problems":
                if let ws = current {
                    let c = ws.intelligence.counts
                    NSLog("Utopia: problems errors=\(c.errors) warnings=\(c.warnings) servers=\(ws.intelligence.running)")
                    for (uri, items) in ws.intelligence.allDiagnostics {
                        for d in items.prefix(6) {
                            NSLog("Utopia:   \((LSP.path(uri) ?? uri).lastPathComponent):\(d.line + 1):\(d.character + 1) [\(d.severity)] \(d.message.prefix(90))")
                        }
                    }
                }
            case "breakpoint":
                if let line = Int(arg), let editor = current?.activeEditor { editor.toggleBreakpoint(line: line) }
            case "debug":
                if let ws = current {
                    switch arg {
                    case "start": ws.debugger.start()
                    case "continue": ws.debugger.resume()
                    case "over": ws.debugger.stepOver()
                    case "in": ws.debugger.stepIn()
                    case "out": ws.debugger.stepOut()
                    case "stop": ws.debugger.stop()
                    case "state":
                        let d = ws.debugger
                        let top = d.frames.indices.contains(d.selectedFrame) ? d.frames[d.selectedFrame] : nil
                        NSLog("%@", "Utopia: debugger \(d.state.rawValue) reason=[\(d.stopReason)] frame=\(top.map { "\($0.name) \(($0.path ?? "").lastPathComponent):\($0.line)" } ?? "-") frames=\(d.frames.count) scopes=\(d.scopes.map(\.name))")
                        if let first = d.scopes.first {
                            d.children(of: first) {
                                NSLog("%@", "Utopia: locals \((first.children ?? []).prefix(8).map { "\($0.name)=\($0.value)" })")
                            }
                        }
                    default:
                        if arg.hasPrefix("eval ") { ws.debugger.evaluate(String(arg.dropFirst(5))) }
                    }
                }
            case "exthost":
                if let ws = current {
                    let host = ws.extensionHost
                    NSLog("%@", "Utopia: extension host running=\(host.isRunning) commands=\(host.commands.map(\.id)) status=\(host.statusItems.values.map(\.text))")
                    if arg.hasPrefix("run ") { host.run(command: String(arg.dropFirst(4))) }
                }
            case "output":
                if let ws = current {
                    let text = ws.intelligence.output.contents(arg)
                    NSLog("%@", "Utopia: output[\(arg)] \(text.suffix(600))")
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
            case "drag":
                // "drag:x1,y1,x2,y2" presses on the dock at the first point, moves to
                // the second and lets go, without touching the real pointer; ",alt"
                // holds ⌥. Points are from the dock's top left.
                let parts = arg.split(separator: ",").map(String.init)
                let p = parts.prefix(4).compactMap { Double($0) }
                if p.count == 4, let ws = current {
                    let flags: NSEvent.ModifierFlags = parts.dropFirst(4).contains("alt") ? [.option] : []
                    func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent? {
                        NSEvent.mouseEvent(with: type, location: ws.dock.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: flags,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                    }
                    // The press goes straight to the view under it: a window that is
                    // not the key window would keep a first click to itself.
                    if let down = event(.leftMouseDown, p[0], p[1]), let content = window.contentView, let frame = content.superview,
                       let hit = content.hitTest(frame.convert(down.locationInWindow, from: nil)) {
                        let later = [event(.leftMouseDragged, (p[0] + p[2]) / 2, (p[1] + p[3]) / 2),
                                     event(.leftMouseDragged, p[2], p[3]), event(.leftMouseUp, p[2], p[3])]
                        // The press comes from the run loop, as a real one does, and not
                        // from inside this step: work queued for the main thread waits for
                        // a step to end, but runs while a real press is being followed.
                        RunLoop.main.perform {
                            // The rest arrives while the press is followed, as a hand's
                            // would: halfway, the far point, then letting go.
                            for (i, next) in later.enumerated() {
                                let timer = Timer(timeInterval: 0.1 * Double(i + 1), repeats: false) { _ in
                                    if let next { NSApp.postEvent(next, atStart: false) }
                                }
                                RunLoop.main.add(timer, forMode: .common)
                            }
                            // A drag may replace the views it began in, and the dock must
                            // keep them until it ends. The pool takes away what the system
                            // would otherwise hold on to them with for a while by chance.
                            let kept = { [weak pressed = hit.superview] in pressed != nil }
                            autoreleasepool { hit.mouseDown(with: down) }
                            NSLog("%@", "Utopia: drag \(arg): the view pressed was kept=\(kept())")
                        }
                        delay = 1.5
                    }
                }
            case "themes":
                // "themes:label" logs the names of the themes on offer.
                NSLog("%@", "Utopia: themes[\(arg)] \(ThemeManager.shared.catalog.map(\.name).joined(separator: " | "))")
            case "stretch":
                // "stretch:x,y" logs the part of a line that a drag with ⌥ at that point
                // of the dock would move by itself, and shows it as holding ⌥ there does.
                let p = arg.split(separator: ",").compactMap { Double($0) }
                if p.count == 2, let ws = current {
                    ws.dock.layoutSubtreeIfNeeded()
                    let point = NSPoint(x: p[0], y: p[1])
                    let found = ws.dock.stretchRect(at: point).map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width)),\(Int($0.height))" }
                    ws.dock.showStretch(at: point)
                    NSLog("%@", "Utopia: stretch at \(arg) = \(found ?? "none")")
                }
            case "layout":
                // "layout:label" logs the tree's shape and where each group is on
                // screen, as kind=x,y,width,height from the dock's top left.
                if let ws = current {
                    ws.dock.layoutSubtreeIfNeeded()
                    let places = ws.dock.model.groups.map { group -> String in
                        let name = group.tabs.first?.kind.rawValue ?? "empty"
                        guard let view = ws.dock.groupViews[group.id] else { return "\(name)=?" }
                        let r = view.convert(view.bounds, to: ws.dock)
                        return "\(name)=\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))"
                    }
                    NSLog("%@", "Utopia: layout[\(arg)] \(ws.dock.model.root.outline) | \(places.joined(separator: " "))")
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
            case "split": current?.activeDock.splitActive(arg == "down" ? .bottom : .right)
            case "tearoff":
                if let ws = current, let kind = PaneKind(rawValue: arg), let ref = ws.allTabs.first(where: { $0.kind == kind }) {
                    ws.moveToNewWindow(ref)
                    NSLog("Utopia: pane windows now \(ws.floats.count)")
                }
            case "floatdrop":
                // Drops a pane from wherever it is onto the middle of the first pane window.
                if let ws = current, let kind = PaneKind(rawValue: arg), let ref = ws.allTabs.first(where: { $0.kind == kind }),
                   let float = ws.floats.first, let source = ws.dock(holding: ref) {
                    DockDrag.ref = ref
                    DockDrag.sourceGroupID = source.model.group(containing: ref)?.id
                    DockDrag.dock = source
                    ws.beginPaneDrag()
                    let b = float.dock.bounds
                    if let (target, _) = float.dock.dropTarget(at: NSPoint(x: b.midX, y: b.midY)) {
                        float.dock.performDrop(target)
                    }
                    ws.endPaneDrag(ref, from: source, at: .zero, dropped: true)
                    DockDrag.ref = nil
                    DockDrag.dock = nil
                    NSLog("Utopia: pane window holds \(float.dock.model.allTabs.map { $0.kind.rawValue })")
                }
            case "floatcapture":
                if let float = current?.floats.first {
                    let task = Process()
                    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    task.arguments = ["-x", "-o", "-l", "\(float.window.windowNumber)", arg]
                    try? task.run()
                    task.waitUntilExit()
                }
            case "gather":
                current?.gatherFloats()
                NSLog("Utopia: pane windows now \(current?.floats.count ?? -1)")
            case "claude": sendSelectionToClaude()
            case "switch": if let i = Int(arg) { switchToIndex(i - 1) }
            case "close": closeActiveTab()
            case "tree":
                func dump(_ v: NSView, _ depth: Int) {
                    guard depth < 7 else { return }
                    NSLog("%@%@ frame=%@ hidden=%d", String(repeating: "  ", count: depth), String(describing: type(of: v)), NSStringFromRect(v.frame), v.isHidden ? 1 : 0)
                    v.subviews.forEach { dump($0, depth + 1) }
                }
                if let kind = PaneKind(rawValue: arg), let ws = current, let ref = ws.allTabs.first(where: { $0.kind == kind }) {
                    // One pane's views, to any depth, with each table's row count.
                    func deep(_ v: NSView, _ depth: Int) {
                        let rows = (v as? NSTableView).map { " rows=\($0.numberOfRows) columns=\($0.tableColumns.map { Int($0.width) })" } ?? ""
                        NSLog("%@%@ frame=%@ hidden=%d%@", String(repeating: "  ", count: depth), String(describing: type(of: v)), NSStringFromRect(v.frame), v.isHidden ? 1 : 0, rows)
                        if depth < 12 { v.subviews.forEach { deep($0, depth + 1) } }
                    }
                    deep(ws.paneView(for: ref), 0)
                } else if let dock = current?.dock { dump(dock, 0) }
            case "capture":
                // A picture of this window alone, exactly as it is on screen.
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", arg]
                try? task.run()
                task.waitUntilExit()
            case "update":
                // "update:check" looks quietly, "update:ask" as Check for Updates
                // does, "update:install" restarts into a downloaded version.
                switch arg {
                case "check": Updater.shared.check(asked: false)
                case "ask": Updater.shared.check(asked: true)
                case "install": Updater.shared.restartToInstall()
                default: NSLog("%@", "Utopia: update state: \(Updater.shared.stateForLog)")
                }
            case "scrollend":
                // Scrolls the active pane's first scrolling area to its end.
                func scroller(in view: NSView) -> NSScrollView? {
                    if let found = view as? NSScrollView { return found }
                    for child in view.subviews { if let found = scroller(in: child) { return found } }
                    return nil
                }
                if let ws = current, let ref = ws.activeDock.activePane,
                   let scroll = scroller(in: ws.paneView(for: ref)), let document = scroll.documentView {
                    document.scroll(NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentSize.height)))
                }
            case "frame":
                // "frame:x,y,w,h" moves and sizes the window, from the bottom left of the main screen.
                let p = arg.split(separator: ",").compactMap { Double($0) }
                if p.count == 4 { window.setFrame(NSRect(x: p[0], y: p[1], width: p[2], height: p[3]), display: true) }
            case "minimize": window.miniaturize(nil)
            case "restore": window.deminiaturize(nil)
            case "zoom": window.performZoom(nil)
            case "fullscreen": window.toggleFullScreen(nil)
            case "chrome":
                // Where the bars and the dock are, to check that they fit the window.
                NSLog("%@", "Utopia: chrome[\(arg)] window=\(Int(window.frame.height)) bar=\(Int(topBar.frame.height)) dock=\(Int(dockHolder.frame.minY))+\(Int(dockHolder.frame.height)) status=\(Int(statusBar.frame.minY)) layoutRect=\(Int(window.contentLayoutRect.height))")
            case "sheet":
                // Presses a button, by its title, in the question the window is asking.
                func button(in view: NSView?) -> NSButton? {
                    guard let view else { return nil }
                    if let found = view as? NSButton, found.title == arg { return found }
                    for child in view.subviews { if let found = button(in: child) { return found } }
                    return nil
                }
                let found = button(in: window.attachedSheet?.contentView)
                NSLog("%@", "Utopia: sheet \(arg): \(found == nil ? "no such button" : "pressed")")
                found?.performClick(nil)
            case "extension": extensionStep(arg)
            case "rightclick": rightClickStep(arg)
            case "alliance": allianceStep(arg)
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
