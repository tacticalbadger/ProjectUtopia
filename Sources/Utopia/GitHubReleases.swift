import Foundation
import UtopiaAlliance
import UtopiaUpdate

/// Reads a repository's releases from GitHub, with the owner's own `gh`
/// sign-in. That sign-in is what lets a draft be seen, and a private
/// repository be read at all.
enum GitHubReleases {
    /// The newest 30 releases, drafts included. It waits for GitHub, so it
    /// is called off the main thread.
    static func read(_ repository: String) -> Result<[Release], UpdateError> {
        // The name becomes part of a request, so it is checked once more.
        guard RunRules.isRepository(repository) else {
            return .failure(UpdateError("“\(repository)” is not the name of a repository on GitHub."))
        }
        // A check run reads a folder of files in place of GitHub.
        if let folder = ProcessInfo.processInfo.environment["UTOPIA_ALLIANCE_RELEASES"] {
            let file = folder.appendingPath(repository.replacingOccurrences(of: "/", with: "__") + ".json")
            guard let data = FileManager.default.contents(atPath: file) else {
                return .failure(UpdateError("The releases of \(repository) could not be read."))
            }
            return decode(data, repository)
        }
        guard let gh = Shell.which("gh") else {
            return .failure(UpdateError("GitHub's command-line tool, gh, is not installed."))
        }
        let listed = Updater.tool(
            gh, ["api", "repos/\(repository)/releases?per_page=30"], environment: Updater.cliEnvironment, timeout: 40)
        guard listed.status == 0 else {
            let said = listed.errors.split(separator: "\n").first.map(String.init) ?? "gh gave no reason"
            return .failure(UpdateError(said))
        }
        return decode(Data(listed.output.utf8), repository)
    }

    private static func decode(_ data: Data, _ repository: String) -> Result<[Release], UpdateError> {
        guard let releases = try? JSONDecoder().decode([Release].self, from: data) else {
            return .failure(UpdateError("What GitHub said about the releases of \(repository) could not be understood."))
        }
        return .success(releases)
    }
}
