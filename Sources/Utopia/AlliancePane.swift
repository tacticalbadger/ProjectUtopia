import AppKit
import SwiftUI
import UtopiaAlliance

/// What one Alliance pane keeps for itself: what is typed but not yet
/// entered, and a count that redraws it when the theme changes.
final class AlliancePaneModel: ObservableObject {
    @Published var addresses: [String: String] = [:]
    @Published var revision = 0
    @Published var showsInstruction = false
    /// The workspace the pane is in, which a counterpart can be added for.
    weak var workspace: WorkspaceController?
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.revision += 1
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}

struct AllianceView: View {
    @ObservedObject var alliance: Alliance
    @ObservedObject var pane: AlliancePaneModel
    @ObservedObject var hosting = AllianceWorker.shared
    @ObservedObject var leading = AlliancePrime.shared

    private var role: AllianceState.Role { alliance.state.role }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Alliance").font(.system(size: 15, weight: .semibold)).foregroundColor(.theme(.fg))
                    Spacer()
                    Text(heading).font(.system(size: 12)).foregroundColor(.theme(.muted))
                }
                switch role {
                case .none: neither
                case .prime: prime
                case .worker: worker
                }
                if let problem = alliance.problem {
                    Text(problem).font(.system(size: 12)).foregroundColor(.theme(.muted))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.theme(.bg))
        .environment(\.colorScheme, T.isDark ? .dark : .light)
        .id(pane.revision)
    }

    private var heading: String {
        switch role {
        case .none: return "This Mac is in no alliance"
        case .prime: return "This Mac is the prime"
        case .worker: return "This Mac is a worker"
        }
    }

    // MARK: Parts

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundColor(.theme(.muted)).fixedSize(horizontal: false, vertical: true)
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 10.5, weight: .semibold)).foregroundColor(.theme(.muted))
    }

    private func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.theme(.sidebarBg))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// The six digits in two groups, as they are easier to compare.
    private func spaced(_ code: String) -> String {
        code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
    }

    private func digits(_ code: String) -> some View {
        Text(spaced(code)).font(.system(size: 22, weight: .semibold, design: .monospaced)).foregroundColor(.theme(.fg))
    }

    private var acceptSwitch: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { alliance.state.accepting }, set: { alliance.setAccepting($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .disabled(!alliance.state.workers.isEmpty)
            Text("Accept an alliance (port \(String(Alliance.port)))").font(.system(size: 12.5)).foregroundColor(.theme(.fg))
            if alliance.state.accepting && !alliance.listening {
                Text("the port could not be opened").font(.system(size: 11.5)).foregroundColor(.theme(.warning))
            }
        }
    }

    private var addWorker: some View {
        HStack(spacing: 10) {
            Button("Add a Worker…") { AllianceActions.addWorker() }
                .disabled(alliance.request != nil || alliance.calling != nil || alliance.state.accepting || alliance.state.prime != nil)
            if let address = alliance.calling {
                ProgressView().controlSize(.small)
                Text("Calling \(address)…").font(.system(size: 12)).foregroundColor(.theme(.muted))
            }
        }
    }

    // MARK: No role yet

    @ViewBuilder private var neither: some View {
        note("An alliance lets Utopia on one machine work through Utopia on another. The prime is the machine you work at: "
            + "it shows where each app's port on a worker stands, and can start Claude Code there to bring a port level. "
            + "A machine is a prime or a worker, one at a time.")
        box {
            label("To make this Mac the prime")
            note("On the other machine, open Utopia and switch on “Accept an alliance” in its Alliance pane. Then add it here.")
            addWorker
        }
        if let request = alliance.request, !request.incoming { asking(request) }
        box {
            label("To make this Mac a worker")
            note("While the switch is on, a prime on your network can ask to form an alliance. Nothing is agreed until you allow it here.")
            acceptSwitch
        }
    }

    // MARK: The prime

    @ViewBuilder private var prime: some View {
        box {
            label("Workers")
            ForEach(alliance.state.workers, id: \.id) { worker in
                workerRow(worker)
            }
            addWorker
        }
        if let request = alliance.request, !request.incoming { asking(request) }
        box {
            label("Counterparts")
            if alliance.state.counterparts.isEmpty {
                note("A counterpart is the folder on a worker that matches a workspace here: the same app, for the worker's system.")
            }
            ForEach(alliance.state.counterparts, id: \.workspace) { counterpart in
                counterpartRow(counterpart)
            }
            if let workspace = pane.workspace {
                Button(leading.counterpart(of: workspace.path) == nil
                       ? "Add a Counterpart for \(workspace.name)…" : "Change the Counterpart of \(workspace.name)…") {
                    AllianceActions.chooseCounterpart(for: workspace)
                }
                .disabled(alliance.connected.isEmpty)
            }
        }
        box {
            Button(pane.showsInstruction ? "Instruction for a Run" : "Instruction for a Run…") { pane.showsInstruction.toggle() }
                .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundColor(.theme(.fg))
            if pane.showsInstruction {
                note("What Claude Code on a worker is told when a run starts, the same for every workspace. "
                    + "{lead} becomes the lead's repository and {version} the version it has published. "
                    + "A run should end at a draft: Utopia publishes nothing, and neither should a run.")
                TextEditor(text: Binding(get: { alliance.state.instruction }, set: { leading.setInstruction($0) }))
                    .font(.system(size: 12)).frame(minHeight: 110, maxHeight: 180)
                    .scrollContentBackground(.hidden).padding(6)
                    .background(Color.theme(.inputBg)).clipShape(RoundedRectangle(cornerRadius: 6))
                Button("Use the Default") { leading.setInstruction(RunRules.defaultInstruction) }
                    .controlSize(.small).disabled(alliance.state.instruction == RunRules.defaultInstruction)
            }
        }
        note("To make this Mac a worker instead, remove its workers first. A machine is a prime or a worker, one at a time.")
    }

    private func counterpartRow(_ counterpart: CounterpartRecord) -> some View {
        let worker = leading.worker(counterpart.worker)?.name ?? "a worker that was removed"
        let standing = leading.standings[counterpart.workspace]
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("\(counterpart.workspace.lastPathComponent)  →  \(worker) › \(counterpart.name)")
                    .font(.system(size: 12.5)).foregroundColor(.theme(.fg)).lineLimit(1)
                Spacer(minLength: 8)
                Text("By itself").font(.system(size: 11.5)).foregroundColor(.theme(.muted)).fixedSize()
                Toggle("", isOn: Binding(
                    get: { counterpart.byItself },
                    set: { leading.setByItself($0, workspace: counterpart.workspace) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                Button("Remove") { leading.clearCounterpart(workspace: counterpart.workspace) }.controlSize(.small).fixedSize()
            }
            if let standing {
                HStack(spacing: 10) {
                    Text(leading.text(of: standing, for: counterpart)).font(.system(size: 11.5))
                        .foregroundColor(.theme(AllianceView.isAsking(standing) ? .warning : .muted))
                    if let offer = AllianceView.offer(standing, byItself: counterpart.byItself) {
                        Button(offer) { leading.startRun(workspace: counterpart.workspace) }.controlSize(.small)
                    }
                }
                if case .unknown(let why) = standing { note(why) }
            } else {
                Text("Reading the releases on GitHub…").font(.system(size: 11.5)).foregroundColor(.theme(.muted))
            }
        }
    }

    /// What the owner can start by hand from a standing, if anything.
    private static func offer(_ standing: Standing, byItself: Bool) -> String? {
        switch standing {
        case .behind: return byItself ? nil : "Start a Port Now"
        case .needsYou, .stopped: return "Run Again"
        case .level, .working, .draftWaiting, .unknown: return nil
        }
    }

    /// Whether a standing is one the owner may want to do something about.
    private static func isAsking(_ standing: Standing) -> Bool {
        switch standing {
        case .needsYou, .stopped, .draftWaiting, .unknown: return true
        case .level, .behind, .working: return false
        }
    }

    private func workerRow(_ worker: WorkerRecord) -> some View {
        let isConnected = alliance.connected.contains(worker.id)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Circle().fill(Color.theme(isConnected ? .added : .muted)).frame(width: 8, height: 8)
                Text(worker.name).font(.system(size: 12.5, weight: .medium)).foregroundColor(.theme(.fg)).lineLimit(1)
                Text(isConnected ? "connected" : "not reachable").font(.system(size: 11.5))
                    .foregroundColor(.theme(isConnected ? .muted : .warning)).fixedSize()
                Spacer(minLength: 8)
                Button("Remove") { AllianceActions.remove(worker) }.controlSize(.small).fixedSize()
            }
            HStack(spacing: 8) {
                Text("\(worker.system), Utopia \(worker.version)").font(.system(size: 11.5)).foregroundColor(.theme(.muted))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("at").font(.system(size: 11.5)).foregroundColor(.theme(.muted))
                TextField("name or address", text: Binding(
                    get: { pane.addresses[worker.id] ?? worker.address },
                    set: { pane.addresses[worker.id] = $0 }))
                    .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 170)
                    .onSubmit {
                        if let typed = pane.addresses[worker.id] { alliance.setAddress(typed, ofWorker: worker.id) }
                        pane.addresses[worker.id] = nil
                    }
            }
            .padding(.leading, 16)
            if let formed = alliance.formed, formed.worker == worker.id {
                HStack(spacing: 10) {
                    Text("Formed with the number \(spaced(formed.code)). If \(worker.name) did not show that number and wait for you to allow it, something else answered: remove it.")
                        .font(.system(size: 11.5)).foregroundColor(.theme(.warning)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("It Did") { alliance.dismissFormed() }.controlSize(.small).fixedSize()
                }
                .padding(.leading, 16)
            }
        }
    }

    /// The prime's request, waiting for the worker's owner.
    private func asking(_ request: Alliance.Request) -> some View {
        box {
            label("Forming an alliance")
            HStack(spacing: 14) {
                digits(request.code)
                Text("Click Allow on \(request.name) if it shows the same number.")
                    .font(.system(size: 12.5)).foregroundColor(.theme(.fg)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Cancel") { alliance.answer(allow: false) }
            }
        }
    }

    // MARK: A worker

    @ViewBuilder private var worker: some View {
        box {
            acceptSwitch
            if let prime = alliance.state.prime {
                HStack(spacing: 8) {
                    let isConnected = alliance.connected.contains(Alliance.primeID)
                    Circle().fill(Color.theme(isConnected ? .added : .muted)).frame(width: 8, height: 8)
                    Text("Prime: \(prime.name), \(isConnected ? "connected" : "not connected")")
                        .font(.system(size: 12.5)).foregroundColor(.theme(.fg))
                    Spacer(minLength: 8)
                    Button("Leave the Alliance") { AllianceActions.leave() }.controlSize(.small)
                }
            } else if alliance.request == nil {
                note("Waiting for a prime to ask. On the prime, choose “Add a Worker…” and name this Mac.")
            }
            if alliance.state.prime != nil || alliance.state.accepting {
                note("To make this Mac a prime instead, switch this off and leave the alliance first.")
            }
            if !alliance.state.hosted.isEmpty {
                note("Counterparts here: " + alliance.state.hosted.map(hosting.name(of:)).joined(separator: ", "))
            }
            ForEach(hosting.terminals.filter(\.running), id: \.id) { terminal in
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Running for the prime: Claude in \(hosting.name(of: terminal.path))")
                        .font(.system(size: 12.5)).foregroundColor(.theme(.fg))
                    Spacer(minLength: 8)
                    Button("Stop") { hosting.stop(terminal.id) }.controlSize(.small)
                }
            }
        }
        if let request = alliance.request, request.incoming {
            box {
                label("A request")
                HStack(spacing: 14) {
                    digits(request.code)
                    Text("\(request.name) wants to form an alliance. Allow it only if it shows the same number.")
                        .font(.system(size: 12.5)).foregroundColor(.theme(.fg)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Refuse") { alliance.answer(allow: false) }
                    Button("Allow") { alliance.answer(allow: true) }
                }
            }
        }
    }
}

/// What the Alliance pane and menu do that asks the owner something first.
enum AllianceActions {
    static func addWorker() {
        let detail = "Type the name or address of the other machine. On that machine, open Utopia and switch on "
            + "“Accept an alliance” in its Alliance pane first. Both machines then show the same six digits."
        guard let address = Dialog.prompt("Add a Worker", detail: detail, placeholder: "its name or address", button: "Call")
        else { return }
        Alliance.shared.addWorker(address: address)
    }

    static func remove(_ worker: WorkerRecord) {
        let detail = "This Mac forgets \(worker.name) and its counterparts. To end the alliance on \(worker.name) as well, "
            + "choose Leave the Alliance there."
        guard Dialog.confirm("Remove \(worker.name)?", detail, button: "Remove", destructive: true) else { return }
        AlliancePrime.shared.removeWorker(worker.id)
    }

    /// Lists the folders the connected workers offer, to pick the one that
    /// matches a workspace here.
    static func chooseCounterpart(for workspace: WorkspaceController) {
        let prime = AlliancePrime.shared
        let workers = Alliance.shared.state.workers.filter { Alliance.shared.connected.contains($0.id) }
        guard !workers.isEmpty else {
            Dialog.error("No worker is connected", "A counterpart is chosen from the folders a worker has open in Utopia.")
            return
        }
        var items: [PaletteItem] = []
        var waiting = workers.count
        for worker in workers {
            prime.remoteWorkspaces(of: worker.id) { [weak workspace] result in
                for remote in (try? result.get()) ?? [] {
                    let title = Alliance.plain(remote.name, or: remote.path.lastPathComponent)
                    items.append(PaletteItem(title: title, subtitle: "\(worker.name) › \(Alliance.plain(remote.path, limit: 200))", symbol: "link") {
                        guard let workspace else { return }
                        prime.setCounterpart(workspace: workspace.path, worker: worker.id, remote: remote) { problem in
                            if let problem { Dialog.error("That folder could not be made the counterpart", problem) }
                        }
                    })
                }
                waiting -= 1
                guard waiting == 0, let workspace else { return }
                if items.isEmpty {
                    Dialog.error("The worker has no workspace to offer", "Open the folder in Utopia on the worker first.")
                } else {
                    workspace.window?.pick(placeholder: "The counterpart of \(workspace.name)", items: items)
                }
            }
        }
    }

    static func leave() {
        let detail = "This Mac forgets its prime and its counterparts. What is running for the prime is left running "
            + "until you stop it."
        guard Dialog.confirm("Leave the alliance?", detail, button: "Leave", destructive: true) else { return }
        Alliance.shared.leave()
    }
}

final class AlliancePane: Pane {
    private let model = AlliancePaneModel()
    private lazy var host: NSHostingView<AllianceView> = {
        model.workspace = workspace
        return NSHostingView(rootView: AllianceView(alliance: .shared, pane: model))
    }()

    override var view: NSView { host }
}
