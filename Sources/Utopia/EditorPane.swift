import AppKit

// MARK: - Text view

final class CodeTextView: NSTextView {
    weak var pane: EditorPane?

    /// A text view on TextKit 1, which copes well with large files.
    static func make() -> CodeTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 6
        layout.addTextContainer(container)
        let view = CodeTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), textContainer: container)
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = true
        view.autoresizingMask = [.width]
        view.isRichText = false
        view.importsGraphics = false
        view.usesFontPanel = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.textContainerInset = NSSize(width: 0, height: 6)
        return view
    }

    override func insertNewline(_ sender: Any?) {
        let ns = string as NSString
        let selection = selectedRange()
        let lineStart = ns.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let before = ns.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
        var indent = String(before.prefix { $0 == " " || $0 == "\t" })
        if let last = before.trimmingCharacters(in: .whitespaces).last, "{[(:".contains(last) {
            indent += pane?.indentUnit ?? "    "
        }
        insertText("\n" + indent, replacementRange: selection)
    }

    override func insertTab(_ sender: Any?) {
        let selection = selectedRange()
        let ns = string as NSString
        if selection.length > 0, ns.substring(with: selection).contains("\n") {
            pane?.shiftLines(indent: true)
            return
        }
        let settings = AppState.shared.settings
        guard settings.insertSpaces else {
            super.insertTab(sender)
            return
        }
        let lineStart = ns.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let column = selection.location - lineStart
        let width = max(1, settings.tabWidth)
        insertText(String(repeating: " ", count: width - column % width), replacementRange: selection)
    }

    override func insertBacktab(_ sender: Any?) {
        pane?.shiftLines(indent: false)
    }

    /// The rectangle of the line holding the insertion point, in view coordinates.
    private func currentLineRect() -> NSRect? {
        guard let layoutManager, selectedRange().length == 0 else { return nil }
        let length = (string as NSString).length
        let location = selectedRange().location
        var rect: NSRect
        if length == 0 || (location >= length && string.hasSuffix("\n")) {
            rect = layoutManager.extraLineFragmentRect
            if rect.height == 0 { return nil }
        } else {
            let glyph = layoutManager.glyphIndexForCharacter(at: min(location, length - 1))
            rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        rect.origin.x = 0
        rect.origin.y += textContainerOrigin.y
        rect.size.width = bounds.width
        return rect
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if let line = currentLineRect(), line.intersects(rect) {
            T[.lineHighlight].setFill()
            line.intersection(rect).fill()
        }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        needsDisplay = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        pane?.addContextItems(to: menu)
        return menu
    }
}

// MARK: - Gutter

/// Line numbers, drawn beside the scroll view.
final class GutterView: FlippedView {
    weak var pane: EditorPane?

    override func draw(_ dirtyRect: NSRect) {
        T[.bg].setFill()
        bounds.fill()
        guard let pane, let layout = pane.textView.layoutManager, let container = pane.textView.textContainer else { return }
        let textView = pane.textView
        let visible = textView.visibleRect
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let starts = pane.lineStarts
        let length = (textView.string as NSString).length
        let current = pane.lineIndex(for: textView.selectedRange().location)
        let font = NSFont.monospacedDigitSystemFont(ofSize: max(9, pane.font.pointSize - 1.5), weight: .regular)
        let originY = textView.textContainerOrigin.y
        var line = pane.lineIndex(for: chars.location)
        while line < starts.count {
            let start = starts[line]
            if start > NSMaxRange(chars) { break }
            var rect: NSRect
            if start >= length {
                rect = layout.extraLineFragmentRect
                if rect.height == 0 { break }
            } else {
                rect = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: start), effectiveRange: nil)
            }
            let y = convert(NSPoint(x: 0, y: rect.minY + originY), from: textView).y
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: line == current ? T[.lineNumberActive] : T[.lineNumber],
            ]
            let text = "\(line + 1)" as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: bounds.width - size.width - 10, y: y + (rect.height - size.height) / 2), withAttributes: attributes)
            line += 1
        }
    }
}

// MARK: - Editor pane

final class EditorPane: Pane, NSTextViewDelegate {
    let path: String
    let textView = CodeTextView.make()
    private let scroll = NSScrollView()
    private let gutter = GutterView()
    private let container = FlippedView()
    private var placeholder: NSView?

    private(set) var dirty = false
    private var encoding: String.Encoding = .utf8
    private var modified: Date?
    private var loaded = false
    private(set) var lineStarts: [Int] = [0]
    private(set) var language = "Plain Text"

    private var version = 0
    private var spans: [UInt32] = []
    private var spansValid = false
    private var applied: NSRange?
    private let highlightDebounce = Debouncer(0.12)
    private var colorCache: [UInt32: NSColor] = [:]

    /// Above this size a file is shown without syntax colours.
    private static let maxHighlightBytes = 1_500_000
    private static let maxOpenBytes = 30_000_000

    override init(workspace: WorkspaceController, ref: PaneRef) {
        path = ref.id
        super.init(workspace: workspace, ref: ref)
        textView.pane = self
        textView.delegate = self
        gutter.pane = self
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.borderType = .noBorder
        scroll.contentView.postsBoundsChangedNotifications = true
        container.addSubview(gutter)
        container.addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: container)
        container.postsFrameChangedNotifications = true
        applySettings()
        load()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var view: NSView { container }
    override var title: String { path.lastPathComponent }
    override var isDirty: Bool { dirty }
    var font: NSFont { ThemeManager.shared.editorFont }

    var indentUnit: String {
        let s = AppState.shared.settings
        return s.insertSpaces ? String(repeating: " ", count: max(1, s.tabWidth)) : "\t"
    }

    override func focus() {
        if placeholder == nil { view.window?.makeFirstResponder(textView) }
    }

    override func didShow() {
        layoutViews()
        applyVisibleSpans()
    }

    // MARK: Layout

    @objc private func resized() { layoutViews() }

    private var gutterWidth: CGFloat {
        let digits = max(3, String(lineStarts.count).count)
        let sample = String(repeating: "8", count: digits) as NSString
        return ceil(sample.size(withAttributes: [.font: font]).width) + 22
    }

    private func layoutViews() {
        let b = container.bounds
        if let placeholder {
            placeholder.frame = b
            return
        }
        let w = gutterWidth
        gutter.frame = NSRect(x: 0, y: 0, width: w, height: b.height)
        scroll.frame = NSRect(x: w, y: 0, width: max(0, b.width - w), height: b.height)
        gutter.needsDisplay = true
    }

    @objc private func scrolled() {
        gutter.needsDisplay = true
        applyVisibleSpans()
    }

    // MARK: Appearance

    override func applyTheme() {
        let theme = T
        container.fill = theme[.bg]
        textView.backgroundColor = theme[.bg]
        scroll.backgroundColor = theme[.bg]
        textView.insertionPointColor = theme[.cursor]
        textView.selectedTextAttributes = [.backgroundColor: theme[.selection]]
        textView.textColor = theme[.fg]
        textView.typingAttributes = typingAttributes
        scroll.scrollerStyle = .overlay
        scroll.scrollerKnobStyle = theme.isDark ? .light : .dark
        colorCache = [:]
        gutter.needsDisplay = true
        (placeholder as? FlippedView)?.fill = theme[.bg]
        rehighlight()
    }

    private var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        style.tabStops = []
        style.defaultTabInterval = space * CGFloat(max(1, AppState.shared.settings.tabWidth))
        return style
    }

    private var typingAttributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: T[.fg], .paragraphStyle: paragraphStyle]
    }

    /// Applies the font, tab width and wrapping from the settings.
    func applySettings() {
        let style = paragraphStyle
        textView.font = font
        textView.defaultParagraphStyle = style
        if let storage = textView.textStorage, storage.length > 0 {
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
        }
        textView.typingAttributes = typingAttributes
        let wrap = AppState.shared.settings.wordWrap
        if let c = textView.textContainer {
            c.widthTracksTextView = wrap
            if wrap {
                c.size = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
                textView.isHorizontallyResizable = false
                textView.setFrameSize(NSSize(width: scroll.contentSize.width, height: textView.frame.height))
            } else {
                c.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                textView.isHorizontallyResizable = true
            }
        }
        scroll.hasHorizontalScroller = !wrap
        layoutViews()
    }

    // MARK: Loading and saving

    private func showPlaceholder(_ message: String, image: NSImage? = nil) {
        let holder = FlippedView()
        holder.fill = T[.bg]
        if let image {
            let imageView = NSImageView(image: image)
            imageView.imageScaling = .scaleProportionallyDown
            imageView.pin(to: holder)
        } else {
            let label = makeLabel(message, size: 13, color: T[.muted])
            label.alignment = .center
            label.frame = NSRect(x: 20, y: 60, width: 600, height: 20)
            label.autoresizingMask = [.width]
            holder.addSubview(label)
            let open = ActionButton(title: "Open in Default App") { [path] in
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            }
            open.frame.origin = NSPoint(x: 20, y: 92)
            holder.addSubview(open)
        }
        gutter.isHidden = true
        scroll.isHidden = true
        container.addSubview(holder)
        placeholder = holder
        layoutViews()
    }

    private func load() {
        let url = URL(fileURLWithPath: path)
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        modified = attributes?[.modificationDate] as? Date
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        if size > EditorPane.maxOpenBytes {
            showPlaceholder("This file is \(size / 1_000_000) MB, too large to edit here.")
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            // A file that does not exist yet starts empty and is created on save.
            setText("")
            loaded = true
            return
        }
        let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "tiff", "bmp", "icns", "heic", "webp", "ico", "pdf"]
        if imageTypes.contains(path.pathExtension.lowercased()), let image = NSImage(data: data) {
            showPlaceholder("", image: image)
            return
        }
        if data.prefix(8000).contains(0) {
            showPlaceholder("This is a binary file, so its contents are not shown.")
            return
        }
        if let text = String(data: data, encoding: .utf8) {
            encoding = .utf8
            setText(text)
        } else {
            encoding = .isoLatin1
            setText(String(data: data, encoding: .isoLatin1) ?? "")
        }
        loaded = true
    }

    private func setText(_ text: String) {
        textView.string = text
        textView.undoManager?.removeAllActions()
        applySettings()
        textView.textColor = T[.fg]
        dirty = false
        textChanged(initial: true)
        language = (try? Core.call(String.self, "syntax.detect", ["path": path, "first_line": String(text.prefix(200))])) ?? "Plain Text"
    }

    func save() {
        guard placeholder == nil else { return }
        let text = textView.string
        do {
            try FileManager.default.createDirectory(atPath: path.deletingLastPathComponent, withIntermediateDirectories: true)
            guard let data = text.data(using: encoding) ?? text.data(using: .utf8) else { return }
            // Written in place so the file keeps its owner, mode and links.
            if FileManager.default.fileExists(atPath: path) {
                let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: data)
                try handle.close()
            } else {
                try data.write(to: URL(fileURLWithPath: path))
            }
            modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            dirty = false
            workspace.paneChanged(self)
            workspace.refreshGit()
        } catch {
            Dialog.error("\(path.lastPathComponent) could not be saved", error.localizedDescription, in: view.window)
        }
    }

    override func filesChanged(_ paths: [String]) {
        guard loaded, placeholder == nil, paths.isEmpty || paths.contains(path) else { return }
        let onDisk = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        guard let onDisk, onDisk != modified else { return }
        modified = onDisk
        // Unsaved work is never replaced by what is on disk.
        guard !dirty, let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let text = String(data: data, encoding: encoding), text != textView.string else { return }
        let selection = textView.selectedRange()
        let origin = scroll.contentView.bounds.origin
        setText(text)
        let length = (text as NSString).length
        textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    override func confirmClose() -> Bool {
        guard dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save the changes to \(path.lastPathComponent)?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            save()
            return !dirty
        case .alertThirdButtonReturn:
            return true
        default:
            return false
        }
    }

    // MARK: Text changes

    func textDidChange(_ notification: Notification) {
        if !dirty {
            dirty = true
            workspace.paneChanged(self)
        }
        textChanged(initial: false)
    }

    private func textChanged(initial: Bool) {
        version += 1
        spansValid = false
        let before = lineStarts.count
        recomputeLineStarts()
        if String(before).count != String(lineStarts.count).count { layoutViews() }
        gutter.needsDisplay = true
        if initial {
            rehighlight()
        } else {
            highlightDebounce.call { [weak self] in self?.rehighlight() }
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        gutter.needsDisplay = true
        workspace.window?.cursorMoved(in: self)
    }

    private func recomputeLineStarts() {
        let ns = textView.string as NSString
        let length = ns.length
        var starts = [0]
        let chunk = 1 << 16
        var buffer = [unichar](repeating: 0, count: chunk)
        var i = 0
        while i < length {
            let n = min(chunk, length - i)
            ns.getCharacters(&buffer, range: NSRange(location: i, length: n))
            for j in 0..<n where buffer[j] == 10 { starts.append(i + j + 1) }
            i += n
        }
        lineStarts = starts
    }

    /// The zero-based line holding a character position.
    func lineIndex(for location: Int) -> Int {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// The insertion point as one-based line and column.
    var cursorPosition: (line: Int, column: Int) {
        let location = textView.selectedRange().location
        let line = lineIndex(for: location)
        return (line + 1, location - lineStarts[line] + 1)
    }

    var encodingName: String { encoding == .utf8 ? "UTF-8" : "Latin-1" }

    // MARK: Highlighting

    private func rehighlight() {
        guard placeholder == nil, let layout = textView.layoutManager else { return }
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        let theme = T
        guard theme.syntaxEnabled, full.length > 0, full.length <= EditorPane.maxHighlightBytes else {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
            spans = []
            spansValid = false
            return
        }
        let text = textView.string
        let stamp = version
        let file = path
        let themeID = theme.id
        Core.background { [weak self] in
            let result = Core.highlight(text: text, path: file, themeID: themeID)
            DispatchQueue.main.async {
                guard let self, self.version == stamp, T.id == themeID else { return }
                self.spans = result
                self.spansValid = true
                self.applied = nil
                let now = NSRange(location: 0, length: (self.textView.string as NSString).length)
                self.textView.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: now)
                self.applyVisibleSpans()
            }
        }
    }

    /// Colours only the part of the document near what is on screen, so a
    /// large file costs no more than a small one.
    private func applyVisibleSpans() {
        guard spansValid, !spans.isEmpty, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let length = (textView.string as NSString).length
        let glyphs = layout.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let margin = 12_000
        let from = max(0, visible.location - margin)
        let to = min(length, NSMaxRange(visible) + margin)
        if let applied, applied.location <= from, NSMaxRange(applied) >= to { return }

        // Find the first span that ends after `from`.
        let count = spans.count / 4
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if Int(spans[mid * 4]) + Int(spans[mid * 4 + 1]) <= from { low = mid + 1 } else { high = mid }
        }
        var i = low
        while i < count {
            let start = Int(spans[i * 4])
            if start >= to { break }
            let len = Int(spans[i * 4 + 1])
            if start + len <= length {
                let rgb = spans[i * 4 + 2]
                let color: NSColor
                if let cached = colorCache[rgb] {
                    color = cached
                } else {
                    color = NSColor(rgb: rgb)
                    colorCache[rgb] = color
                }
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: NSRange(location: start, length: len))
            }
            i += 1
        }
        let done = NSRange(location: from, length: to - from)
        if let old = applied, NSIntersectionRange(old, done).length > 0 || NSMaxRange(old) == from || NSMaxRange(done) == old.location {
            applied = NSUnionRange(old, done)
        } else {
            applied = done
        }
    }

    // MARK: Editing commands

    func goTo(line: Int, column: Int = 0, select: Int = 0) {
        guard placeholder == nil else { return }
        let index = min(max(line - 1, 0), lineStarts.count - 1)
        let length = (textView.string as NSString).length
        let location = min(lineStarts[index] + max(0, column), length)
        let range = NSRange(location: location, length: min(max(0, select), length - location))
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        if let layout = textView.layoutManager, length > 0 {
            // Put the line a third of the way down instead of at the edge.
            let glyph = layout.glyphIndexForCharacter(at: min(location, length - 1))
            let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let y = max(0, rect.minY - scroll.contentSize.height / 3)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        textView.showFindIndicator(for: range.length > 0 ? range : (textView.string as NSString).lineRange(for: range))
    }

    func promptGoToLine() {
        guard let text = Dialog.prompt("Go to Line", detail: "1 – \(lineStarts.count)", placeholder: "Line number", button: "Go"),
              let line = Int(text.split(separator: ":").first ?? "") else { return }
        goTo(line: line)
        focus()
    }

    private func replace(_ range: NSRange, with text: String, select: Bool = true) {
        guard textView.shouldChangeText(in: range, replacementString: text) else { return }
        textView.textStorage?.replaceCharacters(in: range, with: text)
        textView.didChangeText()
        if select { textView.setSelectedRange(NSRange(location: range.location, length: (text as NSString).length)) }
    }

    /// The whole lines the selection touches, split into lines.
    private func selectedLines() -> (range: NSRange, lines: [String], trailingNewline: Bool) {
        let ns = textView.string as NSString
        let range = ns.lineRange(for: textView.selectedRange())
        let block = ns.substring(with: range)
        var lines = block.components(separatedBy: "\n")
        let trailing = block.hasSuffix("\n")
        if trailing { lines.removeLast() }
        return (range, lines, trailing)
    }

    func shiftLines(indent: Bool) {
        let (range, lines, trailing) = selectedLines()
        let unit = indentUnit
        let width = max(1, AppState.shared.settings.tabWidth)
        let out = lines.map { line -> String in
            if indent { return line.isEmpty ? line : unit + line }
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            let spaces = line.prefix { $0 == " " }.count
            return String(line.dropFirst(min(spaces, width)))
        }
        replace(range, with: out.joined(separator: "\n") + (trailing ? "\n" : ""))
    }

    private var commentMarkers: (open: String, close: String) {
        let ext = path.pathExtension.lowercased()
        let name = path.lastPathComponent.lowercased()
        let hash: Set<String> = ["py", "rb", "sh", "bash", "zsh", "fish", "yaml", "yml", "toml", "pl", "r", "conf", "ini", "cfg",
                                 "tf", "ps1", "nix", "ex", "exs", "cmake", "gitignore", "env", "gd", "properties", "dockerfile", "mk"]
        if hash.contains(ext) || ["makefile", "dockerfile", "gemfile", "rakefile", ".gitignore", ".env"].contains(name) { return ("#", "") }
        if ["sql", "lua", "hs", "elm", "ada"].contains(ext) { return ("--", "") }
        if ["lisp", "clj", "cljs", "el", "scm", "asm", "s"].contains(ext) { return (";", "") }
        if ["tex", "erl", "m4"].contains(ext) { return ("%", "") }
        if ["html", "htm", "xml", "md", "markdown", "svg", "vue", "plist", "xaml"].contains(ext) { return ("<!--", "-->") }
        if ["css"].contains(ext) { return ("/*", "*/") }
        return ("//", "")
    }

    func toggleComment() {
        guard placeholder == nil else { return }
        let (open, close) = commentMarkers
        let (range, lines, trailing) = selectedLines()
        let blank = { (s: String) in s.trimmingCharacters(in: .whitespaces).isEmpty }
        let content = lines.filter { !blank($0) }
        guard !content.isEmpty else { return }
        let commented = content.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix(open) }
        let out = lines.map { line -> String in
            if blank(line) { return line }
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            var rest = String(line.dropFirst(indent.count))
            if commented {
                rest = String(rest.dropFirst(open.count))
                if rest.hasPrefix(" ") { rest.removeFirst() }
                if !close.isEmpty, rest.hasSuffix(close) {
                    rest = String(rest.dropLast(close.count))
                    if rest.hasSuffix(" ") { rest.removeLast() }
                }
                return indent + rest
            }
            return indent + open + " " + rest + (close.isEmpty ? "" : " " + close)
        }
        replace(range, with: out.joined(separator: "\n") + (trailing ? "\n" : ""))
    }

    /// The selection as a reference Claude Code understands: @path#L1-9.
    var claudeReference: String {
        let relative = path.relative(to: workspace.path)
        let selection = textView.selectedRange()
        guard selection.length > 0 else { return "@\(relative) " }
        let first = lineIndex(for: selection.location) + 1
        let last = lineIndex(for: max(selection.location, NSMaxRange(selection) - 1)) + 1
        return first == last ? "@\(relative)#L\(first) " : "@\(relative)#L\(first)-\(last) "
    }

    func addContextItems(to menu: NSMenu) {
        menu.insertItem(.separator(), at: 0)
        let reveal = BlockMenuItem("Reveal in Finder") { [path] in
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
        menu.insertItem(reveal, at: 0)
        let comment = BlockMenuItem("Toggle Comment") { [weak self] in self?.toggleComment() }
        menu.insertItem(comment, at: 0)
        let hasSelection = textView.selectedRange().length > 0
        let send = BlockMenuItem(hasSelection ? "Send Selection to Claude" : "Mention File in Claude", symbol: "sparkle") { [weak self] in
            guard let self else { return }
            self.workspace.sendToClaude(self.claudeReference)
        }
        menu.insertItem(send, at: 0)
    }
}

// MARK: - Diff pane

enum DiffRenderer {
    /// Colours a unified diff: additions, removals, hunk and file headers.
    static func render(_ diff: String, font: NSFont) -> NSAttributedString {
        let theme = T
        let out = NSMutableAttributedString()
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        for line in diff.components(separatedBy: "\n") {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: theme[.fg]]
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff --git") || line.hasPrefix("index ")
                || line.hasPrefix("new file") || line.hasPrefix("deleted file") || line.hasPrefix("similarity") || line.hasPrefix("rename ") {
                attributes[.foregroundColor] = theme[.muted]
                attributes[.font] = bold
            } else if line.hasPrefix("@@") {
                attributes[.foregroundColor] = theme[.accent]
            } else if line.hasPrefix("+") {
                attributes[.backgroundColor] = theme[.diffAddBg]
            } else if line.hasPrefix("-") {
                attributes[.backgroundColor] = theme[.diffDelBg]
            }
            out.append(NSAttributedString(string: line + "\n", attributes: attributes))
        }
        return out
    }

    /// A read-only, scrolling text view for showing diffs.
    static func makeView() -> (NSScrollView, NSTextView) {
        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let text = scroll.documentView as! NSTextView
        text.isEditable = false
        text.isRichText = false
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.textContainerInset = NSSize(width: 6, height: 8)
        text.isHorizontallyResizable = true
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        return (scroll, text)
    }

    static func style(_ scroll: NSScrollView, _ text: NSTextView) {
        text.backgroundColor = T[.bg]
        scroll.backgroundColor = T[.bg]
        text.selectedTextAttributes = [.backgroundColor: T[.selection]]
        scroll.scrollerKnobStyle = T.isDark ? .light : .dark
    }
}

/// The changes to one file: unstaged, staged, or made by a commit.
final class DiffPane: Pane {
    private let scroll: NSScrollView
    private let text: NSTextView
    private let mode: String
    private let commit: String
    private let file: String
    private var raw = ""

    override init(workspace: WorkspaceController, ref: PaneRef) {
        let parts = ref.id.components(separatedBy: "\u{1f}")
        mode = parts.first ?? "work"
        commit = parts.count > 1 ? parts[1] : ""
        file = parts.count > 2 ? parts[2] : ""
        (scroll, text) = DiffRenderer.makeView()
        super.init(workspace: workspace, ref: ref)
        reload()
    }

    override var view: NSView { scroll }

    override var title: String {
        let name = file.lastPathComponent
        switch mode {
        case "staged": return "\(name) (Staged)"
        case "commit": return "\(name) (\(commit.prefix(7)))"
        default: return "\(name) (Changes)"
        }
    }

    override func focus() { view.window?.makeFirstResponder(text) }

    override func applyTheme() {
        DiffRenderer.style(scroll, text)
        show()
    }

    override func gitChanged() {
        if mode != "commit" { reload() }
    }

    private func show() {
        let body = raw.isEmpty ? "No changes to show.\n" : raw
        text.textStorage?.setAttributedString(DiffRenderer.render(body, font: ThemeManager.shared.editorFont))
    }

    func reload() {
        let args: [String]
        switch mode {
        case "staged": args = ["diff", "--cached", "--", file]
        case "commit": args = ["show", "--format=", "--diff-merges=first-parent", commit, "--", file]
        case "untracked": args = ["diff", "--no-index", "--", "/dev/null", file]
        default: args = ["diff", "--", file]
        }
        Git.run(workspace.gitRoot, args) { [weak self] result in
            guard let self, result.out != self.raw || self.text.string.isEmpty else { return }
            self.raw = result.out
            self.show()
        }
    }
}
