import AppKit
import SwiftTerm

/// A terminal running the user's login shell in the workspace folder.
class TerminalPane: Pane {
    private(set) var terminal: LocalProcessTerminalView
    private let container = FlippedView()
    private var notice: NSView?
    /// Where the shell starts; the workspace folder unless set.
    var directory: String?
    private(set) var started = false
    private(set) var startedAt: Date?
    private var shellTitle: String?
    /// Text waiting to be typed once the program is ready for it.
    var queued: [String] = []
    /// A name given by whoever asked for the terminal (an extension, a debugger).
    var fixedTitle: String?
    /// A program to run in place of the login shell.
    var customLaunch: (executable: String, args: [String])?
    var extraEnvironment: [String: String] = [:]

    override init(workspace: WorkspaceController, ref: PaneRef) {
        terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        super.init(workspace: workspace, ref: ref)
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: container)
        install()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    private var events: TerminalEvents?

    private func install() {
        let events = TerminalEvents(pane: self)
        self.events = events
        terminal.processDelegate = events
        container.addSubview(terminal)
        layoutViews()
    }

    override var view: NSView { container }
    override var title: String { fixedTitle ?? shellTitle ?? ref.defaultTitle }
    override func focus() { view.window?.makeFirstResponder(terminal) }

    var shell: String { ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh" }

    /// The program and arguments this pane runs.
    var launch: (executable: String, args: [String]) { customLaunch ?? (shell, ["-l"]) }

    /// Types text once the shell has had a moment to start.
    func typeWhenReady(_ text: String) {
        start()
        let wait = max(0, 1.2 - Date().timeIntervalSince(startedAt ?? Date()))
        if wait == 0 {
            type(text)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.type(text) }
        }
    }

    /// What to do when the program ends. A plain terminal closes its tab.
    func ended(exitCode: Int32?) {
        workspace.requestClose([ref])
    }

    @objc private func layoutViews() {
        let b = container.bounds
        terminal.frame = b.insetBy(dx: 6, dy: 4)
        notice?.frame = NSRect(x: 0, y: max(0, b.height - 40), width: b.width, height: 40)
    }

    /// Whether the program starts as soon as the pane is first shown.
    var startsOnShow: Bool { true }

    override func didShow() {
        layoutViews()
        if startsOnShow { start() }
    }

    /// The view the pane's subviews live in, for subclasses that add their own.
    var holder: NSView { container }

    func start() {
        guard !started else { return }
        willStart()
        started = true
        startedAt = Date()
        let environment = TerminalPane.environment(shell: shell, extra: extraEnvironment)
        let (executable, args) = launch
        terminal.startProcess(executable: executable, args: args, environment: environment,
                              execName: nil, currentDirectory: directory ?? workspace.path)
    }

    /// What a program started in a terminal is given as its environment.
    static func environment(shell: String, extra: [String: String] = [:]) -> [String] {
        var environment = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        environment.append("SHELL=\(shell)")
        environment.append("TERM_PROGRAM=Utopia")
        for (key, value) in extra { environment.append("\(key)=\(value)") }
        return environment
    }

    /// Starts the program again in a fresh terminal.
    func restart() {
        notice?.removeFromSuperview()
        notice = nil
        terminal.removeFromSuperview()
        terminal = LocalProcessTerminalView(frame: container.bounds)
        install()
        applyTheme()
        started = false
        start()
        focus()
    }

    /// Called just before the program starts.
    func willStart() {}

    func showNotice(_ message: String, button: String, action: @escaping () -> Void) {
        notice?.removeFromSuperview()
        let bar = FlippedView()
        bar.fill = T[.sidebarBg]
        let label = makeLabel(message, size: 12, color: T[.sidebarFg])
        label.frame = NSRect(x: 12, y: 12, width: 2000, height: 16)
        bar.addSubview(label)
        let b = ActionButton(title: button, onClick: action)
        b.frame.origin = NSPoint(x: 12 + label.intrinsicContentSize.width + 12, y: 9)
        bar.addSubview(b)
        container.addSubview(bar)
        notice = bar
        layoutViews()
    }

    override func applyTheme() {
        let theme = T
        container.fill = theme[.termBg]
        terminal.nativeBackgroundColor = theme[.termBg]
        terminal.nativeForegroundColor = theme[.termFg]
        terminal.caretColor = theme[.cursor]
        terminal.selectedTextBackgroundColor = theme[.selection]
        terminal.installColors(theme.ansi.map { color in
            let c = color.usingColorSpace(.sRGB) ?? color
            return SwiftTerm.Color(red: UInt16(c.redComponent * 65535), green: UInt16(c.greenComponent * 65535), blue: UInt16(c.blueComponent * 65535))
        })
        terminal.font = ThemeManager.shared.terminalFont
        terminal.needsDisplay = true
    }

    override func dispose() {
        terminal.processDelegate = nil
        if started { terminal.terminate() }
    }

    /// Types text at the prompt, as if on the keyboard.
    func type(_ text: String) {
        terminal.send(txt: text)
    }

    fileprivate func titleChanged(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        shellTitle = trimmed.isEmpty ? nil : String(trimmed.prefix(40))
        workspace.paneChanged(self)
    }

    fileprivate func processEnded(_ source: TerminalView, _ exitCode: Int32?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, source === self.terminal else { return }
            self.ended(exitCode: exitCode)
        }
    }
}

/// Receives the terminal's events and passes them to its pane. It is a
/// separate object because the delegate protocol belongs to the main actor,
/// and conforming a pane class to it would tie every pane method to that too.
private final class TerminalEvents: LocalProcessTerminalViewDelegate {
    nonisolated(unsafe) private weak var pane: TerminalPane?

    nonisolated init(pane: TerminalPane) {
        self.pane = pane
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        pane?.titleChanged(title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        pane?.processEnded(source, exitCode)
    }
}

/// Claude Code, running in the workspace folder. It is the same `claude`
/// the user runs in a terminal, so it uses their sign-in and settings.
final class ClaudePane: TerminalPane {
    private var prompt: StartPromptView?

    override var startsOnShow: Bool { AppState.shared.settings.claudeAutoStart }

    /// Until Claude Code is started, the pane offers a button instead of
    /// launching a session in every workspace that happens to show it.
    override func didShow() {
        super.didShow()
        if !started, prompt == nil { showPrompt() }
    }

    private func showPrompt() {
        let view = StartPromptView(title: "Claude Code", detail: "Runs in \(workspace.name), with your own sign-in.",
                                   button: "Start Claude Code") { [weak self] in
            self?.start()
            self?.focus()
        }
        view.pin(to: holder)
        prompt = view
    }

    override func willStart() {
        prompt?.removeFromSuperview()
        prompt = nil
    }

    override func applyTheme() {
        super.applyTheme()
        prompt?.applyTheme()
    }

    override var title: String { "Claude" }

    override var launch: (executable: String, args: [String]) {
        let command = AppState.shared.settings.claudeCommand.trimmingCharacters(in: .whitespaces)
        // An interactive login shell, so the PATH is the one a terminal has.
        return (shell, ["-l", "-i", "-c", command.isEmpty ? "claude" : command])
    }

    override func ended(exitCode: Int32?) {
        queued = []
        let message: String
        if exitCode == 127 {
            message = "The claude command was not found. Install Claude Code, or set the command in Settings."
        } else {
            message = "Claude Code has ended."
        }
        showNotice(message, button: "Start Again") { [weak self] in self?.restart() }
    }

    /// Text sent before Claude Code is ready to read it would be lost, so it
    /// waits a few seconds after launch.
    override func type(_ text: String) {
        start()
        let age = Date().timeIntervalSince(startedAt ?? Date())
        let wait = max(0, 4 - age)
        if wait == 0, queued.isEmpty {
            super.type(text)
            focus()
            return
        }
        queued.append(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, !self.queued.isEmpty else { return }
            let all = self.queued.joined()
            self.queued = []
            self.typeNow(all)
        }
    }

    private func typeNow(_ text: String) {
        super.type(text)
        focus()
    }
}

/// A title, a line of explanation and one button, centred in a pane.
final class StartPromptView: FlippedView {
    private let titleLabel: NSTextField
    private let detailLabel: NSTextField
    private let button: ActionButton

    init(title: String, detail: String, button: String, action: @escaping () -> Void) {
        titleLabel = makeLabel(title, size: 15, weight: .semibold)
        detailLabel = makeLabel(detail, size: 12)
        self.button = ActionButton(title: button, onClick: action)
        super.init(frame: .zero)
        titleLabel.alignment = .center
        detailLabel.alignment = .center
        self.button.controlSize = .large
        self.button.font = .systemFont(ofSize: 13)
        self.button.sizeToFit()
        // With no title for it, there is nothing to press.
        self.button.isHidden = button.isEmpty
        [titleLabel, detailLabel, self.button].forEach(addSubview)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyTheme() {
        fill = T[.termBg]
        titleLabel.textColor = T[.termFg]
        detailLabel.textColor = T[.muted]
    }

    override func layout() {
        super.layout()
        let b = bounds
        let y = max(30, b.height * 0.3)
        titleLabel.frame = NSRect(x: 10, y: y, width: max(0, b.width - 20), height: 20)
        detailLabel.frame = NSRect(x: 10, y: y + 26, width: max(0, b.width - 20), height: 16)
        button.frame.origin = NSPoint(x: ((b.width - button.frame.width) / 2).rounded(), y: y + 58)
    }
}
