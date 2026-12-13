# Utopia

A code editor for macOS, written in Swift (the app) and Rust (the core).

What makes it different from the editors it borrows from:

- **Workspaces, not windows.** Every folder or repository you open becomes a
  tab in one window. Switching (click, `⌘1`–`⌘9`, or `⌃R`) swaps the whole
  context — files, layout, terminals — and leaves the one you left running
  exactly as it was. Point Utopia at the folder that holds your projects and
  every one of them is offered in the switcher without File › Open.
- **Panes go anywhere.** Explorer, search, changes, the git graph, terminals,
  Claude, settings and every open file are all tabs. Drag any tab onto another
  group, onto an edge of a group to split it, or onto an edge of the window.
- **VS Code's themes are its themes.** Utopia reads VS Code's theme format
  directly: themes from a VS Code installed on the same Mac are listed
  automatically, and the Extensions pane installs more from the Open VSX
  registry. You can also set the text, background, cursor and selection
  colours yourself, the way a terminal profile works.
- **A git graph built in.** Branch lanes, branch and tag labels, the branch
  list, each commit's files and diff, and checkout, branch, cherry-pick,
  revert, reset, stash, fetch, pull and push.
- **Claude Code in a pane.** The Claude pane runs your own `claude` in the
  workspace folder. `⌥⌘K` sends it the current selection as `@file#L1-9`.

## Building

You need the Xcode Command Line Tools and Rust (`rustup`).

    scripts/build.sh              # build build/Utopia.app, signed for this Mac
    scripts/build.sh --run        # build it and open it
    scripts/build.sh --release    # sign with your Developer ID (hardened runtime)
    scripts/build.sh --notarize   # as --release, then notarize and staple

The top of `scripts/build.sh` says how to give it your notary credentials.

The Rust core has its own tests:

    cargo test --manifest-path core/Cargo.toml

## Layout of the code

| Path | What it is |
| --- | --- |
| `core/` | The Rust core: file listing, the file index and fuzzy matching, search, git (by running your own `git`), the commit-graph layout, syntax highlighting, themes, and unpacking extensions. |
| `Sources/CUtopiaCore/` | The C header through which Swift calls the core. |
| `Sources/Utopia/` | The app. `DockModel` and `DockView` are the pane system; `Workspace` owns one workspace's panes; `MainWindow` owns the window and the workspace list; each `…Pane.swift` is one kind of pane. |
| `scripts/` | The build script and the icon generator. |

Settings and the workspace list are kept in
`~/Library/Application Support/Utopia/state.json`.

## Keyboard

| Keys | Does |
| --- | --- |
| `⌃R` | Switch workspace (the previous one is listed first) |
| `⌘1`–`⌘9`, `⌃⌘←` `⌃⌘→` | Go to a workspace |
| `⌘P` | Open a file by name (`name:42` goes to a line) |
| `⇧⌘P` | Command palette — every command, with its shortcut |
| `⇧⌘F` | Find in files |
| `⌘\`, `⌥⌘\` | Split the active tab right, or down |
| `⇧⌘[` `⇧⌘]` | Previous and next tab |
| `⌃\`` , `⌃⇧\`` | Show the terminal, new terminal |
| `⌘⎋`, `⌥⌘K` | Show Claude, send the selection to Claude |
| `⌥⌘G`, `⌃⇧G` | Git graph, changes |
| `⌃⌘T` | Choose a theme, with live preview |

## Not there yet

- **VS Code extensions that run code** (language servers, linters, debuggers).
  They need VS Code's extension host. Only themes are used so far.
- **Code intelligence**: no completion, go-to-definition or diagnostics.
- **Dragging a pane out into its own window.**
- **Rebinding keys.**

## Checking a build without a person at the keyboard

Set `UTOPIA_RUN` to a list of steps separated by `;` and the app carries them
out after launch — for example
`open:/path/to/repo;wait:2;pane:gitGraph;capture:/tmp/shot.png;quit`.
`UTOPIA_SUPPORT_DIR` points the run at its own settings folder so that it
leaves yours alone. The steps are listed in `runScript` in
`Sources/Utopia/MainWindow.swift`.
