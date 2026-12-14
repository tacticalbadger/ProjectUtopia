// Tests for UtopiaAlliance: the rules of an alliance that need no window.
// `swift run UtopiaChecks` runs them with the update checks.
import Foundation
import UtopiaAlliance

/// A published release.
private func r(_ tag: String) -> Release {
    Release(tagName: tag, draft: false, prerelease: false, assetCount: 1)
}

private func draft(_ tag: String, assets: Int) -> Release {
    Release(tagName: tag, draft: true, prerelease: false, assetCount: assets)
}

private func pre(_ tag: String) -> Release {
    Release(tagName: tag, draft: false, prerelease: true, assetCount: 1)
}

/// A counterpart that is behind, set to run by itself, on a worker that is
/// connected and idle, with no session of the owner's and no run before.
private func q() -> RunRules.Question {
    RunRules.Question(
        standing: .behind(port: "0.6.0", lead: "0.6.1"),
        byItself: true, workerConnected: true, workerBusy: false, paneOpen: false, alreadyRan: false)
}

func allianceChecks() {
    group("Where a port stands")

    check("level when the port has the lead's version") {
        try expectEqual(Standing.of(lead: [r("v0.6.0")], port: [r("v0.6.0")], run: nil), .level("0.6.0"))
    }

    check("behind when the lead is newer") {
        try expectEqual(
            Standing.of(lead: [r("v0.6.1"), r("v0.6.0")], port: [r("v0.6.0")], run: nil),
            .behind(port: "0.6.0", lead: "0.6.1"))
    }

    check("0.10.0 is newer than 0.9.0") {
        try expectEqual(
            Standing.of(lead: [r("v0.10.0")], port: [r("v0.9.0")], run: nil),
            .behind(port: "0.9.0", lead: "0.10.0"))
    }

    check("the newest release is found whatever the order of the list") {
        try expectEqual(
            Standing.of(lead: [r("v0.6.0"), r("v0.6.2"), r("v0.6.1")], port: [r("v0.6.1"), r("v0.5.0")], run: nil),
            .behind(port: "0.6.1", lead: "0.6.2"))
    }

    check("a port ahead of its lead is level") {
        try expectEqual(Standing.of(lead: [r("v0.6.0")], port: [r("v0.7.0")], run: nil), .level("0.7.0"))
    }

    check("a draft with files is waiting; a draft with none is not") {
        try expectEqual(
            Standing.of(lead: [r("v0.6.1")], port: [draft("v0.6.1", assets: 2), r("v0.6.0")], run: nil),
            .draftWaiting("0.6.1"))
        try expectEqual(
            Standing.of(lead: [r("v0.6.1")], port: [draft("v0.6.1", assets: 0), r("v0.6.0")], run: nil),
            .behind(port: "0.6.0", lead: "0.6.1"))
    }

    check("a draft of an older version is not the one that is waited for") {
        try expectEqual(
            Standing.of(lead: [r("v0.6.2")], port: [draft("v0.6.1", assets: 2), r("v0.6.0")], run: nil),
            .behind(port: "0.6.0", lead: "0.6.2"))
    }

    check("a run that prints is working; quiet for 1800 s it needs you; ended it is stopped") {
        let l = [r("v0.6.1")], p = [r("v0.6.0")]
        try expectEqual(Standing.of(lead: l, port: p, run: RunView(running: true, quietSeconds: 1799)), .working)
        try expectEqual(Standing.of(lead: l, port: p, run: RunView(running: true, quietSeconds: 1800)), .needsYou)
        try expectEqual(Standing.of(lead: l, port: p, run: RunView(running: false, quietSeconds: 5)), .stopped)
    }

    check("a draft outranks a quiet run") {
        try expectEqual(
            Standing.of(
                lead: [r("v0.6.1")], port: [draft("v0.6.1", assets: 1)],
                run: RunView(running: true, quietSeconds: 9000)),
            .draftWaiting("0.6.1"))
    }

    check("a port that is level stays level whatever a run is doing") {
        try expectEqual(
            Standing.of(lead: [r("v0.6.1")], port: [r("v0.6.1")], run: RunView(running: true, quietSeconds: 0)),
            .level("0.6.1"))
    }

    check("tags that are not versions, drafts and pre-releases are not the newest release") {
        try expectEqual(
            Standing.of(
                lead: [r("nightly"), r("v0.7.0-beta"), pre("v0.8.0"), draft("v0.9.0", assets: 1), r("v0.6.0")],
                port: [r("v0.6.0")], run: nil),
            .level("0.6.0"))
    }

    check("a lead with no release is unknown, and a port with none is behind") {
        guard case .unknown = Standing.of(lead: [], port: [r("v0.6.0")], run: nil) else {
            throw Failed(description: "wanted unknown")
        }
        try expectEqual(Standing.of(lead: [r("v0.6.0")], port: [], run: nil), .behind(port: nil, lead: "0.6.0"))
    }

    check("what counts as a version") {
        try expectEqual(Version(tag: "v0.6.1")?.text, "0.6.1")
        try expectEqual(Version(tag: "0.6.1")?.text, "0.6.1")
        try expect(Version(tag: "v1.2")! == Version(tag: "1.2.0")!)
        try expect(Version(tag: "v0.9.9")! < Version(tag: "v0.10.0")!)
        for not in ["", "v", "nightly", "v0.7.0-beta", "0..1", "1.2.3.4.5", "v-1", "0.6.1 ", "٣.١"] {
            try expect(Version(tag: not) == nil, "for \(not)")
        }
    }

    check("the status-bar text") {
        try expectEqual(
            Standing.behind(port: "0.6.0", lead: "0.6.1").text(portSystem: "Windows", leadSystem: "Mac"),
            "Windows 0.6.0, Mac 0.6.1: behind")
        try expectEqual(Standing.level("0.6.3").text(portSystem: "Windows", leadSystem: "Mac"), "Windows 0.6.3: level")
        try expectEqual(Standing.needsYou.text(portSystem: "Windows", leadSystem: "Mac"), "Windows: needs you")
        try expectEqual(
            Standing.draftWaiting("0.6.1").text(portSystem: "Windows", leadSystem: "Mac"),
            "Windows 0.6.1: draft waiting")
        try expectEqual(
            Standing.behind(port: nil, lead: "0.6.1").text(portSystem: "Windows", leadSystem: "Mac"),
            "Windows has no release, Mac 0.6.1: behind")
        try expectEqual(Standing.working.text(portSystem: "Linux", leadSystem: "Mac"), "Linux: working")
        try expectEqual(Standing.stopped.text(portSystem: "Linux", leadSystem: "Mac"), "Linux: stopped")
        try expectEqual(Standing.unknown("why").text(portSystem: "Linux", leadSystem: "Mac"), "Linux: unknown")
    }

    check("the newest published version of a list of releases") {
        try expectEqual(Release.newest([r("v0.6.0"), r("v0.6.2"), draft("v0.7.0", assets: 1), pre("v0.8.0"), r("nightly")])?.text, "0.6.2")
        try expect(Release.newest([draft("v0.7.0", assets: 1)]) == nil)
        try expect(Release.newest([]) == nil)
    }

    check("each standing has a name for checks to read") {
        let all: [Standing] = [.level("1"), .behind(port: nil, lead: "1"), .working, .needsYou, .draftWaiting("1"), .stopped, .unknown("why")]
        try expectEqual(all.map(\.name), ["level", "behind", "working", "needsYou", "draftWaiting", "stopped", "unknown"])
    }

    check("releases are read as GitHub lists them") {
        let listed = """
            [{"tag_name": "v0.6.1", "draft": true, "prerelease": false, "name": "x",
              "assets": [{"name": "a.zip", "size": 3}, {"name": "b.zip"}]},
             {"tag_name": "v0.6.0", "draft": false, "prerelease": false, "assets": []},
             {"tag_name": "v0.5.0", "draft": false, "prerelease": true}]
            """
        let releases = try JSONDecoder().decode([Release].self, from: Data(listed.utf8))
        try expectEqual(releases, [draft("v0.6.1", assets: 2), Release(tagName: "v0.6.0", draft: false, prerelease: false, assetCount: 0),
                                   Release(tagName: "v0.5.0", draft: false, prerelease: true, assetCount: 0)])
    }

    group("When a run starts")

    check("all conditions met") { try expect(RunRules.shouldStart(q())) }

    check("each condition alone prevents it") {
        let changes: [(inout RunRules.Question) -> Void] = [
            { $0.byItself = false }, { $0.workerConnected = false }, { $0.workerBusy = true },
            { $0.paneOpen = true }, { $0.alreadyRan = true }, { $0.standing = .level("0.6.0") },
            { $0.standing = .unknown("GitHub could not be read") }, { $0.standing = .draftWaiting("0.6.1") },
            { $0.standing = .working }, { $0.standing = .needsYou }, { $0.standing = .stopped },
        ]
        for (index, change) in changes.enumerated() {
            var x = q()
            change(&x)
            try expect(!RunRules.shouldStart(x), "for change \(index)")
        }
    }

    check("the instruction is filled in") {
        try expectEqual(
            RunRules.instruction("{lead} has published version {version}.", lead: "owner/app", version: "0.6.1"),
            "owner/app has published version 0.6.1.")
    }

    check("the default instruction is the spec's") {
        try expect(RunRules.defaultInstruction.hasPrefix("{lead} has published version {version}. Bring this app level with it"))
        try expect(RunRules.defaultInstruction.contains("leave it on GitHub as a draft. Do not publish it."))
        try expect(RunRules.defaultInstruction.hasSuffix("If you cannot finish, say what stopped you."))
    }

    check("quoting survives quotes, dollars and newlines") {
        try expectEqual(RunRules.shellQuoted("it's $HOME\nnow"), "'it'\\''s $HOME\nnow'")
        try expectEqual(RunRules.shellQuoted(""), "''")
        try expectEqual(RunRules.shellQuoted("a\"b`c`\\d"), "'a\"b`c`\\d'")
    }

    check("the shell hands a quoted instruction on unchanged") {
        let text = "it's \"$HOME\" `id` $(id) \\ ;& | > x\nsecond line 'quoted' é"
        let printed = try run("/bin/sh", ["-c", "printf %s " + RunRules.shellQuoted(text)])
        try expectEqual(printed, text)
    }

    check("repository names") {
        try expectEqual(RunRules.repository(fromRemote: "https://github.com/owner/app.git"), "owner/app")
        try expectEqual(RunRules.repository(fromRemote: "git@github.com:owner/app"), "owner/app")
        try expectEqual(RunRules.repository(fromRemote: "ssh://git@github.com/owner/app.git"), "owner/app")
        try expectEqual(RunRules.repository(fromRemote: "https://example.com/owner/app.git"), nil)
        try expectEqual(RunRules.repository(fromRemote: "https://github.com/owner/app.git\n"), "owner/app")
        try expectEqual(RunRules.repository(fromRemote: "https://user@github.com/Owner-1/my.app_2/"), "Owner-1/my.app_2")
        for not in ["", "owner/app", "https://github.com/owner", "https://github.com/owner/app/extra",
                    "https://github.com/owner/..", "https://github.com/../app", "https://github.com/own er/app",
                    "https://github.com/owner/app?x=1", "git@example.com:owner/app", "https://github.com.example.com/owner/app"] {
            try expectEqual(RunRules.repository(fromRemote: not), nil)
        }
    }

    check("a name is a repository's only in the form owner/name") {
        try expect(RunRules.isRepository("owner/app"))
        for not in ["", "owner", "owner/app/x", "owner/..", "../app", "owner/a b", "owner/app?x", "/app", "owner/"] {
            try expect(!RunRules.isRepository(not), "for \(not)")
        }
    }

    group("What a worker allows, and keeps")

    check("only a counterpart, and one terminal for each") {
        try expect(WorkerRules.refusal(toStartIn: "/a", hosted: ["/b"], open: []) != nil)
        try expect(WorkerRules.refusal(toStartIn: "/a", hosted: ["/a"], open: []) == nil)
        try expect(
            WorkerRules.refusal(
                toStartIn: "/a", hosted: ["/a"],
                open: [RemoteTerminal(terminal: "1", path: "/a", running: true, isRun: false, quietSeconds: 0)]) != nil)
    }

    check("a terminal that has ended, or is in another counterpart, is no obstacle") {
        try expect(
            WorkerRules.refusal(
                toStartIn: "/a", hosted: ["/a", "/b"],
                open: [RemoteTerminal(terminal: "1", path: "/a", running: false, isRun: true, quietSeconds: 0),
                       RemoteTerminal(terminal: "2", path: "/b", running: true, isRun: true, quietSeconds: 0)]) == nil)
    }

    check("a worker takes as its prime only the one it knows, or the one its owner has just allowed") {
        try expect(WorkerRules.takesPrime(key: "a", known: "a", allowedByOwner: false))
        try expect(!WorkerRules.takesPrime(key: "b", known: "a", allowedByOwner: false))
        try expect(!WorkerRules.takesPrime(key: "b", known: "a", allowedByOwner: true))
        try expect(WorkerRules.takesPrime(key: "b", known: nil, allowedByOwner: true))
        // A worker that has left is not given its old prime back by a link that was already on its way.
        try expect(!WorkerRules.takesPrime(key: "a", known: nil, allowedByOwner: false))
    }

    check("a run remembers what the owner was last told about it") {
        var run = RunRecord(workspace: "/l", version: "0.6.1", terminal: "3", startedAt: 1)
        try expect(run.announced == nil)
        run.announced = "working"
        try expectEqual(try JSONDecoder().decode(RunRecord.self, from: JSONEncoder().encode(run)), run)
        let old = #"{"workspace": "/l", "version": "0.6.1", "startedAt": 1}"#
        try expect(try JSONDecoder().decode(RunRecord.self, from: Data(old.utf8)).announced == nil)
    }

    check("recent text keeps the newest bytes") {
        var recent = RecentBytes(limit: 4)
        recent.append([1, 2, 3][...])
        recent.append([4, 5, 6][...])
        try expectEqual(recent.bytes, [3, 4, 5, 6])
        recent.append([7, 8, 9, 10, 11, 12][...])
        try expectEqual(recent.bytes, [9, 10, 11, 12])
        recent.append([][...])
        try expectEqual(recent.bytes, [9, 10, 11, 12])
    }

    check("the role") {
        var s = AllianceState()
        try expect(s.role == .none)
        s.accepting = true
        try expect(s.role == .worker)
        s = AllianceState()
        s.prime = PrimeRecord(name: "p", key: "k")
        try expect(s.role == .worker)
        s = AllianceState()
        s.workers = [WorkerRecord(id: "1", name: "w", address: "a", key: "k", system: "Windows", version: "0.4.0")]
        try expect(s.role == .prime)
    }

    check("state saved by an older build still loads") {
        try expectEqual(try JSONDecoder().decode(AllianceState.self, from: Data("{}".utf8)), AllianceState())
    }

    check("a part of the saved state that cannot be read does not cost the rest") {
        let saved = #"{"accepting": true, "workers": [{"id": 7}], "prime": "nobody", "hosted": ["/p"], "instruction": 5}"#
        var wanted = AllianceState()
        wanted.accepting = true
        wanted.hosted = ["/p"]
        try expectEqual(try JSONDecoder().decode(AllianceState.self, from: Data(saved.utf8)), wanted)
    }

    check("state is read back as it was saved") {
        var s = AllianceState()
        s.accepting = true
        s.prime = PrimeRecord(name: "p", key: "k")
        s.workers = [WorkerRecord(id: "1", name: "w", address: "a", key: "k", system: "Windows", version: "0.4.0")]
        s.counterparts = [CounterpartRecord(workspace: "/l", worker: "1", path: "/p", name: "port", repository: "o/p", byItself: true)]
        s.hosted = ["/p"]
        s.runs = [RunRecord(workspace: "/l", version: "0.6.1", terminal: "3", startedAt: 12.5)]
        s.instruction = "Do it."
        let saved = try JSONEncoder().encode(s)
        try expectEqual(try JSONDecoder().decode(AllianceState.self, from: saved), s)
    }

    check("messages between two copies are read back as they were written") {
        let terminal = RemoteTerminal(terminal: "7", path: "/a", running: true, isRun: true, quietSeconds: 2.5)
        try expectEqual(try RemoteTerminal(json: terminal.json), terminal)
        let workspace = RemoteWorkspace(name: "port", path: "/a")
        try expectEqual(try RemoteWorkspace(json: workspace.json), workspace)
        try expect((workspace.json as? [String: Any])?["name"] as? String == "port")
        try expectThrows(DecodingError.self) { _ = try RemoteWorkspace(json: ["name": 3]) }
    }
}
