import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: MainWindowController!
    private var pendingPaths: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = ThemeManager.shared
        // Language servers and extensions need the PATH a terminal would have.
        Shell.load()
        ExtensionCatalog.registerLanguages()
        controller = MainWindowController()
        let menu = buildMenu()
        NSApp.mainMenu = menu
        Keymap.shared.register(menu: menu)
        controller.show()
        Updater.shared.start()
        AllianceWorker.shared.start()
        AlliancePrime.shared.start()
        Alliance.shared.start()
        // A scripted check run stays in the background instead of taking the keyboard.
        let scripted = ProcessInfo.processInfo.environment["UTOPIA_RUN"] != nil
        if !scripted { NSApp.activate(ignoringOtherApps: true) }

        // Folders and files named on the command line are opened too.
        let arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        (pendingPaths + arguments).forEach { controller.openPath($0) }
        pendingPaths = []
        if let script = ProcessInfo.processInfo.environment["UTOPIA_RUN"] {
            controller.runScript(script)
        }
        // Loading the grammars takes a moment; do it before the first file needs them.
        Core.background { _ = Core.highlight(text: "let x = 1\n", path: "warm.swift", themeID: T.id) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let paths = urls.filter(\.isFileURL).map(\.path)
        if controller == nil {
            pendingPaths += paths
        } else {
            paths.forEach { controller.openPath($0) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if controller.confirmQuit() { return .terminateNow }
        Updater.shared.quitCancelled()
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
        // Last, so that everything is saved before a new version is put in place.
        Updater.shared.installOnQuit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Menu

    private func standard(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command], tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        return item
    }

    private func editor() -> EditorPane? { controller.current?.activeEditor }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        let c = controller!
        func top(_ title: String, _ build: (NSMenu) -> Void) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            menu.autoenablesItems = true
            build(menu)
            item.submenu = menu
            main.addItem(item)
        }

        top("Utopia") { m in
            m.addItem(standard("About Utopia", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
            m.add("Check for Updates…") { Updater.shared.check(asked: true) }
            m.addSeparator()
            m.add("Settings…", key: ",") { c.showPane(.settings) }
            m.add("Keyboard Shortcuts…", key: ",", modifiers: [.command, .option]) { c.showPane(.keys) }
            m.add("Choose Theme…", key: "t", modifiers: [.command, .control]) { c.showThemePicker() }
            m.addSeparator()
            m.addItem(standard("Hide Utopia", #selector(NSApplication.hide(_:)), "h"))
            m.addItem(standard("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
            m.addItem(standard("Show All", #selector(NSApplication.unhideAllApplications(_:))))
            m.addSeparator()
            m.addItem(standard("Quit Utopia", #selector(NSApplication.terminate(_:)), "q"))
        }

        top("File") { m in
            m.add("New File…", key: "n") { c.newFile() }
            m.add("Open File by Name…", key: "p") { c.showQuickOpen() }
            m.addSeparator()
            m.add("Save", key: "s") { [weak self] in self?.editor()?.save() }
            m.add("Save All", key: "s", modifiers: [.command, .option]) { c.current?.saveAll() }
            m.addSeparator()
            m.add("Close Tab", key: "w") { c.closeActiveTab() }
            m.add("Close Workspace", key: "W") { c.closeCurrentWorkspace() }
        }

        top("Edit") { m in
            m.addItem(standard("Undo", Selector(("undo:")), "z"))
            m.addItem(standard("Redo", Selector(("redo:")), "Z"))
            m.addSeparator()
            m.addItem(standard("Cut", #selector(NSText.cut(_:)), "x"))
            m.addItem(standard("Copy", #selector(NSText.copy(_:)), "c"))
            m.addItem(standard("Paste", #selector(NSText.paste(_:)), "v"))
            m.addItem(standard("Select All", #selector(NSText.selectAll(_:)), "a"))
            m.addSeparator()
            let find = #selector(NSResponder.performTextFinderAction(_:))
            m.addItem(standard("Find…", find, "f", tag: NSTextFinder.Action.showFindInterface.rawValue))
            m.addItem(standard("Find and Replace…", find, "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue))
            m.addItem(standard("Find Next", find, "g", tag: NSTextFinder.Action.nextMatch.rawValue))
            m.addItem(standard("Find Previous", find, "G", tag: NSTextFinder.Action.previousMatch.rawValue))
            m.addItem(standard("Use Selection for Find", find, "e", tag: NSTextFinder.Action.setSearchString.rawValue))
            m.add("Find in Files…", key: "F") { c.findInFiles() }
            m.addSeparator()
            m.add("Go to Line…", key: "l") { [weak self] in self?.editor()?.promptGoToLine() }
            m.add("Toggle Comment", key: "/") { [weak self] in self?.editor()?.toggleComment() }
            m.add("Indent Lines", key: "]") { [weak self] in self?.editor()?.shiftLines(indent: true) }
            m.add("Outdent Lines", key: "[") { [weak self] in self?.editor()?.shiftLines(indent: false) }
        }

        top("View") { m in
            m.add("Command Palette…", key: "P") { c.showCommandPalette() }
            m.addSeparator()
            m.add("Explorer", key: "E") { c.showPane(.explorer) }
            m.add("Search") { c.showPane(.search) }
            m.add("Changes", key: "G", modifiers: [.control]) { c.showPane(.sourceControl) }
            m.add("Git Graph", key: "g", modifiers: [.command, .option]) { c.showPane(.gitGraph) }
            m.add("Terminal", key: "`", modifiers: [.control]) { c.current?.showTerminal() }
            m.add("Claude", key: "\u{1b}", modifiers: [.command]) { c.showPane(.claude) }
            m.addSeparator()
            m.add("Split Right", key: "\\") { c.current?.activeDock.splitActive(.right) }
            m.add("Split Down", key: "\\", modifiers: [.command, .option]) { c.current?.activeDock.splitActive(.bottom) }
            m.add("Next Tab", key: "}") { c.current?.activeDock.cycleTab(1) }
            m.add("Previous Tab", key: "{") { c.current?.activeDock.cycleTab(-1) }
            m.add("Move Tab to New Window", key: "n", modifiers: [.command, .control]) {
                if let ws = c.current, let ref = ws.activeDock.activePane { ws.moveToNewWindow(ref) }
            }
            m.add("Bring All Panes Back to This Window") { c.current?.gatherFloats() }
            m.addSeparator()
            m.add("Use This Layout for New Workspaces") { c.saveLayoutAsDefault() }
            m.add("Reset Layout") { c.resetLayout() }
            m.addSubmenu("Workspace Bar") { sub in
                for (title, value) in [("Top", "top"), ("Left", "left"), ("Right", "right"), ("Hidden", "hidden")] {
                    sub.add(title) { AppState.shared.update { $0.workspaceBar = value } }
                }
            }
            m.addSeparator()
            m.add("Bigger Text", key: "=") { AppState.shared.update { $0.fontSize = min(32, $0.fontSize + 1) } }
            m.add("Smaller Text", key: "-") { AppState.shared.update { $0.fontSize = max(8, $0.fontSize - 1) } }
            m.add("Use My Own Text Colours") { AppState.shared.update { $0.overrides.enabled.toggle() } }
            m.addSeparator()
            m.addItem(standard("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        }

        top("Go") { m in
            let assist = { [weak self] in self?.editor()?.assist }
            m.add("Go to Definition", key: "\u{F70F}", modifiers: []) { assist()?.goTo(.definition) }
            m.add("Go to Type Definition") { assist()?.goTo(.typeDefinition) }
            m.add("Go to Implementation", key: "\u{F70F}", modifiers: [.command]) { assist()?.goTo(.implementation) }
            m.add("Find References", key: "\u{F70F}", modifiers: [.shift]) { assist()?.findReferences() }
            m.addSeparator()
            m.add("Go to Symbol in File…", key: "o", modifiers: [.command, .control]) { assist()?.showSymbols() }
            m.add("Go to Symbol in Workspace…", key: "t") { c.showWorkspaceSymbols() }
            m.add("Go Back", key: "-", modifiers: [.control]) { c.current?.intelligence.goBack() }
            m.add("Go Forward", key: "_", modifiers: [.control]) { c.current?.intelligence.goForward() }
            m.addSeparator()
            m.add("Next Problem", key: "\u{F70B}", modifiers: []) { c.goToProblem(1) }
            m.add("Previous Problem", key: "\u{F70B}", modifiers: [.shift]) { c.goToProblem(-1) }
            m.addSeparator()
            m.add("Suggest Completions", key: " ", modifiers: [.control]) { assist()?.requestCompletion(trigger: nil) }
            m.add("Show Hover", key: "i", modifiers: [.command, .option]) {
                if let e = self.editor() { e.assist.showHover(at: e.textView.selectedRange().location) }
            }
            m.add("Rename Symbol…", key: "\u{F705}", modifiers: []) { assist()?.rename() }
            m.add("Quick Fix…", key: ".") { assist()?.showCodeActions() }
            m.add("Format Document", key: "F", modifiers: [.option]) { assist()?.format() }
            m.addSeparator()
            m.add("Problems", key: "M") { c.showPane(.problems) }
            m.add("Output", key: "U") { c.showPane(.output) }
            m.add("Restart Language Servers") { c.current?.intelligence.restart() }
        }

        top("Debug") { m in
            let debugger = { c.current?.debugger }
            m.add("Start or Continue", key: "\u{F708}", modifiers: []) { debugger()?.startOrContinue() }
            m.add("Stop", key: "\u{F708}", modifiers: [.shift]) { debugger()?.stop() }
            m.add("Restart", key: "\u{F708}", modifiers: [.command, .shift]) { debugger()?.restart() }
            m.add("Pause", key: "\u{F709}", modifiers: []) { debugger()?.pause() }
            m.addSeparator()
            m.add("Step Over", key: "\u{F70D}", modifiers: []) { debugger()?.stepOver() }
            m.add("Step Into", key: "\u{F70E}", modifiers: []) { debugger()?.stepIn() }
            m.add("Step Out", key: "\u{F70E}", modifiers: [.shift]) { debugger()?.stepOut() }
            m.addSeparator()
            m.add("Toggle Breakpoint", key: "\u{F70C}", modifiers: []) { [weak self] in
                if let e = self?.editor() { e.toggleBreakpoint(line: e.cursorPosition.line) }
            }
            m.add("Remove All Breakpoints") {
                guard let ws = c.current else { return }
                let files = Array(ws.breakpoints.keys)
                ws.breakpoints = [:]
                files.forEach { ws.breakpointsChanged(in: $0) }
                ws.editors.forEach { $0.gutterNeedsDisplay() }
            }
            m.addSeparator()
            m.add("Show Debug Pane", key: "D") { c.showPane(.debug) }
        }

        top("Extensions") { m in
            m.add("Browse and Manage Extensions…", key: "X") { c.showPane(.extensions) }
            m.add("Restart Extensions") { c.current?.extensionHost.restart() }
            m.add("Show Extension Output") {
                guard let ws = c.current else { return }
                ws.showTool(.output)
                (ws.pane(for: .tool(.output)) as? OutputPane)?.select("Extensions")
            }
            m.add("Open Extension Settings File") {
                let path = ExtensionSettings.userFile
                if !FileManager.default.fileExists(atPath: path) {
                    try? "{\n}\n".write(toFile: path, atomically: true, encoding: .utf8)
                }
                c.current?.openFile(path)
            }
        }

        top("Workspace") { m in
            m.add("Switch Workspace…", key: "r", modifiers: [.control]) { c.showWorkspaceSwitcher() }
            m.add("Next Workspace", key: "\u{F703}", modifiers: [.command, .control]) { c.cycleWorkspace(1) }
            m.add("Previous Workspace", key: "\u{F702}", modifiers: [.command, .control]) { c.cycleWorkspace(-1) }
            m.addSeparator()
            m.add("Open Folder…", key: "o") { c.addFolder() }
            m.add("Clone Repository…", key: "O") { c.cloneRepository() }
            m.add("Add Projects Folder…") { c.addProjectsRoot() }
            m.addSeparator()
            for n in 1...9 {
                m.add("Go to Workspace \(n)", key: "\(n)") { c.switchToIndex(n - 1) }
            }
        }

        top("Git") { m in
            let git = { (args: [String], status: String) in
                c.current?.git(args, status: status)
            }
            m.add("Fetch") { git(["fetch", "--all", "--prune"], "Fetching…") }
            m.add("Pull") { git(["pull"], "Pulling…") }
            m.add("Push") { git(["push"], "Pushing…") }
            m.addSeparator()
            m.add("Stage All Changes") { git(["add", "-A"], "Staging…") }
            m.add("Stash Changes") { git(["stash", "push", "--include-untracked"], "Stashing…") }
            m.add("Pop Latest Stash") { git(["stash", "pop"], "Applying the stash…") }
            m.addSeparator()
            m.add("Show Git Graph") { c.showPane(.gitGraph) }
            m.add("Show Changes") { c.showPane(.sourceControl) }
        }

        top("Terminal") { m in
            m.add("New Terminal", key: "~", modifiers: [.control]) { c.current?.newTerminal() }
            m.add("Show Terminal") { c.current?.showTerminal() }
        }

        top("Claude") { m in
            m.add("Show Claude") { c.showPane(.claude) }
            m.add("Send Selection or File to Claude", key: "k", modifiers: [.command, .option]) { c.sendSelectionToClaude() }
            m.add("Start Claude Again") {
                guard let ws = c.current else { return }
                ws.showTool(.claude)
                (ws.pane(for: .tool(.claude)) as? ClaudePane)?.restart()
            }
        }

        top("Alliance") { m in
            m.add("Show Alliance") { c.showPane(.alliance) }
            m.add("Check Ports Now") { AlliancePrime.shared.checkNow() }
            m.addSeparator()
            m.add("Claude on the Worker") { c.showPane(.remoteClaude) }
            m.add("End Claude on the Worker") {
                if let ws = c.current { AlliancePrime.shared.end(workspace: ws.path) }
            }
            m.add("Start a Port Now") {
                if let ws = c.current { AlliancePrime.shared.startRun(workspace: ws.path) }
            }
        }

        top("Window") { m in
            m.addItem(standard("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
            m.addItem(standard("Zoom", #selector(NSWindow.performZoom(_:))))
            NSApp.windowsMenu = m
        }

        top("Help") { m in
            m.add("Keyboard Shortcuts in the Command Palette") { c.showCommandPalette() }
            NSApp.helpMenu = m
        }
        return main
    }
}
