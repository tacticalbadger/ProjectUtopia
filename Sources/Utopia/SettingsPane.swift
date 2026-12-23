import AppKit
import SwiftUI

/// What the settings and extensions views watch.
final class SettingsModel: ObservableObject {
    @Published var settings = AppState.shared.settings
    @Published var themes: [ThemeInfo] = ThemeManager.shared.catalog
    @Published var revision = 0
    @Published var filter = ""
    @Published var updateSummary = Updater.shared.summary
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.themes = ThemeManager.shared.catalog
            self?.revision += 1
        })
        // The themes extensions bring are read after launch, and may arrive
        // while the settings are on show.
        observers.append(center.addObserver(forName: .themeCatalogChanged, object: nil, queue: .main) { [weak self] _ in
            self?.themes = ThemeManager.shared.catalog
        })
        observers.append(center.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.settings = AppState.shared.settings
        })
        observers.append(center.addObserver(forName: .updateChanged, object: nil, queue: .main) { [weak self] _ in
            self?.updateSummary = Updater.shared.summary
        })
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func set(_ change: (inout Settings) -> Void) {
        change(&settings)
        AppState.shared.update(change)
    }

    func bind<V>(_ path: WritableKeyPath<Settings, V>) -> Binding<V> {
        Binding(get: { self.settings[keyPath: path] }, set: { value in self.set { $0[keyPath: path] = value } })
    }

    func color(_ path: WritableKeyPath<Settings, String>) -> Binding<Color> {
        Binding(
            get: { Color(nsColor: NSColor(hex: self.settings[keyPath: path]) ?? .white) },
            set: { value in
                let hex = NSColor(value).hexString
                if hex != self.settings[keyPath: path] { self.set { $0[keyPath: path] = hex } }
            })
    }

    static let monospacedFamilies: [String] = {
        NSFontManager.shared.availableFontFamilies.filter { family in
            !family.hasPrefix(".") && (NSFont(name: family, size: 12)?.isFixedPitch ?? false)
        }
    }()
}

extension Color {
    static func theme(_ key: K) -> Color { Color(nsColor: T[key]) }
}

private struct SettingsSection<Content: View>: View {
    let title: String
    let note: String?
    @ViewBuilder var content: Content

    init(_ title: String, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundColor(.theme(.fg))
            if let note {
                Text(note).font(.system(size: 12)).foregroundColor(.theme(.muted)).fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    private var grouped: [(String, [ThemeInfo])] {
        let filter = model.filter
        let wanted = model.themes.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
        var order: [String] = []
        var map: [String: [ThemeInfo]] = [:]
        for theme in wanted {
            if map[theme.source] == nil { order.append(theme.source) }
            map[theme.source, default: []].append(theme)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                themeSection
                colorSection
                fontSection
                editorSection
                workspaceSection
                claudeSection
                updateSection
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.theme(.bg))
        .environment(\.colorScheme, T.isDark ? .dark : .light)
        .id(model.revision)
    }

    private var themeSection: some View {
        SettingsSection("Theme", note: "Utopia uses VS Code's theme format. Themes from the copy of VS Code on this Mac are listed here too, and the Extensions pane installs more.") {
            TextField("Filter themes", text: $model.filter)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(grouped, id: \.0) { source, themes in
                    Text(source.uppercased())
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.theme(.muted))
                        .padding(.top, 10).padding(.bottom, 4).padding(.horizontal, 10)
                    ForEach(themes) { theme in
                        ThemeRow(theme: theme, selected: theme.id == model.settings.themeID) {
                            ThemeManager.shared.select(theme)
                        }
                    }
                }
            }
            .padding(.bottom, 8)
            .frame(maxWidth: 460, alignment: .leading)
            .background(Color.theme(.sidebarBg))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private var colorSection: some View {
        SettingsSection("Text colours", note: "Pick the text and background colours yourself, the way a terminal profile works. They replace the theme's own colours everywhere: editor, terminal and side panes.") {
            Toggle("Use my own text colours", isOn: model.bind(\.overrides.enabled))
            if model.settings.overrides.enabled {
                HStack(spacing: 18) {
                    ColorPicker("Text", selection: model.color(\.overrides.foreground), supportsOpacity: false)
                    ColorPicker("Background", selection: model.color(\.overrides.background), supportsOpacity: false)
                    ColorPicker("Cursor", selection: model.color(\.overrides.cursor), supportsOpacity: false)
                    ColorPicker("Selection", selection: model.color(\.overrides.selection), supportsOpacity: false)
                }
                Toggle("Keep the theme's syntax colours on top", isOn: model.bind(\.overrides.keepSyntaxColors))
                HStack(spacing: 8) {
                    ForEach(ColorPreset.all) { preset in
                        Button {
                            model.set {
                                $0.overrides.foreground = preset.foreground
                                $0.overrides.background = preset.background
                                $0.overrides.cursor = preset.cursor
                                $0.overrides.selection = preset.selection
                            }
                        } label: {
                            Text(preset.name)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundColor(Color(nsColor: NSColor(hex: preset.foreground) ?? .white))
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .background(Color(nsColor: NSColor(hex: preset.background) ?? .black))
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.theme(.border)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var fontSection: some View {
        SettingsSection("Font") {
            HStack(spacing: 14) {
                Picker("Family", selection: model.bind(\.fontName)) {
                    Text("System Monospaced").tag("")
                    ForEach(SettingsModel.monospacedFamilies, id: \.self) { Text($0).tag($0) }
                }
                .frame(maxWidth: 300)
                Stepper("Editor \(model.settings.fontSize, specifier: "%.0f") pt", value: model.bind(\.fontSize), in: 8...32, step: 1)
                Stepper("Terminal \(model.settings.terminalFontSize, specifier: "%.1f") pt", value: model.bind(\.terminalFontSize), in: 8...32, step: 0.5)
            }
        }
    }

    private var editorSection: some View {
        SettingsSection("Editor") {
            HStack(spacing: 18) {
                Stepper("Tab width \(model.settings.tabWidth)", value: model.bind(\.tabWidth), in: 1...8)
                Toggle("Insert spaces for Tab", isOn: model.bind(\.insertSpaces))
                Toggle("Wrap long lines", isOn: model.bind(\.wordWrap))
            }
            Toggle("Show hidden files in the Explorer", isOn: model.bind(\.showHiddenFiles))
        }
    }

    private var workspaceSection: some View {
        SettingsSection("Workspaces", note: "Every folder inside a projects folder is offered in the workspace switcher (⌃R), so you never need File › Open to reach it.") {
            Picker("Workspace bar", selection: model.bind(\.workspaceBar)) {
                Text("Top").tag("top")
                Text("Left").tag("left")
                Text("Right").tag("right")
                Text("Hidden").tag("hidden")
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 320)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.settings.projectRoots, id: \.self) { root in
                    HStack {
                        Image(systemName: "folder")
                        Text(root.abbreviatingTilde).font(.system(size: 12, design: .monospaced))
                        Spacer()
                        Button("Remove") { model.set { $0.projectRoots.removeAll { $0 == root } } }
                    }
                    .foregroundColor(.theme(.fg))
                    .frame(maxWidth: 460)
                }
                Button("Add Projects Folder…") {
                    guard let url = Dialog.chooseFolder(title: "Choose a folder that holds your projects", button: "Add") else { return }
                    model.set { if !$0.projectRoots.contains(url.path) { $0.projectRoots.append(url.path) } }
                }
            }
        }
    }

    private var claudeSection: some View {
        SettingsSection("Claude", note: "The Claude pane runs Claude Code in the workspace folder, using your own sign-in. Change the command to pass options, for example “claude --continue”.") {
            TextField("Command", text: model.bind(\.claudeCommand))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .frame(maxWidth: 360)
            Toggle("Start Claude Code as soon as a workspace shows its pane", isOn: model.bind(\.claudeAutoStart))
        }
    }
}

extension SettingsView {
    fileprivate var updateSection: some View {
        SettingsSection("Updates", note: "Utopia looks on GitHub for a new version once a day, downloads it in the background and installs it when you quit. It installs a download only if the developer who signed this copy signed it too, and Apple has notarized it.") {
            Toggle("Keep Utopia up to date automatically", isOn: model.bind(\.autoUpdate))
            HStack(spacing: 12) {
                Button("Check Now") { Updater.shared.check(asked: true) }
                Text(model.updateSummary)
                    .font(.system(size: 12))
                    .foregroundColor(.theme(.muted))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ThemeRow: View {
    let theme: ThemeInfo
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : (theme.kind == "light" ? "sun.max" : "moon"))
                    .foregroundColor(selected ? .theme(.accent) : .theme(.muted))
                    .frame(width: 16)
                Text(theme.name).foregroundColor(.theme(.sidebarFg))
                Spacer()
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(selected ? Color.theme(.listActiveBg) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

final class SettingsPane: Pane {
    private let model = SettingsModel()
    private lazy var host = NSHostingView(rootView: SettingsView(model: model))

    override var view: NSView { host }
}
