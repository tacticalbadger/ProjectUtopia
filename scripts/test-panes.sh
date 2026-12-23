#!/bin/sh
# Checks the window's bars, that the window opens without waiting for
# extensions' themes, the menus of the panes, resizing them by dragging the
# lines between them, and the pages and diffs that extensions show. A copy
# of Utopia is started with a settings folder of its own
# and the extension in scripts/fixtures, and driven by UTOPIA_RUN steps.
#
# It opens Utopia windows on screen while it runs, and takes about a minute.
#
#   scripts/test-panes.sh                 build build/Utopia.app, then check it
#   scripts/test-panes.sh --no-build      check the build that is there
#
# UTOPIA_APP names another Utopia.app to check, and implies --no-build.
set -u

cd "$(dirname "$0")/.."
APP="${UTOPIA_APP:-$PWD/build/Utopia.app}/Contents/MacOS/Utopia"
if [ -z "${UTOPIA_APP:-}" ] && [ "${1:-}" != --no-build ]; then
    scripts/build.sh >/dev/null 2>&1 || { echo "error: the build failed (run scripts/build.sh to see why)" >&2; exit 2; }
fi
[ -x "$APP" ] || { echo "error: there is no build at $APP" >&2; exit 2; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/utopia-panes-test.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
LOG="$WORK/log"
FAILED=0
COUNT=0
PID=""
WRITER=""
cleanup() {
    [ -n "$PID" ] && kill "$PID" 2>/dev/null
    [ -n "$WRITER" ] && kill "$WRITER" 2>/dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

# run STEPS: carries the steps out in a fresh copy, with what it logs in $LOG.
# SUPPORT names a settings folder other than the usual one, and FIXED_HOME a
# folder for the copy to take as the home folder.
run() {
    if [ -n "${FIXED_HOME:-}" ]; then
        CFFIXED_USER_HOME="$FIXED_HOME" UTOPIA_SUPPORT_DIR="${SUPPORT:-$WORK/support}" UTOPIA_RUN="$1;quit" "$APP" >"$LOG" 2>&1 &
    else
        UTOPIA_SUPPORT_DIR="${SUPPORT:-$WORK/support}" UTOPIA_RUN="$1;quit" "$APP" >"$LOG" 2>&1 &
    fi
    PID=$!
    left=240
    while kill -0 "$PID" 2>/dev/null && [ $left -gt 0 ]; do sleep 0.25; left=$((left - 1)); done
    kill "$PID" 2>/dev/null && echo "  (stopped: it did not quit by itself)"
    PID=""
}

# logged "what should be true" PATTERN, and absent for the opposite.
logged() {
    COUNT=$((COUNT + 1))
    if grep -qE -- "$2" "$LOG"; then echo "  ok    $1"; else echo "  FAIL  $1"; FAILED=$((FAILED + 1)); fi
}
absent() {
    COUNT=$((COUNT + 1))
    if grep -qE -- "$2" "$LOG"; then echo "  FAIL  $1"; FAILED=$((FAILED + 1)); else echo "  ok    $1"; fi
}

# same "what should be true" GOT WANTED, and differ for two that must not match.
same() {
    COUNT=$((COUNT + 1))
    if [ -n "$2" ] && [ "$2" = "$3" ]; then echo "  ok    $1"; else echo "  FAIL  $1 (got '$2', wanted '$3')"; FAILED=$((FAILED + 1)); fi
}
differ() {
    COUNT=$((COUNT + 1))
    if [ -n "$2" ] && [ -n "$3" ] && [ "$2" != "$3" ]; then echo "  ok    $1"; else echo "  FAIL  $1 (got '$2' and '$3')"; FAILED=$((FAILED + 1)); fi
}

# said LABEL: what a "layout:LABEL" step logged, which is the tree's shape,
# then " | ", then each group as kind=x,y,width,height.
said() { sed -n "s/.*Utopia: layout\[$1\] //p" "$LOG" | tail -1; }
# part "WHAT WAS SAID" KIND N: number N of the group whose first pane is of
# that kind (1 x, 2 y, 3 width, 4 height).
part() { printf '%s\n' "$1" | sed -n "s/.* $2=\([0-9,]*\).*/\1/p" | cut -d, -f"$3"; }

mkdir -p "$WORK/support/extensions" "$WORK/folder"
cp -R scripts/fixtures/webview-extension "$WORK/support/extensions/utopia-checks.webview-fixture-1.0.0"
printf 'one\ntwo\n' > "$WORK/folder/a.txt"
(cd "$WORK/folder" && git init -q)

echo "window"
run "open:$WORK/folder;frame:100,100,1000,700;chrome:small;frame:100,100,1400,1000;chrome:grown;minimize;wait:1.5;frame:100,100,1000,700;restore;wait:1.5;chrome:shrunk;minimize;wait:1.5;frame:100,100,1400,1000;restore;wait:1.5;chrome:restored"
for size in "small 700" "grown 1000" "shrunk 700" "restored 1000"; do
    set -- $size
    logged "the bar is one line high: $1" "chrome\[$1\] window=$2 bar=(2[89]|3[0-9]) "
done

# Finding the themes that extensions bring means opening every extension's
# manifest, and a first read of one can be held up for a long time (by
# software that checks files as they are opened, for one). Here the manifest
# is a pipe: reading it waits until something is written to it.
echo "opening"
SUPPORT="$WORK/opening"
FIXED_HOME="$WORK/home"
SLOW="$FIXED_HOME/.vscode/extensions/utopia-checks.slow-theme-1.0.0"
mkdir -p "$SLOW/themes"
echo '{}' > "$SLOW/themes/slow.json"
mkfifo "$SLOW/package.json"
run "chrome:up;themes:early"
logged "the window opens while an extension's themes cannot be read" 'chrome\[up\]'
logged "with the built-in themes on offer" 'themes\[early\] .*Utopia Dark'
(sleep 5; echo '{"name":"slow-theme","publisher":"utopia-checks","version":"1.0.0","contributes":{"themes":[{"label":"Slow Fixture Theme","uiTheme":"vs-dark","path":"./themes/slow.json"}]}}' > "$SLOW/package.json") &
WRITER=$!
run "themes:before;wait:8;themes:after"
kill "$WRITER" 2>/dev/null; WRITER=""
logged "the built-in themes are listed before the extension's can be read" 'themes\[before\] .*Utopia Dark'
absent "and the extension's are not" 'themes\[before\] .*Slow Fixture Theme'
logged "they are listed once they have been read" 'themes\[after\] .*Slow Fixture Theme'
unset SUPPORT FIXED_HOME

echo "menus"
FIXTURE='Extensions ▸ \[Webview Fixture \| Open Fixture \| Show Fixture: Side View \| More Commands ▸ \[Fixture: Show a Diff\] \| Manage Extensions…\]'
run "frame:60,60,1400,900;wait:2;pane:settings;rightclick:60,100;rightclick:150,600;rightclick:700,200;rightclick:700,820;rightclick:1250,400;rightclick:640,45;file:a.txt;wait:1;rightclick:700,300;pane:output;wait:1;rightclick:700,820"
for place in "60,100 a file in the explorer" "150,600 the explorer's empty part" "700,200 the settings" "1250,400 the Claude pane" "640,45 the tab bar" "700,300 the editor" "700,820 the lower pane"; do
    point=${place%% *}
    logged "extensions are offered in ${place#* }" "menu at $point: .*$FIXTURE"
done

echo "resizing"
SUPPORT="$WORK/resize"
SHOWN="frame:60,60,1400,900;wait:2"
run "open:$WORK/folder;$SHOWN;dragdrop:claude,996,700;pane:search;split:down;wait:1;layout:built"
BUILT=$(said built)
same "there is a layout to resize" "${BUILT%% |*}" "row(column(explorer+sourceControl, search), column(gitGraph, row(terminal, claude)))"
# X is the line beside the explorer; Y1 the line under it; Y2 the line under the git graph.
X=$(part "$BUILT" explorer 3); X=${X:-0}
Y1=$(part "$BUILT" search 2); Y1=$((${Y1:-1} - 1))
Y2=$(part "$BUILT" terminal 2); Y2=$((${Y2:-1} - 1))
H=$(($(part "$BUILT" search 2) + $(part "$BUILT" search 4)))
run "$SHOWN;stretch:$X,200;stretch:150,300;drag:$X,300,$((X + 40)),300;layout:plain;drag:$((X + 40)),300,$X,300,alt;layout:held;drag:150,$Y1,150,$Y1,alt;layout:clicked;drag:150,$Y1,150,$((Y2 - 3)),alt;layout:level;drag:$X,200,$X,200,alt;layout:pressed;drag:$X,200,$((X + 1)),200,alt;layout:nudged;stretch:$X,200;drag:$X,200,$((X - 30)),200,alt;layout:stretch"
PLAIN=$(said plain); HELD=$(said held); CLICKED=$(said clicked); LEVEL=$(said level); STRETCH=$(said stretch)
PRESSED=$(said pressed); NUDGED=$(said nudged)
logged "with no crossing, ⌥ would move the whole line" "stretch at $X,200 = $((X - 1)),0,3,$H\$"
logged "away from a line it would move nothing" 'stretch at 150,300 = none$'
logged "at a crossing it would move the stretch alone" "stretch at $X,200 = $((X - 1)),0,3,$Y2\$"
same "a plain drag moves the line" "$(part "$PLAIN" explorer 3)" "$((X + 40))"
differ "and shares the change with the pane beyond" "$(part "$PLAIN" claude 3)" "$(part "$BUILT" claude 3)"
same "a drag with ⌥ moves the line" "$(part "$HELD" explorer 3)" "$X"
same "and leaves the pane beyond as it was" "$(part "$HELD" claude 3)" "$(part "$PLAIN" claude 3)"
same "a click with ⌥ changes nothing" "$CLICKED" "$HELD"
same "a line snaps level with the one across" "$(part "$LEVEL" search 2)" "$(part "$LEVEL" terminal 2)"
same "a click with ⌥ at a crossing regroups nothing" "$PRESSED" "$LEVEL"
same "nor does a drag of one point" "$NUDGED" "$LEVEL"
same "a stretch moves by itself" "$(part "$STRETCH" explorer 3)" "$((X - 30))"
logged "the views that drag began in last until it ends" "drag $X,200,$((X - 30)),200,alt: the view pressed was kept=true\$"
same "the pane below it keeps its width" "$(part "$STRETCH" search 3)" "$X"
same "and the one beside that stays where it was" "$(part "$STRETCH" terminal 1)" "$(part "$LEVEL" terminal 1)"
same "the panes are regrouped round the stretch" "${STRETCH%% |*}" "column(row(explorer+sourceControl, gitGraph), row(search, terminal, claude))"
run "$SHOWN;layout:again"
same "the sizes are there after a restart" "$(said again)" "$STRETCH"
unset SUPPORT

echo "pages"
PAGE="extension:page return [fixture.opened, document.getElementById('said').textContent, document.getElementById('picture').naturalWidth > 0, document.getElementById('outside').naturalWidth > 0, fixture.secure, document.body.className]"
run "wait:2;file:a.txt;rightclick:700,300,Extensions>Open Fixture;wait:2;extension:state;$PAGE;output:Fixture"
logged "a page opens in the group that was clicked" 'panes .*"editor=a.txt", "webview\*=Fixture, Renamed"'
logged "it runs, reads its own files and no others" 'page\[Fixture, Renamed\] \[1,"The extension said: welcome to panel",true,false,true,"vscode-(dark|light)"\]'
logged "what it says reaches the extension" 'panel echo welcome to panel bytes 9,8'
run "wait:3;$PAGE;rightclick:150,600,Extensions>Show Fixture: Side View;wait:1.5;extension:state;rightclick:700,300,Extensions>More Commands>Fixture: Show a Diff;wait:1.5;extension:state;rightclick:700,300,Extensions>Fixture: Close the Diff;wait:1;output:Fixture;extension:state"
logged "it is there again after a restart, with what it saved" 'page\[Fixture, Renamed\] \[2,'
logged "a side view opens where it was asked for" 'panes .*"explorer=Explorer".*"extensionView\*=Side View"'
logged "a diff opens" 'panes .*"extensionDiff\*=a.txt \(proposed\)"'
logged "and its extension can close it" 'diff closed=true left=false'
COUNT=$((COUNT + 1))
if grep 'Utopia: panes' "$LOG" | tail -1 | grep -q extensionDiff; then echo "  FAIL  and it is gone"; FAILED=$((FAILED + 1)); else echo "  ok    and it is gone"; fi
run "wait:3;extension:state;pane:output;rightclick:700,300,Extensions>Manage Extensions…;wait:1;extension:state"
logged "a page behind another tab keeps its name after a restart" 'panes .*"webview=Fixture, Renamed"'
logged "the menu leads to the Extensions pane" 'panes .*"extensions\*=Extensions"'
absent "nothing went wrong in a page" '\[webview\] '

echo
if [ $FAILED -eq 0 ]; then echo "All $COUNT checks passed"; else echo "$FAILED of $COUNT checks failed"; exit 1; fi
