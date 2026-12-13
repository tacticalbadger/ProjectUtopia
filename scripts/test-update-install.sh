#!/bin/sh
# Checks Resources/update/install.sh, the script that puts a new version of
# the app in place once Utopia has quit. It works on made-up app folders in a
# temporary directory and never touches a real app.
#
#   scripts/test-update-install.sh
set -u

cd "$(dirname "$0")/.."
SCRIPT="$PWD/Resources/update/install.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/utopia-install-test.XXXXXX")
FAILED=0
COUNT=0

cleanup() {
    chmod -R u+rwx "$WORK" 2>/dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

# A stand-in for `open` that records what it was asked to open.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/open" <<EOF
#!/bin/sh
echo "\$@" >> "$WORK/opened"
EOF
chmod +x "$WORK/bin/open"

check() {
    # check "what should be true" command...
    what=$1
    shift
    COUNT=$((COUNT + 1))
    if "$@" >/dev/null 2>&1; then
        echo "  ok    $what"
    else
        echo "  FAIL  $what"
        FAILED=$((FAILED + 1))
    fi
}

make_app() {
    # make_app <folder> <version>
    mkdir -p "$1/Contents/MacOS" "$1/Contents/Resources"
    echo "program $2" > "$1/Contents/MacOS/Utopia"
    chmod +x "$1/Contents/MacOS/Utopia"
    echo "version $2" > "$1/Contents/Info.plist"
    ln -s ../MacOS/Utopia "$1/Contents/Resources/link"
}

version_of() {
    sed -n 's/^version //p' "$1/Contents/Info.plist" 2>/dev/null
}

# Each case gets its own folders: $CASE/apps/Utopia.app is the installed
# copy (version 1) and $CASE/staged/Utopia.app the new one (version 2).
begin() {
    echo "$1"
    CASE="$WORK/case-$COUNT"
    mkdir -p "$CASE/apps" "$CASE/staged"
    make_app "$CASE/apps/Utopia.app" 1
    make_app "$CASE/staged/Utopia.app" 2
    cp -R "$CASE/staged/Utopia.app" "$CASE/expected.app"
    rm -f "$WORK/opened"
    INSTALLED="$CASE/apps/Utopia.app"
    STAGED="$CASE/staged/Utopia.app"
    RESULT="$CASE/result"
}

# A process id that is certainly not running any more.
gone_pid() {
    sh -c 'exit 0' &
    wait $!
    echo $!
}

install() {
    # install <pid> <relaunch> [seconds to wait]
    PATH="$WORK/bin:/usr/bin:/bin" /bin/sh "$SCRIPT" "$1" "$STAGED" "$INSTALLED" "$2" "$RESULT" ${3:-}
}

leftovers() {
    # Anything in the apps folder besides the app itself.
    ls -A "$CASE/apps" | grep -v '^Utopia\.app$'
}

begin "The new version replaces the installed one"
install "$(gone_pid)" no
check "the installed app is now version 2" test "$(version_of "$INSTALLED")" = 2
check "it is an exact copy of the new version" diff -r "$CASE/expected.app" "$INSTALLED"
check "a link inside it is still a link" test -L "$INSTALLED/Contents/Resources/link"
check "the result says ok" grep -qx "ok" "$RESULT"
check "the downloaded copy is cleared away" test ! -e "$STAGED"
check "nothing else is left beside the app" test -z "$(leftovers)"
check "the app is not reopened when that was not asked for" test ! -e "$WORK/opened"

begin "The app is reopened when asked"
install "$(gone_pid)" yes
check "the installed app is now version 2" test "$(version_of "$INSTALLED")" = 2
check "open was given the installed app" grep -qxF "$INSTALLED" "$WORK/opened"

begin "It waits for Utopia to quit before touching the app"
sleep 2 &
RUNNING=$!
install "$RUNNING" no &
INSTALLER=$!
sleep 0.8
check "the app is untouched while Utopia is still running" test "$(version_of "$INSTALLED")" = 1
wait "$INSTALLER"
check "the app is replaced once Utopia has gone" test "$(version_of "$INSTALLED")" = 2
check "the result says ok" grep -qx "ok" "$RESULT"

begin "The old version stays in place while the new one is copied in"
# A slow stand-in for ditto shows what is on disk part-way through.
mkdir -p "$CASE/slow"
cat > "$CASE/slow/ditto" <<'EOF'
#!/bin/sh
sleep 1.5
exec /usr/bin/ditto "$@"
EOF
chmod +x "$CASE/slow/ditto"
PATH="$CASE/slow:$WORK/bin:/usr/bin:/bin" /bin/sh "$SCRIPT" "$(gone_pid)" "$STAGED" "$INSTALLED" no "$RESULT" &
INSTALLER=$!
sleep 0.7
check "the installed app is still there, at version 1, during the copy" test "$(version_of "$INSTALLED")" = 1
wait "$INSTALLER"
check "the app is version 2 once the copy is done" test "$(version_of "$INSTALLED")" = 2
check "nothing else is left beside the app" test -z "$(leftovers)"

begin "It gives up when Utopia never quits"
sleep 30 &
RUNNING=$!
install "$RUNNING" yes 1
kill "$RUNNING" 2>/dev/null
wait "$RUNNING" 2>/dev/null
check "the installed app is still version 1" test "$(version_of "$INSTALLED")" = 1
check "the result says why" grep -q "^failed: .*quit" "$RESULT"
check "the new version is kept for another try" test "$(version_of "$STAGED")" = 2
check "the running app is not opened a second time" test ! -e "$WORK/opened"

begin "A missing download changes nothing"
rm -rf "$STAGED"
install "$(gone_pid)" yes
check "the installed app is still version 1" test "$(version_of "$INSTALLED")" = 1
check "the result says it failed" grep -q "^failed: " "$RESULT"
check "the old version is reopened" grep -qxF "$INSTALLED" "$WORK/opened"

begin "A copy that fails part-way puts the old version back"
echo "secret" > "$STAGED/Contents/Resources/unreadable"
chmod 000 "$STAGED/Contents/Resources/unreadable"
install "$(gone_pid)" yes
check "the installed app is still version 1" test "$(version_of "$INSTALLED")" = 1
check "the old version is complete" test -x "$INSTALLED/Contents/MacOS/Utopia"
check "the result says it failed" grep -q "^failed: " "$RESULT"
check "nothing else is left beside the app" test -z "$(leftovers)"
check "the new version is kept for another try" test -d "$STAGED"
check "the old version is reopened" grep -qxF "$INSTALLED" "$WORK/opened"

begin "A folder that cannot be written to changes nothing"
chmod 555 "$CASE/apps"
install "$(gone_pid)" yes
chmod 755 "$CASE/apps"
check "the installed app is still version 1" test "$(version_of "$INSTALLED")" = 1
check "the result says it failed" grep -q "^failed: " "$RESULT"
check "the new version is kept for another try" test "$(version_of "$STAGED")" = 2
check "the old version is reopened" grep -qxF "$INSTALLED" "$WORK/opened"

echo
if [ "$FAILED" -gt 0 ]; then
    echo "$FAILED of $COUNT checks failed"
    exit 1
fi
echo "all $COUNT checks passed"
