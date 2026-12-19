# Resizing one pane at a time

Design, 2026-12-18. Approved by the owner in conversation the same day.

## Why

The owner works in a layout of seven panes and wants to give one pane more
room without the others shifting. Today that cannot be done, for two reasons:

- **A line moves as a whole.** A line that runs past several panes gives them
  all the same size on that side. The terminal and Claude, side by side under
  the editors, always have the same height.
- **Everything beyond a line shares the change.** Dragging a line divides the
  change among all the panes on each side in proportion, so panes that do not
  touch the line change size too.

## Words

- **Line**: the boundary between panes that can be dragged.
- **Crossing**: a point on a line where another line arrives from each side
  at the same place.
- **Stretch**: the part of a line between two neighbouring crossings, or
  between a crossing and the end of the line. A line without crossings is one
  stretch.

## What the owner sees

Dragging a line does exactly what it does today. One gesture is added.

**⌥-drag a line** changes only the panes that touch the stretch under the
pointer. Panes further away keep their size.

    ┌──────────┬─────────────┬─────────────┬────────────┐
    │ Explorer │ editor      │ editor      │ page       │
    │          │             │             │            │
    ├──────────┤             │             │            │
    │ Git      ├─────────────┼─────────────┤            │
    │ Graph    │ Terminal    │ Claude      │            │
    └──────────┴─────────────┴─────────────┴────────────┘

- ⌥-drag under the right-hand editor: that editor and Claude change height.
  The left-hand editor and the terminal keep theirs.
- ⌥-drag beside the Explorer: the Explorer, the Git Graph, the left-hand
  editor and the terminal change width. The right-hand editor and Claude keep
  theirs.

**Highlight.** While ⌥ is held with the pointer over a line, the stretch that
would move is drawn in the accent colour.

**Snapping.** During a ⌥-drag the line snaps level with a line that arrives at
a neighbouring line from the other side, when it comes within 6 points of it.
This is how a T becomes a crossing: ⌥-drag the line between the Explorer and
the Git Graph down until it snaps level with the line under the editors, and
the line beside the Explorer then has two stretches that move separately.

**The limit.** Panes are rectangles that fill the window. At a crossing one of
the two lines can be staggered, never both. After the ⌥-drag under the
right-hand editor, the line between the editors and the line between the
terminal and Claude are one line and move together. ⌥-dragging a stretch back
level and then ⌥-dragging the other line turns it round again.

**Unchanged.** The smallest size of a pane (70 points); a ⌥-drag stops when a
pane that touches the stretch reaches it. Sizes are saved with the layout.
Resizing the window scales every pane in proportion. Dragging tabs, splitting,
pane windows and the saved default layout are untouched.

## Goals, and what is left out

- Goal: any stretch of any line can be moved by itself, in the main window and
  in pane windows.
- Goal: a layout made this way is an ordinary layout. It is saved, restored
  and read by older versions of Utopia like any other.
- Not a goal: arrangements that are not rows and columns nested in each other
  (a pinwheel, for instance).
- Not a goal: resizing from the keyboard, or to a typed size.
- Must not happen: a plain drag behaving differently from today in a layout
  that has never been ⌥-dragged.

## Approaches

1. **One added gesture that rewrites the layout tree where a stretch is
   moved** (chosen). The layout stays a tree of rows and columns. Moving a
   stretch regroups the panes on either side of that line into bands, one per
   stretch, so that each stretch becomes a line of its own. Nothing else about
   the tree, the saved file or the other pane features changes.
2. **Make this the plain drag, and keep today's drag behind ⌥.** The same
   work, but it changes what every drag does now. The owner asked for the
   current features to be left as they are.
3. **Replace the tree with a free arrangement of rectangles.** It would allow
   arrangements a tree cannot hold, but dropping tabs on edges, splitting,
   saved layouts and older versions reading them all rest on the tree.
4. **Only stop far panes from changing.** Smaller, but panes that share a line
   still could not differ, which is the main thing asked for.

## How it works

These are the builder's calls unless marked as the owner's.

**The rewrite.** A line belongs to a split and lies between two of its
children, `L` and `R`. When both are splits lying the other way, their own
child boundaries are compared; boundaries within 1 point of each other are
crossings. With `k` crossings the two children are replaced by one split lying
the other way that holds `k + 1` bands, and each band is a split lying the
original way that holds the part of `L` and the part of `R` in that band. The
existing tidying then merges splits that lie the same way as their parent.
Only boundaries of `L`'s and `R`'s own children count. A line that stops
deeper inside is not a crossing, because moving a stretch there could make an
arrangement no tree can hold.

The rewrite happens at the first movement of a ⌥-drag, not at the click, and
only when the line has a crossing. It leaves every pane exactly where it was.

**Keeping far panes still.** When a stretch moves, the split on each side
gives the whole change to its child nearest the line and keeps the others at
their size in points; this repeats inwards until it reaches panes. Sizes are
kept as fractions, as now, worked out from sizes in points so that nothing
drifts by a point.

**One arithmetic.** The sizes a split gives its children are worked out in one
place, used both to draw and to decide, so that the two cannot disagree.

**Where the code goes.** The layout tree and these rules need no window. They
move to a module of their own, `UtopiaDock`, as the rules of an alliance are in
`UtopiaAlliance`, so that `swift run UtopiaChecks` can test them. Pane titles
and symbols stay in the app. `DockView` gains the gesture, the highlight and
the wiring.

**Testing.** Checks of the rules in `UtopiaChecks`. A `drag` step and a
`layout` step for `UTOPIA_RUN`, and a "resizing" part of
`scripts/test-panes.sh` that drags lines in a real window with and without ⌥.

**The owner's decisions.** Plain dragging is not changed. The gesture is
⌥-drag. Far panes keep their size during it. The stretch is highlighted. Lines
snap level. The minimum size, saving and window resizing stay as they are.

## Left to the builder

- The exact look of the highlight.
- Whether the README's shortcut table or its section on panes describes the
  gesture, or both.
