import AppKit
import UniformTypeIdentifiers
import WebKit

/// A page drawn by an extension: either a tab the extension opened (a webview
/// panel) or one of the views it declares for a side bar.
///
/// The page has an origin of its own, `utopia-webview://<extension id>`. The
/// only files it can read are those under the folders its extension named, and
/// the only way out of it is messages to that extension.
final class WebviewPane: Pane {
    private let holder = WebviewHolder()
    /// Made when there is a page to show, so a tab that stays hidden costs little.
    private var web: WebviewPageView?
    private let events = WebviewEvents()
    private let files = WebviewFiles()
    private var notice: StartPromptView?

    private var label: String?
    private(set) var icon: NSImage?
    private var html: String?
    private var origin = "extension"
    private var savedState: String?
    private var scripts = false
    /// Counts the pages shown, so that word from an earlier one is not taken for the latest.
    private var load = 0
    private var ready = false
    private var waiting: [String] = []

    /// True once the extension host knows this pane and fills it.
    var attached = false
    /// What the host was last told about where the pane is.
    var reported = ""

    override init(workspace: WorkspaceController, ref: PaneRef) {
        super.init(workspace: workspace, ref: ref)
        events.pane = self
        holder.onMove = { [weak self] in self?.workspace.extensionHost.views.refresh() }
    }

    private func makeWeb() -> WebviewPageView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(files, forURLScheme: WebviewFiles.scheme)
        configuration.userContentController.add(events, name: "utopia")
        // A page goes on working, more slowly, while another tab covers it.
        configuration.preferences.inactiveSchedulingPolicy = .throttle
        // A test run leaves nothing behind among the user's own data.
        if ProcessInfo.processInfo.environment["UTOPIA_SUPPORT_DIR"] != nil { configuration.websiteDataStore = .nonPersistent() }
        let web = WebviewPageView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: configuration)
        web.navigationDelegate = events
        web.uiDelegate = events
        // The pane's own colour shows until the page has drawn.
        web.setValue(false, forKey: "drawsBackground")
        web.pin(to: holder)
        self.web = web
        return web
    }

    override var view: NSView { holder }
    override var title: String { label ?? ref.defaultTitle }
    override func focus() { view.window?.makeFirstResponder(web ?? view) }
    var isOnScreen: Bool { holder.window != nil }

    override func didShow() {
        workspace.extensionHost.views.attach(self)
    }

    override func dispose() {
        workspace.extensionHost.views.closed(self)
        web?.stopLoading()
        web?.navigationDelegate = nil
        web?.uiDelegate = nil
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    override func applyTheme() {
        holder.fill = T[.bg]
        notice?.applyTheme()
        if ready { run("__utopia.theme(theme)", ["theme": WebviewTheme.current]) }
    }

    // MARK: From the extension

    func setTitle(_ text: String) {
        guard label != text else { return }
        label = text
        workspace.paneChanged(self)
    }

    func setIcon(path: String?) {
        icon = path.flatMap { NSImage(contentsOfFile: $0) }
        icon?.size = NSSize(width: 13, height: 13)
        workspace.paneChanged(self)
    }

    func setOptions(scripts: Bool, roots: [String]) {
        files.roots = roots.map(canonicalPath)
        let changed = scripts != self.scripts
        self.scripts = scripts
        if changed, html != nil { show() }
    }

    func setPage(_ html: String, origin: String, state: String?) {
        self.html = html
        self.origin = origin
        savedState = state
        show()
    }

    /// Hands the page a message, once it has loaded enough to listen.
    func post(_ message: String) {
        guard ready else {
            waiting.append(message)
            return
        }
        run("__utopia.receive(message)", ["message": message])
    }

    private func show() {
        guard let html else { return }
        let hadKeyboard = holder.window?.firstResponder === holder
        let web = self.web ?? makeWeb()
        hideNotice()
        load += 1
        ready = false
        let controller = web.configuration.userContentController
        controller.removeAllUserScripts()
        let start = "(\(WebviewPane.bridge))(\(load), \(savedState ?? "undefined"), \(WebviewPane.json(WebviewTheme.current)));"
        controller.addUserScript(WKUserScript(source: start, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        guard let url = URL(string: "\(WebviewFiles.scheme)://\(origin)/page/\(load)") else { return }
        files.page = (url.path, Data(html.utf8))
        events.page = url
        web.load(URLRequest(url: url))
        if hadKeyboard { focus() }
    }

    /// The extension host stopped; the page has nobody to talk to.
    func detach() {
        attached = false
        ready = false
        reported = ""
        waiting = []
        html = nil
        load += 1
        web?.stopLoading()
    }

    // MARK: Standing in for the page

    func showNotice(_ text: String, button: String = "", action: @escaping () -> Void = {}) {
        hideNotice()
        let prompt = StartPromptView(title: title, detail: text, button: button, action: action)
        prompt.pin(to: holder)
        notice = prompt
    }

    private func hideNotice() {
        notice?.removeFromSuperview()
        notice = nil
    }

    // MARK: From the page

    fileprivate func heard(_ body: [String: Any]) {
        guard body["load"] as? Int == load else { return }
        switch body["kind"] as? String {
        case "ready":
            ready = true
            let messages = waiting
            waiting = []
            messages.forEach(post)
        case "message":
            workspace.extensionHost.views.send("webview.message", ["id": ref.id, "message": body["body"] as? String ?? "null"])
        case "state":
            savedState = body["body"] as? String
            workspace.extensionHost.views.send("webview.saveState", ["id": ref.id, "state": savedState ?? "null"])
        default:
            break
        }
    }

    fileprivate var runsScripts: Bool { scripts }

    /// The page's process ended by itself: show the page again as it last was.
    fileprivate func pageDied() { show() }

    private func run(_ script: String, _ arguments: [String: Any]) {
        web?.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
            if case .failure(let error) = result {
                self?.workspace.intelligence.log("Extensions", "[webview] \(error.localizedDescription)\n")
            }
        }
    }

    /// Runs a script in the page and gives what it returns, for checking a build.
    func evaluate(_ script: String, completion: @escaping (String) -> Void) {
        guard let web else {
            completion("error: no page yet")
            return
        }
        web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let value): completion(WebviewPane.json(value))
            case .failure(let error): completion("error: \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error.localizedDescription)")
            }
        }
    }

    static func json(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// What every page starts with: `acquireVsCodeApi`, the theme's colours as
    /// `--vscode-…` variables, and the styles VS Code gives a bare page. It
    /// works through the DOM alone, so a page's content policy does not stop it.
    private static let bridge = #"""
    (load, state, theme) => {
      const port = window.webkit.messageHandlers.utopia;
      const tell = (kind, body) => port.postMessage({ load, kind, body });
      const BYTES = '$utopia.bytes';
      const base64 = (buffer, at, length) => {
        const bytes = new Uint8Array(buffer, at, length);
        let text = '';
        for (let i = 0; i < bytes.length; i += 32768) text += String.fromCharCode.apply(null, bytes.subarray(i, i + 32768));
        return btoa(text);
      };
      const encode = (value) => JSON.stringify(value, function (name, converted) {
        const raw = this[name];
        if (raw instanceof ArrayBuffer) return { [BYTES]: base64(raw), type: 'ArrayBuffer' };
        if (ArrayBuffer.isView(raw)) return { [BYTES]: base64(raw.buffer, raw.byteOffset, raw.byteLength), type: raw.constructor.name };
        return converted;
      }) ?? 'null';
      const VIEWS = { Uint8Array, Int8Array, Uint8ClampedArray, Uint16Array, Int16Array, Uint32Array, Int32Array, Float32Array, Float64Array, BigInt64Array, BigUint64Array, DataView };
      const decode = (text) => JSON.parse(text, (name, value) => {
        if (!value || typeof value !== 'object' || typeof value[BYTES] !== 'string') return value;
        const { buffer } = Uint8Array.from(atob(value[BYTES]), (c) => c.charCodeAt(0));
        return VIEWS[value.type] ? new VIEWS[value.type](buffer) : buffer;
      });

      let acquired = false;
      window.acquireVsCodeApi = () => {
        if (acquired) throw new Error('An instance of the VS Code API has already been acquired');
        acquired = true;
        return Object.freeze({
          postMessage: (message) => tell('message', encode(message)),
          setState: (next) => { state = next; tell('state', JSON.stringify(next) ?? 'null'); return next; },
          getState: () => state ?? undefined,
        });
      };

      const root = document.documentElement;
      const dressBody = () => {
        const { body } = document;
        if (!body) return false;
        body.classList.remove('vscode-dark', 'vscode-light');
        body.classList.add(`vscode-${theme.kind}`);
        body.dataset.vscodeThemeKind = `vscode-${theme.kind}`;
        body.dataset.vscodeThemeName = theme.name;
        body.dataset.vscodeThemeId = theme.id;
        return true;
      };
      const dress = (next) => {
        theme = next;
        for (const [name, value] of Object.entries(theme.variables)) document.documentElement.style.setProperty(name, value);
        document.documentElement.style.colorScheme = theme.kind;
        return dressBody();
      };
      if (!dress(theme)) {
        const observer = new MutationObserver(() => { if (dress(theme)) observer.disconnect(); });
        observer.observe(document, { childList: true, subtree: true });
      }
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(`@layer {
        body { margin: 0; padding: 0 20px; color: var(--vscode-foreground); background: transparent;
               font-family: var(--vscode-font-family); font-size: var(--vscode-font-size); font-weight: var(--vscode-font-weight); overscroll-behavior: none; }
        img, video { max-width: 100%; max-height: 100%; }
        a, a code { color: var(--vscode-textLink-foreground); }
        a:hover { color: var(--vscode-textLink-activeForeground); }
        a:focus, input:focus, select:focus, textarea:focus { outline: 1px solid -webkit-focus-ring-color; outline-offset: -1px; }
        code { font-family: var(--vscode-editor-font-family); color: var(--vscode-textPreformat-foreground); background: var(--vscode-textPreformat-background); padding: 1px 3px; border-radius: 4px; }
        pre code { padding: 0; }
        blockquote { background: var(--vscode-textBlockQuote-background); border-color: var(--vscode-textBlockQuote-border); }
        ::-webkit-scrollbar { width: 10px; height: 10px; }
        ::-webkit-scrollbar-thumb { background: var(--vscode-scrollbarSlider-background); }
        ::-webkit-scrollbar-thumb:hover { background: var(--vscode-scrollbarSlider-hoverBackground); }
        ::-webkit-scrollbar-corner { background: transparent; }
      }`);
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];

      Object.defineProperty(window, '__utopia', { value: Object.freeze({
        theme: dress,
        receive: (text) => { window.dispatchEvent(new MessageEvent('message', { data: decode(text), origin: location.origin })); },
      }) });
      document.addEventListener('DOMContentLoaded', () => tell('ready'));
    }
    """#
}

/// Tells its pane when it comes on screen or leaves it.
private final class WebviewHolder: FlippedView {
    var onMove: (() -> Void)?

    /// So that a pane chosen before its page is there keeps the keyboard for it.
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMove?()
    }
}

/// The web view itself, whose own menu offers what every pane's menu does.
final class WebviewPageView: WKWebView {
    /// What a browser would offer, and a pane has no use for.
    private static let unwanted = ["Reload", "GoBack", "GoForward", "OpenLinkInNewWindow", "OpenImageInNewWindow", "OpenFrameInNewWindow",
                                   "OpenMediaInNewWindow", "DownloadLinkedFile", "DownloadImage", "DownloadMedia"]

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items where WebviewPageView.unwanted.contains(where: { item.identifier?.rawValue == "WKMenuItemIdentifier" + $0 }) {
            menu.removeItem(item)
        }
        while menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
        enclosingGroup?.addExtensionItems(to: menu)
    }
}

/// Receives what WebKit reports and passes it to the pane. It is separate from
/// the pane for the same reason as TerminalEvents: the delegate protocols
/// belong to the main actor.
private final class WebviewEvents: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    weak var pane: WebviewPane?
    var page: URL?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        pane?.heard(body)
    }

    /// The pane shows the extension's page and nothing else. Links open in the browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.allowsContentJavaScript = pane?.runsScripts ?? false
        guard let target = action.targetFrame, target.isMainFrame else {
            // A frame inside the page is the page's business; a new window is asked for below.
            decisionHandler(.allow, preferences)
            return
        }
        let same = action.request.url.map { $0.scheme == page?.scheme && $0.host == page?.host && $0.path == page?.path } ?? false
        if !same, action.navigationType == .linkActivated { WebviewEvents.openOutside(action.request.url) }
        decisionHandler(same ? .allow : .cancel, preferences)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        WebviewEvents.openOutside(action.request.url)
        return nil
    }

    private static func openOutside(_ url: URL?) {
        guard let url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { pane?.pageDied() }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        completionHandler(panel.runModal() == .OK ? panel.urls : nil)
    }
}

/// Serves a page and the files it may read.
private final class WebviewFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "utopia-webview"

    var page: (path: String, data: Data)?
    /// The folders the page may read from, as real paths.
    var roots: [String] = []
    private var running = Set<ObjectIdentifier>()

    private static let types = [
        "js": "text/javascript", "mjs": "text/javascript", "css": "text/css", "html": "text/html", "svg": "image/svg+xml",
        "json": "application/json", "map": "application/json", "wasm": "application/wasm", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf",
    ]

    private static func type(of path: String) -> String {
        let ext = path.pathExtension.lowercased()
        return types[ext] ?? UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// The file a page asked for, if it is inside one of its folders once links are followed.
    private func allowed(_ path: String) -> String? {
        let real = canonicalPath(path)
        return roots.contains { real == $0 || real.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") } ? real : nil
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        if let page, url.path == page.path {
            answer(task, url, 200, "text/html; charset=utf-8", page.data)
            return
        }
        guard url.path.hasPrefix("/file/"), let path = allowed(String(url.path.dropFirst("/file".count))) else {
            answer(task, url, 403, "text/plain", Data())
            return
        }
        let key = ObjectIdentifier(task)
        running.insert(key)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = FileManager.default.contents(atPath: path)
            DispatchQueue.main.async {
                // A task WebKit has stopped must not be answered.
                guard let self, self.running.remove(key) != nil else { return }
                self.answer(task, url, data == nil ? 404 : 200, WebviewFiles.type(of: path), data ?? Data())
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { running.remove(ObjectIdentifier(task)) }

    private func answer(_ task: WKURLSchemeTask, _ url: URL, _ status: Int, _ type: String, _ data: Data) {
        let headers = ["Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "no-cache", "X-Content-Type-Options": "nosniff"]
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }
}

/// The theme in use, under the names VS Code's pages know its colours by.
enum WebviewTheme {
    static var current: [String: Any] {
        let t = T
        return ["kind": t.isDark ? "dark" : "light", "name": t.name, "id": t.id, "variables": variables(t)]
    }

    private static let names: [(K, [String])] = [
        (.fg, ["foreground", "editor-foreground", "editorWidget-foreground", "icon-foreground", "menu-foreground", "dropdown-foreground", "charts-foreground",
               "settings-textInputForeground", "settings-dropdownForeground", "quickInput-foreground", "notifications-foreground", "breadcrumb-foreground",
               "editorHoverWidget-foreground", "editorSuggestWidget-foreground", "chat-slashCommandForeground", "textPreformat-foreground"]),
        (.bg, ["editor-background", "editorPane-background", "editorGutter-background", "panel-background", "editorStickyScroll-background",
               "terminal-background", "notebook-editorBackground"]),
        (.sidebarBg, ["sideBar-background", "activityBar-background", "sideBarSectionHeader-background", "editorWidget-background", "menu-background",
                      "dropdown-background", "dropdown-listBackground", "quickInput-background", "notifications-background", "editorHoverWidget-background",
                      "editorSuggestWidget-background", "textCodeBlock-background", "textBlockQuote-background", "textPreformat-background",
                      "editorGroupHeader-tabsBackground", "settings-dropdownBackground", "editorMarkerNavigationInfo-headerBackground"]),
        (.sidebarFg, ["sideBar-foreground", "sideBarTitle-foreground", "sideBarSectionHeader-foreground", "activityBar-foreground"]),
        (.muted, ["descriptionForeground", "disabledForeground", "input-placeholderForeground", "editorCodeLens-foreground", "tab-inactiveForeground",
                  "editorInlayHint-foreground", "breadcrumb-focusForeground"]),
        (.border, ["panel-border", "sideBar-border", "widget-border", "editorWidget-border", "menu-border", "menu-separatorBackground", "dropdown-border",
                   "editorGroup-border", "textSeparator-foreground", "textBlockQuote-border", "diffEditor-border", "sideBarActivityBarTop-border",
                   "editorHoverWidget-border", "tree-indentGuidesStroke", "settings-dropdownBorder", "diffEditor-diagonalFill", "editorStickyScroll-border",
                   "inlineChatInput-border", "chat-requestBorder", "commandCenter-border"]),
        (.accent, ["focusBorder", "textLink-foreground", "textLink-activeForeground", "progressBar-background", "inputOption-activeBorder", "charts-blue",
                   "panelTitle-activeBorder", "list-highlightForeground", "sash-hoverBorder", "activityBarBadge-background", "notificationLink-foreground"]),
        (.inputBg, ["input-background", "settings-textInputBackground", "checkbox-background"]),
        (.inputFg, ["input-foreground", "checkbox-foreground"]),
        (.inputBorder, ["input-border", "settings-textInputBorder", "checkbox-border"]),
        (.buttonBg, ["button-background"]),
        (.buttonFg, ["button-foreground", "activityBarBadge-foreground"]),
        (.listActiveBg, ["list-activeSelectionBackground", "menu-selectionBackground", "quickInputList-focusBackground", "list-focusBackground",
                         "editorSuggestWidget-selectedBackground", "badge-background", "inputOption-activeBackground"]),
        (.listActiveFg, ["list-activeSelectionForeground", "menu-selectionForeground", "quickInputList-focusForeground", "badge-foreground",
                         "inputOption-activeForeground", "list-inactiveSelectionForeground"]),
        (.listHoverBg, ["list-hoverBackground", "toolbar-hoverBackground", "list-inactiveSelectionBackground", "button-secondaryBackground",
                        "editorStickyScrollHover-background", "list-dropBackground", "editorGroup-dropBackground", "chat-slashCommandBackground"]),
        (.selection, ["editor-selectionBackground", "selection-background"]),
        (.lineHighlight, ["editor-lineHighlightBackground", "editor-rangeHighlightBackground"]),
        (.lineNumber, ["editorLineNumber-foreground"]),
        (.lineNumberActive, ["editorLineNumber-activeForeground"]),
        (.cursor, ["editorCursor-foreground"]),
        (.tabActiveBg, ["tab-activeBackground"]),
        (.tabInactiveBg, ["tab-inactiveBackground"]),
        (.tabActiveFg, ["tab-activeForeground", "panelTitle-activeForeground"]),
        (.statusBg, ["statusBar-background"]),
        (.statusFg, ["statusBar-foreground"]),
        (.titleBg, ["titleBar-activeBackground"]),
        (.titleFg, ["titleBar-activeForeground"]),
        (.added, ["gitDecoration-addedResourceForeground", "editorGutter-addedBackground", "charts-green", "testing-iconPassed"]),
        (.untracked, ["gitDecoration-untrackedResourceForeground"]),
        (.modified, ["gitDecoration-modifiedResourceForeground", "editorGutter-modifiedBackground"]),
        (.deleted, ["gitDecoration-deletedResourceForeground", "editorGutter-deletedBackground", "charts-red"]),
        (.conflict, ["gitDecoration-conflictingResourceForeground"]),
        (.error, ["errorForeground", "editorError-foreground", "inputValidation-errorBorder", "testing-iconFailed", "problemsErrorIcon-foreground"]),
        (.warning, ["editorWarning-foreground", "inputValidation-warningBorder", "charts-yellow", "charts-orange", "problemsWarningIcon-foreground",
                    "notificationsWarningIcon-foreground"]),
        (.diffAddBg, ["diffEditor-insertedTextBackground", "diffEditor-insertedLineBackground", "diffEditorGutter-insertedLineBackground"]),
        (.diffDelBg, ["diffEditor-removedTextBackground", "diffEditor-removedLineBackground", "diffEditorGutter-removedLineBackground"]),
        (.termFg, ["terminal-foreground"]),
    ]

    private static let ansiNames = ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White"]

    private static func variables(_ t: Theme) -> [String: String] {
        var out: [String: String] = [:]
        for (key, list) in names {
            let color = css(t[key])
            for name in list { out["--vscode-" + name] = color }
        }
        for (i, color) in t.ansi.enumerated() {
            out["--vscode-terminal-ansi" + (i < 8 ? "" : "Bright") + ansiNames[i % 8]] = css(color)
        }
        out["--vscode-charts-purple"] = css(t.ansi[5])
        out["--vscode-button-hoverBackground"] = css(t[.buttonBg].mixed(t[.fg], 0.12))
        out["--vscode-button-secondaryForeground"] = css(t[.fg])
        out["--vscode-button-secondaryHoverBackground"] = css(t[.listHoverBg].mixed(t[.fg], 0.08))
        for (name, strength) in [("background", 0.2), ("hoverBackground", 0.35), ("activeBackground", 0.45)] {
            out["--vscode-scrollbarSlider-" + name] = css(t[.fg].withAlphaComponent(strength))
        }
        for name in ["scrollbar-shadow", "widget-shadow", "editorStickyScroll-shadow"] { out["--vscode-" + name] = t.isDark ? "rgba(0,0,0,0.4)" : "rgba(0,0,0,0.16)" }
        out["--vscode-editor-findMatchHighlightBackground"] = css(t[.warning].withAlphaComponent(0.3))
        out["--vscode-editor-findMatchBackground"] = css(t[.warning].withAlphaComponent(0.5))

        let font = ThemeManager.shared.editorFont
        let family = font.familyName.map { $0.hasPrefix(".") ? "ui-monospace, Menlo, monospace" : "\"\($0)\", Menlo, monospace" } ?? "Menlo, monospace"
        out["--vscode-font-family"] = "-apple-system, BlinkMacSystemFont, sans-serif"
        out["--vscode-font-size"] = "13px"
        out["--vscode-font-weight"] = "normal"
        out["--vscode-editor-font-family"] = family
        out["--vscode-editor-font-size"] = "\(Int(font.pointSize.rounded()))px"
        out["--vscode-editor-font-weight"] = "normal"
        return out
    }

    private static func css(_ color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        guard c.alphaComponent < 1 else { return c.hexString }
        let part = { (v: CGFloat) in Int((v * 255).rounded()) }
        return "rgba(\(part(c.redComponent)),\(part(c.greenComponent)),\(part(c.blueComponent)),\(String(format: "%.3f", c.alphaComponent)))"
    }
}
