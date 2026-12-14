import AppKit
import SwiftTerm

/// The pane "Claude on <worker>": Claude Code running in this workspace's
/// counterpart on a worker, shown and typed into here like any terminal.
///
/// The program and its terminal are the worker's. This pane only draws the
/// text the worker passes on and sends back what is typed. Showing it starts
/// nothing: it looks for a terminal already running in the counterpart, and
/// otherwise offers a button.
final class RemoteClaudePane: Pane {
    /// What the pane has to show for itself.
    enum Showing: Equatable {
        /// It has not asked the worker yet.
        case nothing
        case noCounterpart
        /// The worker, by name, is not connected.
        case unreachable(String)
        /// Nothing is running in the counterpart on this worker.
        case idle(String)
        case starting(String)
        /// It shows this terminal of the worker's.
        case attached(String)
        /// The program it showed has ended, on this worker.
        case ended(String)
        /// It could not be started on this worker, for this reason.
        case failed(String, String)

        var name: String {
            switch self {
            case .nothing: return "nothing"
            case .noCounterpart: return "noCounterpart"
            case .unreachable: return "unreachable"
            case .idle: return "idle"
            case .starting: return "starting"
            case .attached: return "attached"
            case .ended: return "ended"
            case .failed: return "failed"
            }
        }
    }

    private(set) var showing: Showing = .nothing
    private(set) var cols = 80
    private(set) var rows = 24
    /// The newest of what the pane has been given to draw, for checks.
    private(set) var fed: [UInt8] = []

    private let container = FlippedView()
    private let terminal = TerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
    private var events: RemoteTerminalEvents?
    private var prompt: StartPromptView?
    private var notice: NSView?

    override init(workspace: WorkspaceController, ref: PaneRef) {
        super.init(workspace: workspace, ref: ref)
        let events = RemoteTerminalEvents(pane: self)
        self.events = events
        terminal.terminalDelegate = events
        terminal.isHidden = true
        container.addSubview(terminal)
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: container)
        AlliancePrime.shared.register(self)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var view: NSView { container }

    override var title: String {
        "Claude on \(AlliancePrime.shared.workerName(of: workspace.path) ?? "the Worker")"
    }

    override func focus() {
        view.window?.makeFirstResponder(terminal.isHidden ? container : terminal)
    }

    override func didShow() {
        layoutViews()
        if showing == .nothing { AlliancePrime.shared.attach(workspace: workspace.path, to: self) }
    }

    @objc private func layoutViews() {
        let b = container.bounds
        terminal.frame = b.insetBy(dx: 6, dy: 4)
        notice?.frame = NSRect(x: 0, y: max(0, b.height - 40), width: b.width, height: 40)
    }

    // MARK: What it shows

    /// Changes what the pane shows. Called by `AlliancePrime`.
    func show(_ next: Showing) {
        showing = next
        prompt?.removeFromSuperview()
        prompt = nil
        notice?.removeFromSuperview()
        notice = nil
        let prime = AlliancePrime.shared
        let path = workspace.path
        switch next {
        case .nothing:
            terminal.isHidden = true
        case .noCounterpart:
            ask("No counterpart", "This workspace has no counterpart. Choose one in the Alliance pane.", "Show Alliance") { [weak self] in
                self?.workspace.showTool(.alliance)
            }
        case .unreachable(let worker):
            ask("Claude on \(worker)", "\(worker) is not reachable.", "") {}
        case .idle(let worker):
            let folder = prime.counterpart(of: path)?.name ?? "the counterpart"
            ask("Claude on \(worker)", "Runs in \(folder) on \(worker), with the sign-in and settings it has there.",
                "Start Claude on \(worker)") { [weak self] in
                guard let self else { return }
                prime.open(workspace: path, instruction: nil, in: self)
            }
        case .starting(let worker):
            ask("Claude on \(worker)", "Starting…", "") {}
        case .attached:
            terminal.isHidden = false
            fed = []
            // Whatever an earlier program left on the screen goes.
            terminal.resetToInitialState()
        case .ended(let worker):
            // What it said stays, to be read.
            terminal.isHidden = false
            tell("Claude Code on \(worker) has ended.", "Start Again") { [weak self] in
                guard let self else { return }
                prime.open(workspace: path, instruction: nil, in: self)
            }
        case .failed(let worker, let why):
            ask("Claude could not be started on \(worker)", why, "Try Again") { [weak self] in
                guard let self else { return }
                prime.attach(workspace: path, to: self)
            }
        }
        layoutViews()
        workspace.paneChanged(self)
    }

    /// A title, a line and perhaps a button, in place of the terminal.
    private func ask(_ title: String, _ detail: String, _ button: String, _ action: @escaping () -> Void) {
        terminal.isHidden = true
        let view = StartPromptView(title: title, detail: detail, button: button, action: action)
        view.pin(to: container)
        prompt = view
    }

    /// A line and a button along the top, over the terminal.
    private func tell(_ message: String, _ button: String, _ action: @escaping () -> Void) {
        let bar = FlippedView()
        bar.fill = T[.sidebarBg]
        let label = makeLabel(message, size: 12, color: T[.sidebarFg])
        label.frame = NSRect(x: 12, y: 12, width: 2000, height: 16)
        bar.addSubview(label)
        let press = ActionButton(title: button, onClick: action)
        press.frame.origin = NSPoint(x: 12 + label.intrinsicContentSize.width + 12, y: 9)
        bar.addSubview(press)
        container.addSubview(bar)
        notice = bar
    }

    /// Text from the worker's terminal.
    func feed(_ bytes: [UInt8]) {
        fed.append(contentsOf: bytes)
        if fed.count > 1 << 20 { fed.removeFirst(fed.count - (1 << 20)) }
        terminal.feed(byteArray: bytes[...])
    }

    /// The program on the worker has ended.
    func ended(code: Int?) {
        guard case .attached = showing else { return }
        show(.ended(AlliancePrime.shared.workerName(of: workspace.path) ?? "the worker"))
    }

    // MARK: What it sends

    /// Keys typed here, or text put in by a check.
    func typed(_ bytes: ArraySlice<UInt8>) {
        AlliancePrime.shared.input(from: self, bytes)
    }

    fileprivate func resized(cols: Int, rows: Int) {
        guard cols != self.cols || rows != self.rows else { return }
        self.cols = cols
        self.rows = rows
        AlliancePrime.shared.resized(self)
    }

    // MARK: Closing

    /// Closing the pane does not end the program by itself: it is the
    /// worker's, and may be a run. The owner is asked which they mean.
    override func confirmClose() -> Bool {
        guard case .attached = showing, ProcessInfo.processInfo.environment["UTOPIA_RUN"] == nil else { return true }
        let worker = AlliancePrime.shared.workerName(of: workspace.path) ?? "the worker"
        let alert = NSAlert()
        alert.messageText = "End Claude on \(worker) too?"
        alert.informativeText = "Claude Code is still running in this workspace's counterpart on \(worker). "
            + "Left running, it goes on there, and this pane shows it again when you open it."
        alert.addButton(withTitle: "End It")
        alert.addButton(withTitle: "Leave It Running")
        if alert.runModal() == .alertFirstButtonReturn { AlliancePrime.shared.end(workspace: workspace.path) }
        return true
    }

    override func dispose() {
        terminal.terminalDelegate = nil
        AlliancePrime.shared.forget(self)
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
        prompt?.applyTheme()
    }
}

/// Receives the terminal view's events and passes them to its pane. It is a
/// separate object for the reason `TerminalEvents` is: the delegate protocol
/// belongs to the main actor.
private final class RemoteTerminalEvents: TerminalViewDelegate {
    nonisolated(unsafe) private weak var pane: RemoteClaudePane?

    nonisolated init(pane: RemoteClaudePane) {
        self.pane = pane
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        pane?.resized(cols: newCols, rows: newRows)
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        pane?.typed(data)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
