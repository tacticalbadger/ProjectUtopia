import AppKit
import UtopiaAlliance
import UtopiaUpdate

extension Notification.Name {
    /// Where a port stands has changed, so the status bar should be drawn again.
    static let allianceChanged = Notification.Name("utopia.allianceChanged")
}

/// The prime's role: which workspace goes with which folder on which worker,
/// and Claude Code in those folders, shown here in the pane "Claude on
/// <worker>". It asks a worker only what `AllianceMethod` names.
final class AlliancePrime: ObservableObject {
    static let shared = AlliancePrime()

    private final class Held {
        weak var pane: RemoteClaudePane?
        let worker: String

        init(_ pane: RemoteClaudePane, worker: String = "") {
            self.pane = pane
            self.worker = worker
        }
    }

    /// The pane "Claude on <worker>" of each workspace that has one, by the
    /// workspace's folder.
    private var panes: [String: Held] = [:]
    /// Which pane shows which terminal, and whose terminal it is.
    private var routes: [String: Held] = [:]

    /// Where each workspace's port stands, by the workspace's folder.
    @Published private(set) var standings: [String: Standing] = [:]

    /// What was last read about one counterpart's two repositories.
    private struct Reading {
        let counterpart: CounterpartRecord
        /// The prime workspace's own repository on GitHub, if its origin is one.
        let leadRepository: String?
        let lead: Result<[Release], UpdateError>?
        let port: Result<[Release], UpdateError>?
    }

    private var readings: [String: Reading] = [:]
    private var checking = false
    private var checkAgain = false
    private var checkTimer: Timer?
    private var soon: Timer?
    /// What each worker last said it is running, since launch.
    private var seen: [String: [RemoteTerminal]] = [:]
    /// The workspaces whose run is being started this moment.
    private var starting: Set<String> = []
    /// What the owner was told, newest last.
    private(set) var notices: [String] = []
    /// Counterparts a worker would not take when it was last told of them,
    /// by workspace, with the worker's reason.
    private var declined: [String: String] = [:]
    /// Shows a workspace's pane "Claude on <worker>" if the workspace is
    /// open in this window, without taking the keyboard. Set by the window.
    var paneOpener: ((String) -> RemoteClaudePane?)?

    private init() {}

    func start() {
        let alliance = Alliance.shared
        alliance.whenNotified { [weak self] link, method, params in
            guard link != Alliance.primeID, let self, let params = params as? [String: Any],
                  let terminal = params["terminal"] as? String else { return }
            if method == AllianceMethod.terminalEnded, self.seen[link]?.contains(where: { $0.terminal == terminal }) == true {
                // A run may just have ended: its port is looked at again.
                self.checkNow()
            }
            // Only the worker whose terminal it is may speak for it.
            guard let route = self.routes[terminal], route.worker == link else { return }
            switch method {
            case AllianceMethod.terminalData:
                guard let pane = route.pane, pane.showing == .attached(terminal),
                      let data = (params["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return }
                pane.feed([UInt8](data))
            case AllianceMethod.terminalEnded:
                self.routes[terminal] = nil
                if let pane = route.pane, pane.showing == .attached(terminal) { pane.ended(code: params["code"] as? Int) }
            default:
                break
            }
        }
        alliance.whenAllied { [weak self] link, _ in
            guard link != Alliance.primeID else { return }
            self?.reassert(worker: link)
            self?.refreshPanes(ofWorker: link)
            self?.checkNow()
        }
        alliance.whenLost { [weak self] link in
            guard link != Alliance.primeID, let self else { return }
            self.routes = self.routes.filter { $0.value.worker != link }
            self.refreshPanes(ofWorker: link)
        }
        alliance.addToDump { [weak self] in
            guard let self else { return [:] }
            return [
                "counterparts": Alliance.shared.state.counterparts.map(self.described),
                "runs": Alliance.shared.state.runs.map { run -> [String: Any] in
                    var out: [String: Any] = ["workspace": run.workspace, "version": run.version]
                    if let terminal = run.terminal { out["terminal"] = terminal }
                    return out
                },
                "notices": self.notices,
            ]
        }
        // `gh` is found on the PATH a terminal would have, which is known a
        // moment after launch.
        Shell.whenReady { [weak self] in self?.checkNow() }
        checkTimer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in self?.checkNow() }
    }

    private func described(_ counterpart: CounterpartRecord) -> [String: Any] {
        var out: [String: Any] = [
            "workspace": counterpart.workspace, "path": counterpart.path, "byItself": counterpart.byItself,
        ]
        if let repository = counterpart.repository { out["repository"] = repository }
        if let standing = standings[counterpart.workspace] {
            out["standing"] = standing.name
            out["standingText"] = text(of: standing, for: counterpart)
            if case .unknown(let why) = standing { out["why"] = why }
        }
        return out
    }

    // MARK: Where a port stands

    /// Reads the releases of every counterpart's two repositories again.
    func checkNow() {
        guard !checking else {
            checkAgain = true
            return
        }
        let counterparts = Alliance.shared.state.counterparts
        guard !counterparts.isEmpty else {
            readings = [:]
            settle()
            return
        }
        checking = true
        soon?.invalidate()
        soon = nil
        Core.background { [weak self] in
            // A repository that several counterparts share is read once.
            var lists: [String: Result<[Release], UpdateError>] = [:]
            func releases(of repository: String) -> Result<[Release], UpdateError> {
                if let known = lists[repository] { return known }
                let read = GitHubReleases.read(repository)
                lists[repository] = read
                return read
            }
            var read: [String: Reading] = [:]
            for counterpart in counterparts {
                // The lead's repository is this workspace's origin, read as a worker reads its own.
                let origin = Git.runSync(counterpart.workspace, ["remote", "get-url", "origin"])
                let lead = origin.ok ? RunRules.repository(fromRemote: origin.out) : nil
                read[counterpart.workspace] = Reading(
                    counterpart: counterpart, leadRepository: lead,
                    lead: lead.map(releases(of:)), port: counterpart.repository.map(releases(of:)))
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.readings = read
                self.askWorkers {
                    self.checking = false
                    self.settle()
                    self.decide()
                    if self.checkAgain {
                        self.checkAgain = false
                        self.checkNow()
                    }
                }
            }
        }
    }

    /// Works out every standing from what was last read, and says so.
    private func settle() {
        var next: [String: Standing] = [:]
        for counterpart in Alliance.shared.state.counterparts {
            // What was read about a counterpart that has since changed does not count.
            guard let reading = readings[counterpart.workspace], reading.counterpart.path == counterpart.path,
                  reading.counterpart.worker == counterpart.worker else { continue }
            if let why = declined[counterpart.workspace] {
                let on = worker(counterpart.worker)?.name ?? "The worker"
                next[counterpart.workspace] = .unknown("\(on) no longer has this counterpart. \(why) Choose the counterpart again.")
                continue
            }
            let run = leadVersion(reading).flatMap { self.run(of: counterpart, version: $0.text) }
            next[counterpart.workspace] = standing(from: reading, run: run)
        }
        let before = standings
        if next != standings { standings = next }
        for counterpart in Alliance.shared.state.counterparts {
            guard let now = next[counterpart.workspace] else { continue }
            tell(now, was: before[counterpart.workspace], counterpart)
        }
        // A run that is being worked on is looked at every minute.
        if soon == nil, next.values.contains(.working) {
            soon = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
                self?.soon = nil
                self?.checkNow()
            }
        }
        NotificationCenter.default.post(name: .allianceChanged, object: nil)
    }

    private func leadVersion(_ reading: Reading) -> Version? {
        (try? reading.lead?.get()).flatMap(Release.newest)
    }

    /// The run that was started for a workspace and a version of its lead,
    /// as its worker last described it. Nil if none was started, or if the
    /// worker has not been heard from since launch.
    private func run(of counterpart: CounterpartRecord, version: String) -> RunView? {
        let runs = Alliance.shared.state.runs
        guard let record = runs.first(where: { $0.workspace == counterpart.workspace && $0.version == version }) else { return nil }
        if starting.contains(counterpart.workspace) { return RunView(running: true, quietSeconds: 0) }
        guard let listed = seen[counterpart.worker] else { return nil }
        // A run whose terminal the worker no longer lists has ended.
        guard let terminal = listed.first(where: { $0.terminal == record.terminal }) else {
            return RunView(running: false, quietSeconds: 0)
        }
        return RunView(running: terminal.running, quietSeconds: terminal.quietSeconds)
    }

    /// Tells the owner what has become of a workspace's port, once.
    private func tell(_ now: Standing, was: Standing?, _ counterpart: CounterpartRecord) {
        let workspace = counterpart.workspace
        let newest = readings[workspace].flatMap(leadVersion)
        if case .level = now, let newest {
            // Its runs for versions the lead has left behind are done with.
            Alliance.shared.update { state in
                state.runs.removeAll { run in
                    run.workspace == workspace && (Version(tag: run.version).map { $0 < newest } ?? true)
                }
            }
        }
        let isNews: Bool
        switch now {
        case .working, .needsYou, .draftWaiting, .stopped: isNews = true
        case .level, .behind, .unknown: isNews = false
        }
        guard isNews else { return }
        let runs = Alliance.shared.state.runs
        if let record = runs.first(where: { $0.workspace == workspace && $0.version == newest?.text }) {
            // A run of Utopia's remembers what was last said about it. So
            // what happened while Utopia was closed is said when it is
            // opened, and nothing is said twice.
            guard record.announced != now.name else { return }
            Alliance.shared.update { state in
                if let index = state.runs.firstIndex(where: { $0.workspace == workspace && $0.version == record.version }) {
                    state.runs[index].announced = now.name
                }
            }
            announce(now, counterpart)
        } else if let was, was.name != now.name {
            // No run of Utopia's (a draft made by hand, say): only what
            // changes while Utopia is open is news.
            announce(now, counterpart)
        }
    }

    private func announce(_ standing: Standing, _ counterpart: CounterpartRecord) {
        let name = counterpart.workspace.lastPathComponent
        let record = worker(counterpart.worker)
        let on = record?.name ?? "the worker"
        switch standing {
        case .working:
            let version = readings[counterpart.workspace].flatMap(leadVersion)?.text ?? "the new version"
            post("\(name): a port to \(version) has started on \(on).")
        case .needsYou:
            post("\(name): the port on \(on) has been quiet for 30 minutes.")
        case .draftWaiting(let version):
            let system = record.map { AlliancePrime.spoken($0.system) } ?? "the worker"
            post("\(name) \(version) for \(system) is a draft on GitHub, waiting for you to publish it.")
        case .stopped:
            post("\(name): the port on \(on) stopped without a draft.")
        case .level, .behind, .unknown:
            break
        }
    }

    private func post(_ words: String) {
        notices.append(words)
        if notices.count > 50 { notices.removeFirst(notices.count - 50) }
        AllianceNotices.post(title: "Alliance", body: words)
    }

    // MARK: Runs

    /// Asks every connected worker what it is running.
    private func askWorkers(_ done: @escaping () -> Void) {
        let connected = Alliance.shared.state.workers.map(\.id).filter { Alliance.shared.peer($0) != nil }
        guard !connected.isEmpty else {
            done()
            return
        }
        var waiting = connected.count
        for id in connected {
            terminals(of: id) { [weak self] listed in
                if let listed { self?.seen[id] = listed }
                waiting -= 1
                if waiting == 0 { done() }
            }
        }
    }

    /// After a look at every port: starts the runs that should start by
    /// themselves, one for a worker at the most.
    private func decide() {
        let state = Alliance.shared.state
        for record in state.workers {
            guard Alliance.shared.peer(record.id) != nil, let listed = seen[record.id] else { continue }
            let theirs = state.counterparts.filter { $0.worker == record.id }
            let busy = theirs.contains { isBeingWorkedOn($0.workspace) }
            for counterpart in theirs {
                guard let standing = standings[counterpart.workspace], let reading = readings[counterpart.workspace],
                      let version = leadVersion(reading)?.text, let lead = reading.leadRepository else { continue }
                let question = RunRules.Question(
                    standing: standing, byItself: counterpart.byItself, workerConnected: true, workerBusy: busy,
                    paneOpen: listed.contains { $0.path == counterpart.path && $0.running && !$0.isRun },
                    alreadyRan: state.runs.contains { $0.workspace == counterpart.workspace && $0.version == version })
                if RunRules.shouldStart(question) {
                    beginRun(counterpart, version: version, lead: lead)
                    break
                }
            }
        }
    }

    /// A run for this workspace is working, needs the owner, or is starting.
    private func isBeingWorkedOn(_ workspace: String) -> Bool {
        if starting.contains(workspace) { return true }
        switch standings[workspace] {
        case .working, .needsYou: return true
        default: return false
        }
    }

    /// Starts a run by hand: "Start a Port Now" and "Run Again".
    func startRun(workspace: String) {
        guard let counterpart = counterpart(of: workspace), let record = worker(counterpart.worker),
              !starting.contains(workspace) else { return }
        let name = workspace.lastPathComponent
        guard let reading = readings[workspace], let lead = reading.leadRepository, let version = leadVersion(reading)?.text else {
            post("\(name): no run was started, because its releases on GitHub could not be read.")
            return
        }
        switch standings[workspace] {
        case .behind, .needsYou, .stopped: break
        default:
            post("\(name): no run was started, because the port is not behind.")
            return
        }
        guard Alliance.shared.peer(record.id) != nil else {
            post("\(name): no run was started, because \(record.name) is not reachable.")
            return
        }
        // One run at a time on a worker.
        let others = Alliance.shared.state.counterparts.filter { $0.worker == record.id && $0.workspace != workspace }
        guard !others.contains(where: { isBeingWorkedOn($0.workspace) }) else {
            post("\(name): no run was started, because \(record.name) is busy with another port.")
            return
        }
        beginRun(counterpart, version: version, lead: lead)
    }

    /// The run is recorded first, so that whatever happens next it is not
    /// started a second time by itself.
    private func beginRun(_ counterpart: CounterpartRecord, version: String, lead: String) {
        let workspace = counterpart.workspace
        Alliance.shared.update { state in
            state.runs.removeAll { $0.workspace == workspace && $0.version == version }
            state.runs.append(RunRecord(workspace: workspace, version: version, terminal: nil, startedAt: Date().timeIntervalSince1970))
        }
        starting.insert(workspace)
        let written = Alliance.shared.state.instruction
        let template = written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? RunRules.defaultInstruction : written
        let instruction = RunRules.instruction(template, lead: lead, version: version)
        launch(counterpart, instruction: instruction, attempt: 0) { [weak self] result in
            guard let self else { return }
            self.starting.remove(workspace)
            switch result {
            case .success(let terminal):
                Alliance.shared.update { state in
                    if let index = state.runs.firstIndex(where: { $0.workspace == workspace && $0.version == version }) {
                        state.runs[index].terminal = terminal
                    }
                }
                // Known to be running before the worker is next asked.
                var listed = (self.seen[counterpart.worker] ?? []).filter { $0.path != counterpart.path }
                listed.append(RemoteTerminal(terminal: terminal, path: counterpart.path, running: true, isRun: true, quietSeconds: 0))
                self.seen[counterpart.worker] = listed
            case .failure(let failure):
                let on = self.worker(counterpart.worker)?.name ?? "the worker"
                self.post("\(workspace.lastPathComponent): the port could not be started on \(on). \(failure.message)")
            }
            self.settle()
        }
    }

    /// Starts Claude Code with the instruction in the counterpart, once
    /// nothing else of a run's is going there. A run left from an earlier
    /// version is ended first; a session the owner started is left alone.
    private func launch(_ counterpart: CounterpartRecord, instruction: String, attempt: Int,
                        completion: @escaping (Result<String, RPCFailure>) -> Void) {
        terminals(of: counterpart.worker) { [weak self] listed in
            guard let self else { return }
            guard let listed else {
                completion(.failure(RPCFailure(code: -1, message: "The worker did not answer.")))
                return
            }
            self.seen[counterpart.worker] = listed
            if let old = listed.first(where: { $0.path == counterpart.path && $0.running }) {
                guard old.isRun else {
                    completion(.failure(RPCFailure(code: -1, message: "A session you started there is still going.")))
                    return
                }
                guard attempt < 12 else {
                    completion(.failure(RPCFailure(code: -1, message: "The earlier run there did not end.")))
                    return
                }
                if attempt == 0 {
                    Alliance.shared.peer(counterpart.worker)?.notify(AllianceMethod.terminalEnd, ["terminal": old.terminal])
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.launch(counterpart, instruction: instruction, attempt: attempt + 1, completion: completion)
                }
                return
            }
            let pane = self.paneOpener?(counterpart.workspace) ?? self.panes[counterpart.workspace]?.pane
            self.open(workspace: counterpart.workspace, instruction: instruction, in: pane, completion: completion)
        }
    }

    /// What a run is told. Nothing at all means the default.
    func setInstruction(_ text: String) {
        Alliance.shared.update { $0.instruction = text }
        objectWillChange.send()
    }

    private func standing(from reading: Reading, run: RunView?) -> Standing {
        guard let lead = reading.lead else {
            return .unknown("This workspace's origin is not a repository on GitHub.")
        }
        guard let port = reading.port else {
            return .unknown("The counterpart's origin is not a repository on GitHub.")
        }
        switch (lead, port) {
        case (.failure(let problem), _), (_, .failure(let problem)): return .unknown(problem.message)
        case (.success(let leads), .success(let ports)): return Standing.of(lead: leads, port: ports, run: run)
        }
    }

    /// A system as a person names it.
    static func spoken(_ system: String) -> String {
        system == "macOS" ? "Mac" : system
    }

    /// The words for a standing: "Windows 0.6.0, Mac 0.6.1: behind".
    func text(of standing: Standing, for counterpart: CounterpartRecord) -> String {
        let system = worker(counterpart.worker).map { AlliancePrime.spoken($0.system) } ?? "The port"
        return standing.text(portSystem: system, leadSystem: "Mac")
    }

    /// What the status bar says about a workspace's port, if it has one.
    func statusSegment(for workspace: String, onClick: @escaping () -> Void) -> StatusBarView.Segment? {
        guard let counterpart = counterpart(of: workspace), let standing = standings[workspace] else { return nil }
        return .init(text: text(of: standing, for: counterpart), symbol: "link", action: onClick)
    }

    // MARK: Counterparts

    func counterpart(of workspace: String) -> CounterpartRecord? {
        Alliance.shared.state.counterparts.first { $0.workspace == workspace }
    }

    func worker(_ id: String) -> WorkerRecord? {
        Alliance.shared.state.workers.first { $0.id == id }
    }

    /// The name of the worker a workspace's counterpart is on.
    func workerName(of workspace: String) -> String? {
        counterpart(of: workspace).flatMap { worker($0.worker)?.name }
    }

    /// The folders a worker would let this prime make counterparts.
    func remoteWorkspaces(of worker: String, completion: @escaping (Result<[RemoteWorkspace], Error>) -> Void) {
        guard let peer = Alliance.shared.peer(worker) else {
            completion(.failure(RPCFailure(code: -1, message: "That worker is not connected.")))
            return
        }
        peer.request(AllianceMethod.workspaces) { result in
            completion(result.mapError { $0 as Error }.map { value in
                let listed = (value as? [String: Any])?["workspaces"] as? [Any] ?? []
                return listed.compactMap { try? RemoteWorkspace(json: $0) }
            })
        }
    }

    /// Makes a folder on a worker the counterpart of a workspace here: the
    /// worker is asked for the folder's repository, then to keep the folder
    /// as a counterpart, and only then is it kept here. `completion` gets
    /// what went wrong, in words, or nil.
    func setCounterpart(workspace: String, worker: String, remote: RemoteWorkspace, completion: ((String?) -> Void)? = nil) {
        guard let peer = Alliance.shared.peer(worker) else {
            completion?("That worker is not connected.")
            return
        }
        if let taken = Alliance.shared.state.counterparts.first(where: { $0.worker == worker && $0.path == remote.path && $0.workspace != workspace }) {
            completion?("That folder is already the counterpart of \(taken.workspace.lastPathComponent).")
            return
        }
        peer.request(AllianceMethod.repository, ["path": remote.path]) { [weak self] result in
            if case .failure(let failure) = result {
                completion?(failure.message)
                return
            }
            let named = ((try? result.get()) as? [String: Any])?["repository"] as? String
            // The name goes into requests to GitHub, so it is checked here
            // whatever the worker says.
            let repository = named.flatMap { RunRules.isRepository($0) ? $0 : nil }
            peer.request(AllianceMethod.counterpartSet, ["path": remote.path]) { result in
                guard let self else { return }
                if case .failure(let failure) = result {
                    completion?(failure.message)
                    return
                }
                // A workspace has one counterpart; the one it had gives way.
                if let old = self.counterpart(of: workspace), old.worker != worker || old.path != remote.path {
                    Alliance.shared.peer(old.worker)?.notify(AllianceMethod.counterpartClear, ["path": old.path])
                }
                let name = Alliance.plain(remote.name, or: remote.path.lastPathComponent)
                Alliance.shared.update { state in
                    // Choosing the folder it already has changes nothing but
                    // what the worker calls it: its switch and its runs stay.
                    if let index = state.counterparts.firstIndex(where: {
                        $0.workspace == workspace && $0.worker == worker && $0.path == remote.path
                    }) {
                        state.counterparts[index].name = name
                        state.counterparts[index].repository = repository
                        return
                    }
                    state.counterparts.removeAll { $0.workspace == workspace }
                    state.runs.removeAll { $0.workspace == workspace }
                    state.counterparts.append(CounterpartRecord(
                        workspace: workspace, worker: worker, path: remote.path, name: name, repository: repository, byItself: false))
                }
                self.changed(workspace)
                completion?(nil)
            }
        }
    }

    func clearCounterpart(workspace: String) {
        guard let old = counterpart(of: workspace) else { return }
        Alliance.shared.peer(old.worker)?.notify(AllianceMethod.counterpartClear, ["path": old.path])
        Alliance.shared.update { state in
            state.counterparts.removeAll { $0.workspace == workspace }
            state.runs.removeAll { $0.workspace == workspace }
        }
        changed(workspace)
    }

    func setByItself(_ on: Bool, workspace: String) {
        Alliance.shared.update { state in
            if let index = state.counterparts.firstIndex(where: { $0.workspace == workspace }) {
                state.counterparts[index].byItself = on
            }
        }
        changed(workspace)
    }

    /// Forgets a worker, telling it first that its counterparts are no more.
    func removeWorker(_ id: String) {
        let theirs = Alliance.shared.state.counterparts.filter { $0.worker == id }
        for counterpart in theirs {
            Alliance.shared.peer(id)?.notify(AllianceMethod.counterpartClear, ["path": counterpart.path])
        }
        Alliance.shared.removeWorker(id)
        theirs.forEach { changed($0.workspace) }
    }

    /// Tells a worker that has just connected which of its folders are this
    /// prime's counterparts. It usually knows. One that left the alliance and
    /// was added again has forgotten them, and without this every one of
    /// them would be refused from then on.
    private func reassert(worker id: String) {
        guard let peer = Alliance.shared.peer(id) else { return }
        for counterpart in Alliance.shared.state.counterparts where counterpart.worker == id {
            peer.request(AllianceMethod.counterpartSet, ["path": counterpart.path]) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.declined[counterpart.workspace] = nil
                case .failure(let failure):
                    // Only the worker's own "no" counts, not a link that was lost meanwhile.
                    guard failure.code == -32000 else { return }
                    self.declined[counterpart.workspace] = Alliance.plain(failure.message, or: "It gave no reason.", limit: 200)
                }
                self.settle()
            }
        }
    }

    /// A workspace's counterpart is not what it was: its pane looks again.
    private func changed(_ workspace: String) {
        declined[workspace] = nil
        objectWillChange.send()
        settle()
        checkNow()
        if let pane = panes[workspace]?.pane {
            routes = routes.filter { $0.value.pane !== pane }
            if pane.showing != .nothing { attach(workspace: workspace, to: pane) }
        }
    }

    // MARK: The pane "Claude on <worker>"

    func register(_ pane: RemoteClaudePane) {
        panes[pane.workspace.path] = Held(pane)
    }

    func forget(_ pane: RemoteClaudePane) {
        if panes[pane.workspace.path]?.pane === pane { panes[pane.workspace.path] = nil }
        routes = routes.filter { $0.value.pane !== pane }
    }

    /// A workspace's pane, if it has made one.
    func pane(of workspace: String) -> RemoteClaudePane? {
        panes[workspace]?.pane
    }

    private func refreshPanes(ofWorker id: String) {
        for counterpart in Alliance.shared.state.counterparts where counterpart.worker == id {
            if let pane = panes[counterpart.workspace]?.pane, pane.showing != .nothing {
                attach(workspace: counterpart.workspace, to: pane)
            }
        }
    }

    /// What a worker is running for this prime, or nil if it cannot be asked.
    func terminals(of worker: String, completion: @escaping ([RemoteTerminal]?) -> Void) {
        guard let peer = Alliance.shared.peer(worker) else {
            completion(nil)
            return
        }
        // A worker that does not answer must not hold everything up.
        var answered = false
        let asked = peer.request(AllianceMethod.terminalList) { result in
            guard !answered else { return }
            answered = true
            guard case .success(let value) = result else {
                completion(nil)
                return
            }
            let listed = (value as? [String: Any])?["terminals"] as? [Any] ?? []
            completion(listed.compactMap { try? RemoteTerminal(json: $0) })
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            guard !answered else { return }
            answered = true
            peer.forget(asked)
            completion(nil)
        }
    }

    /// Shows in the pane the terminal that is running in the workspace's
    /// counterpart, if there is one. It starts nothing.
    func attach(workspace: String, to pane: RemoteClaudePane) {
        guard let counterpart = counterpart(of: workspace), let record = worker(counterpart.worker) else {
            pane.show(.noCounterpart)
            return
        }
        guard Alliance.shared.peer(record.id) != nil else {
            pane.show(.unreachable(record.name))
            return
        }
        terminals(of: record.id) { [weak self, weak pane] listed in
            guard let self, let pane else { return }
            // The counterpart may have changed while the worker was asked.
            guard self.counterpart(of: workspace) == counterpart else { return }
            guard let listed else {
                pane.show(.unreachable(record.name))
                return
            }
            if let running = listed.first(where: { $0.path == counterpart.path && $0.running }) {
                // If it is on show already there is nothing to do, and nothing to draw twice.
                if pane.showing == .attached(running.terminal), self.routes[running.terminal]?.pane === pane { return }
                self.show(running.terminal, of: record, in: pane)
            } else if case .ended = pane.showing {
                // What the program said before it ended is on show already.
            } else if let ended = listed.last(where: { $0.path == counterpart.path }) {
                // It ended while this pane was not looking. The worker has
                // kept what it said, so that it can still be read.
                self.show(ended.terminal, of: record, in: pane, ended: true)
            } else {
                pane.show(.idle(record.name))
            }
        }
    }

    private func show(_ terminal: String, of worker: WorkerRecord, in pane: RemoteClaudePane, ended: Bool = false) {
        guard let peer = Alliance.shared.peer(worker.id) else {
            pane.show(.unreachable(worker.name))
            return
        }
        routes = routes.filter { $0.value.pane !== pane }
        routes[terminal] = Held(pane, worker: worker.id)
        pane.show(.attached(terminal))
        // The worker answers, then sends the recent text, then what follows.
        peer.request(AllianceMethod.terminalAttach, ["terminal": terminal]) { [weak self, weak pane] result in
            guard let pane, pane.showing == .attached(terminal) else { return }
            if case .failure(let failure) = result {
                self?.routes[terminal] = nil
                pane.show(.failed(worker.name, Alliance.plain(failure.message, or: "It gave no reason.", limit: 200)))
                return
            }
            guard ended else { return }
            // The worker sends what the program printed straight after its
            // answer. Whatever is asked now is answered after that text, so
            // when this answer comes the text is all here.
            peer.request(AllianceMethod.ping) { [weak self, weak pane] _ in
                guard let pane, pane.showing == .attached(terminal) else { return }
                self?.routes[terminal] = nil
                pane.ended(code: nil)
            }
        }
        if !ended {
            peer.notify(AllianceMethod.terminalResize, ["terminal": terminal, "cols": pane.cols, "rows": pane.rows])
        }
    }

    /// Starts Claude Code in the workspace's counterpart, with an opening
    /// instruction or without, and shows it in the pane if there is one.
    /// `completion` gets the terminal's name, or what went wrong.
    func open(workspace: String, instruction: String?, in pane: RemoteClaudePane?,
              completion: ((Result<String, RPCFailure>) -> Void)? = nil) {
        guard let counterpart = counterpart(of: workspace), let record = worker(counterpart.worker) else {
            pane?.show(.noCounterpart)
            completion?(.failure(RPCFailure(code: -1, message: "This workspace has no counterpart.")))
            return
        }
        guard let peer = Alliance.shared.peer(record.id) else {
            pane?.show(.unreachable(record.name))
            completion?(.failure(RPCFailure(code: -1, message: "\(record.name) is not reachable.")))
            return
        }
        var asked: [String: Any] = ["path": counterpart.path, "cols": pane?.cols ?? 100, "rows": pane?.rows ?? 30]
        if let instruction { asked["instruction"] = instruction }
        pane?.show(.starting(record.name))
        peer.request(AllianceMethod.terminalStart, asked) { [weak self, weak pane] result in
            switch result {
            case .success(let value):
                guard let terminal = (value as? [String: Any])?["terminal"] as? String else {
                    pane?.show(.failed(record.name, "The worker did not say what it started."))
                    completion?(.failure(RPCFailure(code: -1, message: "The worker did not say what it started.")))
                    return
                }
                if let pane { self?.show(terminal, of: record, in: pane) }
                completion?(.success(terminal))
            case .failure(let failure):
                pane?.show(.failed(record.name, failure.message))
                completion?(.failure(failure))
            }
        }
    }

    /// Ends Claude Code in the workspace's counterpart.
    func end(workspace: String) {
        guard let counterpart = counterpart(of: workspace) else { return }
        terminals(of: counterpart.worker) { listed in
            for terminal in listed ?? [] where terminal.path == counterpart.path && terminal.running {
                Alliance.shared.peer(counterpart.worker)?.notify(AllianceMethod.terminalEnd, ["terminal": terminal.terminal])
            }
        }
    }

    /// What was typed into a pane goes to the terminal it shows.
    func input(from pane: RemoteClaudePane, _ bytes: ArraySlice<UInt8>) {
        guard case .attached(let terminal) = pane.showing, let route = routes[terminal],
              let peer = Alliance.shared.peer(route.worker) else { return }
        var rest = bytes
        while !rest.isEmpty {
            let piece = rest.prefix(terminalChunk)
            rest = rest.dropFirst(piece.count)
            peer.notify(AllianceMethod.terminalInput, ["terminal": terminal, "data": Data(piece).base64EncodedString()])
        }
    }

    func resized(_ pane: RemoteClaudePane) {
        guard case .attached(let terminal) = pane.showing, let route = routes[terminal] else { return }
        Alliance.shared.peer(route.worker)?.notify(
            AllianceMethod.terminalResize, ["terminal": terminal, "cols": pane.cols, "rows": pane.rows])
    }
}
