#!/bin/sh
# Puts a new version of Utopia in place once the running copy has quit.
# Utopia starts this just before it exits, from a copy outside the app, with
# a PATH of the system's own folders.
#
#   install.sh <pid> <new app> <installed app> <reopen: yes|no> <result file> [seconds to wait]
#
# The result file ends up holding "ok", or "failed: " and the reason. When
# anything goes wrong the installed app is left exactly as it was, and the
# new one is kept for another try.
set -u

PID=$1
NEW=$2
INSTALLED=$3
REOPEN=$4
RESULT=$5
WAIT=${6:-120}

reopen() {
    if [ "$REOPEN" = yes ]; then
        open "$INSTALLED"
    fi
}

fail() {
    echo "failed: $1" > "$RESULT"
    reopen
    exit 1
}

# The app must be gone before its files are moved from under it.
TRIES=$((WAIT * 5))
while kill -0 "$PID" 2>/dev/null; do
    if [ "$TRIES" -le 0 ]; then
        # It is still running, so there is nothing to reopen.
        echo "failed: Utopia did not quit, so the update was not installed" > "$RESULT"
        exit 1
    fi
    TRIES=$((TRIES - 1))
    sleep 0.2
done

[ -d "$NEW/Contents/MacOS" ] || fail "the downloaded update was no longer there"

# The new version is copied in beside the old one first, under another name.
# Swapping them is then two quick renames, so there is next to no time when
# the app is missing, even if this script is stopped part-way.
FOLDER=$(dirname "$INSTALLED")
INCOMING="$FOLDER/.Utopia-incoming-$$"
OLD="$FOLDER/.Utopia-previous-$$"

if ! ditto "$NEW" "$INCOMING" 2>/dev/null; then
    rm -rf "$INCOMING"
    fail "the new version could not be copied into $FOLDER"
fi

if ! mv "$INSTALLED" "$OLD" 2>/dev/null; then
    rm -rf "$INCOMING"
    fail "Utopia is not allowed to change $FOLDER"
fi

if ! mv "$INCOMING" "$INSTALLED" 2>/dev/null; then
    mv "$OLD" "$INSTALLED"
    rm -rf "$INCOMING"
    fail "the new version could not be put in place in $FOLDER"
fi

rm -rf "$OLD" "$NEW"
echo "ok" > "$RESULT"
reopen
