#!/bin/sh
# Checks the window's bars, the menus of the panes, and the pages and diffs that
# extensions show. A copy of Utopia is started with a settings folder of its own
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
cleanup() {
    [ -n "$PID" ] && kill "$PID" 2>/dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

# run STEPS: carries the steps out in a fresh copy, with what it logs in $LOG.
run() {
    UTOPIA_SUPPORT_DIR="$WORK/support" UTOPIA_RUN="$1;quit" "$APP" >"$LOG" 2>&1 &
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

echo "menus"
FIXTURE='Extensions ▸ \[Webview Fixture \| Open Fixture \| Show Fixture: Side View \| More Commands ▸ \[Fixture: Show a Diff\] \| Manage Extensions…\]'
run "frame:60,60,1400,900;wait:2;pane:settings;rightclick:60,100;rightclick:150,600;rightclick:700,200;rightclick:700,820;rightclick:1250,400;rightclick:640,45;file:a.txt;wait:1;rightclick:700,300;pane:output;wait:1;rightclick:700,820"
for place in "60,100 a file in the explorer" "150,600 the explorer's empty part" "700,200 the settings" "1250,400 the Claude pane" "640,45 the tab bar" "700,300 the editor" "700,820 the lower pane"; do
    point=${place%% *}
    logged "extensions are offered in ${place#* }" "menu at $point: .*$FIXTURE"
done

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
