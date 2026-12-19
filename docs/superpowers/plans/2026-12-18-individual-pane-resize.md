# Resizing One Pane at a Time Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** ⌥-dragging a line between panes changes only the panes that touch the stretch under the pointer; plain dragging is untouched.

**Architecture:** The layout stays the tree of rows and columns it is. The tree and its rules move to a window-free module, `UtopiaDock`, so `UtopiaChecks` can test them. New rules there find the stretch of a line, regroup the tree so a stretch is a line of its own, and move a line while far panes keep their size. `DockView` adds the gesture, the highlight and two `UTOPIA_RUN` steps.

**Tech Stack:** Swift 5.9 package, AppKit. No Xcode on this Mac: no test targets, no macros.

**Spec:** `docs/superpowers/specs/2026-12-18-individual-pane-resize-design.md`. Read it first; its "Words" (line, crossing, stretch) are used here.

## Global Constraints

- A plain drag behaves exactly as today in a layout that has never been ⌥-dragged. `SplitView.drag(divider:from:)` is not changed.
- The gesture is ⌥-drag. Snap distance: 6 points. Two boundaries within 1 point are a crossing. Smallest pane: 70 points.
- The tree is rewritten at the first movement of a ⌥-drag (2 points or more), never at the click, and only when the line has a crossing.
- Only boundaries of the two children's own children count as crossings.
- The saved layout keeps its shape: `id, isSplit, vertical, children, fractions, tabs, active, isEditorHome`. Fractions stay finite and above zero.
- Rules are tested with `swift run UtopiaChecks` (a plain program), the window with `scripts/test-panes.sh`, which opens Utopia windows on screen.
- Work on the branch `individual-pane-resize`. Commit per task. Do not push; do not change `main`. Do not use `lldb`.

## Review Focus

- **A ⌥-click with no movement** leaves the tree as it was. Pinned in Task 5 (`drag` with equal ends, then the tree's shape).
- **A window too small for the minimum**, so a pane at the line is already under 70 points: the line does not move that way, and no fraction becomes zero or not a number. Pinned in Task 4.
- **Boundaries one point apart** (sizes are rounded) are a crossing, and no pane moves more than a point when the stretch is made a line; two points apart are not. Pinned in Task 3.
- **A line that stops deeper inside** one side is not a crossing; the whole line moves. Pinned in Task 3.
- **The views the drag began in are replaced by the rewrite** while the mouse is still down: the drag carries on and nothing crashes. Pinned in Task 5 (the stretch drag in a real window).

---

## File Structure

| File | Responsibility |
| --- | --- |
| `Sources/UtopiaDock/DockModel.swift` (moved from `Sources/Utopia/`) | The layout tree and how it is rearranged, now `public` |
| `Sources/UtopiaDock/DockResize.swift` (new) | Sizes in points, stretches, the rewrite, moving a line |
| `Sources/Utopia/PaneNames.swift` (new) | `PaneRef.defaultTitle` and `.symbol`, which need the app |
| `Sources/Utopia/DockView.swift` | The gesture, the highlight, `@_exported import UtopiaDock` |
| `Sources/Utopia/MainWindow.swift` | The `drag`, `layout` and `stretch` steps |
| `Sources/UtopiaChecks/DockChecks.swift` (new) | Checks for `UtopiaDock`; `main.swift` calls `dockChecks()` |
| `scripts/test-panes.sh` | A "resizing" part |
| `Package.swift`, `README.md` | The module; the gesture, the code table, the tests list |

The fixture every check uses is the owner's layout, in a dock of 1400 × 848:

    row [0.2, 0.54, 0.26]
      column [0.5, 0.5]    explorer / gitGraph
      column [0.7, 0.3]    row [0.5, 0.5] editor a | editor b
                           row [0.5, 0.5] terminal | claude
      webview

Its frames (x, y, width, height): explorer 0,0,280,424 · gitGraph 0,425,280,423 · editor a 281,0,377,593 · editor b 659,0,377,593 · terminal 281,594,377,254 · claude 659,594,377,254 · webview 1037,0,363,848.

---

### Task 1: The layout tree in a module of its own

**Files:**
- Create: `Sources/UtopiaDock/` (move `Sources/Utopia/DockModel.swift` into it with `git mv`), `Sources/Utopia/PaneNames.swift`, `Sources/UtopiaChecks/DockChecks.swift`
- Modify: `Package.swift`, `Sources/Utopia/DockView.swift`, `Sources/UtopiaChecks/main.swift`, `README.md`

**Interfaces:**
- Produces: module `UtopiaDock` exporting `PaneKind`, `PaneRef` (with `public init(kind:id:)`), `DockEdge`, `DockNode`, `DockLayout` with every member the app uses today made `public`. `func dockChecks()` in `DockChecks.swift`, with helpers `shape(_ node: DockNode) -> String` (for example `row(column(explorer, gitGraph), webview)`; a group is its tabs' kinds joined by `+`, an editor is `editor:<id>`, an empty group is `empty`) `ownerLayout() -> DockLayout` (the fixture above; editors are `PaneRef.editor("a")` and `("b")`), and `thousandths(_ fractions: [Double]) -> [Double]` (each times 1000, rounded: tidying divides fractions by their sum, so they are not compared exactly).

- [ ] **Step 1: Write the failing checks** in `DockChecks.swift`, importing `UtopiaDock`, and call `dockChecks()` from `main.swift` just before the totals are printed. They pin what the tree does today:

```swift
check("a new workspace starts with the standard layout") {
    let layout = DockLayout(root: DockLayout.standard(isRepo: true))
    try expectEqual(shape(layout.root), "row(explorer+search+sourceControl, column(gitGraph, terminal), claude)")
    try expectEqual(thousandths(layout.root.fractions), [200, 540, 260])
}
check("splitting a group along its row halves its share") {
    let layout = DockLayout(root: DockLayout.standard(isRepo: true))
    let side = try unwrap(layout.group(containing: .tool(.explorer)))
    layout.split(groupID: side.id, edge: .right, with: .tool(.search))
    try expectEqual(shape(layout.root), "row(explorer+sourceControl, search, column(gitGraph, terminal), claude)")
    try expectEqual(thousandths(layout.root.fractions), [100, 100, 540, 260])
}
check("a split lying the same way as its parent is merged into it") {
    let inner = DockNode(split: [DockNode(group: [.tool(.search)]), DockNode(group: [.tool(.problems)])], vertical: false, fractions: [0.25, 0.75])
    let layout = DockLayout(root: DockNode(split: [DockNode(group: [.tool(.explorer)]), inner], vertical: false, fractions: [0.6, 0.4]))
    try expectEqual(shape(layout.root), "row(explorer, search, problems)")
    try expectEqual(thousandths(layout.root.fractions), [600, 100, 300])
}
check("a layout is read back as it was saved") {
    let layout = ownerLayout()
    try expectEqual(shape(layout.root.copy()), shape(layout.root))
    try expectEqual(shape(layout.root), "row(column(explorer, gitGraph), column(row(editor:a, editor:b), row(terminal, claude)), webview)")
}
```

- [ ] **Step 2: Run** `swift run UtopiaChecks`. Expected: the build fails with "no such module 'UtopiaDock'".
- [ ] **Step 3: Make the module.** Add `.target(name: "UtopiaDock", path: "Sources/UtopiaDock")` to `Package.swift` and make it a dependency of `Utopia` and `UtopiaChecks`. Move the file, mark its declarations `public`, and move `defaultTitle` and `symbol` unchanged into `extension PaneRef` in `PaneNames.swift`. Add `@_exported import UtopiaDock` at the top of `DockView.swift` so no other app file needs an import. Change no behaviour.
- [ ] **Step 4: Run** `swift run UtopiaChecks` (expected: all pass, 62) and `swift build --product Utopia` (expected: builds).
- [ ] **Step 5: README.** In "Layout of the code" add a row for `Sources/UtopiaDock/` ("The pane layout: the tree of rows and columns, and the rules for rearranging and resizing it. `Sources/UtopiaChecks/` tests it.") and take `DockModel` out of the `Sources/Utopia/` row. In the tests list, `swift run UtopiaChecks` now also covers "the pane layout".
- [ ] **Step 6: Commit** — "The pane layout in a module of its own, so its rules can be tested".

### Task 2: One arithmetic for sizes

**Files:**
- Create: `Sources/UtopiaDock/DockResize.swift`
- Modify: `Sources/Utopia/DockView.swift` (`SplitView.arrange`), `Sources/UtopiaChecks/DockChecks.swift`

**Interfaces:**
- Produces, in `extension DockLayout`:
  - `public static let gap: Double = 1`
  - `public static func sizes(length: Double, fractions: [Double]) -> [Double]` — exactly what `SplitView.arrange` works out today: `usable = max(0, length - gaps)`; every child but the last gets `(usable * share).rounded()`; the last gets what is left, never below zero.
  - `public static func fractions(sizes: [Double]) -> [Double]` — sizes over their sum, each size taken as at least 0.01 so no fraction is zero; even shares when the sum is zero.
  - `public func frames(in size: CGSize) -> [String: CGRect]` — every node's rectangle by node id, origin top left, the root filling `size`.
  - `public func node(id: String) -> DockNode?` — any node, split or group.
- `DockChecks.swift` gains `frame(_ kind: PaneKind, _ id: String? = nil, in layout: DockLayout) -> CGRect` (the frame of the group holding that pane, in 1400 × 848) for later tasks.

- [ ] **Step 1: Write the failing checks.**

```swift
check("a split's sizes are whole points and fill its length") {
    try expectEqual(DockLayout.sizes(length: 1400, fractions: [0.2, 0.54, 0.26]), [280, 755, 363])
    try expectEqual(DockLayout.sizes(length: 848, fractions: [0.5, 0.5]), [424, 423])
    try expectEqual(DockLayout.sizes(length: 1, fractions: [0.5, 0.5, 0.5]), [0, 0, 0])
    try expectEqual(DockLayout.sizes(length: 100, fractions: []), [])
}
check("fractions made from sizes give those sizes back") {
    for sizes in [[280.0, 755, 363], [320, 337], [70, 1, 900], [0, 500]] {
        let length = sizes.reduce(0, +) + Double(sizes.count - 1)
        try expectEqual(DockLayout.sizes(length: length, fractions: DockLayout.fractions(sizes: sizes)), sizes)
    }
    try expect(DockLayout.fractions(sizes: [0, 0]).allSatisfy { $0 > 0 && $0.isFinite })
}
check("every pane has its place") {
    let layout = ownerLayout()
    try expectEqual(frame(.explorer, in: layout), CGRect(x: 0, y: 0, width: 280, height: 424))
    try expectEqual(frame(.gitGraph, in: layout), CGRect(x: 0, y: 425, width: 280, height: 423))
    try expectEqual(frame(.editor, "b", in: layout), CGRect(x: 659, y: 0, width: 377, height: 593))
    try expectEqual(frame(.claude, in: layout), CGRect(x: 659, y: 594, width: 377, height: 254))
    try expectEqual(frame(.webview, in: layout), CGRect(x: 1037, y: 0, width: 363, height: 848))
}
```

- [ ] **Step 2: Run** `swift run UtopiaChecks`. Expected: does not build (`sizes` is not a member).
- [ ] **Step 3: Implement** the four members in `DockResize.swift`.
- [ ] **Step 4: Run** `swift run UtopiaChecks`. Expected: all pass.
- [ ] **Step 5: Make `SplitView.arrange` use `DockLayout.sizes(length:fractions:)`** for the pane sizes, keeping its handle frames as they are (a 7-point handle centred on each 1-point line). Run `swift build --product Utopia`.
- [ ] **Step 6: Commit** — "One arithmetic for the sizes a split gives its panes".

### Task 3: Stretches, and making one a line of its own

**Files:**
- Modify: `Sources/UtopiaDock/DockResize.swift`, `Sources/UtopiaChecks/DockChecks.swift`

**Interfaces:**
- Consumes: `frames(in:)`, `fractions(sizes:)`, `node(id:)`, `tidy()`.
- Produces:
  - `public struct DockLine: Equatable { public var splitID: String; public var index: Int }` with a public memberwise init — the line between `children[index]` and `children[index + 1]` of that split.
  - `public struct DockStretch: Equatable { public var line: DockLine; public var from: Double; public var to: Double; public var band: Int? }` — `from`/`to` run along the line in the dock's coordinates (y for a line in a row, x for one in a column); `band` is nil when the stretch is the whole line.
  - `public static let crossingTolerance: Double = 1`
  - `public func stretch(of line: DockLine, at point: CGPoint, in size: CGSize) -> DockStretch?` — nil when there is no such line. Changes nothing.
  - `@discardableResult public func isolate(_ stretch: DockStretch, in size: CGSize) -> DockLine` — the rewrite of the spec; returns the line the stretch now is. With `band == nil` it changes nothing and returns `stretch.line`.

The algorithm of `isolate`, which the signature does not determine:

```
P = the split; L, R = its children either side of the line
old = frames(in: size)                      // of every group, before anything moves
crossings = L's child boundaries that lie within 1 point of one of R's
            (a child's boundary is its far edge along the line; only when L and R are splits lying across P)
cut L's children and R's children at the crossings into bands
for each band:  band = split lying as P does of [ part(L), part(R) ]
                part(x) = the one child, or a split lying across P of the several
B = split lying across P of the bands
in P, replace L and R by B, with the sum of their two shares
right = the first piece of part(R) of the stretch's band (its first child if it lies as P does)
tidy()                                      // may merge B into P's parent, and parts into their bands
top = the split that now holds the bands (the parent of the first band)
set the fractions of top and of every split beneath it from `old`:
    a child's size is the extent, along its split, of the union of its groups' old frames
return DockLine(splitID: right.parent.id, index: index of right - 1)
```

- [ ] **Step 1: Write the failing checks** (names and what they assert; lines are found with small helpers `line(above:)`/`line(leftOf:)` that return the `DockLine` just before the group holding a pane):
  - "a line with no crossing is one stretch": the line beside the Explorer, at (280, 100), gives `from 0, to 848, band nil`.
  - "a crossing divides a line into stretches": the line under the editors gives `from 281, to 658, band 0` at (400, 593) and `from 659, to 1036, band 1` at (900, 593); the tree's shape is unchanged by asking.
  - "making a stretch a line of its own moves no pane": isolate the band-1 stretch; shape is `row(column(explorer, gitGraph), column(editor:a, terminal), column(editor:b, claude), webview)`; all seven frames equal the fixture's; the returned line's split holds exactly editor b and claude, index 0.
  - "a whole line is left as it is": isolate a `band: nil` stretch returns the same line and shape.
  - "boundaries a point apart are a crossing, two points apart are not": set the terminal row's fractions from sizes `[378, 376]` → band 1 exists, and after isolate no frame differs from before by more than 1 in any edge; from sizes `[379, 375]` → `band nil`.
  - "a line that stops deeper inside is not a crossing": `row(column(g1, row(x, column(y1, y2))), column(r1, r2))` with r1/r2 level with y1/y2 → `band nil`.
  - "three panes against two": `row(column(a, b, c), column(r1, r2))` with fractions `[0.25, 0.25, 0.5]` and r sizes `[425, 422]`; isolating the lower stretch gives `column(row(column(a, b), r1), row(c, r2))` and unchanged frames.
  - "an empty group for files counts as a pane": the fixture with editor a replaced by `DockNode(group: [], editorHome: true)`; the first check of this list and the isolate check still hold.
- [ ] **Step 2: Run** `swift run UtopiaChecks`. Expected: does not build.
- [ ] **Step 3: Implement** `DockLine`, `DockStretch`, `stretch`, `isolate`.
- [ ] **Step 4: Run** `swift run UtopiaChecks`. Expected: all pass.
- [ ] **Step 5: Commit** — "A stretch of a line can be made a line of its own".

### Task 4: Moving a line while far panes keep their size

**Files:**
- Modify: `Sources/UtopiaDock/DockResize.swift`, `Sources/UtopiaChecks/DockChecks.swift`

**Interfaces:**
- Consumes: Task 2 and Task 3.
- Produces, in `extension DockLayout`:
  - `public static let minimumPane: Double = 70`, `public static let snapDistance: Double = 6`
  - `public func position(of line: DockLine, in size: CGSize) -> Double?` — the far edge of `children[index]` along the split, in the dock's coordinates.
  - `public func limits(of line: DockLine, in size: CGSize) -> ClosedRange<Double>?` — how far the line can go each way before a pane that touches it is 70 points; a pane already smaller allows no movement towards it.
  - `public func snaps(for line: DockLine, in size: CGSize) -> [Double]` — the positions of the boundaries of the split's two neighbours in its parent, where a neighbour is a split lying the same way.
  - `public func settle(_ line: DockLine, at wanted: Double, in size: CGSize) -> Double?` — `wanted` rounded, kept inside the limits, then replaced by the nearest snap within 6 points that is inside the limits.
  - `public func move(_ line: DockLine, to position: Double, in size: CGSize)` — the two children take the change; inside each, a split lying along the movement gives all of it to its child nearest the line and keeps the others' sizes in points, a split lying across passes it to every child; repeated to the panes. All fractions come from `fractions(sizes:)`.

- [ ] **Step 1: Write the failing checks** on the fixture:
  - "only the panes at the line change": move the line beside the Explorer to 320 → explorer and gitGraph are 320 wide; editor a and terminal are `x 321, width 337`; editor b, claude and webview equal the fixture's frames.
  - "the line stops when a pane at it is at its smallest": `limits` is `70...587`; `settle(at: 10)` is 70; `settle(at: 900)` is 587.
  - "a pane already too small is not made smaller": the fixture in 300 × 848 (explorer is 60 wide, editor a 80): `limits` of that line is `60...70`; after `move(to: 70)` every split's fractions are finite and above zero.
  - "a line snaps level with the line across": for the line under the Explorer, `snaps` is `[593]`, `settle(at: 589)` is 593, `settle(at: 586)` is 586.
  - "level lines make a crossing, and each stretch then moves alone": move that line to 593; the line beside the Explorer at (280, 100) now gives `from 0, to 593, band 0`; isolate it and move it to 240 → explorer `width 240`, editor a `x 241`; gitGraph `width 280` and terminal `x 281` as before.
  - "a staggered stretch snaps back level": after isolating the stretch under editor b and moving it to 500, `snaps` for it contains 593 and `settle(at: 590)` is 593.
  - "a resized layout is read back as it was saved": after the moves above, `DockLayout(root: layout.root.copy())` gives the same frames for every group.
- [ ] **Step 2: Run** `swift run UtopiaChecks`. Expected: does not build.
- [ ] **Step 3: Implement** the five members.
- [ ] **Step 4: Run** `swift run UtopiaChecks`. Expected: all pass.
- [ ] **Step 5: Commit** — "A line can move while the panes beyond it keep their size".

### Task 5: The gesture in a window

**Files:**
- Modify: `Sources/Utopia/DockView.swift`, `Sources/Utopia/MainWindow.swift`, `scripts/test-panes.sh`

**Interfaces:**
- Consumes: Tasks 2–4.
- Produces:
  - `SplitView`: `var onIndividualDrag: ((Int, NSEvent) -> Void)?`, `func setFractions(_ new: [Double])` (re-arranges when they differ). `DividerHandle.mouseDown` calls `onIndividualDrag` when the event has `.option` and the handler is set, else `drag(divider:from:)` as now.
  - `DockView`: `private(set) var splitViews: [String: SplitView]` filled in `build`; `func individualDrag(of line: DockLine, from event: NSEvent)`; `func line(at point: NSPoint) -> DockLine?` (the line whose handle is at a point of the dock).
  - `UTOPIA_RUN` steps: `drag:x1,y1,x2,y2[,alt]` (points from the dock's top left; `alt` holds ⌥) and `layout:<label>`, which logs `Utopia: layout[<label>] <shape> | <kind>=x,y,w,h …` for every group in tree order, measured from the group views on screen, with `shape` as in the checks.

`individualDrag`, in outline: find the stretch at the mouse-down point; wait for a movement of 2 points along the split; then `isolate`, and `rebuild()` if the stretch had a band; read the line's `position`; on each drag event `settle` at `position + movement`, `move`, push every split's fractions to its view with `setFractions`, `displayIfNeeded()`; on mouse up call `host?.dockChanged()` if anything moved. `rebuild()` replaces the views the event came from: keep the old root view alive until the next turn of the run loop (`DispatchQueue.main.async`) so the handle and split that are still on the stack are not freed under it.

The `drag` step posts a `leftMouseDragged` at the far point and a `leftMouseUp` to the app's queue, then sends a `leftMouseDown` to the window, as the `click` step does; `alt` puts `.option` in all three events' modifier flags.

- [ ] **Step 1: Write the failing part of `scripts/test-panes.sh`**, a "resizing" part after "menus". It uses a settings folder of its own (`$WORK/resize`) and three runs. Add a helper `part LABEL KIND N` that prints field N (1 x, 2 y, 3 w, 4 h) of the first group whose active pane is of that kind in the `layout[LABEL]` line, `said LABEL` that prints that line after its label, and `same`/`differ "what" A B` comparing two strings.
  - Run 1 builds the layout: `open:$WORK/folder;frame:60,60,1400,900;wait:2;dragdrop:claude,996,700;pane:search;split:down;wait:1;layout:built`. Check: the shape is `row(column(explorer+sourceControl, search), column(gitGraph, row(terminal, claude)))`.
  - From `built`, read `X` = explorer's width (the line beside it), `Y1` = search's y − 1, `Y2` = terminal's y − 1.
  - Run 2: `frame:60,60,1400,900;wait:2;drag:X,300,X+40,300;layout:plain;drag:X+40,300,X,300,alt;layout:held;drag:150,Y1,150,Y1,alt;layout:clicked;drag:150,Y1,150,Y2-3,alt;layout:level;drag:X,200,X-30,200,alt;layout:stretch`.
    - "a plain drag shares the change": claude's width in `plain` differs from `built`.
    - "a ⌥-drag leaves the far pane alone": claude's width in `held` equals `plain`; explorer's width in `held` equals `built`.
    - "a ⌥-click changes nothing": the whole `clicked` line after its label equals `held`'s.
    - "a line snaps level with the one across": search's y in `level` equals terminal's y.
    - "a stretch moves by itself": in `stretch`, explorer's width is X − 30, search's width is X, terminal's x equals its x in `level`; the shape is `column(row(explorer+sourceControl, gitGraph), row(search, terminal, claude))`.
  - Run 3: `frame:60,60,1400,900;wait:2;layout:again`. "the sizes are there after a restart": `again` equals `stretch` after the label.
- [ ] **Step 2: Run** `scripts/test-panes.sh`. Expected: the resizing checks FAIL ("unknown script step drag"), the others pass.
- [ ] **Step 3: Implement** the `SplitView`, `DividerHandle` and `DockView` changes and the two steps.
- [ ] **Step 4: Run** `swift run UtopiaChecks` and `scripts/test-panes.sh`. Expected: all pass.
- [ ] **Step 5: Commit** — "⌥-drag a line to resize only the panes at that stretch".

### Task 6: The highlight, and the words

**Files:**
- Modify: `Sources/Utopia/DockView.swift`, `Sources/Utopia/MainWindow.swift`, `scripts/test-panes.sh`, `README.md`

**Interfaces:**
- Consumes: `DockView.line(at:)`, `DockLayout.stretch(of:at:in:)`.
- Produces: `DockView.stretchRect(at point: NSPoint) -> NSRect?` — the rectangle, in the dock's coordinates, of the stretch a ⌥-drag at that point would move: 3 points thick, centred on the line. The `UTOPIA_RUN` step `stretch:x,y` logs `Utopia: stretch at x,y = x,y,w,h`, or `= none` where there is no line.

- [ ] **Step 1: Add the failing checks** to the "resizing" part. Run 2 gains `stretch:X,200;stretch:150,300` before its first drag and `stretch:X,200` after `layout:level`. "with no crossing the whole line would move": it logs `stretch at X,200 = X-1,0,3,H`, where H is the dock's height (search's y plus its height in `built`). "at a crossing only the stretch would": it logs `stretch at X,200 = X-1,0,3,Y2`. "away from a line there is nothing": `stretch at 150,300 = none`.
- [ ] **Step 2: Run** `scripts/test-panes.sh --no-build`. Expected: those three FAIL.
- [ ] **Step 3: Implement** `stretchRect(at:)` and the step. In `DividerHandle`, add a tracking area (`mouseEnteredAndExited`, `mouseMoved`, `activeInKeyWindow`, `inVisibleRect`) and, while the pointer is inside, a local monitor for `.flagsChanged`, removed on exit and when the view leaves its window. While ⌥ is down and the pointer inside, draw the stretch from `stretchRect` (converted to the handle) in `T[.accent]` over the 1-point border line; otherwise draw as now.
- [ ] **Step 4: Run** `scripts/test-panes.sh`. Expected: all pass. Take one picture to look at: `UTOPIA_RUN` cannot hold ⌥, so check the drawing by eye in the built app.
- [ ] **Step 5: README.** In "Panes go anywhere" add: "Drag the line between two groups to resize them; hold `⌥` to move only the stretch of the line under the pointer and leave the panes beyond it as they are." In the Keyboard table add a row: `⌥`-drag a line between panes — "Resize only the panes at that stretch of the line". In "Checking a build…" nothing changes (the steps are listed in `runScript`).
- [ ] **Step 6: Commit** — "The stretch a ⌥-drag would move is shown, and the README says how".
