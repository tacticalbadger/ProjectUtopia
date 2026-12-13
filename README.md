# Utopia

A code editor for macOS, written in Swift (the app) and Rust (the core).

What makes it different from the editors it borrows from:

- **Workspaces, not windows.** Every folder or repository you open becomes a
  tab in one window. Switching (click, `⌘1`–`⌘9`, or `⌃R`) swaps the whole
  context — files, layout, terminals — and leaves the one you left running
  exactly as it was. Point Utopia at the folder that holds your projects and
  every one of them is offered in the switcher without File › Open.
- **Panes go anywhere.** Explorer, search, changes, the git graph, terminals,
  Claude, problems, the debugger and every open file are all tabs. Drag a tab
  onto another group, onto an edge of a group to split it, onto an edge of
  the window — or right out of the window, where it becomes a window of its
  own that takes more panes.
- **VS Code's themes and extensions.** Utopia reads VS Code's theme format
  directly, and runs VS Code extensions in an extension host of its own:
  language support, linters, formatters and debuggers. The Extensions pane
  installs them from the Open VSX registry, and can switch on, one at a time,
  the extensions of a VS Code installed on the same Mac.
- **Code intelligence built in.** Utopia speaks the Language Server Protocol
  and starts the servers already on your Mac (`sourcekit-lsp`, `clangd`,
  `rust-analyzer`, `gopls`, `pyright` and others): completion, hover,
  signature help, go to definition, references, rename, quick fixes,
  formatting, symbols, and problems underlined as you type.
- **Debugging.** Breakpoints, the call stack, variables and a console, through
  the Debug Adapter Protocol: `lldb-dap` for Swift, Rust and C, `debugpy` for
  Python, and the debuggers extensions bring.
- **A git graph built in.** Branch lanes, branch and tag labels, the branch
  list, each commit's files and diff, and checkout, branch, cherry-pick,
  revert, reset, stash, fetch, pull and push.
- **Claude Code in a pane.** The Claude pane runs your own `claude` in the
  workspace folder. `⌥⌘K` sends it the current selection as `@file#L1-9`.
- **Every shortcut is yours.** The Keyboard Shortcuts pane lists every
  command; press the keys you want for it.
- **It keeps itself up to date.** Utopia finds new versions among this
  repository's releases, and installs one when you quit.

## Building

You need the Xcode Command Line Tools and Rust (`rustup`).

    scripts/build.sh              # build build/Utopia.app, signed for this Mac
    scripts/build.sh --run        # build it and open it
    scripts/build.sh --release    # sign with your Developer ID (hardened runtime)
    scripts/build.sh --notarize   # as --release, then notarize and staple

The top of `scripts/build.sh` says how to give it your notary credentials.

There are three sets of tests:

    cargo test --manifest-path core/Cargo.toml   # the Rust core
    swift run UtopiaChecks                       # the checks made on a downloaded update
    scripts/test-update-install.sh               # the script that puts an update in place

`UtopiaChecks` is a plain program, not a Swift test target: the Command Line
Tools alone do not build Swift's test targets reliably.

## Layout of the code

| Path | What it is |
| --- | --- |
| `core/` | The Rust core: file listing, the file index and fuzzy matching, search, git (by running your own `git`), the commit-graph layout, syntax highlighting, themes, unpacking extensions, and running helper programs (language servers, debug adapters, the extension host) and carrying their messages. |
| `Sources/CUtopiaCore/` | The C header through which Swift calls the core. |
| `Sources/Utopia/` | The app. `DockModel` and `DockView` are the pane system; `Workspace` owns one workspace's panes and windows; `MainWindow` owns the main window and the workspace list; each `…Pane.swift` is one kind of pane. `LSP`, `Intelligence` and `CodeAssist` are code intelligence; `ExtensionHost` runs extensions; `Debugger` is debugging; `Keymap` is shortcuts; `Updater` is updates. |
| `Sources/UtopiaUpdate/` | The checks made on a downloaded update: its checksum, its code signature, and where the app sits. `Sources/UtopiaChecks/` tests them. |
| `Resources/exthost/` | The extension host: a Node program that gives extensions the `vscode` API. `types.js` is the API's value types; `host.js` is everything else. |
| `Resources/update/` | `install.sh`, which swaps a new version into place once the app has quit. |
| `scripts/` | The build script, the icon generator and the installer's test. |

Settings and the workspace list are kept in
`~/Library/Application Support/Utopia/state.json`. Settings for language
servers and extensions, in VS Code's own form, are in `extension-settings.json`
beside it; a workspace's `.vscode/settings.json` is laid over them.

## Code intelligence

Opening a file starts the language server for its language, if one is
installed. Utopia looks for these, among others:

| Language | Server |
| --- | --- |
| Swift | `sourcekit-lsp` (comes with the developer tools) |
| C, C++, Objective-C | `clangd` (comes with the developer tools) |
| Rust | `rust-analyzer` (`rustup component add rust-analyzer`) |
| Go | `gopls` |
| Python | `basedpyright`, `pyright`, `pylsp` or `ruff` |
| TypeScript, JavaScript | `vtsls` or `typescript-language-server` — or switch on VS Code's own TypeScript extension in the Extensions pane |

To use a different server for a language, add it to `languageServers` in
`state.json`, as language id to command line. The Output pane shows what each
server prints; the status bar names the ones that are running.

## Extensions

Extensions run in a Node process per workspace, so Node.js must be installed
(`brew install node`). Utopia implements the part of the `vscode` API that
language, linter, formatter and debugger extensions use: documents and
editors, settings, commands, diagnostics, the language-feature providers,
output channels, messages and pickers, status-bar items, terminals, tasks and
debug adapters.

What an extension draws for itself does not appear: webviews, custom
editors, tree views in the side bar, notebooks and the test explorer. Such
calls are accepted and ignored, so an extension that also has language
features still gives you those. The Output pane's "Extensions" channel lists
any part of the API an extension asked for that Utopia does not have.

## Debugging

Click in an editor's margin to set a breakpoint, then press F5. Utopia offers
the configurations in the workspace's `.vscode/launch.json`, and the programs
it finds in `target/debug` and `.build/debug`.

macOS asks for your password before a program may be debugged with `lldb`,
unless developer mode is on (`sudo DevToolsSecurity -enable`).

## Updates

Once a day, and when you choose **Utopia › Check for Updates…**, Utopia reads
the newest release of the GitHub repository it was built from. A newer one is
downloaded in the background; the status bar then offers to restart, and
quitting installs it either way. Settings has the switch that turns the daily
check off.

A download is installed only when all of these hold:

- its checksum is the one GitHub lists for it;
- it is the version its release names;
- it is signed with a Developer ID certificate of the same team that signed
  the copy doing the updating, and no file has changed since;
- Apple has notarized it.

So a copy built with plain `scripts/build.sh`, which is signed for one Mac
only, does not update itself. Nor does a copy that macOS is running from a
temporary place because it was never moved out of the folder it was
downloaded to, or one in a folder your account cannot change; Utopia says
which, and why. What the updater did is noted in
`~/Library/Application Support/Utopia/Updates/update.log`.

**A private repository.** GitHub does not show a private repository's releases
to strangers. Utopia then asks GitHub's command-line tool, `gh`, and so uses
your own sign-in (`gh auth login`). On a Mac without that, the check reports
that it could not reach the releases.

**Publishing a release.** Copies in use look for a release that is not a
draft or pre-release, tagged `vX.Y.Z` with a higher version than their own,
holding the notarized app as `Utopia-X.Y.Z-mac.zip`:

    scripts/build.sh --notarize
    ditto -c -k --keepParent build/Utopia.app build/Utopia-X.Y.Z-mac.zip
    gh release create vX.Y.Z build/Utopia-X.Y.Z-mac.zip --title "Utopia X.Y.Z"

`UTOPIA_UPDATE_REPO=owner/name` at build time points a build at another
repository's releases.

## Keyboard

Every shortcut can be changed in the Keyboard Shortcuts pane (`⌥⌘,`).

| Keys | Does |
| --- | --- |
| `⌃R` | Switch workspace (the previous one is listed first) |
| `⌘1`–`⌘9`, `⌃⌘←` `⌃⌘→` | Go to a workspace |
| `⌘P` | Open a file by name (`name:42` goes to a line) |
| `⇧⌘P` | Command palette — every command, with its shortcut |
| `⇧⌘F` | Find in files |
| `⌘\`, `⌥⌘\` | Split the active tab right, or down |
| `⌃⌘N` | Move the active tab to a window of its own |
| `⇧⌘[` `⇧⌘]` | Previous and next tab |
| `F12`, `⇧F12`, `⌘-click` | Go to definition, find references |
| `F2`, `⌘.`, `⌥⇧F` | Rename, quick fix, format |
| `⌃Space` | Suggest completions |
| `⌘T`, `⌃⌘O` | Go to a symbol in the workspace, in the file |
| `F8`, `⇧F8` | Next and previous problem |
| `F5`, `⇧F5`, `F10`, `F11`, `⇧F11`, `F9` | Start or continue, stop, step over, into, out, toggle breakpoint |
| `` ⌃` ``, `` ⌃⇧` `` | Show the terminal, new terminal |
| `⌘⎋`, `⌥⌘K` | Show Claude, send the selection to Claude |
| `⌥⌘G`, `⌃⇧G` | Git graph, changes |
| `⌃⌘T` | Choose a theme, with live preview |

## Not there yet

- **Extension UI**: webviews, custom tree views, notebooks and the test
  explorer (see Extensions above).
- **Semantic highlighting, inlay hints and code lenses** from language servers.
- **Snippet tab stops**: a completion's first placeholder is selected, but Tab
  does not yet move to the next one.
- **Conditional breakpoints and watch expressions.**

## Checking a build without a person at the keyboard

Set `UTOPIA_RUN` to a list of steps separated by `;` and the app carries them
out after launch — for example
`open:/path/to/repo;wait:2;pane:gitGraph;capture:/tmp/shot.png;quit`.
`UTOPIA_SUPPORT_DIR` points the run at its own settings folder so that it
leaves yours alone. The steps are listed in `runScript` in
`Sources/Utopia/MainWindow.swift`.

To try the updater, build an "older" copy with
`UTOPIA_VERSION=0.0.1 scripts/build.sh --release`, and run it with the steps
`update:ask;wait:30;quit`. `UTOPIA_UPDATE_FEED` names a file holding a release
as GitHub's API describes it, to use in place of GitHub; a download from it
must still pass every check above.
