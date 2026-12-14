import AppKit
import Combine
import UtopiaAlliance

/// This copy's part in an alliance, whichever role it has: what it remembers,
/// whether its port is open, which of the others it is connected to, and the
/// request that is on show while an alliance is being formed.
///
/// The connection itself (the port, the keys, the encryption) is the core's.
/// This class tells the core what to do and turns what the core reports into
/// state the panes can show. What a prime asks of a worker once the two are
/// allied belongs to the two roles, `AlliancePrime` and `AllianceWorker`,
/// which get each link from here.
final class Alliance: ObservableObject {
    static let shared = Alliance()

    /// The worker's port: 8867, which spells UTOP on a phone's keys.
    static var port: Int {
        ProcessInfo.processInfo.environment["UTOPIA_ALLIANCE_PORT"].flatMap { Int($0) } ?? 8867
    }

    /// A worker's link to its prime goes by this name; a prime's links go by
    /// the ids of its workers.
    static let primeID = "prime"

    /// A request to form an alliance, on show on both machines.
    struct Request: Equatable {
        let link: Int
        let code: String
        /// What the other machine calls itself.
        let name: String
        /// True on the worker, which is asked; false on the prime, which asks.
        let incoming: Bool
    }

    /// Saved through `AppState` on every change.
    @Published private(set) var state: AllianceState
    @Published private(set) var listening = false
    /// Worker ids; `primeID` on a worker.
    @Published private(set) var connected: Set<String> = []
    @Published private(set) var request: Request?
    /// The last failure, in words.
    @Published private(set) var problem: String?
    /// The address being called for the first time, until it answers.
    @Published private(set) var calling: String?
    /// The worker this prime has just formed an alliance with, and the
    /// number that was on show. Nobody clicks on the prime, so the number is
    /// kept beside the worker for the owner to check against the worker's.
    @Published private(set) var formed: Formed?

    struct Formed: Equatable {
        let worker: String
        let code: String
    }

    /// A request from the other side of an allied link that is not a ping:
    /// the link's name, the method, its parameters, and a reply to call once.
    var requests: ((String, String, Any?, @escaping (Result<Any?, RPCFailure>) -> Void) -> Void)?

    private enum Call {
        /// To a worker this prime knows, by its id.
        case known(String)
        /// To an address the owner typed, to form an alliance.
        case forming(String)
    }

    private struct Linked: Decodable {
        let link: Int
    }

    private struct Opened: Decodable {
        let port: Int
    }

    private var calls: [Int: Call] = [:]
    /// The request the owner of this worker has allowed, until it is allied.
    private var allowed: Int?
    /// What the core reported about a call before its number was known here.
    private var early: [Int: [[String: Any]]] = [:]
    /// The workers a call is on its way to.
    private var trying: Set<String> = []
    private var links: [String: (link: Int, peer: RPCPeer)] = [:]
    /// When each link last answered a ping, by the clock that stops in sleep.
    private var heard: [String: TimeInterval] = [:]
    private var notifiedHandlers: [(String, String, Any?) -> Void] = []
    private var dumpParts: [() -> [String: Any]] = []
    private var alliedHandlers: [(String, RPCPeer) -> Void] = []
    private var lostHandlers: [(String) -> Void] = []
    private var timer: Timer?

    private init() {
        state = AppState.shared.file.alliance
    }

    private func change(_ body: (inout AllianceState) -> Void) {
        var next = state
        body(&next)
        guard next != state else { return }
        state = next
        AppState.shared.file.alliance = next
        AppState.shared.save()
    }

    /// For the roles, which keep counterparts, runs and the instruction here.
    func update(_ body: (inout AllianceState) -> Void) {
        change(body)
    }

    // MARK: Starting

    /// Called once at launch: opens the port if this copy accepts an
    /// alliance, and calls every worker it knows.
    func start() {
        guard timer == nil else { return }
        Transport.install()
        Transport.onAllianceEvent = { [weak self] event in self?.handle(event) }
        if state.accepting { listen() }
        state.workers.forEach(call)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.upkeep() }
    }

    /// What this copy tells the other about itself.
    private var hello: [String: Any] {
        ["name": Host.current().localizedName ?? "A Mac", "system": "macOS", "version": Updater.shared.version]
    }

    private func identity() -> (private: String, public: String)? {
        do {
            return try AllianceKeys.identity()
        } catch {
            problem = error.localizedDescription
            return nil
        }
    }

    /// Text from another machine is shown as plain words, and not much of it.
    static func plain(_ value: Any?, or fallback: String = "", limit: Int = 80) -> String {
        guard let text = value as? String else { return fallback }
        let kept = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        let clean = String(String(String.UnicodeScalarView(kept)).prefix(limit)).trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? fallback : clean
    }

    // MARK: Every half minute

    private func upkeep() {
        if state.accepting && !listening { listen() }
        let now = ProcessInfo.processInfo.systemUptime
        for (id, entry) in links {
            if now - (heard[id] ?? now) > 60 {
                drop(id)
                continue
            }
            entry.peer.request(AllianceMethod.ping) { [weak self] result in
                if case .success = result { self?.heard[id] = ProcessInfo.processInfo.systemUptime }
            }
        }
        state.workers.forEach(call)
    }

    // MARK: A worker's port

    private func listen() {
        guard !listening, let me = identity() else { return }
        var asked: [String: Any] = ["port": Alliance.port, "private": me.private, "hello": hello]
        if let prime = state.prime { asked["prime"] = prime.key }
        do {
            _ = try Core.call(Opened.self, "alliance.listen", asked)
            listening = true
        } catch {
            problem = "This Mac cannot accept an alliance: \(error.localizedDescription)."
        }
    }

    private func unlisten() {
        _ = try? Core.call(Bool.self, "alliance.unlisten")
        listening = false
        if request?.incoming == true { request = nil }
    }

    /// The switch "Accept an alliance". Off until the owner turns it on.
    func setAccepting(_ on: Bool) {
        if on {
            guard state.workers.isEmpty else {
                problem = "This Mac is a prime. Remove its workers before it accepts an alliance."
                return
            }
            problem = nil
            change { $0.accepting = true }
            listen()
        } else {
            change { $0.accepting = false }
            unlisten()
        }
    }

    /// A worker forgets its prime. What runs for the prime is left running.
    func leave() {
        drop(Alliance.primeID)
        change {
            $0.prime = nil
            $0.hosted = []
        }
        // The port is opened afresh, so that it too forgets the prime.
        if listening {
            unlisten()
            if state.accepting { listen() }
        }
    }

    // MARK: A prime's workers

    /// Calls a machine the owner named, to form an alliance with it. Its
    /// code comes on show when it answers.
    func addWorker(address: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, request == nil, calling == nil else { return }
        guard !state.accepting, state.prime == nil else {
            problem = "This Mac is a worker. Leave its alliance before it takes a worker of its own."
            return
        }
        guard let me = identity() else { return }
        problem = nil
        calling = address
        let asked: [String: Any] = ["host": address, "port": Alliance.port, "private": me.private, "hello": hello]
        Core.async(Linked.self, "alliance.connect", asked) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let linked):
                self.register(linked.link, .forming(address))
            case .failure:
                self.calling = nil
                self.problem = "\(address) is not reachable."
            }
        }
    }

    private func call(_ worker: WorkerRecord) {
        guard links[worker.id] == nil, !trying.contains(worker.id), let me = identity() else { return }
        trying.insert(worker.id)
        let asked: [String: Any] = [
            "host": worker.address, "port": Alliance.port, "private": me.private, "hello": hello, "worker": worker.key,
        ]
        Core.async(Linked.self, "alliance.connect", asked) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let linked):
                self.register(linked.link, .known(worker.id))
            case .failure:
                self.trying.remove(worker.id)
                if let still = self.state.workers.first(where: { $0.id == worker.id }) {
                    self.problem = "\(still.name) is not reachable."
                }
            }
        }
    }

    private func register(_ link: Int, _ call: Call) {
        calls[link] = call
        (early.removeValue(forKey: link) ?? []).forEach(handle)
    }

    /// The owner's answer to the request on show: Allow or Refuse on the
    /// worker, Cancel (`allow` false) on the prime.
    func answer(allow: Bool) {
        guard let request else { return }
        if request.incoming {
            let taken = (try? Core.call(Bool.self, "alliance.allow", ["link": request.link, "allow": allow])) ?? false
            // Once allowed, the request stays on show until the core says the two are allied.
            if allow && taken { allowed = request.link }
            if !allow || !taken { self.request = nil }
        } else if !allow {
            calls[request.link] = nil
            close(request.link)
            self.request = nil
            calling = nil
        }
    }

    func setAddress(_ address: String, ofWorker id: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, let worker = state.workers.first(where: { $0.id == id }), worker.address != address else { return }
        change { state in
            if let index = state.workers.firstIndex(where: { $0.id == id }) { state.workers[index].address = address }
        }
        if links[id] == nil, let changed = state.workers.first(where: { $0.id == id }) { call(changed) }
    }

    func removeWorker(_ id: String) {
        drop(id)
        trying.remove(id)
        change { state in
            state.counterparts.removeAll { $0.worker == id }
            state.workers.removeAll { $0.id == id }
        }
        if formed?.worker == id { formed = nil }
        if state.workers.isEmpty { problem = nil }
    }

    // MARK: What the core reports

    private func close(_ link: Int) {
        _ = try? Core.call(Bool.self, "alliance.close", ["link": link])
    }

    private func handle(_ event: [String: Any]) {
        guard let link = event["link"] as? Int, let name = event["event"] as? String else { return }
        let mine = event["side"] as? String == "prime"
        if mine && calls[link] == nil {
            // A call's events can arrive before `alliance.connect` has come
            // back with its number. They are kept until it has.
            if early.count < 32 { early[link, default: []].append(event) }
            return
        }
        let hello = event["hello"] as? [String: Any] ?? [:]
        let who = Alliance.plain(hello["name"], or: "Another machine")
        let key = Alliance.plain(event["key"])
        switch (name, mine) {
        case ("code", _):
            calling = nil
            request = Request(link: link, code: Alliance.plain(event["code"]), name: who, incoming: !mine)
        case ("allied", true):
            alliedToWorker(link, key: key, name: who, hello: hello, code: request?.link == link ? request?.code : nil)
        case ("allied", false):
            alliedToPrime(link, key: key, name: who)
        case ("refused", true):
            refused(link, reason: event["reason"] as? String ?? "closed")
        case ("gone", false):
            if request?.link == link { request = nil }
        case ("locked", false):
            problem = "Three requests to form an alliance did not finish, so this Mac takes no more. "
                + "Switch “Accept an alliance” off and on to take requests again."
        default:
            break
        }
    }

    private func alliedToWorker(_ link: Int, key: String, name: String, hello: [String: Any], code: String?) {
        guard let call = calls.removeValue(forKey: link) else { return }
        let system = Alliance.plain(hello["system"], or: "unknown", limit: 24)
        let version = Alliance.plain(hello["version"], or: "?", limit: 24)
        let id: String
        switch call {
        case .known(let known):
            trying.remove(known)
            // It may have been removed while the call was on its way.
            guard state.workers.contains(where: { $0.id == known }) else {
                close(link)
                return
            }
            id = known
        case .forming(let address):
            calling = nil
            if request?.link == link { request = nil }
            // A worker formed with before keeps its place and its counterparts.
            id = state.workers.first(where: { $0.key == key })?.id ?? UUID().uuidString
            if !state.workers.contains(where: { $0.id == id }) {
                change { $0.workers.append(WorkerRecord(id: id, name: name, address: address, key: key, system: system, version: version)) }
            } else {
                change { state in
                    if let index = state.workers.firstIndex(where: { $0.id == id }) { state.workers[index].address = address }
                }
            }
        }
        change { state in
            guard let index = state.workers.firstIndex(where: { $0.id == id }) else { return }
            state.workers[index].name = name
            state.workers[index].system = system
            state.workers[index].version = version
        }
        problem = nil
        if let code { formed = Formed(worker: id, code: code) }
        establish(id, link)
    }

    /// The owner has checked the number beside the new worker.
    func dismissFormed() {
        formed = nil
    }

    private func alliedToPrime(_ link: Int, key: String, name: String) {
        if request?.link == link { request = nil }
        let byOwner = allowed == link
        if byOwner { allowed = nil }
        // The core lets nobody through but the prime, or the one the owner
        // has just allowed. This is the same rule, checked again here.
        guard WorkerRules.takesPrime(key: key, known: state.prime?.key, allowedByOwner: byOwner) else {
            close(link)
            return
        }
        change { $0.prime = PrimeRecord(name: name, key: key) }
        problem = nil
        establish(Alliance.primeID, link)
    }

    private func refused(_ link: Int, reason: String) {
        guard let call = calls.removeValue(forKey: link) else { return }
        if request?.link == link { request = nil }
        switch call {
        case .forming:
            calling = nil
            problem = Alliance.words(forRefusal: reason)
        case .known(let id):
            trying.remove(id)
            guard let worker = state.workers.first(where: { $0.id == id }) else { return }
            problem = reason == "closed"
                ? "\(worker.name) did not answer as this Mac's worker. Utopia keeps trying. "
                    + "If it has left the alliance, choose Add a Worker… and name it again."
                : Alliance.words(forRefusal: reason)
        }
    }

    static func words(forRefusal reason: String) -> String {
        switch reason {
        case "refused": return "That machine refused."
        case "expired": return "Nobody allowed the request in time. Choose Add a Worker… to ask again."
        case "other-worker": return "That is not the worker this alliance was formed with."
        case "allied-already":
            return "That worker is already in an alliance with this Mac. Choose Leave the Alliance there, then add it again."
        default:
            return "That machine did not accept. If it already has a prime, choose Leave the Alliance there first."
        }
    }

    // MARK: Allied links

    private func establish(_ id: String, _ link: Int) {
        // A newer link to the same machine takes the place of an older one.
        drop(id)
        let peer = RPCPeer(transport: Transport.adopt(session: link))
        links[id] = (link, peer)
        heard[id] = ProcessInfo.processInfo.systemUptime
        peer.transport.onExit = { [weak self] _ in self?.lost(id, link: link) }
        peer.onRequest = { [weak self] method, params, reply in
            if method == AllianceMethod.ping {
                reply(.success([String: Any]()))
            } else if let requests = self?.requests {
                requests(id, method, params, reply)
            } else {
                reply(.failure(RPCFailure(code: -32601, message: "\(method) is not something this copy answers")))
            }
        }
        peer.onNotification = { [weak self] method, params in
            self?.notifiedHandlers.forEach { $0(id, method, params) }
        }
        connected.insert(id)
        alliedHandlers.forEach { $0(id, peer) }
    }

    private func lost(_ id: String, link: Int) {
        guard let entry = links[id], entry.link == link else { return }
        links[id] = nil
        heard[id] = nil
        connected.remove(id)
        entry.peer.failAll("The other machine is not connected.")
        lostHandlers.forEach { $0(id) }
    }

    /// Ends the link to one machine from this side.
    private func drop(_ id: String) {
        guard let entry = links[id] else { return }
        entry.peer.transport.stop()
        lost(id, link: entry.link)
    }

    /// The allied link to a worker (by its id) or to the prime (`primeID`).
    func peer(_ id: String) -> RPCPeer? {
        links[id]?.peer
    }

    /// Adds something to do whenever a link becomes allied.
    func whenAllied(_ handler: @escaping (String, RPCPeer) -> Void) {
        alliedHandlers.append(handler)
    }

    /// Adds something to do with what the other side of a link says without
    /// asking: the link's name, the method and its parameters.
    func whenNotified(_ handler: @escaping (String, String, Any?) -> Void) {
        notifiedHandlers.append(handler)
    }

    /// Adds a part to `dump`, for a role to say where it stands.
    func addToDump(_ part: @escaping () -> [String: Any]) {
        dumpParts.append(part)
    }

    /// Adds something to do whenever an allied link is lost.
    func whenLost(_ handler: @escaping (String) -> Void) {
        lostHandlers.append(handler)
    }

    // MARK: For checks

    private var roleName: String {
        switch state.role {
        case .none: return "none"
        case .prime: return "prime"
        case .worker: return "worker"
        }
    }

    /// Where this copy stands, for `alliance:dump`. A part that does not
    /// apply is left out.
    func dump() -> [String: Any] {
        var out: [String: Any] = [
            "role": roleName,
            "accepting": state.accepting,
            "listening": listening,
            "workers": state.workers.map { worker -> [String: Any] in
                ["name": worker.name, "address": worker.address, "connected": connected.contains(worker.id),
                 "system": worker.system, "version": worker.version]
            },
        ]
        if let request { out["code"] = request.code }
        if let formed { out["formed"] = ["code": formed.code] }
        if let problem { out["problem"] = problem }
        if let prime = state.prime {
            out["prime"] = ["name": prime.name, "connected": connected.contains(Alliance.primeID)]
        }
        for part in dumpParts { out.merge(part()) { _, new in new } }
        return out
    }
}

// MARK: - Steps for a scripted run

/// What `alliance:ask` was answered, in the order it asked.
private var scriptReplies: [[String: Any]] = []
private var liveDump: Timer?
private var obeyed: Timer?

extension MainWindowController {
    private func writeAllianceDump(to file: String) {
        var dump = Alliance.shared.dump()
        if let showing = paneShowing { dump["showing"] = showing }
        if let ws = current, let pane = AlliancePrime.shared.pane(of: ws.path) {
            dump["pane"] = ["state": pane.showing.name]
        }
        if !scriptReplies.isEmpty { dump["replies"] = scriptReplies }
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys]
        if let data = try? JSONSerialization.data(withJSONObject: dump, options: options) {
            try? data.write(to: URL(fileURLWithPath: file), options: .atomic)
        }
    }

    /// `ask <method> <parameters as JSON>`: one request to the first worker.
    private func allianceAsk(_ text: String) {
        let method = text.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        let json = text.dropFirst(method.count).trimmingCharacters(in: .whitespaces)
        let params = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) ?? [String: Any]()
        let place = scriptReplies.count
        scriptReplies.append(["error": "no answer yet"])
        guard let worker = Alliance.shared.state.workers.first, let peer = Alliance.shared.peer(worker.id) else {
            scriptReplies[place] = ["error": "the worker is not connected"]
            return
        }
        peer.request(method, params) { result in
            switch result {
            case .success(let value): scriptReplies[place] = ["result": value ?? [String: Any]()]
            case .failure(let failure): scriptReplies[place] = ["error": failure.message]
            }
            NSLog("%@", "Utopia: alliance \(method) answered \(scriptReplies[place])")
        }
    }

    /// `alliance:<what> [<argument>]` in UTOPIA_RUN.
    func allianceStep(_ step: String) {
        let what = step.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        let argument = step.dropFirst(what.count).trimmingCharacters(in: .whitespaces)
        let alliance = Alliance.shared
        switch what {
        case "accept": alliance.setAccepting(argument == "on")
        case "add": alliance.addWorker(address: argument)
        case "allow": alliance.answer(allow: true)
        case "refuse": alliance.answer(allow: false)
        case "leave": alliance.leave()
        case "dump": writeAllianceDump(to: argument)
        case "live":
            // Keeps the file up to date, for a check that reads it as it goes.
            liveDump?.invalidate()
            liveDump = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                self?.writeAllianceDump(to: argument)
            }
        case "ask": allianceAsk(argument)
        case "counterpart":
            // `counterpart <folder on the worker>`, for the current workspace and the first worker.
            guard let ws = current, let worker = alliance.state.workers.first else { return }
            AlliancePrime.shared.remoteWorkspaces(of: worker.id) { result in
                guard let remote = (try? result.get())?.first(where: { $0.path == argument }) else {
                    NSLog("%@", "Utopia: the worker does not list \(argument)")
                    return
                }
                AlliancePrime.shared.setCounterpart(workspace: ws.path, worker: worker.id, remote: remote) { problem in
                    if let problem { NSLog("%@", "Utopia: no counterpart: \(problem)") }
                }
            }
        case "byitself":
            if let ws = current { AlliancePrime.shared.setByItself(argument == "on", workspace: ws.path) }
        case "open":
            // Shows the pane and presses its button.
            guard let ws = current else { return }
            ws.showTool(.remoteClaude)
            if let pane = AlliancePrime.shared.pane(of: ws.path) {
                AlliancePrime.shared.open(workspace: ws.path, instruction: nil, in: pane)
            }
        case "type":
            if let ws = current { AlliancePrime.shared.pane(of: ws.path)?.typed(Array(argument.utf8)[...]) }
        case "text":
            // What the pane has been given to draw.
            let fed = current.flatMap { AlliancePrime.shared.pane(of: $0.path)?.fed } ?? []
            try? Data(fed).write(to: URL(fileURLWithPath: argument), options: .atomic)
        case "end":
            if let ws = current { AlliancePrime.shared.end(workspace: ws.path) }
        case "check": AlliancePrime.shared.checkNow()
        case "stopall": AllianceWorker.shared.endAll()
        case "savelayout": saveLayoutAsDefault()
        case "start":
            if let ws = current { AlliancePrime.shared.startRun(workspace: ws.path) }
        case "obey":
            // Does the steps that are added to a file, a line each, as they
            // are added, so a check can decide what comes next as it goes.
            var done = 0
            obeyed?.invalidate()
            obeyed = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                guard let self, let text = try? String(contentsOfFile: argument, encoding: .utf8) else { return }
                // A line counts once it is complete.
                let lines = text.components(separatedBy: "\n").dropLast()
                for line in lines.dropFirst(done) {
                    done += 1
                    if line.hasPrefix("alliance:") {
                        self.allianceStep(String(line.dropFirst("alliance:".count)))
                    } else if !line.isEmpty {
                        self.runScript(line)
                    }
                }
            }
        default: NSLog("%@", "Utopia: unknown alliance step \(step)")
        }
    }
}
