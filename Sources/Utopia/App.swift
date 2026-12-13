import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: MainWindowController!
    private var pendingPaths: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = ThemeManager.shared
        controller = MainWindowController()
        NSApp.mainMenu = buildMenu()
        controller.show()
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
        controller.confirmQuit() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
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
            m.addSeparator()
            m.add("Settings…", key: ",") { c.showPane(.settings) }
            m.add("Extensions…") { c.showPane(.extensions) }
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
            m.add("Split Right", key: "\\") { c.current?.dock.splitActive(.right) }
            m.add("Split Down", key: "\\", modifiers: [.command, .option]) { c.current?.dock.splitActive(.bottom) }
            m.add("Next Tab", key: "}") { c.current?.dock.cycleTab(1) }
            m.add("Previous Tab", key: "{") { c.current?.dock.cycleTab(-1) }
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
