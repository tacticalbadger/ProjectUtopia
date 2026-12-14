import AppKit
import UtopiaUpdate

extension Notification.Name {
    static let updateChanged = Notification.Name("utopia.updateChanged")
}

/// What the core makes of a release on GitHub (see core/src/update.rs).
struct UpdateOffer: Decodable {
    struct Asset: Decodable {
        let id: Int
        let name: String
        let size: Int
        let sha256: String?
        let url: String
    }

    /// "newer" or "current".
    let status: String
    let version: String
    let tag: String?
    let title: String?
    let notes: String?
    let page: String?
    let asset: Asset?
}

/// Keeps the app up to date. It reads the newest release from GitHub,
/// downloads it, and installs it when the app quits, but only once the
/// download has proved to be the same developer's work: signed with the
/// Developer ID team that signed this copy, unchanged since, and notarized.
final class Updater {
    static let shared = Updater()

    enum Phase: Equatable {
        case idle
        case checking
        case downloading(String)
        /// This version is downloaded, checked and waiting for the app to quit.
        case ready(String)
    }

    /// Where the release list was read; the download comes the same way.
    private enum Source {
        /// GitHub's public API.
        case github
        /// GitHub's command-line tool with the user's own sign-in, which is
        /// how a private repository is reached.
        case cli(String)
        /// A file named by UTOPIA_UPDATE_FEED, for testing the updater.
        case file
    }

    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { changed() } }
    }
    /// One line on where things stand, for the settings pane.
    private(set) var summary: String
    /// This copy's version.
    let version: String

    private let repository: String?
    private let signer: CodeSignature.Signer?
    private let bundlePath = Bundle.main.bundlePath
    private let scripted = ProcessInfo.processInfo.environment["UTOPIA_RUN"] != nil
    private let feedFile = ProcessInfo.processInfo.environment["UTOPIA_UPDATE_FEED"]
    private let work = DispatchQueue(label: "utopia.updates", qos: .utility)

    private var offer: UpdateOffer?
    private var stagedApp: String?
    private var lastChecked: Date?
    /// A passing message for the status bar.
    private var notice: String?
    /// The user chose Check for Updates, so the outcome is shown, not just noted.
    private var asked = false
    private var reopen = false
    private var poweringOff = false
    private var timer: Timer?

    private var folder: String { AppState.supportDir.appendingPath("Updates") }
    private var unpacked: String { folder.appendingPath("unpacked") }
    private var resultFile: String { folder.appendingPath("result") }
    private var logFile: String { folder.appendingPath("update.log") }

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        version = info["CFBundleShortVersionString"] as? String ?? "0"
        let named = (info["UtopiaUpdateRepository"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let isRepository = named.range(of: "^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", options: .regularExpression) != nil
        repository = isRepository ? named : nil
        signer = CodeSignature.signer(ofAppAt: bundlePath)
        summary = "You have Utopia \(version)."
    }

    // MARK: Starting and checking

    /// Called once at launch.
    func start() {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        trimLog()
        reportLastInstall()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            self?.poweringOff = true
        }
        // A scripted check run asks for what it wants to see.
        guard !scripted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.checkIfDue() }
    }

    /// Once shortly after launch, then whenever a day has gone by.
    private func checkIfDue() {
        guard AppState.shared.settings.autoUpdate, phase == .idle, obstacle == nil else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < 24 * 3600 { return }
        check(asked: false)
    }

    /// Why this copy cannot update itself at all, in words for the user.
    private var obstacle: String? {
        if signer == nil {
            return "This copy was built on this Mac and is not signed by a developer, so there is no telling whether a download comes from the same place. Released copies of Utopia update themselves."
        }
        if repository == nil && feedFile == nil {
            return "This copy was not told where its releases are published."
        }
        return UpdateFiles.problemInstalling(at: bundlePath)
    }

    /// Looks for a newer release, and downloads one that is found. `asked`
    /// is true when the user chose Check for Updates and so wants an answer.
    func check(asked: Bool) {
        if case .ready = phase {
            if asked { offerRestart() }
            return
        }
        guard phase == .idle else {
            // A check that was already under way now answers to the user.
            if asked { self.asked = true }
            return
        }
        self.asked = asked
        if let obstacle {
            summary = obstacle
            log("cannot update: \(obstacle)")
            if asked { present("This copy of Utopia cannot update itself", obstacle) }
            changed()
            return
        }
        log("checking; this is \(version)")
        phase = .checking
        Shell.whenReady { [self] in
            work.async { [self] in
                let result = Result { try findOffer() }
                DispatchQueue.main.async { self.found(result) }
            }
        }
    }

    private func found(_ result: Result<(UpdateOffer, Source), Error>) {
        lastChecked = Date()
        switch result {
        case .failure(let error):
            let message = Self.message(of: error)
            log("the check failed: \(message)")
            summary = "The last check for updates failed: \(message)"
            phase = .idle
            if asked { present("Utopia could not check for updates", message) }
        case .success(let (offer, source)):
            guard offer.status == "newer", offer.asset != nil else {
                log("\(version) is the newest")
                summary = "Utopia \(version) is the newest version."
                phase = .idle
                if asked { present("Utopia is up to date", "Version \(version) is the newest there is.") }
                break
            }
            log("found \(offer.version)")
            self.offer = offer
            if asked, !confirm("Utopia \(offer.version) is available",
                               "You have \(version). The new version is downloaded, checked, and installed when Utopia restarts.",
                               notes: offer.notes, button: "Download and Install") {
                summary = "Utopia \(offer.version) is available."
                phase = .idle
                break
            }
            download(offer, from: source)
        }
        changed()
    }

    // MARK: The release list

    private func findOffer() throws -> (UpdateOffer, Source) {
        let (release, source) = try latestRelease()
        return (try Core.call(UpdateOffer.self, "update.offer", ["release": release, "current": version]), source)
    }

    private func latestRelease() throws -> (String, Source) {
        if let feedFile {
            guard let text = try? String(contentsOfFile: feedFile, encoding: .utf8) else {
                throw UpdateError("The release list at \(feedFile) could not be read.")
            }
            return (text, .file)
        }
        guard let repository, let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw UpdateError("This copy was not told where its releases are published.")
        }
        let reply = get(url)
        if reply.status == 200, let data = reply.data {
            return (String(decoding: data, as: UTF8.self), .github)
        }
        if reply.status == 0 {
            throw UpdateError("GitHub could not be reached: \(reply.error ?? "there was no answer").")
        }
        // A private repository answers 404 to a stranger. The user's own
        // sign-in with GitHub's command-line tool can read it.
        log("GitHub answered \(reply.status) without a sign-in")
        guard let gh = Shell.which("gh") else {
            throw UpdateError("GitHub does not show the releases of \(repository) to the public (it answered \(reply.status)). "
                + "If that repository is private, install GitHub's command-line tool and sign in with “gh auth login”. Utopia then uses your sign-in to fetch updates.")
        }
        let listed = Self.tool(gh, ["api", "repos/\(repository)/releases/latest"], environment: Self.cliEnvironment)
        guard listed.status == 0 else {
            throw UpdateError("GitHub does not show the releases of \(repository) to the public, and “gh” could not read them either: \(Self.firstLine(listed.errors))")
        }
        return (listed.output, .cli(gh))
    }

    /// What `gh` is run with: the login shell's environment, and nothing that
    /// would make it stop to ask.
    static var cliEnvironment: [String: String] {
        var environment = Shell.environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        environment["NO_COLOR"] = "1"
        return environment
    }

    // MARK: Downloading and checking

    private func download(_ offer: UpdateOffer, from source: Source) {
        guard let asset = offer.asset else { return }
        phase = .downloading(offer.version)
        work.async { [self] in
            let result = Result { try fetchAndCheck(offer, asset, source) }
            DispatchQueue.main.async { self.downloaded(offer, result) }
        }
    }

    private func downloaded(_ offer: UpdateOffer, _ result: Result<String, Error>) {
        switch result {
        case .success(let app):
            log("\(offer.version) is downloaded and checked")
            stagedApp = app
            summary = "Utopia \(offer.version) is downloaded and will be installed when you quit."
            phase = .ready(offer.version)
            if asked { offerRestart() }
        case .failure(let error):
            let message = Self.message(of: error)
            log("\(offer.version) was not installed: \(message)")
            clearDownloads()
            summary = "Utopia \(offer.version) was not installed: \(message)"
            phase = .idle
            if asked {
                present("Utopia \(offer.version) was not installed", message)
            } else {
                flash("Utopia \(offer.version) could not be installed. Settings has the reason.")
            }
        }
        changed()
    }

    /// Downloads a release's app and puts it through every check. Returns
    /// the path of the unpacked app, which is then fit to install.
    private func fetchAndCheck(_ offer: UpdateOffer, _ asset: UpdateOffer.Asset, _ source: Source) throws -> String {
        guard let signer, let requirement = CodeSignature.requirement(for: signer) else {
            throw UpdateError("This copy's own signature could not be read, so there is nothing to compare the download with.")
        }
        let files = FileManager.default
        let downloads = folder.appendingPath("download")
        for directory in [downloads, unpacked] {
            try? files.removeItem(atPath: directory)
            try files.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }
        // The core made this name from a version it had read as numbers.
        let zip = downloads.appendingPath(asset.name)
        switch source {
        case .file:
            // A test's download is a file, or an https address to try the real fetch.
            if let url = URL(string: asset.url), url.scheme == "https" {
                try fetch(url, to: zip)
                break
            }
            let from = URL(string: asset.url).flatMap { $0.isFileURL ? $0.path : nil } ?? asset.url
            do { try files.copyItem(atPath: from, toPath: zip) } catch {
                throw UpdateError("The download at \(from) could not be read.")
            }
        case .github:
            guard let url = URL(string: asset.url), url.scheme == "https" else {
                throw UpdateError("The release gave no address for its download.")
            }
            try fetch(url, to: zip)
        case .cli(let gh):
            guard let repository, let tag = offer.tag else { throw UpdateError("The release gave no tag to download.") }
            let got = Self.tool(gh, ["release", "download", tag, "--repo", repository, "--pattern", asset.name, "--dir", downloads, "--clobber"],
                                environment: Self.cliEnvironment)
            guard got.status == 0 else {
                throw UpdateError("“gh” could not download \(asset.name): \(Self.firstLine(got.errors))")
            }
        }
        guard files.fileExists(atPath: zip) else { throw UpdateError("The download did not arrive.") }

        if let sha256 = asset.sha256, try UpdateFiles.sha256(ofFileAt: zip) != sha256 {
            throw UpdateError("The download does not match the checksum GitHub lists for it.")
        }
        // ditto keeps every entry inside the folder it unpacks into.
        guard Self.tool("/usr/bin/ditto", ["-x", "-k", zip, unpacked]).status == 0 else {
            throw UpdateError("The download could not be unpacked.")
        }
        let app = try UpdateFiles.app(in: unpacked)
        guard UpdateFiles.version(ofAppAt: app) == offer.version else {
            throw UpdateError("The download is not Utopia \(offer.version), the version its release names.")
        }
        try checkSignature(of: app, requirement)
        guard Self.tool("/usr/sbin/spctl", ["--assess", "--type", "execute", app]).status == 0 else {
            throw UpdateError("Apple has not notarized the download.")
        }
        try? files.removeItem(atPath: downloads)
        return app
    }

    private func checkSignature(of app: String, _ requirement: String) throws {
        do {
            try CodeSignature.check(app, requirement: requirement)
        } catch let problem as SignatureProblem {
            switch problem {
            case .unsigned: throw UpdateError("The download is not signed.")
            case .changed: throw UpdateError("The download's files are not the ones its developer signed.")
            case .wrongSigner: throw UpdateError("The download is not signed by the developer of this copy of Utopia.")
            case .other(let code): throw UpdateError("The download's signature could not be checked (error \(code)).")
            }
        }
    }

    // MARK: Installing

    /// Offers to restart into the version that is waiting.
    func offerRestart() {
        guard case .ready(let waiting) = phase else { return }
        if confirm("Utopia \(waiting) is ready to install",
                   "Utopia will close, update itself and open again with your workspaces as they were. If you would rather carry on, it updates when you next quit.",
                   notes: offer?.notes, button: "Restart and Update", cancel: "Later"), !scripted {
            restartToInstall()
        }
    }

    /// Quits so the waiting version can be installed, then opens it.
    func restartToInstall() {
        guard case .ready = phase else { return }
        reopen = true
        NSApp.terminate(nil)
    }

    /// The user backed out of quitting, at an unsaved file's prompt.
    func quitCancelled() {
        reopen = false
    }

    /// Called as the app quits. Hands a version that is waiting to the
    /// installer, which works once this process has gone.
    func installOnQuit() {
        guard case .ready(let waiting) = phase, let stagedApp else { return }
        // A Mac that is shutting down would stop the installer half-way.
        guard !poweringOff else {
            log("\(waiting) was not installed because the Mac is shutting down")
            return
        }
        guard obstacle == nil, let signer, let requirement = CodeSignature.requirement(for: signer) else { return }
        // Checked again: it has been sitting in a folder other programs can write to.
        do {
            try CodeSignature.check(stagedApp, requirement: requirement)
        } catch {
            log("\(waiting) was not installed: it no longer passes the signature check (\(error))")
            return
        }
        let files = FileManager.default
        guard let script = Bundle.main.path(forResource: "install", ofType: "sh", inDirectory: "update") else {
            log("\(waiting) was not installed: this copy has no installer script")
            return
        }
        // The script runs from a copy, because the app it lives in is about to be replaced.
        let copy = folder.appendingPath("install.sh")
        try? files.removeItem(atPath: copy)
        try? files.removeItem(atPath: resultFile)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The installer is started in the background so that it outlives this process.
        task.arguments = ["-c", "/usr/bin/nohup /bin/sh \"$0\" \"$@\" >> \"$UTOPIA_UPDATE_LOG\" 2>&1 &",
                          copy, "\(ProcessInfo.processInfo.processIdentifier)", stagedApp, bundlePath, reopen ? "yes" : "no", resultFile]
        task.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "UTOPIA_UPDATE_LOG": logFile]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try files.copyItem(atPath: script, toPath: copy)
            try task.run()
            task.waitUntilExit()
            log("handed \(waiting) to the installer\(reopen ? ", to reopen afterwards" : "")")
        } catch {
            log("\(waiting) was not installed: the installer could not be started (\(error.localizedDescription))")
        }
    }

    /// At launch: says how the installer got on, if it ran since last time.
    private func reportLastInstall() {
        guard let result = try? String(contentsOfFile: resultFile, encoding: .utf8) else {
            clearDownloads()
            return
        }
        try? FileManager.default.removeItem(atPath: resultFile)
        let line = result.trimmingCharacters(in: .whitespacesAndNewlines)
        log("the installer said “\(line)”; this is \(version)")
        if line == "ok" {
            clearDownloads()
            summary = "Utopia was updated to \(version)."
            flash("Utopia was updated to \(version)")
            return
        }
        // The new version is kept so it can be put in place by hand.
        let reason = line.hasPrefix("failed: ") ? String(line.dropFirst("failed: ".count)) : line
        summary = "The last update could not be installed: \(reason)."
        let kept = try? UpdateFiles.app(in: unpacked)
        guard !scripted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Utopia could not install its update"
            alert.informativeText = "The installer reported that \(reason). You still have version \(self.version)."
                + (kept == nil ? "" : " The new version was kept, so you can put it in place yourself.")
            alert.addButton(withTitle: "OK")
            if kept != nil { alert.addButton(withTitle: "Show the New Version in Finder") }
            if alert.runModal() == .alertSecondButtonReturn, let kept {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: kept)])
            }
        }
    }

    private func clearDownloads() {
        stagedApp = nil
        for name in ["download", "unpacked", "install.sh"] {
            try? FileManager.default.removeItem(atPath: folder.appendingPath(name))
        }
    }

    // MARK: What the window shows

    /// What the status bar says about updates, when there is something to say.
    var statusSegment: StatusBarView.Segment? {
        switch phase {
        case .checking where asked:
            return .init(text: "Checking for updates…", symbol: "arrow.triangle.2.circlepath", action: nil)
        case .downloading(let incoming):
            return .init(text: "Downloading Utopia \(incoming)…", symbol: "arrow.down.circle", action: nil)
        case .ready(let waiting):
            return .init(text: "Restart to update to \(waiting)", symbol: "arrow.down.app") { [weak self] in self?.offerRestart() }
        default:
            return notice.map { .init(text: $0, symbol: "checkmark.seal", action: nil) }
        }
    }

    /// For checking a build end to end: what the updater is doing.
    var stateForLog: String {
        "\(phase), version \(version), at \(bundlePath), signed by a developer: \(signer != nil), obstacle: \(obstacle ?? "none"), summary: \(summary)"
    }

    private func changed() {
        NotificationCenter.default.post(name: .updateChanged, object: nil)
    }

    /// Shows a message in the status bar for a few seconds.
    private func flash(_ message: String) {
        notice = message
        changed()
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.notice == message else { return }
            self.notice = nil
            self.changed()
        }
    }

    private func present(_ title: String, _ detail: String) {
        log("told the user: \(title). \(detail)")
        guard !scripted else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    /// Asks a question whose answer starts something. A scripted run says yes.
    private func confirm(_ title: String, _ detail: String, notes: String?, button: String, cancel: String = "Not Now") -> Bool {
        log("asked the user: \(title)")
        guard !scripted else { return true }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        if let notes, !notes.isEmpty {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 180))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let text = NSTextView(frame: scroll.bounds)
            text.isEditable = false
            text.autoresizingMask = [.width]
            text.textContainerInset = NSSize(width: 6, height: 6)
            text.font = .systemFont(ofSize: 12)
            text.string = notes
            scroll.documentView = text
            alert.accessoryView = scroll
        }
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: cancel)
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Plumbing

    private static func message(of error: Error) -> String {
        (error as? UpdateError)?.message ?? error.localizedDescription
    }

    private static func firstLine(_ text: String) -> String {
        text.split(separator: "\n").first.map(String.init) ?? "it gave no reason"
    }

    private final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Utopia/\(version)", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Fetches a small reply from GitHub's API and waits for it.
    private func get(_ url: URL) -> (data: Data?, status: Int, error: String?) {
        var request = request(url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let reply = Box<(data: Data?, status: Int, error: String?)>((nil, 0, nil))
        let done = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, error in
            reply.value = (data, (response as? HTTPURLResponse)?.statusCode ?? 0, error?.localizedDescription)
            done.signal()
        }.resume()
        done.wait()
        return reply.value
    }

    /// Downloads a file and waits for it.
    private func fetch(_ url: URL, to path: String) throws {
        let failure = Box<String?>(nil)
        let done = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).downloadTask(with: request(url)) { file, response, error in
            defer { done.signal() }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let file, status == 200 else {
                failure.value = error?.localizedDescription ?? "GitHub answered \(status)"
                return
            }
            do {
                // The file is gone when this block returns, so it is moved now.
                try FileManager.default.moveItem(atPath: file.path, toPath: path)
            } catch {
                failure.value = error.localizedDescription
            }
        }.resume()
        done.wait()
        if let failure = failure.value { throw UpdateError("The download failed: \(failure).") }
    }

    /// Runs a program and waits for it. With `timeout`, a program that has
    /// not finished after that many seconds is ended.
    static func tool(_ path: String, _ arguments: [String], environment: [String: String]? = nil,
                     timeout: TimeInterval? = nil) -> (status: Int32, output: String, errors: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        if let environment { task.environment = environment }
        let output = Pipe()
        let errors = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = output
        task.standardError = errors
        do { try task.run() } catch { return (-1, "", error.localizedDescription) }
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if task.isRunning { task.terminate() }
            }
        }
        // Both pipes are read at once, so a talkative program cannot stall.
        let said = Box(Data())
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global().async {
            said.value = errors.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        reading.wait()
        task.waitUntilExit()
        return (task.terminationStatus, String(decoding: printed, as: UTF8.self), String(decoding: said.value, as: UTF8.self))
    }

    /// Notes what the updater did, in Updates/update.log beside the settings.
    private func log(_ message: String) {
        NSLog("%@", "Utopia: update: \(message)")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let handle = FileHandle(forWritingAtPath: logFile) else {
            try? line.write(toFile: logFile, atomically: true, encoding: .utf8)
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }

    /// Keeps the log from growing for ever.
    private func trimLog() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: logFile))?[.size] as? Int, size > 200_000,
              let text = try? String(contentsOfFile: logFile, encoding: .utf8) else { return }
        try? String(text.suffix(50_000)).write(toFile: logFile, atomically: true, encoding: .utf8)
    }
}
