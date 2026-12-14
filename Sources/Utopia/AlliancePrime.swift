import AppKit
import UtopiaAlliance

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

    private init() {}

    func start() {
        let alliance = Alliance.shared
        alliance.whenNotified { [weak self] link, method, params in
            guard link != Alliance.primeID, let self, let params = params as? [String: Any],
                  let terminal = params["terminal"] as? String,
                  // Only the worker whose terminal it is may speak for it.
                  let route = self.routes[terminal], route.worker == link else { return }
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
            if link != Alliance.primeID { self?.refreshPanes(ofWorker: link) }
        }
        alliance.whenLost { [weak self] link in
            guard link != Alliance.primeID, let self else { return }
            self.routes = self.routes.filter { $0.value.worker != link }
            self.refreshPanes(ofWorker: link)
        }
        alliance.addToDump { [weak self] in
            guard let self else { return [:] }
            return ["counterparts": Alliance.shared.state.counterparts.map(self.described)]
        }
    }

    private func described(_ counterpart: CounterpartRecord) -> [String: Any] {
        var out: [String: Any] = [
            "workspace": counterpart.workspace, "path": counterpart.path, "byItself": counterpart.byItself,
        ]
        if let repository = counterpart.repository { out["repository"] = repository }
        return out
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

    /// A workspace's counterpart is not what it was: its pane looks again.
    private func changed(_ workspace: String) {
        objectWillChange.send()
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
        peer.request(AllianceMethod.terminalList) { result in
            guard case .success(let value) = result else {
                completion(nil)
                return
            }
            let listed = (value as? [String: Any])?["terminals"] as? [Any] ?? []
            completion(listed.compactMap { try? RemoteTerminal(json: $0) })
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
                self.show(running.terminal, of: record, in: pane)
            } else if case .ended = pane.showing {
                // What the program said before it ended stays on show.
            } else {
                pane.show(.idle(record.name))
            }
        }
    }

    private func show(_ terminal: String, of worker: WorkerRecord, in pane: RemoteClaudePane) {
        guard let peer = Alliance.shared.peer(worker.id) else {
            pane.show(.unreachable(worker.name))
            return
        }
        routes = routes.filter { $0.value.pane !== pane }
        routes[terminal] = Held(pane, worker: worker.id)
        pane.show(.attached(terminal))
        // The worker answers, then sends the recent text, then what follows.
        peer.request(AllianceMethod.terminalAttach, ["terminal": terminal]) { [weak self, weak pane] result in
            guard case .failure(let failure) = result, let pane, pane.showing == .attached(terminal) else { return }
            self?.routes[terminal] = nil
            pane.show(.failed(worker.name, failure.message))
        }
        peer.notify(AllianceMethod.terminalResize, ["terminal": terminal, "cols": pane.cols, "rows": pane.rows])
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
