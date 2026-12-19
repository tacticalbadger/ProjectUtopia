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
  own that takes more panes. Drag the line between two groups to resize
  them; hold `⌥` to move only the stretch of the line under the pointer and
  leave the panes beyond it as they are.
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
- **Alliance: one machine works through another.** Utopia on the machine you
  work at shows where each app's port on another machine stands, and runs
  Claude Code there to bring it level.

## Building

You need the Xcode Command Line Tools and Rust (`rustup`).

    scripts/build.sh              # build build/Utopia.app, signed for this Mac
    scripts/build.sh --run        # build it and open it
    scripts/build.sh --release    # sign with your Developer ID (hardened runtime)
    scripts/build.sh --notarize   # as --release, then notarize and staple

The top of `scripts/build.sh` says how to give it your notary credentials.

There are six sets of tests:

    cargo test --manifest-path core/Cargo.toml   # the Rust core
    swift run UtopiaChecks                       # the checks on a downloaded update, an alliance's rules, and the pane layout
    scripts/test-update-install.sh               # the script that puts an update in place
    node scripts/test-exthost.js                 # the extension host, without the app
    scripts/test-panes.sh                        # the window, the panes' menus, resizing panes, and what extensions show
    scripts/test-alliance.sh                     # Alliance, with copies of the app on this Mac

The last two build the app and open Utopia windows on screen while they run.
Alliance's takes a few minutes.

`UtopiaChecks` is a plain program, not a Swift test target: the Command Line
Tools alone do not build Swift's test targets reliably.

## Layout of the code

| Path | What it is |
| --- | --- |
| `core/` | The Rust core: file listing, the file index and fuzzy matching, search, git (by running your own `git`), the commit-graph layout, syntax highlighting, themes, unpacking extensions, running helper programs (language servers, debug adapters, the extension host) and carrying their messages, and the connection between two allied copies (`alliance.rs`). |
| `Sources/CUtopiaCore/` | The C header through which Swift calls the core. |
| `Sources/Utopia/` | The app. `DockView` is the pane system, laid out by `Sources/UtopiaDock/`; `Workspace` owns one workspace's panes and windows; `MainWindow` owns the main window and the workspace list; each `…Pane.swift` is one kind of pane. `LSP`, `Intelligence` and `CodeAssist` are code intelligence; `ExtensionHost` runs extensions, `ExtensionViews` and `WebviewPane` show what they draw; `Debugger` is debugging; `Keymap` is shortcuts; `Updater` is updates. `Alliance` is this copy's part in an alliance, `AllianceWorker` and `AlliancePrime` the two roles. |
| `Sources/UtopiaUpdate/` | The checks made on a downloaded update: its checksum, its code signature, and where the app sits. `Sources/UtopiaChecks/` tests them. |
| `Sources/UtopiaAlliance/` | The rules of an alliance that need no window: where a port stands, when a run starts, what a worker allows, what is saved. `Sources/UtopiaChecks/` tests them too. |
| `Sources/UtopiaDock/` | The pane layout: the tree of rows and columns, and the rules for rearranging and resizing it. They need no window, and `Sources/UtopiaChecks/` tests them. |
| `Resources/exthost/` | The extension host: a Node program that gives extensions the `vscode` API. `types.js` is the API's value types, `views.js` is web pages, diffs and the Extensions menu, `when.js` reads menu conditions, and `host.js` is everything else. |
| `Resources/update/` | `install.sh`, which swaps a new version into place once the app has quit. |
| `scripts/` | The build script, the icon generator, and the tests of the installer, the extension host, the panes and Alliance. `fixtures/` holds the extension those tests use. |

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

It also shows the web pages an extension draws, such as Claude Code's chat.
Right-click in any pane and choose **Extensions** to open one: the menu lists
what each extension opens, its side bar views, and its other commands. A page
opens in the group you clicked, is an ordinary pane from then on, and is there
again after a restart if its extension can restore it. The Extensions pane has
an **Open** button for the same thing. Diffs an extension proposes open as
panes too.

A page can read only the files its extension allows it, and opens links in
your browser.

Custom editors, tree views in the side bar, notebooks and the test explorer do
not appear. Such calls are accepted and ignored, so an extension that also has
language features still gives you those. The Output pane's "Extensions" channel
lists any part of the API an extension asked for that Utopia does not have.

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

## Alliance

You keep an app on more than one system, each version native to its own:
one for the Mac, one for Windows on a PC. The port falls behind when nobody
goes to the other machine and asks for it. An alliance lets
Utopia on the machine you work at do the asking.

The machine you work at is the **prime**. A machine that accepts it is a
**worker**; it runs Utopia too. Every copy of Utopia can be either, one at a
time. The folder on a worker that matches a workspace on the prime is that
workspace's **counterpart**. Everything is in the Alliance pane and the
Alliance menu.

**Forming one.** On the worker, switch on **Accept an alliance**: that opens
port 8867 to your network, and nothing is agreed yet. On the prime, choose
**Add a Worker…** and type the worker's name or address. Both screens show
the same six digits; click **Allow** on the worker if they match. This
happens once. After that the prime connects by itself whenever both copies
are open, the connection is encrypted, and each end proves it is the copy
the other agreed to. A worker has one prime and answers nobody else. Each
copy's key stays on its own machine, in the keychain.

Nobody clicks on the prime, so it keeps the number on show beside its new
worker: if the worker never showed that number and waited for you, something
else answered at that address, and you remove it. A request nobody allows
runs out after five minutes. After three requests that did not finish, a
worker takes no more until you switch **Accept an alliance** off and on:
six digits are only as good as the number of tries somebody gets.

**Counterparts.** In a workspace on the prime, choose **Add a Counterpart
for…** in the Alliance pane and pick one of the folders the worker has open
in Utopia. The worker lists its counterparts in its own pane, and starts
nothing for the prime anywhere else.

**Where a port stands.** Utopia reads the releases of the workspace's
repository and of the counterpart's on GitHub, with your own `gh` sign-in,
at launch, every 15 minutes and when you choose **Check Ports Now**. The
status bar of a workspace with a counterpart says one of:

| Status | Means |
| --- | --- |
| level | The port's newest published release has the lead's version |
| behind | The lead has a newer published release |
| working | A run is going on the worker |
| needs you | The run has printed nothing for 30 minutes and there is no draft |
| draft waiting | The port has a draft release with the lead's version, holding its files |
| stopped | The run's program ended and there is no draft |
| unknown | GitHub could not be read; the Alliance pane says why |

**Claude on the worker.** The pane **Claude on <worker>** is Claude Code
running in the counterpart's folder on the worker, shown and typed into on
the prime like any terminal. The program is the worker's: it keeps going when
the prime sleeps or quits, and the pane picks it up again. Showing the pane
starts nothing; it offers a button. Closing it asks whether to end the
program on the worker too.

**A run.** When a workspace is behind, its **By itself** switch is on, and
the worker is connected and has no run going, the prime starts Claude Code in
the counterpart with an opening instruction: by default, to bring the app
level with the lead's new version, test it, build the release and leave it on
GitHub as a draft. **Instruction for a Run…** in the Alliance pane changes
that text. A run ends at a draft. Utopia publishes nothing, and you publish
the draft yourself; the status then reads level. There is one run by itself
for a workspace and a version: after "needs you" or "stopped" nothing starts
again until you choose **Run Again**. A new counterpart's switch is off;
**Start a Port Now** starts one run by hand.

**What the worker decides.** A run uses the Claude command in the worker's
own Settings, as the person signed in there, with that account's sign-in and
keys. Utopia adds nothing to the command but the instruction, so what Claude
Code may do without asking is whatever you have set on the worker. Where it
stops to ask, it waits, and the prime comes to say "needs you". The worker's
pane shows what is running for the prime, with a Stop button, and Utopia on
the worker asks before it quits while something is.

For a port's repository to be brought level this way, its own notes should
say how a parity update is made there, and that a run started by the alliance
is your standing request to commit and push it and to stop at a draft.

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
| `⌥`-drag a line between panes | Resize only the panes at that stretch of the line (see below) |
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

### Resizing one pane at a time

Dragging a line between panes moves the whole line, and the panes on each
side share the change. Holding `⌥` changes only the panes that touch the line
where you drag it:

- Panes further away keep their size.
- Where a line arrives at the dragged line from both sides at the same place
  (a crossing), only the stretch on your side of the crossing moves. While `⌥`
  is held over a line, the stretch that would move is drawn in the accent
  colour.
- A line being `⌥`-dragged snaps level with a line across from it, which makes
  a crossing. To make the Explorer wider than the pane below it, `⌥`-drag the
  line between those two until it snaps level with the line on the other side,
  then `⌥`-drag the line beside the Explorer.

Panes are rectangles that fill the window, so at a crossing one of the two
lines can be staggered, never both: staggering one makes the other move as a
single line there.

## Not there yet

- **Some extension UI**: custom editors, tree views, notebooks and the test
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

Alliance has steps of its own, `alliance:accept on`, `alliance:add <address>`,
`alliance:allow`, `alliance:dump <file>` and the rest, listed in `allianceStep`
in `Sources/Utopia/Alliance.swift`; `scripts/test-alliance.sh` shows them in
use. Three more variables exist for such runs: `UTOPIA_ALLIANCE_PORT` is the
port in place of 8867, `UTOPIA_ALLIANCE_RELEASES` names a folder of files to
read in place of GitHub's releases (`owner__name.json`), and
`UTOPIA_ALLIANCE_QUIET` adds seconds to how long a worker says its terminals
have been quiet.

To try the updater, build an "older" copy with
`UTOPIA_VERSION=0.0.1 scripts/build.sh --release`, and run it with the steps
`update:ask;wait:30;quit`. `UTOPIA_UPDATE_FEED` names a file holding a release
as GitHub's API describes it, to use in place of GitHub; a download from it
must still pass every check above.
