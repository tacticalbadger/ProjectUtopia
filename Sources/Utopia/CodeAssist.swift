import AppKit

// MARK: - Snippets

/// Turns a completion snippet ("print(${1:value})$0") into plain text and the
/// range to leave selected: the first placeholder, or the final cursor stop.
enum Snippet {
    static func expand(_ source: String) -> (text: String, selection: NSRange?) {
        var out = ""
        var stops: [Int: NSRange] = [:]
        let chars = Array(source)
        var i = 0

        func utf16Count(_ s: String) -> Int { (s as NSString).length }

        // Parses up to an unescaped terminator, returning the text produced.
        func parse(until terminator: Character?) -> String {
            var text = ""
            while i < chars.count {
                let c = chars[i]
                if let terminator, c == terminator {
                    i += 1
                    return text
                }
                if c == "\\", i + 1 < chars.count, "$}\\,|".contains(chars[i + 1]) {
                    text.append(chars[i + 1])
                    i += 2
                    continue
                }
                guard c == "$", i + 1 < chars.count else {
                    text.append(c)
                    i += 1
                    continue
                }
                let base = utf16Count(out) + utf16Count(text)
                let next = chars[i + 1]
                if next.isNumber {
                    i += 1
                    var digits = ""
                    while i < chars.count, chars[i].isNumber {
                        digits.append(chars[i])
                        i += 1
                    }
                    if let n = Int(digits), stops[n] == nil { stops[n] = NSRange(location: base, length: 0) }
                } else if next == "{" {
                    i += 2
                    var name = ""
                    while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" {
                        name.append(chars[i])
                        i += 1
                    }
                    var inner = ""
                    if i < chars.count, chars[i] == ":" {
                        i += 1
                        // The default may hold placeholders of its own.
                        let saved = out
                        out += text
                        inner = parse(until: "}")
                        out = saved
                    } else if i < chars.count, chars[i] == "|" {
                        i += 1
                        var choice = ""
                        var first: String?
                        while i < chars.count, chars[i] != "|" {
                            if chars[i] == "," {
                                if first == nil { first = choice }
                                choice = ""
                            } else {
                                choice.append(chars[i])
                            }
                            i += 1
                        }
                        inner = first ?? choice
                        i += 1
                        if i < chars.count, chars[i] == "}" { i += 1 }
                    } else {
                        // "${1}", or a transform we do not apply: skip to the brace.
                        while i < chars.count, chars[i] != "}" { i += 1 }
                        if i < chars.count { i += 1 }
                    }
                    if let n = Int(name) {
                        if stops[n] == nil { stops[n] = NSRange(location: base, length: utf16Count(inner)) }
                        text += inner
                    } else {
                        // A variable such as TM_SELECTED_TEXT: its default stands in.
                        text += inner
                    }
                } else if next.isLetter || next == "_" {
                    i += 1
                    while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" { i += 1 }
                } else {
                    text.append(c)
                    i += 1
                }
            }
            return text
        }

        out = parse(until: nil)
        let firstStop = stops.keys.filter { $0 > 0 }.min().flatMap { stops[$0] }
        return (out, firstStop ?? stops[0])
    }
}

// MARK: - Markdown

enum Markdown {
    /// Renders the modest markdown that hovers and documentation use.
    static func render(_ source: String, size: CGFloat = 12, color: NSColor = T[.fg]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: size)
        let mono = NSFont.monospacedSystemFont(ofSize: size - 0.5, weight: .regular)
        var inCode = false
        var paragraph: [String] = []

        // Text with inline marks (`code`, **bold**, *italic*) in a base font.
        func inline(_ text: String, _ base: NSFont) {
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            guard let parsed = try? NSAttributedString(markdown: text, options: options) else {
                out.append(NSAttributedString(string: text + "\n", attributes: [.font: base, .foregroundColor: color]))
                return
            }
            let styled = NSMutableAttributedString(attributedString: parsed)
            let whole = NSRange(location: 0, length: styled.length)
            styled.addAttributes([.font: base, .foregroundColor: color], range: whole)
            styled.enumerateAttribute(.inlinePresentationIntent, in: whole) { value, range, _ in
                guard let raw = value as? NSNumber else { return }
                let intent = InlinePresentationIntent(rawValue: raw.uintValue)
                if intent.contains(.code) {
                    styled.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: base.pointSize - 0.5, weight: base === body ? .regular : .semibold), range: range)
                } else if intent.contains(.stronglyEmphasized) {
                    styled.addAttribute(.font, value: NSFont.systemFont(ofSize: base.pointSize, weight: .semibold), range: range)
                } else if intent.contains(.emphasized) {
                    styled.addAttribute(.font, value: NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask), range: range)
                }
            }
            out.append(styled)
            out.append(NSAttributedString(string: "\n", attributes: [.font: base]))
        }

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.joined(separator: "\n")
            paragraph = []
            inline(text, body)
        }

        for line in source.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flushParagraph()
                inCode.toggle()
                continue
            }
            if inCode {
                out.append(NSAttributedString(string: line + "\n", attributes: [.font: mono, .foregroundColor: color]))
            } else if line.hasPrefix("#") {
                flushParagraph()
                inline(String(line.drop { $0 == "#" || $0 == " " }), NSFont.systemFont(ofSize: size + 1, weight: .semibold))
            } else if line.trimmingCharacters(in: .whitespaces) == "---" {
                flushParagraph()
                out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 4)]))
            } else {
                paragraph.append(line)
            }
        }
        flushParagraph()
        // No blank line at the end.
        while out.length > 0, out.string.hasSuffix("\n") {
            out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1))
        }
        return out
    }
}

// MARK: - Popups

/// A small floating box of text: hovers, diagnostics, signature help.
final class InfoPopup: FlippedView {
    private let label = NSTextField(wrappingLabelWithString: "")
    /// What it is showing: "hover" follows the mouse, "signature" the typing.
    var purpose = "hover"

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        clipsToBounds = false
        label.isSelectable = false
        label.maximumNumberOfLines = 22
        addSubview(label)
        shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 12
            s.shadowOffset = NSSize(width: 0, height: -3)
            s.shadowColor = NSColor.black.withAlphaComponent(0.4)
            return s
        }()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows text beside `anchor` (in `host`'s coordinates): below it, or
    /// above when asked or when there is no room below.
    func show(_ text: NSAttributedString, in host: NSView, anchor: NSRect, above: Bool) {
        layer?.backgroundColor = T[.sidebarBg].mixed(T[.fg], 0.05).cgColor
        layer?.borderColor = T[.border].cgColor
        label.attributedStringValue = text
        let maxWidth = min(560, max(200, host.bounds.width - 24))
        label.preferredMaxLayoutWidth = maxWidth - 20
        let fitted = label.sizeThatFits(NSSize(width: maxWidth - 20, height: 420))
        let size = NSSize(width: min(maxWidth, ceil(fitted.width) + 20), height: min(420, ceil(fitted.height) + 14))
        label.frame = NSRect(x: 10, y: 7, width: size.width - 20, height: size.height - 14)
        var origin = NSPoint(x: anchor.minX, y: above ? anchor.minY - size.height - 4 : anchor.maxY + 4)
        // `host` may be flipped or not; work in a top-left sense either way.
        if !host.isFlipped { origin.y = above ? anchor.maxY + 4 : anchor.minY - size.height - 4 }
        if origin.y < 4 || origin.y + size.height > host.bounds.height - 4 {
            let other = host.isFlipped == above ? anchor.maxY + 4 : anchor.minY - size.height - 4
            if other >= 4, other + size.height <= host.bounds.height - 4 { origin.y = other }
        }
        origin.x = min(max(8, origin.x), max(8, host.bounds.width - size.width - 8))
        origin.y = min(max(4, origin.y), max(4, host.bounds.height - size.height - 4))
        frame = NSRect(origin: origin, size: size)
        if superview !== host { host.addSubview(self) }
    }
}

/// The list of completions under the insertion point.
final class CompletionPopup: FlippedView {
    let table = KeyTableView()
    private let scroll: NSScrollView
    private let detail = makeLabel("", size: 11)
    static let rowHeight: CGFloat = 21
    static let maxRows = 10

    init() {
        scroll = ListStyle.scroll(table)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        clipsToBounds = false
        ListStyle.configure(table, rowHeight: CompletionPopup.rowHeight)
        table.refusesFirstResponder = true
        detail.maximumNumberOfLines = 2
        detail.lineBreakMode = .byTruncatingTail
        addSubview(scroll)
        addSubview(detail)
        shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 14
            s.shadowOffset = NSSize(width: 0, height: -4)
            s.shadowColor = NSColor.black.withAlphaComponent(0.45)
            return s
        }()
    }

    required init?(coder: NSCoder) { fatalError() }

    func place(in host: NSView, anchor: NSRect, rows: Int, detailText: String) {
        layer?.backgroundColor = T[.sidebarBg].mixed(T[.fg], 0.04).cgColor
        layer?.borderColor = T[.border].cgColor
        detail.textColor = T[.muted]
        detail.stringValue = detailText
        let listHeight = CGFloat(min(rows, CompletionPopup.maxRows)) * CompletionPopup.rowHeight
        let detailHeight: CGFloat = detailText.isEmpty ? 0 : 34
        let size = NSSize(width: min(460, max(220, host.bounds.width - 16)), height: listHeight + detailHeight + 6)
        scroll.frame = NSRect(x: 0, y: 3, width: size.width, height: listHeight)
        detail.frame = NSRect(x: 10, y: listHeight + 5, width: size.width - 20, height: max(0, detailHeight - 4))
        var origin = NSPoint(x: anchor.minX - 26, y: host.isFlipped ? anchor.maxY + 3 : anchor.minY - size.height - 3)
        let fitsBelow = host.isFlipped ? origin.y + size.height <= host.bounds.height - 4 : origin.y >= 4
        if !fitsBelow { origin.y = host.isFlipped ? anchor.minY - size.height - 3 : anchor.maxY + 3 }
        origin.x = min(max(6, origin.x), max(6, host.bounds.width - size.width - 6))
        frame = NSRect(origin: origin, size: size)
        if superview !== host { host.addSubview(self) }
    }
}

// MARK: - Code assistance for one editor

/// Everything code intelligence does inside one editor: completion as you
/// type, hovers, signature help, the squiggles under problems, and the
/// commands that go to definitions, rename, format and fix.
final class CodeAssist: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private unowned let editor: EditorPane
    private var intelligence: Intelligence { editor.workspace.intelligence }
    private var textView: CodeTextView { editor.textView }

    private struct Entry {
        let item: [String: Any]
        let provider: CodeProvider
        let label: String
        let filter: String
        let sort: String
        let detail: String
        let kind: Int
    }

    private var popup: CompletionPopup?
    private var entries: [Entry] = []
    private var shown: [Entry] = []
    private var wordStart = 0
    private var incomplete = false
    private var generation = 0
    private var typed: String?
    /// True while the assist itself is editing, so its edits trigger nothing.
    var isApplying = false

    private var info: InfoPopup?
    private var hoverTimer: Timer?
    private var hoverIndex = -1
    private var hoverRange = NSRange(location: NSNotFound, length: 0)
    private var hoverGeneration = 0

    private(set) var diagnostics: [Diagnostic] = []
    /// The worst severity on each line that has a problem, for the gutter.
    private(set) var lineSeverity: [Int: Int] = [:]

    init(editor: EditorPane) {
        self.editor = editor
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(diagnosticsChanged(_:)), name: .diagnosticsChanged, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    private var host: NSView? { textView.window?.contentView }

    private var cursor: Int { textView.selectedRange().location }

    private static func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

    /// The rectangle of a character, in the host view's coordinates.
    private func rect(ofCharacterAt index: Int) -> NSRect? {
        guard let layout = textView.layoutManager, let container = textView.textContainer, let host else { return nil }
        let length = (textView.string as NSString).length
        var rect: NSRect
        if length == 0 || index >= length {
            if length > 0, !textView.string.hasSuffix("\n") {
                let glyph = layout.glyphIndexForCharacter(at: length - 1)
                rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                rect.origin.x = rect.maxX
                rect.size.width = 1
            } else {
                rect = layout.extraLineFragmentRect
                rect.size.width = 1
                rect.origin.x = container.lineFragmentPadding
            }
        } else {
            let glyph = layout.glyphIndexForCharacter(at: index)
            rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        }
        rect.origin.x += textView.textContainerOrigin.x
        rect.origin.y += textView.textContainerOrigin.y
        return textView.convert(rect, to: host)
    }

    // MARK: Typing

    /// Called before the text changes, with what is about to be typed.
    func willChange(replacement: String?) {
        guard !isApplying else { return }
        typed = replacement
    }

    /// Called after the text changed.
    func didChange() {
        guard !isApplying else { return }
        hideInfo(purpose: "hover")
        let text = typed
        typed = nil
        guard let text, text.count == 1, let ch = text.first else {
            // A deletion, a paste, or several characters at once.
            if popup != nil { refilter() }
            return
        }
        if CodeAssist.isWord(ch) {
            if popup != nil { refilter() } else { requestCompletion(trigger: nil) }
        } else if intelligence.completionTriggers(for: editor).contains(text) {
            requestCompletion(trigger: text)
        } else {
            dismissCompletion()
        }
        if text == "(" || text == "," || intelligence.signatureTriggers(for: editor).contains(text) {
            requestSignature(trigger: text)
        } else if text == ")" {
            hideInfo(purpose: "signature")
        }
    }

    func selectionChanged() {
        guard !isApplying else { return }
        if popup != nil {
            let c = cursor
            let ns = textView.string as NSString
            if c < wordStart || c > ns.length || ns.substring(with: NSRange(location: wordStart, length: c - wordStart)).contains(where: { !CodeAssist.isWord($0) }) {
                dismissCompletion()
            }
        }
    }

    /// Keys the completion list takes while it is open. True means handled.
    func handleKey(_ event: NSEvent) -> Bool {
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if let popup, plain {
            switch event.keyCode {
            case 125:
                move(1, in: popup)
                return true
            case 126:
                move(-1, in: popup)
                return true
            case 36, 76, 48:
                accept()
                return true
            case 53:
                dismissCompletion()
                return true
            default:
                break
            }
        } else if plain, event.keyCode == 53, info != nil {
            hideInfo(purpose: nil)
            return true
        }
        return false
    }

    func dismissAll() {
        dismissCompletion()
        hideInfo(purpose: nil)
        hoverTimer?.invalidate()
    }

    // MARK: Completion

    /// Asks for completions at the insertion point.
    func requestCompletion(trigger: String?) {
        guard intelligence.hasProvider(.completion, for: editor) else { return }
        generation += 1
        let stamp = generation
        let at = cursor
        let ns = textView.string as NSString
        var start = at
        while start > 0, let scalar = Unicode.Scalar(ns.character(at: start - 1)), CodeAssist.isWord(Character(scalar)) { start -= 1 }
        wordStart = start
        let context: [String: Any] = trigger.map { ["triggerKind": 2, "triggerCharacter": $0] } ?? ["triggerKind": 1]
        intelligence.ask(.completion, in: editor, at: at, extra: ["context": context], timeout: 3) { [weak self] answers in
            guard let self, stamp == self.generation else { return }
            var all: [Entry] = []
            var partial = false
            for (provider, answer) in answers {
                let items: [[String: Any]]
                if let list = answer as? [[String: Any]] {
                    items = list
                } else if let d = answer as? [String: Any] {
                    items = d["items"] as? [[String: Any]] ?? []
                    partial = partial || (d["isIncomplete"] as? Bool ?? false)
                } else {
                    items = []
                }
                for item in items.prefix(3000) {
                    let label = item["label"] as? String ?? ""
                    guard !label.isEmpty else { continue }
                    let labelDetail = (item["labelDetails"] as? [String: Any]).map {
                        (($0["detail"] as? String) ?? "") + (($0["description"] as? String).map { "  " + $0 } ?? "")
                    } ?? ""
                    all.append(Entry(item: item, provider: provider, label: label,
                                     filter: item["filterText"] as? String ?? label,
                                     sort: item["sortText"] as? String ?? label,
                                     detail: (item["detail"] as? String) ?? labelDetail,
                                     kind: item["kind"] as? Int ?? 1))
                }
            }
            self.entries = all
            self.incomplete = partial
            self.refilter()
        }
    }

    /// 0 for a prefix match, 1 for a match after a word break, 2 for the
    /// letters in order; nil when the candidate does not match.
    private static func rank(_ prefix: String, _ candidate: String) -> Int? {
        if prefix.isEmpty { return 0 }
        let c = candidate.lowercased()
        if c.hasPrefix(prefix) { return 0 }
        if c.contains(prefix) { return 1 }
        var rest = Substring(c)
        for ch in prefix {
            guard let i = rest.firstIndex(of: ch) else { return nil }
            rest = rest[rest.index(after: i)...]
        }
        return 2
    }

    private func refilter() {
        let c = cursor
        let ns = textView.string as NSString
        guard c >= wordStart, c <= ns.length else {
            dismissCompletion()
            return
        }
        let prefix = ns.substring(with: NSRange(location: wordStart, length: c - wordStart))
        guard !prefix.contains(where: { !CodeAssist.isWord($0) }) else {
            dismissCompletion()
            return
        }
        let lower = prefix.lowercased()
        let ranked = entries.compactMap { entry -> (Int, Entry)? in
            CodeAssist.rank(lower, entry.filter.trimmingCharacters(in: CharacterSet(charactersIn: ".:> "))).map { ($0, entry) }
        }
        shown = ranked.sorted { a, b in
            a.0 != b.0 ? a.0 < b.0 : (a.1.sort != b.1.sort ? a.1.sort < b.1.sort : a.1.label < b.1.label)
        }.prefix(300).map(\.1)
        if shown.isEmpty {
            dismissCompletion()
            // A list that was cut short may have more for what is typed now.
            if incomplete, !entries.isEmpty { requestCompletion(trigger: nil) }
            return
        }
        showCompletion()
    }

    private func showCompletion() {
        guard let host, let anchor = rect(ofCharacterAt: wordStart) else { return }
        let view: CompletionPopup
        if let popup {
            view = popup
        } else {
            view = CompletionPopup()
            view.table.dataSource = self
            view.table.delegate = self
            view.table.target = self
            view.table.action = #selector(clickedCompletion)
            popup = view
        }
        view.table.reloadData()
        view.table.selectRowIndexes([0], byExtendingSelection: false)
        view.table.scrollRowToVisible(0)
        view.place(in: host, anchor: anchor, rows: shown.count, detailText: detailText(0))
    }

    private func detailText(_ row: Int) -> String {
        guard shown.indices.contains(row) else { return "" }
        let entry = shown[row]
        let documentation = LSP.markup(entry.item["documentation"]).split(separator: "\n").first.map(String.init) ?? ""
        return [entry.detail, documentation].filter { !$0.isEmpty }.joined(separator: " — ")
    }

    private func move(_ delta: Int, in popup: CompletionPopup) {
        guard !shown.isEmpty else { return }
        let next = min(max(popup.table.selectedRow + delta, 0), shown.count - 1)
        popup.table.selectRowIndexes([next], byExtendingSelection: false)
        popup.table.scrollRowToVisible(next)
        if let host, let anchor = rect(ofCharacterAt: wordStart) {
            popup.place(in: host, anchor: anchor, rows: shown.count, detailText: detailText(next))
        }
    }

    func dismissCompletion() {
        generation += 1
        popup?.removeFromSuperview()
        popup = nil
        entries = []
        shown = []
    }

    var isCompleting: Bool { popup != nil }

    @objc private func clickedCompletion() {
        accept()
    }

    /// Inserts the selected completion.
    func accept() {
        guard let popup, shown.indices.contains(popup.table.selectedRow) else {
            dismissCompletion()
            return
        }
        let entry = shown[popup.table.selectedRow]
        let start = wordStart
        dismissCompletion()
        // Imports and the like may only arrive when the item is resolved; do
        // not keep the user waiting long for them.
        var done = false
        let finish: ([String: Any]) -> Void = { [weak self] item in
            guard !done else { return }
            done = true
            self?.insert(item, from: entry.provider, wordStart: start)
        }
        if entry.item["additionalTextEdits"] != nil {
            finish(entry.item)
        } else {
            entry.provider.resolveCompletion(entry.item, completion: finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { finish(entry.item) }
        }
    }

    private func insert(_ item: [String: Any], from provider: CodeProvider, wordStart: Int) {
        let at = cursor
        guard at >= wordStart else { return }
        var range = NSRange(location: wordStart, length: at - wordStart)
        var text = item["insertText"] as? String ?? item["label"] as? String ?? ""
        if let edit = item["textEdit"] as? [String: Any], let newText = edit["newText"] as? String {
            text = newText
            if let r = LSP.range(edit["range"] ?? edit["insert"] ?? edit["replace"]) {
                let from = editor.offset(line: r.start.line, character: r.start.character)
                if from <= at { range = NSRange(location: from, length: at - from) }
            }
        }
        var selection: NSRange?
        if item["insertTextFormat"] as? Int == 2 {
            (text, selection) = Snippet.expand(text)
        }
        isApplying = true
        editor.insertCompletion(range: range, text: text, selection: selection,
                                additional: item["additionalTextEdits"] as? [[String: Any]] ?? [])
        isApplying = false
        if let command = item["command"] as? [String: Any] { provider.execute(command: command) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = ThemedRowView()
        view.isEmphasized = true
        return view
    }

    /// A letter and a colour for each kind of completion.
    private static func badge(_ kind: Int) -> (String, K) {
        switch kind {
        case 2, 3, 4: return ("ƒ", .accent)
        case 5, 10: return ("•", .modified)
        case 6: return ("v", .untracked)
        case 7, 8, 22, 25: return ("T", .warning)
        case 9: return ("M", .muted)
        case 13, 20: return ("E", .warning)
        case 14: return ("K", .error)
        case 15: return ("≡", .muted)
        case 17, 19: return ("/", .muted)
        case 21: return ("C", .untracked)
        default: return ("·", .muted)
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = shown[row]
        let cell = ListStyle.cell(in: tableView)
        cell.leftPadding = 8
        let (letter, color) = CodeAssist.badge(entry.kind)
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let text = NSMutableAttributedString(string: letter + "  ", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold), .foregroundColor: T[color],
        ])
        let deprecated = (entry.item["deprecated"] as? Bool ?? false) || ((entry.item["tags"] as? [Int])?.contains(1) ?? false)
        var attributes: [NSAttributedString.Key: Any] = [.font: mono, .foregroundColor: T[.fg], .paragraphStyle: ListStyle.truncating]
        if deprecated { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        text.append(NSAttributedString(string: entry.label, attributes: attributes))
        let trailing = entry.detail.isEmpty ? nil : ListStyle.text(String(entry.detail.prefix(40)), color: T[.muted], size: 11)
        cell.set(icon: nil, text: text, trailing: trailing)
        return cell
    }

    // MARK: Hover and signature help

    private func showInfo(_ text: NSAttributedString, at index: Int, above: Bool, purpose: String) {
        guard text.length > 0, let host, let anchor = rect(ofCharacterAt: index) else { return }
        let view = info ?? InfoPopup()
        view.purpose = purpose
        info = view
        view.show(text, in: host, anchor: anchor, above: above)
    }

    private func hideInfo(purpose: String?) {
        guard let info, purpose == nil || info.purpose == purpose else { return }
        info.removeFromSuperview()
        self.info = nil
        if purpose != "signature" { hoverRange = NSRange(location: NSNotFound, length: 0) }
    }

    /// The character under a point in the text view, if the point is on one.
    private func characterIndex(at point: NSPoint) -> Int? {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return nil }
        let origin = textView.textContainerOrigin
        let p = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard layout.numberOfGlyphs > 0 else { return nil }
        let glyph = layout.glyphIndex(for: p, in: container)
        let box = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard box.contains(p) else { return nil }
        return layout.characterIndexForGlyph(at: glyph)
    }

    func mouseMoved(to point: NSPoint) {
        let index = characterIndex(at: point) ?? -1
        guard index != hoverIndex else { return }
        hoverIndex = index
        hoverTimer?.invalidate()
        if info?.purpose == "hover", !(index >= 0 && NSLocationInRange(index, hoverRange)) {
            hideInfo(purpose: "hover")
        }
        guard index >= 0, popup == nil else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.showHover(at: index)
        }
    }

    func mouseLeft() {
        hoverTimer?.invalidate()
        hoverIndex = -1
        hideInfo(purpose: "hover")
    }

    /// Shows what is known about the symbol at a position: any problems
    /// reported there, then what the language server says.
    func showHover(at index: Int) {
        hoverGeneration += 1
        let stamp = hoverGeneration
        let ns = textView.string as NSString
        guard index < ns.length else { return }
        var start = index
        var end = index
        while start > 0, let s = Unicode.Scalar(ns.character(at: start - 1)), CodeAssist.isWord(Character(s)) { start -= 1 }
        while end < ns.length, let s = Unicode.Scalar(ns.character(at: end)), CodeAssist.isWord(Character(s)) { end += 1 }
        let word = NSRange(location: start, length: max(1, end - start))

        let position = editor.position(at: index)
        let problems = diagnostics.filter { d in
            (d.line, d.character) <= (position.line, position.character) && (position.line, position.character) <= (d.endLine, d.endCharacter)
        }
        let present: ([String]) -> Void = { [weak self] sections in
            guard let self, stamp == self.hoverGeneration else { return }
            let out = NSMutableAttributedString()
            for d in problems {
                out.append(NSAttributedString(string: "● ", attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: d.color]))
                let tail = [d.source, d.code].filter { !$0.isEmpty }.joined(separator: " ")
                out.append(NSAttributedString(string: d.message + (tail.isEmpty ? "" : "  (\(tail))") + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: T[.fg],
                ]))
            }
            for (i, section) in sections.enumerated() where !section.isEmpty {
                if out.length > 0 || i > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 5)])) }
                out.append(Markdown.render(section))
            }
            while out.length > 0, out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
            guard out.length > 0 else { return }
            self.hoverRange = word
            self.showInfo(out, at: start, above: false, purpose: "hover")
        }
        guard intelligence.hasProvider(.hover, for: editor) else {
            present([])
            return
        }
        intelligence.ask(.hover, in: editor, at: index, timeout: 2.5) { answers in
            present(answers.map { LSP.markup(($0.answer as? [String: Any])?["contents"]) })
        }
    }

    private func requestSignature(trigger: String?) {
        guard intelligence.hasProvider(.signatureHelp, for: editor) else { return }
        let at = cursor
        var context: [String: Any] = ["triggerKind": trigger == nil ? 1 : 2, "isRetrigger": info?.purpose == "signature"]
        if let trigger { context["triggerCharacter"] = trigger }
        intelligence.ask(.signatureHelp, in: editor, at: at, extra: ["context": context], timeout: 2) { [weak self] answers in
            guard let self, let help = answers.first?.answer as? [String: Any],
                  let signatures = help["signatures"] as? [[String: Any]], !signatures.isEmpty else {
                self?.hideInfo(purpose: "signature")
                return
            }
            let active = min(max(help["activeSignature"] as? Int ?? 0, 0), signatures.count - 1)
            let signature = signatures[active]
            let label = signature["label"] as? String ?? ""
            let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            let out = NSMutableAttributedString(string: label, attributes: [.font: mono, .foregroundColor: T[.fg]])
            let parameters = signature["parameters"] as? [[String: Any]] ?? []
            let index = (signature["activeParameter"] as? Int) ?? (help["activeParameter"] as? Int) ?? 0
            if parameters.indices.contains(index) {
                var range: NSRange?
                if let pair = parameters[index]["label"] as? [Int], pair.count == 2 {
                    range = NSRange(location: pair[0], length: pair[1] - pair[0])
                } else if let name = parameters[index]["label"] as? String {
                    let found = (label as NSString).range(of: name)
                    if found.location != NSNotFound { range = found }
                }
                if let range, NSMaxRange(range) <= out.length {
                    out.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .bold), .foregroundColor: T[.accent]], range: range)
                }
            }
            let documentation = LSP.markup(signature["documentation"])
            if !documentation.isEmpty {
                out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 5)]))
                out.append(Markdown.render(String(documentation.prefix(600)), size: 11.5, color: T[.muted]))
            }
            if signatures.count > 1 {
                out.append(NSAttributedString(string: "   \(active + 1) of \(signatures.count)", attributes: [
                    .font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: T[.muted],
                ]))
            }
            self.showInfo(out, at: at, above: true, purpose: "signature")
        }
    }

    // MARK: Problems

    @objc private func diagnosticsChanged(_ note: Notification) {
        guard let workspace = note.object as? WorkspaceController, workspace === editor.workspace else { return }
        if let uri = note.userInfo?["uri"] as? String, uri != editor.uri { return }
        applyDiagnostics()
    }

    /// Draws the squiggles and updates the gutter's marks.
    func applyDiagnostics() {
        diagnostics = intelligence.diagnostics(for: editor.uri)
        var worst: [Int: Int] = [:]
        for d in diagnostics {
            for line in d.line...max(d.line, min(d.endLine, d.line + 200)) {
                worst[line] = min(worst[line] ?? 9, d.severity)
            }
        }
        lineSeverity = worst
        guard let layout = textView.layoutManager else { return }
        let ns = textView.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: full)
        layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: full)
        // Hints first and errors last, so the worst colour ends up on top.
        for d in diagnostics.sorted(by: { $0.severity > $1.severity }) {
            let from = editor.offset(line: d.line, character: d.character)
            var to = editor.offset(line: d.endLine, character: d.endCharacter)
            if to <= from {
                // A problem at a point: mark the word there, or one character.
                to = from
                while to < ns.length, let s = Unicode.Scalar(ns.character(at: to)), CodeAssist.isWord(Character(s)) { to += 1 }
                if to == from { to = min(ns.length, from + 1) }
            }
            guard to > from, to <= ns.length else { continue }
            let style: NSUnderlineStyle = d.severity <= 2 ? [.thick, .patternDot] : [.single, .patternDot]
            layout.addTemporaryAttributes([.underlineStyle: style.rawValue, .underlineColor: d.color],
                                          forCharacterRange: NSRange(location: from, length: to - from))
        }
        editor.gutterNeedsDisplay()
    }

    // MARK: Commands

    private func word(at index: Int) -> String {
        let ns = textView.string as NSString
        var start = min(index, ns.length)
        var end = start
        while start > 0, let s = Unicode.Scalar(ns.character(at: start - 1)), CodeAssist.isWord(Character(s)) { start -= 1 }
        while end < ns.length, let s = Unicode.Scalar(ns.character(at: end)), CodeAssist.isWord(Character(s)) { end += 1 }
        return ns.substring(with: NSRange(location: start, length: end - start))
    }

    private func unavailable(_ what: String) {
        NSSound.beep()
        intelligence.note("\(what) is not available for this file: no language server or extension offers it.")
    }

    /// Goes to where the symbol at a position is defined (or declared, or implemented).
    func goTo(_ feature: Feature, at index: Int? = nil) {
        guard intelligence.hasProvider(feature, for: editor) else {
            unavailable("Go to \(feature.rawValue)")
            return
        }
        intelligence.ask(feature, in: editor, at: index ?? cursor) { [weak self] answers in
            self?.present(locations: answers.flatMap { LSP.locations($0.answer) }, title: "Go to")
        }
    }

    func findReferences() {
        guard intelligence.hasProvider(.references, for: editor) else {
            unavailable("Find References")
            return
        }
        let name = word(at: cursor)
        intelligence.ask(.references, in: editor, at: cursor, extra: ["context": ["includeDeclaration": true]]) { [weak self] answers in
            self?.present(locations: answers.flatMap { LSP.locations($0.answer) }, title: "References to \(name)", alwaysList: true)
        }
    }

    private func present(locations: [(uri: String, range: [String: Any])], title: String, alwaysList: Bool = false) {
        var seen = Set<String>()
        let unique = locations.filter { seen.insert("\($0.uri)#\($0.range)").inserted }
        guard !unique.isEmpty else {
            NSSound.beep()
            intelligence.note("Nothing found.")
            return
        }
        if unique.count == 1, !alwaysList {
            intelligence.open(uri: unique[0].uri, range: unique[0].range)
            return
        }
        let workspace = editor.workspace
        var lines: [String: [String]] = [:]
        let items = unique.map { location -> PaletteItem in
            let path = LSP.path(location.uri) ?? location.uri
            let line = LSP.range(location.range)?.start.line ?? 0
            if lines[path] == nil {
                lines[path] = (try? String(contentsOfFile: path, encoding: .utf8))?.components(separatedBy: "\n") ?? []
            }
            let preview = lines[path].flatMap { $0.indices.contains(line) ? $0[line].trimmingCharacters(in: .whitespaces) : nil } ?? ""
            return PaletteItem(title: "\(path.relative(to: workspace.path)):\(line + 1)", subtitle: String(preview.prefix(90)),
                               symbol: "arrow.turn.down.right") {
                workspace.intelligence.open(uri: location.uri, range: location.range)
            }
        }
        workspace.window?.pick(placeholder: "\(title) — \(unique.count) places", items: items)
    }

    /// Renames the symbol at the insertion point everywhere it is used,
    /// asking for the new name unless one is given.
    func rename(to given: String? = nil) {
        guard intelligence.hasProvider(.rename, for: editor) else {
            unavailable("Rename")
            return
        }
        let old = word(at: cursor)
        guard !old.isEmpty,
              let name = given ?? Dialog.prompt("Rename “\(old)”", detail: "Every use the language server knows of is renamed.", value: old, button: "Rename"),
              name != old else { return }
        intelligence.ask(.rename, in: editor, at: cursor, extra: ["newName": name], timeout: 10) { [weak self] answers in
            guard let self, let edit = answers.first?.answer as? [String: Any] else {
                self?.intelligence.note("The rename could not be done.")
                return
            }
            let ok = self.intelligence.apply(edit: edit)
            self.intelligence.note(ok ? "Renamed \(old) to \(name)." : "Some files could not be changed by the rename.")
        }
    }

    /// Reformats the document. `then` runs afterwards, changed or not.
    func format(then: (() -> Void)? = nil) {
        guard intelligence.hasProvider(.formatting, for: editor) else {
            if then == nil { unavailable("Format Document") }
            then?()
            return
        }
        let settings = AppState.shared.settings
        let options: [String: Any] = ["tabSize": settings.tabWidth, "insertSpaces": settings.insertSpaces]
        intelligence.ask(.formatting, in: editor, extra: ["options": options], timeout: 6) { [weak self] answers in
            if let edits = answers.compactMap({ $0.answer as? [[String: Any]] }).first(where: { !$0.isEmpty }) {
                self?.editor.apply(textEdits: edits)
            }
            then?()
        }
    }

    /// Offers the fixes and refactorings available at the insertion point.
    func showCodeActions() {
        guard intelligence.hasProvider(.codeAction, for: editor) else {
            unavailable("Quick Fix")
            return
        }
        let at = textView.selectedRange().location
        codeActions { [weak self] actions in
            guard let self else { return }
            guard !actions.isEmpty else {
                self.intelligence.note("No fixes or refactorings here.")
                return
            }
            let menu = NSMenu()
            for (title, run) in actions { menu.add(title, run) }
            guard let host = self.host, let anchor = self.rect(ofCharacterAt: at) else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: host.isFlipped ? anchor.maxY + 4 : anchor.minY - 4), in: host)
        }
    }

    /// The fixes and refactorings for the selection: each one's title and how to run it.
    func codeActions(completion: @escaping ([(String, () -> Void)]) -> Void) {
        let selection = textView.selectedRange()
        let start = editor.position(at: selection.location)
        let end = editor.position(at: NSMaxRange(selection))
        let relevant = diagnostics.filter { $0.line <= end.line && $0.endLine >= start.line }
        let params: [String: Any] = [
            "range": ["start": LSP.position(start.line, start.character), "end": LSP.position(end.line, end.character)],
            "context": ["diagnostics": relevant.map(\.raw), "triggerKind": 1],
        ]
        intelligence.ask(.codeAction, in: editor, extra: params) { [weak self] answers in
            var found: [(String, () -> Void)] = []
            for (provider, answer) in answers {
                for action in answer as? [[String: Any]] ?? [] {
                    guard let title = action["title"] as? String, action["disabled"] == nil else { continue }
                    found.append((title, { [weak self] in self?.run(action: action, from: provider) }))
                }
            }
            completion(found)
        }
    }

    private func run(action: [String: Any], from provider: CodeProvider) {
        // A bare command has its name as a string; an action carries an edit, a command, or both.
        if action["command"] is String {
            provider.execute(command: action)
            return
        }
        let apply: ([String: Any]) -> Void = { [weak self] resolved in
            if let edit = resolved["edit"] as? [String: Any] { self?.intelligence.apply(edit: edit) }
            if let command = resolved["command"] as? [String: Any] { provider.execute(command: command) }
        }
        if action["edit"] == nil, action["command"] == nil {
            provider.resolveCodeAction(action, completion: apply)
        } else {
            apply(action)
        }
    }

    /// Lists the symbols of this file to jump to.
    func showSymbols() {
        guard intelligence.hasProvider(.documentSymbol, for: editor) else {
            unavailable("Go to Symbol")
            return
        }
        let workspace = editor.workspace
        let uri = editor.uri
        intelligence.ask(.documentSymbol, in: editor) { answers in
            var items: [PaletteItem] = []
            func add(_ symbol: [String: Any], _ parent: String) {
                let name = symbol["name"] as? String ?? ""
                let range = (symbol["selectionRange"] ?? symbol["range"] ?? (symbol["location"] as? [String: Any])?["range"]) as? [String: Any]
                if let range {
                    let line = (LSP.range(range)?.start.line ?? 0) + 1
                    let container = parent.isEmpty ? (symbol["containerName"] as? String ?? "") : parent
                    items.append(PaletteItem(title: name, subtitle: container, symbol: SymbolKind.symbol(symbol["kind"] as? Int ?? 0), hint: "\(line)") {
                        workspace.intelligence.open(uri: uri, range: range)
                    })
                }
                for child in symbol["children"] as? [[String: Any]] ?? [] {
                    add(child, parent.isEmpty ? name : "\(parent) › \(name)")
                }
            }
            for answer in answers {
                for symbol in answer.answer as? [[String: Any]] ?? [] { add(symbol, "") }
            }
            guard !items.isEmpty else {
                workspace.intelligence.note("No symbols found in this file.")
                return
            }
            workspace.window?.pick(placeholder: "Go to a symbol in \(workspace.activeEditor?.title ?? "this file")", items: items)
        }
    }
}

enum SymbolKind {
    /// An SF Symbol for a language-server symbol kind.
    static func symbol(_ kind: Int) -> String {
        switch kind {
        case 1, 2, 3, 4: return "shippingbox"
        case 5, 10, 11, 23: return "cube"
        case 6, 9, 12: return "function"
        case 7, 8, 13, 14, 22: return "character.textbox"
        default: return "number"
        }
    }
}
