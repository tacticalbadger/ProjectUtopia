import Foundation

/// What a pane is called and drawn with, before it has a title of its own.
extension PaneRef {
    var defaultTitle: String {
        switch kind {
        case .explorer: return "Explorer"
        case .search: return "Search"
        case .sourceControl: return "Changes"
        case .gitGraph: return "Git Graph"
        case .terminal: return "Terminal"
        case .claude: return "Claude"
        case .editor: return id.lastPathComponent
        case .diff: return (id.components(separatedBy: "\u{1f}").last ?? id).lastPathComponent
        case .settings: return "Settings"
        case .extensions: return "Extensions"
        case .keys: return "Keyboard Shortcuts"
        case .problems: return "Problems"
        case .output: return "Output"
        case .debug: return "Debug"
        case .alliance: return "Alliance"
        case .remoteClaude: return "Claude on the Worker"
        case .webview, .extensionView: return "Extension"
        case .extensionDiff: return "Diff"
        }
    }

    var symbol: String {
        switch kind {
        case .explorer: return "folder"
        case .search: return "magnifyingglass"
        case .sourceControl: return "plusminus.circle"
        case .gitGraph: return "arrow.triangle.branch"
        case .terminal: return "terminal"
        case .claude: return "sparkle"
        case .editor: return "doc.text"
        case .diff: return "plusminus"
        case .settings: return "gearshape"
        case .extensions: return "puzzlepiece.extension"
        case .keys: return "keyboard"
        case .problems: return "exclamationmark.triangle"
        case .output: return "text.alignleft"
        case .debug: return "ladybug"
        case .alliance: return "link"
        case .remoteClaude: return "sparkle"
        case .webview, .extensionView: return "puzzlepiece.extension"
        case .extensionDiff: return "plusminus"
        }
    }
}
