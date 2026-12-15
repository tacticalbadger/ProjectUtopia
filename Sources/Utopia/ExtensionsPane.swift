import AppKit
import CryptoKit
import SwiftUI

struct VSXFiles: Decodable {
    let download: String?
    let icon: String?
    let sha256: String?
}

struct VSXExtension: Decodable, Identifiable {
    let namespace: String
    let name: String
    let version: String?
    let displayName: String?
    let description: String?
    let downloadCount: Int?
    let files: VSXFiles?

    var id: String { "\(namespace).\(name)" }
    var title: String { displayName ?? name }
}

private struct VSXSearch: Decodable {
    let extensions: [VSXExtension]
}

/// One extension's own page in the registry, which names its downloads.
private struct VSXDetail: Decodable {
    let files: VSXFiles?
}

/// Searches the Open VSX registry and installs extensions from it.
final class ExtensionsModel: ObservableObject {
    @Published var query = ""
    @Published var themesOnly = true
    @Published var results: [VSXExtension] = []
    @Published var status = "Loading…"
    @Published var busy: Set<String> = []
    @Published var installed: [String: InstalledExtension] = [:]
    @Published var onDisk: [InstalledCode] = ExtensionCatalog.installed()
    @Published var borrowable: [InstalledCode] = ExtensionCatalog.borrowable()
    @Published var showBorrowable = false
    @Published var revision = 0
    /// The extensions that have something of their own to open, by id.
    @Published var openable: Set<String> = []
    private weak var workspace: WorkspaceController?
    private var generation = 0
    private var observers: [NSObjectProtocol] = []

    init(workspace: WorkspaceController) {
        self.workspace = workspace
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.revision += 1
        })
        observers.append(center.addObserver(forName: .extensionsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.onDisk = ExtensionCatalog.installed()
            self?.borrowable = ExtensionCatalog.borrowable()
        })
        observers.append(center.addObserver(forName: .extensionMenusChanged, object: workspace, queue: .main) { [weak self] _ in
            self?.readMenus()
        })
        readMenus()
        search()
    }

    private func readMenus() {
        openable = Set((workspace?.extensionHost.views.menus ?? []).filter { !($0.openers.isEmpty && $0.views.isEmpty) }.map(\.id))
    }

    func open(_ id: String) { workspace?.extensionHost.views.open(extension: id) }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Whether the programs extensions need are there, in a sentence.
    var runtimeNote: String {
        if let node = ExtensionCatalog.node { return "Extensions run with Node.js at \(node.abbreviatingTilde)." }
        return "Node.js was not found, so extensions that run code cannot start. Install it (for example with “brew install node”)."
    }

    /// The registry's name for this Mac's kind of processor.
    private static var platform: String {
        #if arch(arm64)
        return "darwin-arm64"
        #else
        return "darwin-x64"
        #endif
    }

    /// Extensions with programs inside publish one build per platform; the
    /// one for this Mac is used when there is one, else the universal build.
    private static func download(for ext: VSXExtension) -> (URL, URL?)? {
        let base = "https://open-vsx.org/api/\(ext.namespace)/\(ext.name)"
        if let url = URL(string: "\(base)/\(platform)"), let data = try? Data(contentsOf: url),
           let detail = try? JSONDecoder().decode(VSXDetail.self, from: data),
           let link = detail.files?.download.flatMap(URL.init(string:)) {
            return (link, detail.files?.sha256.flatMap(URL.init(string:)))
        }
        guard let link = ext.files?.download.flatMap(URL.init(string:)) else { return nil }
        return (link, ext.files?.sha256.flatMap(URL.init(string:)))
    }

    func search() {
        generation += 1
        let stamp = generation
        var parts = URLComponents(string: "https://open-vsx.org/api/-/search")!
        let text = query.trimmingCharacters(in: .whitespaces)
        parts.queryItems = [
            URLQueryItem(name: "query", value: text),
            URLQueryItem(name: "size", value: "40"),
            URLQueryItem(name: "sortBy", value: text.isEmpty ? "downloadCount" : "relevance"),
            URLQueryItem(name: "sortOrder", value: "desc"),
        ] + (themesOnly ? [URLQueryItem(name: "category", value: "Themes")] : [])
        guard let url = parts.url else { return }
        status = "Searching…"
        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            let reply = data.flatMap { try? JSONDecoder().decode(VSXSearch.self, from: $0) }
            DispatchQueue.main.async {
                guard let self, self.generation == stamp else { return }
                if let reply {
                    self.results = reply.extensions
                    self.status = reply.extensions.isEmpty ? "Nothing found." : ""
                } else {
                    self.results = []
                    self.status = "The registry could not be reached. \(error?.localizedDescription ?? "")"
                }
            }
        }.resume()
    }

    func install(_ ext: VSXExtension) {
        guard !busy.contains(ext.id) else { return }
        busy.insert(ext.id)
        Core.background { [weak self] in
            let result = Result { () -> InstalledExtension in
                guard let (url, checksum) = ExtensionsModel.download(for: ext) else {
                    throw Core.Failure(message: "The registry lists no download for this extension.")
                }
                let data = try Data(contentsOf: url)
                // The registry publishes a checksum beside each package.
                if let checksum, let expected = try? String(contentsOf: checksum, encoding: .utf8) {
                    let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    let wanted = expected.split(separator: " ").first.map(String.init)?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !wanted.isEmpty, wanted != actual {
                        throw Core.Failure(message: "The download did not match the registry's checksum, so it was not installed.")
                    }
                }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("utopia-\(UUID().uuidString).vsix")
                try data.write(to: file)
                defer { try? FileManager.default.removeItem(at: file) }
                return try Core.call(InstalledExtension.self, "vsix.install", ["vsix": file.path, "dest": AppState.extensionsDir])
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy.remove(ext.id)
                switch result {
                case .success(let info):
                    self.installed[ext.id] = info
                    ThemeManager.shared.reloadCatalog()
                    NotificationCenter.default.post(name: .themeChanged, object: nil)
                    // Extensions that run code start in every open workspace.
                    ExtensionCatalog.invalidate()
                case .failure(let error):
                    Dialog.error("\(ext.title) could not be installed", error.localizedDescription)
                }
            }
        }
    }
}

struct ExtensionsView: View {
    @ObservedObject var model: ExtensionsModel

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Extensions").font(.system(size: 15, weight: .semibold)).foregroundColor(.theme(.fg))
                Text("From the Open VSX registry of VS Code extensions. To open one that has pages of its own, such as a chat, press Open beside it here, or right-click in any pane and choose Extensions.")
                    .font(.system(size: 12)).foregroundColor(.theme(.muted)).fixedSize(horizontal: false, vertical: true)
                Text(model.runtimeNote).font(.system(size: 11.5)).foregroundColor(.theme(.muted))
                if !model.onDisk.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("INSTALLED").font(.system(size: 10.5, weight: .semibold)).foregroundColor(.theme(.muted))
                        ForEach(model.onDisk) { ext in
                            HStack(spacing: 8) {
                                Toggle("", isOn: Binding(get: { ext.isEnabled }, set: { ExtensionCatalog.setEnabled(ext.id, $0) }))
                                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                                Text(ext.name).font(.system(size: 12.5, weight: .medium)).foregroundColor(.theme(.fg))
                                Text(ext.version).font(.system(size: 11)).foregroundColor(.theme(.muted))
                                Text(ext.summary).font(.system(size: 11)).foregroundColor(.theme(.muted)).lineLimit(1)
                                Spacer()
                                if model.openable.contains(ext.id) { Button("Open") { model.open(ext.id) }.controlSize(.small) }
                                Button("Remove") { ExtensionCatalog.uninstall(ext) }.controlSize(.small)
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.theme(.sidebarBg))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                if !model.borrowable.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Button {
                            model.showBorrowable.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: model.showBorrowable ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                                Text("FROM THE VS CODE ON THIS MAC  \(model.borrowable.filter(\.isEnabled).count) of \(model.borrowable.count) on")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundColor(.theme(.muted))
                        }
                        .buttonStyle(.plain)
                        if model.showBorrowable {
                            Text("These are used where VS Code keeps them, and only the ones you switch on. Some publishers, Microsoft among them, license their extensions for use in their own products only.")
                                .font(.system(size: 11)).foregroundColor(.theme(.muted)).fixedSize(horizontal: false, vertical: true)
                            ForEach(model.borrowable) { ext in
                                HStack(spacing: 8) {
                                    Toggle("", isOn: Binding(get: { ext.isEnabled }, set: { ExtensionCatalog.setBorrowed(ext.id, $0) }))
                                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                                    Text(ext.name).font(.system(size: 12.5, weight: .medium)).foregroundColor(.theme(.fg))
                                    Text(ext.origin == .vscodeBundled ? "built into VS Code" : ext.id).font(.system(size: 11)).foregroundColor(.theme(.muted)).lineLimit(1)
                                    Spacer()
                                    if model.openable.contains(ext.id) { Button("Open") { model.open(ext.id) }.controlSize(.small) }
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.theme(.sidebarBg))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                HStack(spacing: 10) {
                    TextField("Search Open VSX", text: $model.query)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.search() }
                    Picker("", selection: $model.themesOnly) {
                        Text("Themes").tag(true)
                        Text("Everything").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                    .onChange(of: model.themesOnly) { model.search() }
                }
                if !model.status.isEmpty {
                    Text(model.status).font(.system(size: 12)).foregroundColor(.theme(.muted))
                }
            }
            .padding(16)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(model.results) { ext in
                    ExtensionRow(ext: ext, model: model)
                    Divider().opacity(0.35)
                }
            }
        }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.theme(.bg))
        .environment(\.colorScheme, T.isDark ? .dark : .light)
        .id(model.revision)
    }
}

private struct ExtensionRow: View {
    let ext: VSXExtension
    @ObservedObject var model: ExtensionsModel

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: ext.files?.icon.flatMap(URL.init(string:))) { image in
                image.resizable().aspectRatio(contentMode: .fit)
            } placeholder: {
                RoundedRectangle(cornerRadius: 6).fill(Color.theme(.sidebarBg))
                    .overlay(Image(systemName: "puzzlepiece.extension").foregroundColor(.theme(.muted)))
            }
            .frame(width: 38, height: 38)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(ext.title).font(.system(size: 13, weight: .semibold)).foregroundColor(.theme(.fg))
                    Text(ext.namespace).font(.system(size: 11.5)).foregroundColor(.theme(.muted))
                    if let n = ext.downloadCount {
                        Text("↓ \(n.formatted(.number.notation(.compactName)))").font(.system(size: 11)).foregroundColor(.theme(.muted))
                    }
                }
                if let description = ext.description, !description.isEmpty {
                    Text(description).font(.system(size: 12)).foregroundColor(.theme(.muted)).lineLimit(2)
                }
                if let info = model.installed[ext.id] { installedNote(info) }
            }
            Spacer(minLength: 8)
            if model.busy.contains(ext.id) {
                ProgressView().controlSize(.small)
            } else if model.installed[ext.id] == nil {
                Button("Install") { model.install(ext) }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    @ViewBuilder
    private func installedNote(_ info: InstalledExtension) -> some View {
        if info.themes.isEmpty {
            Text(info.runsCode ? "Installed and started in the open workspaces." : "Installed.")
                .font(.system(size: 11.5)).foregroundColor(.theme(.added))
        } else {
            HStack(spacing: 6) {
                Text("Installed. Apply:").font(.system(size: 11.5)).foregroundColor(.theme(.muted))
                ForEach(info.themes.prefix(6)) { theme in
                    Button(theme.name) { ThemeManager.shared.select(theme) }
                        .controlSize(.small)
                }
            }
        }
    }
}

final class ExtensionsPane: Pane {
    private(set) lazy var model = ExtensionsModel(workspace: workspace)
    private lazy var host = NSHostingView(rootView: ExtensionsView(model: model))

    override var view: NSView { host }
}
