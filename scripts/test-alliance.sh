#!/bin/sh
# Checks Alliance end to end without a second machine: copies of Utopia are
# started on this Mac, each with a folder of its own for its settings, one as
# the prime and one as a worker on 127.0.0.1, and driven by UTOPIA_RUN steps.
# What each copy ends up knowing is read from the files `alliance:dump` writes.
#
# It opens Utopia windows on screen while it runs, and takes a few minutes.
# It uses port 18867, never the real 8867, and never your own settings.
#
#   scripts/test-alliance.sh                 build build/Utopia.app, then check it
#   scripts/test-alliance.sh --no-build      check the build that is there
#   scripts/test-alliance.sh forming again   run only the phases named
set -u

cd "$(dirname "$0")/.."
APP="$PWD/build/Utopia.app/Contents/MacOS/Utopia"
PORT=18867
BUILD=yes
PHASES=""
for option in "$@"; do
    case "$option" in
        --no-build) BUILD=no ;;
        -*) echo "error: unknown option $option" >&2; exit 2 ;;
        *) PHASES="$PHASES $option" ;;
    esac
done

if [ "$BUILD" = yes ]; then
    scripts/build.sh >/dev/null || { echo "error: the build failed (run scripts/build.sh to see why)" >&2; exit 2; }
fi
[ -x "$APP" ] || { echo "error: there is no build at $APP" >&2; exit 2; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/utopia-alliance-test.XXXXXX")
FAILED=0
COUNT=0
PIDS=""

cleanup() {
    for pid in $PIDS; do kill "$pid" 2>/dev/null; done
    rm -rf "$WORK"
}
trap cleanup EXIT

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

# value <file> <key path>: one value from a dump, such as workers.0.connected
value() {
    plutil -extract "$2" raw "$1" 2>/dev/null
}

# is <file> <key path> <wanted>
is() {
    test "$(value "$1" "$2")" = "$3"
}

absent() {
    ! plutil -extract "$2" raw "$1" >/dev/null 2>&1 && test -s "$1"
}

starts() {
    case "$(value "$1" "$2")" in "$3"*) return 0 ;; *) return 1 ;; esac
}

ends() {
    case "$(value "$1" "$2")" in *"$3") return 0 ;; *) return 1 ;; esac
}

six_digits() {
    value "$1" "$2" | grep -qE '^[0-9]{6}$'
}

# same_code <file> <file>: both show a code, and it is the same one.
same_code() {
    six_digits "$1" code && is "$2" code "$(value "$1" code)"
}

# A copy's own folder, with a small window so the copies do not cover the screen.
home() {
    # home <name> [left edge]
    mkdir -p "$WORK/$1"
    if [ ! -f "$WORK/$1/state.json" ]; then
        printf '{"windowFrame": "{{%s, 60}, {900, 620}}"}\n' "${2:-40}" > "$WORK/$1/state.json"
    fi
}

# start <name> <steps>: runs a copy in the background on that folder.
start() {
    home "$1"
    UTOPIA_SUPPORT_DIR="$WORK/$1" UTOPIA_ALLIANCE_PORT=$PORT UTOPIA_RUN="$2" "$APP" >>"$WORK/$1.log" 2>&1 &
    LAST=$!
    PIDS="$PIDS $LAST"
}

# finish <pid> <seconds>: waits for a copy to quit by itself, and ends it if it has not.
finish() {
    waited=0
    while kill -0 "$1" 2>/dev/null && [ "$waited" -lt "$2" ]; do
        sleep 1
        waited=$((waited + 1))
    done
    if kill -0 "$1" 2>/dev/null; then
        kill "$1" 2>/dev/null
        echo "  (a copy did not quit by itself and was ended)"
    fi
    wait "$1" 2>/dev/null
}

wanted() {
    [ -z "$PHASES" ] && return 0
    case " $PHASES " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

# ---------------------------------------------------------------- the phases

# Leaves $WORK/worker and $WORK/prime allied to each other. Other phases build on it.
forming() {
    echo "Forming an alliance"
    home worker 40
    home prime 520
    D="$WORK/forming"
    mkdir -p "$D"
    start worker "alliance:accept on;wait:6;alliance:dump $D/W1;alliance:allow;wait:4;alliance:dump $D/W2;wait:14;alliance:dump $D/W3;quit"
    worker=$LAST
    start prime "wait:3;alliance:add 127.0.0.1;wait:2;alliance:dump $D/P1;wait:6;alliance:dump $D/P2;quit"
    prime=$LAST
    finish "$prime" 40
    finish "$worker" 50
    check "the worker shows six digits" six_digits "$D/W1" code
    check "the prime shows the same six digits" same_code "$D/W1" "$D/P1"
    check "the prime is a prime and the worker a worker" test "$(value "$D/P2" role)$(value "$D/W2" role)" = primeworker
    check "the prime is connected to its worker" is "$D/P2" workers.0.connected true
    check "the prime knows the worker's system" is "$D/P2" workers.0.system macOS
    check "the worker is connected to its prime" is "$D/W2" prime.connected true
    check "no code stays on show once allied" absent "$D/W2" code
    check "the worker notices that the prime has quit" is "$D/W3" prime.connected false
    check "the worker goes on listening" is "$D/W3" listening true
    check "each copy's key is kept in a file only its owner can read" test "$(stat -f %Lp "$WORK/worker/alliance-key.json")$(stat -f %Lp "$WORK/prime/alliance-key.json")" = 600600
}

again() {
    echo "The two copies started again"
    D="$WORK/again"
    mkdir -p "$D"
    start worker "wait:6;alliance:dump $D/W;wait:4;quit"
    worker=$LAST
    sleep 2
    start prime "wait:5;alliance:dump $D/P;quit"
    prime=$LAST
    finish "$prime" 30
    finish "$worker" 30
    check "the prime connects by itself" is "$D/P" workers.0.connected true
    check "no code is shown" absent "$D/P" code
    check "nobody had to allow anything" is "$D/W" prime.connected true
}

stranger() {
    echo "A stranger calls an allied worker"
    D="$WORK/stranger"
    mkdir -p "$D"
    start worker "wait:11;alliance:dump $D/W;quit"
    worker=$LAST
    sleep 2
    start stranger "wait:1;alliance:add 127.0.0.1;wait:4;alliance:dump $D/S;quit"
    other=$LAST
    finish "$other" 30
    finish "$worker" 30
    check "the stranger is told it was not accepted" starts "$D/S" problem "That machine did not accept"
    check "the stranger has no worker" absent "$D/S" workers.0.name
    check "the worker shows no request" absent "$D/W" code
}

unreachable() {
    echo "A worker that is not running"
    D="$WORK/unreachable"
    mkdir -p "$D"
    start prime "wait:5;alliance:dump $D/P;quit"
    prime=$LAST
    finish "$prime" 30
    check "the prime says its worker is not connected" is "$D/P" workers.0.connected false
    check "and that it is not reachable" ends "$D/P" problem "is not reachable."
}

switch_off() {
    echo "The switch"
    start switch "alliance:accept on;wait:4;alliance:accept off;wait:4;quit"
    copy=$LAST
    sleep 4
    check "the port is open while the switch is on" nc -z 127.0.0.1 "$PORT"
    sleep 4
    check "the port is closed once the switch is off" sh -c "! nc -z 127.0.0.1 $PORT"
    finish "$copy" 30
    check "a copy that only switched it on and off has no prime" absent "$WORK/switch/state.json" alliance.prime.key
}

# "forming" leaves what the phases after it need, so it always runs first.
forming
wanted again && again
wanted stranger && stranger
wanted unreachable && unreachable
wanted switch_off && switch_off

echo
if [ "$FAILED" -gt 0 ]; then
    echo "$FAILED of $COUNT checks failed"
    exit 1
fi
echo "all $COUNT checks passed"
