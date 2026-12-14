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
#
# With UTOPIA_ALLIANCE_KEEP set to a folder, everything the run leaves (the
# dumps, the copies' settings and logs, the pictures of the panes) is copied
# there at the end, to be looked at.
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
    scripts/build.sh >/dev/null 2>&1 || { echo "error: the build failed (run scripts/build.sh to see why)" >&2; exit 2; }
fi
[ -x "$APP" ] || { echo "error: there is no build at $APP" >&2; exit 2; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/utopia-alliance-test.XXXXXX")
# Utopia knows a folder by its real path, so the checks name it that way too.
WORK=$(cd "$WORK" && pwd -P)
FAILED=0
COUNT=0
PIDS=""

cleanup() {
    for pid in $PIDS; do kill "$pid" 2>/dev/null; done
    if [ -n "${UTOPIA_ALLIANCE_KEEP:-}" ]; then
        mkdir -p "$UTOPIA_ALLIANCE_KEEP" && cp -R "$WORK"/. "$UTOPIA_ALLIANCE_KEEP"/ 2>/dev/null
    fi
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

# count <file> <key path>: how many entries a list in a dump has
count() {
    n=$(plutil -extract "$2" raw "$1" 2>/dev/null) || n=0
    echo "$n"
}

# holds <file> <key path> <text>: the value contains the text
holds() {
    value "$1" "$2" | grep -qF -- "$3"
}

# hosts <file> <folder>: the worker has that folder among its counterparts
hosts() {
    n=$(count "$1" hosted)
    i=0
    while [ "$i" -lt "$n" ]; do
        is "$1" "hosted.$i" "$2" && return 0
        i=$((i + 1))
    done
    return 1
}

# until_hosts <file> <folder> [seconds]
until_hosts() {
    tries=$(( ${3:-10} * 4 ))
    while [ "$tries" -gt 0 ]; do
        hosts "$1" "$2" && return 0
        sleep 0.25
        tries=$((tries - 1))
    done
    return 1
}

# until_code <file> [seconds]: waits for a copy to have a code on show
until_code() {
    tries=$(( ${2:-10} * 4 ))
    while [ "$tries" -gt 0 ]; do
        six_digits "$1" code && return 0
        sleep 0.25
        tries=$((tries - 1))
    done
    return 1
}

# until_absent <file> <key path> [seconds]
until_absent() {
    tries=$(( ${3:-10} * 4 ))
    while [ "$tries" -gt 0 ]; do
        absent "$1" "$2" && return 0
        sleep 0.25
        tries=$((tries - 1))
    done
    return 1
}

# until_holds <file> <key path> <text> [seconds]: waits for the value to contain the text
until_holds() {
    tries=$(( ${4:-10} * 4 ))
    while [ "$tries" -gt 0 ]; do
        holds "$1" "$2" "$3" && return 0
        sleep 0.25
        tries=$((tries - 1))
    done
    return 1
}

# occurrences <file> <key path> <text>: how often the value contains the text.
# (Not "times": that name is a builtin of the shell, which wins.)
occurrences() {
    value "$1" "$2" | grep -oF -- "$3" | wc -l | tr -d ' '
}

# until_is <file> <key path> <wanted> [seconds]: waits for a copy that keeps
# its dump up to date (`alliance:live`) to get there.
until_is() {
    tries=$(( ${4:-10} * 4 ))
    while [ "$tries" -gt 0 ]; do
        is "$1" "$2" "$3" && return 0
        sleep 0.25
        tries=$((tries - 1))
    done
    return 1
}

# line_after <file> <key path> <text>: the line after the one with the text
line_after() {
    value "$1" "$2" | tr -d '\r' | grep -A1 -F -- "$3" | tail -1
}

# appears <file> [seconds]: waits for a copy to have written a file.
appears() {
    tries=$(( ${2:-20} * 4 ))
    while [ "$tries" -gt 0 ]; do
        [ -s "$1" ] && return 0
        sleep 0.25
        tries=$((tries - 1))
    done
    return 1
}

# releases <owner/name> <release>...: what GitHub would list for a repository,
# read by the copies in place of GitHub. A release is a tag, or draft:<tag>
# for a draft that holds one file, or empty:<tag> for a draft that holds none.
releases() {
    file="$WORK/releases/$(echo "$1" | sed 's#/#__#').json"
    shift
    mkdir -p "$WORK/releases"
    list=""
    for release in "$@"; do
        case "$release" in
            draft:*) entry="{\"tag_name\": \"${release#draft:}\", \"draft\": true, \"prerelease\": false, \"assets\": [{\"name\": \"app.zip\"}]}" ;;
            empty:*) entry="{\"tag_name\": \"${release#empty:}\", \"draft\": true, \"prerelease\": false, \"assets\": []}" ;;
            *) entry="{\"tag_name\": \"$release\", \"draft\": false, \"prerelease\": false, \"assets\": [{\"name\": \"app.zip\"}]}" ;;
        esac
        list="$list${list:+, }$entry"
    done
    echo "[$list]" > "$file.new" && mv "$file.new" "$file"
}

# tell <name> <step>: has a copy that obeys (`alliance:obey`) do one more step.
tell() {
    echo "$2" >> "$WORK/$1.do"
}

# obeying <name> <dump> [folder]: starts a copy that keeps its dump up to date
# and does what `tell` says.
obeying() {
    : > "$WORK/$1.do"
    rm -f "$2"
    start "$1" "alliance:live $2;alliance:obey $WORK/$1.do" "${3:-}"
}

# noticed <file> <text>: how many of the prime's notices hold the text
noticed() {
    plutil -extract notices json -o - "$1" 2>/dev/null | tr '[' '\n' | tr ',' '\n' | grep -cF -- "$2"
}

# term <file> <folder> <key>: a value of the worker's terminal in that folder
term() {
    n=$(count "$1" terminals)
    i=0
    while [ "$i" -lt "$n" ]; do
        if is "$1" "terminals.$i.path" "$2"; then
            value "$1" "terminals.$i.$3"
            return
        fi
        i=$((i + 1))
    done
}

# until_term <file> <folder> <key> <wanted> [seconds]
until_term() {
    tries=$(( ${5:-10} * 4 ))
    while [ "$tries" -gt 0 ]; do
        [ "$(term "$1" "$2" "$3")" = "$4" ] && return 0
        sleep 0.25
        tries=$((tries - 1))
    done
    return 1
}

# stop <pid>: ends a copy that was left running on purpose.
stop() {
    kill "$1" 2>/dev/null
    wait "$1" 2>/dev/null
}

# A copy's own folder, with a small window so the copies do not cover the
# screen, and with a stand-in for Claude Code as its Claude command.
home() {
    # home <name> [left edge]
    mkdir -p "$WORK/$1"
    if [ ! -f "$WORK/$1/state.json" ]; then
        printf '{"windowFrame": "{{%s, 60}, {900, 620}}", "settings": {"claudeCommand": "%s"}}\n' \
            "${2:-40}" "$WORK/bin/stand-in" > "$WORK/$1/state.json"
    fi
}

# The stand-in says what it was started with, then repeats what it is sent.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/stand-in" <<'EOF2'
#!/bin/sh
echo "ARGS: $*"
exec cat
EOF2
chmod +x "$WORK/bin/stand-in"

# start <name> <steps> [folder]: runs a copy in the background with that
# folder for its settings. A folder named third is opened as a workspace.
start() {
    home "$1"
    if [ -n "${3:-}" ]; then
        UTOPIA_SUPPORT_DIR="$WORK/$1" UTOPIA_ALLIANCE_PORT=$PORT UTOPIA_ALLIANCE_RELEASES="$WORK/releases" \
            UTOPIA_ALLIANCE_QUIET="${QUIET:-0}" UTOPIA_RUN="$2" "$APP" "$3" >>"$WORK/$1.log" 2>&1 &
    else
        UTOPIA_SUPPORT_DIR="$WORK/$1" UTOPIA_ALLIANCE_PORT=$PORT UTOPIA_ALLIANCE_RELEASES="$WORK/releases" \
            UTOPIA_ALLIANCE_QUIET="${QUIET:-0}" UTOPIA_RUN="$2" "$APP" >>"$WORK/$1.log" 2>&1 &
    fi
    LAST=$!
    PIDS="$PIDS $LAST"
}

# repository <folder> <owner/name>: a git repository whose origin is on GitHub.
repository() {
    mkdir -p "$1"
    git -C "$1" init -q
    git -C "$1" remote add origin "https://github.com/$2.git"
    echo "$2" > "$1/README.md"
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
    repository "$WORK/port" example/port
    repository "$WORK/lead" example/lead
    D="$WORK/forming"
    mkdir -p "$D"
    start worker "alliance:accept on;wait:6;alliance:dump $D/W1;pane:alliance;alliance:dump $D/WP;capture:$D/W.png;alliance:allow;wait:4;alliance:dump $D/W2;wait:14;alliance:dump $D/W3;quit" "$WORK/port"
    worker=$LAST
    start prime "wait:3;alliance:add 127.0.0.1;wait:2;alliance:dump $D/P1;pane:alliance;alliance:dump $D/PP;capture:$D/P.png;wait:8;alliance:dump $D/P2;quit" "$WORK/lead"
    prime=$LAST
    finish "$prime" 40
    finish "$worker" 50
    check "the worker shows six digits" six_digits "$D/W1" code
    check "the prime shows the same six digits" same_code "$D/W1" "$D/P1"
    check "the prime is a prime and the worker a worker" test "$(value "$D/P2" role)$(value "$D/W2" role)" = primeworker
    check "the prime is connected to its worker" is "$D/P2" workers.0.connected true
    check "the prime knows the worker's system" is "$D/P2" workers.0.system macOS
    check "the prime keeps the number on show beside its new worker, to be checked" is "$D/P2" formed.code "$(value "$D/W1" code)"
    check "the worker is connected to its prime" is "$D/W2" prime.connected true
    check "no code stays on show once allied" absent "$D/W2" code
    check "the worker notices that the prime has quit" is "$D/W3" prime.connected false
    check "the worker goes on listening" is "$D/W3" listening true
    check "the worker shows its Alliance pane, with the code still on show" test "$(value "$D/WP" showing)$(value "$D/WP" code)" = "alliance$(value "$D/W1" code)"
    check "the prime shows its Alliance pane, with the code still on show" test "$(value "$D/PP" showing)$(value "$D/PP" code)" = "alliance$(value "$D/W1" code)"
    check "a picture was taken of each" test -s "$D/W.png" -a -s "$D/P.png"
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

# The prime asks its worker for everything a prime may ask.
hosting() {
    echo "What a worker does for its prime"
    D="$WORK/hosting"
    mkdir -p "$D"
    PORTDIR="$WORK/port"
    start worker "alliance:live $D/W;wait:120;quit"
    worker=$LAST
    sleep 2
    start prime "wait:3;alliance:ask workspaces {};wait:1;alliance:ask repository {\"path\":\"$PORTDIR\"};wait:1;alliance:ask terminal/start {\"path\":\"$PORTDIR\",\"cols\":80,\"rows\":24};wait:1;alliance:ask counterpart/set {\"path\":\"$PORTDIR\"};wait:1;alliance:ask terminal/start {\"path\":\"$PORTDIR\",\"instruction\":\"it's \$HOME\\nnow\",\"cols\":80,\"rows\":24};wait:3;alliance:ask terminal/start {\"path\":\"$PORTDIR\",\"cols\":80,\"rows\":24};wait:1;alliance:ask terminal/start {\"path\":\"/nowhere\",\"cols\":80,\"rows\":24};wait:1;alliance:ask counterpart/set {\"path\":\"/nowhere\"};wait:1;alliance:ask shell {\"command\":\"id\"};wait:1;alliance:dump $D/P1;quit"
    prime=$LAST
    finish "$prime" 60
    check "the worker lists its workspace" is "$D/P1" replies.0.result.workspaces.0.path "$PORTDIR"
    check "and names its repository" is "$D/P1" replies.1.result.repository example/port
    check "Claude Code is not started in a folder that is not a counterpart" test -n "$(value "$D/P1" replies.2.error)"
    check "a workspace is made a counterpart" test "$(value "$D/P1" replies.3.error)$(value "$D/W" hosted.0)" = "$PORTDIR"
    TERMINAL=$(value "$D/P1" replies.4.result.terminal)
    check "Claude Code is started in a counterpart" test -n "$TERMINAL"
    check "not twice in the same counterpart" test -n "$(value "$D/P1" replies.5.error)"
    check "not in a folder the worker does not list" test -n "$(value "$D/P1" replies.6.error)"
    check "a folder the worker does not list is not made a counterpart" test -n "$(value "$D/P1" replies.7.error)"
    check "a request that is not on the list is not answered" holds "$D/P1" replies.8.error "not something"
    check "the worker runs one program for its prime" test "$(count "$D/W" terminals)" = 1
    check "the instruction reached it unchanged, quote and dollar" holds "$D/W" terminals.0.text "ARGS: it's \$HOME"
    check "and its second line too" test "$(line_after "$D/W" terminals.0.text "ARGS: it's")" = now
    check "started with an instruction, it is a run" is "$D/W" terminals.0.isRun true
    check "it goes on when the prime has quit" until_is "$D/W" prime.connected false
    check "and is still running" is "$D/W" terminals.0.running true

    start prime "wait:3;alliance:ask terminal/list {};wait:1;alliance:dump $D/P2;alliance:ask terminal/end {\"terminal\":\"$TERMINAL\"};wait:2;alliance:ask counterpart/clear {\"path\":\"$PORTDIR\"};wait:1;alliance:dump $D/P3;quit"
    prime=$LAST
    finish "$prime" 40
    check "a prime that comes back finds it" test "$(count "$D/P2" replies.0.result.terminals)$(value "$D/P2" replies.0.result.terminals.0.running)" = 1true
    check "nothing was started a second time" test "$(occurrences "$D/W" terminals.0.text ARGS:)" = 1
    check "the prime can end it" until_is "$D/W" terminals.0.running false
    check "and take the counterpart back" test "$(count "$D/W" hosted)" = 0
    stop "$worker"
}

# The owner's side of the same: a counterpart chosen on the prime, and the
# pane "Claude on <worker>".
counterparts() {
    echo "A counterpart, and Claude on the worker in a pane"
    D="$WORK/counterparts"
    mkdir -p "$D"
    PORTDIR="$WORK/port"
    start worker "alliance:live $D/W;wait:120;quit"
    worker=$LAST
    sleep 2
    start prime "wait:3;pane:remoteClaude;wait:1;alliance:ask terminal/list {};wait:1;alliance:dump $D/P0;alliance:counterpart $PORTDIR;wait:2;alliance:dump $D/P1;alliance:ask terminal/list {};wait:1;alliance:dump $D/P2;alliance:open;wait:3;alliance:type hello;wait:2;alliance:text $D/F;capture:$D/pane.png;alliance:dump $D/P3;quit"
    prime=$LAST
    finish "$prime" 60
    check "the pane is there before there is a counterpart, and says so" test "$(value "$D/P0" showing)$(value "$D/P0" pane.state)" = remoteClaudenoCounterpart
    check "showing it starts nothing on the worker" test "$(count "$D/P0" replies.0.result.terminals)" = 0
    check "the prime keeps the counterpart, with its repository" is "$D/P1" counterparts.0.repository example/port
    check "the counterpart is for the prime's workspace" is "$D/P1" counterparts.0.workspace "$WORK/lead"
    check "a new counterpart does nothing by itself" is "$D/P1" counterparts.0.byItself false
    check "the worker keeps it too" is "$D/W" hosted.0 "$PORTDIR"
    check "choosing a counterpart starts nothing either: the pane offers a button" test "$(value "$D/P2" pane.state)$(count "$D/P2" replies.1.result.terminals)" = idle0
    check "the pane shows what Claude on the worker prints" grep -qF "ARGS:" "$D/F"
    check "and what is typed into it reaches the worker" grep -qF hello "$D/F"
    check "started by hand, it is not a run" is "$D/W" terminals.0.isRun false
    check "the pane says which terminal it shows" is "$D/P3" pane.state attached

    start prime "wait:4;alliance:dump $D/P4;alliance:text $D/G;alliance:end;wait:2;alliance:dump $D/P5;quit"
    prime=$LAST
    finish "$prime" 40
    check "a prime started again shows the terminal in the pane it had" is "$D/P4" pane.state attached
    check "with the recent text, once" test "$(grep -oF hello "$D/G" | wc -l | tr -d ' ')" = 1
    check "and no second terminal on the worker" test "$(count "$D/W" terminals)" = 1
    check "End Claude on the Worker ends it" until_is "$D/W" terminals.0.running false
    check "the pane then offers to start it again" is "$D/P5" pane.state ended
    stop "$worker"
}

# Where the port stands, read from the two repositories' releases.
standing() {
    echo "Where a port stands"
    D="$WORK/standing"
    mkdir -p "$D"
    PORTDIR="$WORK/port"
    releases example/lead v0.6.0
    releases example/port v0.6.0
    start worker "alliance:live $D/W;wait:120;quit"
    worker=$LAST
    sleep 2
    start prime "wait:3;alliance:counterpart $PORTDIR;wait:2;alliance:check;wait:2;alliance:dump $D/S1;wait:3;alliance:check;wait:2;alliance:dump $D/S2;capture:$D/bar.png;wait:3;alliance:check;wait:2;alliance:dump $D/S3;wait:3;alliance:check;wait:2;alliance:dump $D/S4;wait:3;alliance:check;wait:2;alliance:dump $D/S5;quit"
    prime=$LAST
    appears "$D/S1" && releases example/lead v0.6.1 v0.6.0
    appears "$D/S2" && releases example/port draft:v0.6.1 v0.6.0
    appears "$D/S3" && rm -f "$WORK/releases/example__port.json"
    appears "$D/S4" && echo "this is not a list of releases" > "$WORK/releases/example__port.json"
    finish "$prime" 60
    stop "$worker"
    check "level when both have the same version" is "$D/S1" counterparts.0.standing level
    check "in the words for the status bar" is "$D/S1" counterparts.0.standingText "Mac 0.6.0: level"
    check "behind when the lead has a newer release" is "$D/S2" counterparts.0.standing behind
    check "in words that name both versions" is "$D/S2" counterparts.0.standingText "Mac 0.6.0, Mac 0.6.1: behind"
    check "a draft with the lead's version is waiting" is "$D/S3" counterparts.0.standing draftWaiting
    check "unknown when the port's releases cannot be read" is "$D/S4" counterparts.0.standing unknown
    check "and when what comes back is not a list of releases" is "$D/S5" counterparts.0.standing unknown
    check "nothing was started on the worker meanwhile" test "$(count "$D/W" terminals)" = 0
}

# Runs: started by themselves and by hand, one at a time on a worker, each
# ending at a draft or stopping.
runs() {
    echo "Runs"
    D="$WORK/runs"
    mkdir -p "$D"
    PORTDIR="$WORK/port"
    P="$D/P"
    W="$D/W"
    repository "$WORK/port2" example/port2 2>/dev/null
    repository "$WORK/lead2" example/lead2 2>/dev/null
    releases example/lead v0.6.1 v0.6.0
    releases example/port v0.6.0
    releases example/lead2 v1.1.0 v1.0.0
    releases example/port2 v1.0.0
    obeying worker "$W"
    worker=$LAST
    sleep 2
    obeying prime "$P"
    prime=$LAST
    if ! until_is "$P" workers.0.connected true 20; then
        check "the two copies connect" false
        stop "$prime"
        stop "$worker"
        return
    fi
    tell prime "alliance:counterpart $PORTDIR"
    check "a port that is behind" until_is "$P" counterparts.0.standing behind 15
    sleep 2
    check "is left alone while its switch is off" test "$(count "$W" terminals)" = 0

    tell prime "alliance:byitself on"
    tell prime "alliance:check"
    check "with the switch on, a run starts by itself" until_is "$P" counterparts.0.standing working 15
    check "it is told what to do, with the lead and the version filled in" until_holds "$W" terminals.0.text "ARGS: example/lead has published version 0.6.1. Bring this app level"
    check "it is a run" is "$W" terminals.0.isRun true
    check "the prime keeps a record of it" test "$(count "$P" runs)$(value "$P" runs.0.version)" = 10.6.1
    check "and says that it started" test "$(noticed "$P" "a port to 0.6.1 has started on")" = 1
    tell prime "alliance:check"
    sleep 3
    check "looking again starts nothing more" test "$(count "$W" terminals)$(count "$P" runs)" = 11
    tell prime "alliance:counterpart $PORTDIR"
    sleep 3
    check "choosing the same counterpart again keeps its switch and its run" test "$(value "$P" counterparts.0.byItself)$(count "$P" runs)$(value "$P" counterparts.0.standing)" = true1working

    tell prime "alliance:end"
    until_is "$W" terminals.0.running false 10
    tell prime "alliance:check"
    check "a run that ends without a draft has stopped" until_is "$P" counterparts.0.standing stopped 10
    check "and the owner is told so" test "$(noticed "$P" "stopped without a draft")" = 1
    tell prime "alliance:check"
    sleep 3
    check "nothing starts again by itself" test "$(count "$W" terminals)$(value "$W" terminals.0.running)" = 1false
    tell prime "alliance:start"
    check "Run Again starts it" until_is "$P" counterparts.0.standing working 15
    check "still one record for that version" test "$(count "$P" runs)" = 1

    tell prime "alliance:end"
    until_is "$W" terminals.0.running false 10
    tell prime "alliance:byitself off"
    releases example/lead v0.6.2 v0.6.1 v0.6.0
    tell prime "alliance:check"
    check "the lead moves on, and the port is behind again" until_is "$P" counterparts.0.standingText "Mac 0.6.0, Mac 0.6.2: behind" 10
    sleep 3
    check "with the switch off nothing starts" is "$W" terminals.0.running false
    tell prime "alliance:start"
    check "Start a Port Now starts it" until_is "$P" counterparts.0.standing working 15
    check "for the new version" until_holds "$W" terminals.0.text "version 0.6.2."

    tell prime "alliance:end"
    until_is "$W" terminals.0.running false 10
    releases example/lead v0.6.3 v0.6.2 v0.6.1 v0.6.0
    tell prime "alliance:byitself on"
    tell prime "alliance:open"
    until_is "$W" terminals.0.isRun false 10
    tell prime "alliance:check"
    check "behind once more" until_is "$P" counterparts.0.standingText "Mac 0.6.0, Mac 0.6.3: behind" 10
    sleep 3
    check "a session the owner started keeps a run from starting" test "$(count "$W" terminals)$(value "$W" terminals.0.isRun)$(value "$W" terminals.0.running)" = 1falsetrue
    tell prime "alliance:end"
    until_is "$W" terminals.0.running false 10
    tell prime "alliance:check"
    check "when it has ended, the run starts" until_is "$P" counterparts.0.standing working 15
    check "for the version the lead has now" until_holds "$W" terminals.0.text "version 0.6.3."

    releases example/port v0.6.3 v0.6.0
    tell prime "alliance:check"
    check "level when the port is published" until_is "$P" counterparts.0.standing level 10
    check "runs for older versions are forgotten" test "$(count "$P" runs)$(value "$P" runs.0.version)" = 10.6.3
    releases example/lead v0.6.4 v0.6.3
    tell prime "alliance:check"
    check "the lead moves on while the last run's program still runs" until_is "$P" counterparts.0.standing working 20
    check "that program is ended and a new run started" test "$(count "$W" terminals)" = 1
    check "for the new version" until_holds "$W" terminals.0.text "version 0.6.4."

    tell worker "open:$WORK/port2"
    tell prime "open:$WORK/lead2"
    sleep 5
    tell prime "alliance:counterpart $WORK/port2"
    until_is "$P" counterparts.1.standing behind 15
    tell prime "alliance:byitself on"
    tell prime "alliance:check"
    sleep 4
    check "a second port on the same worker waits while the first is being worked on" test "$(value "$P" counterparts.1.standing)$(count "$W" terminals)" = behind1
    releases example/port draft:v0.6.4 v0.6.3
    tell prime "alliance:check"
    check "a draft with the lead's version is waiting" until_is "$P" counterparts.0.standing draftWaiting 10
    check "and the owner is told" test "$(noticed "$P" "0.6.4 for Mac is a draft on GitHub")" = 1
    tell prime "alliance:check"
    check "then the second port's run starts" until_is "$P" counterparts.1.standing working 15
    check "in its own counterpart" until_holds "$W" terminals.1.text "ARGS: example/lead2 has published version 1.1.0."
    tell prime quit
    tell worker quit
    finish "$prime" 15
    finish "$worker" 15

    # A run that falls silent. This worker reads every terminal as quiet for half an hour.
    releases example/lead2 v1.2.0 v1.1.0 v1.0.0
    QUIET=1800
    obeying worker "$W"
    worker=$LAST
    QUIET=0
    sleep 2
    obeying prime "$P"
    prime=$LAST
    check "a run for a new version starts" until_term "$W" "$WORK/port2" running true 30
    tell prime "alliance:check"
    check "silent for half an hour, it needs the owner" until_is "$P" counterparts.1.standing needsYou 15
    tell prime "alliance:check"
    sleep 3
    check "who is told once" test "$(noticed "$P" "has been quiet for 30 minutes")" = 1
    check "the first port's draft is still waiting" is "$P" counterparts.0.standing draftWaiting
    tell prime quit
    tell worker quit
    finish "$prime" 15
    finish "$worker" 15
}

# What the owner is told about what happened while the prime's Utopia was
# closed, and reading what a run said after it has ended.
announcing() {
    echo "What happened while the prime was closed"
    D="$WORK/announcing"
    mkdir -p "$D"
    PORTDIR="$WORK/port"
    P="$D/P"
    W="$D/W"
    releases example/lead v0.9.1 v0.9.0
    releases example/port v0.9.0
    obeying worker "$W"
    worker=$LAST
    sleep 2
    obeying prime "$P"
    prime=$LAST
    until_is "$P" workers.0.connected true 20
    # An earlier phase may have left another workspace in front.
    tell prime "switch:1"
    sleep 3
    tell prime "alliance:counterpart $PORTDIR"
    until_is "$P" counterparts.0.standing behind 15
    tell prime "alliance:byitself on"
    tell prime "alliance:check"
    check "a run starts, and the owner is told" until_is "$P" counterparts.0.standing working 20
    check "once" test "$(noticed "$P" "lead: a port to 0.9.1 has started")" = 1
    until_holds "$W" terminals.0.text "ARGS:" 10
    tell prime quit
    finish "$prime" 15

    obeying prime "$P"
    prime=$LAST
    check "the prime comes back and finds the run working" until_is "$P" counterparts.0.standing working 20
    sleep 2
    check "what the owner was told is not told again" test "$(noticed "$P" "lead: a port to 0.9.1 has started")" = 0
    tell prime quit
    finish "$prime" 15

    tell worker "alliance:stopall"
    until_term "$W" "$PORTDIR" running false 10
    obeying prime "$P"
    prime=$LAST
    check "a run that stopped while the prime was closed has stopped" until_is "$P" counterparts.0.standing stopped 20
    tell prime "switch:1"
    sleep 3
    check "and the owner is told when the prime is opened" test "$(noticed "$P" "lead: the port on")" = 1
    tell prime "pane:remoteClaude"
    check "the pane shows that it has ended" until_is "$P" pane.state ended 15
    tell prime "alliance:text $D/said"
    check "with what it said, to be read" appears "$D/said" 5
    check "which is the run's own text" grep -qF "ARGS: example/lead has published version 0.9.1." "$D/said"
    tell prime quit
    tell worker quit
    finish "$prime" 15
    finish "$worker" 15
}

# A worker that takes no more requests after three that did not finish.
lockout() {
    echo "Requests that do not finish"
    D="$WORK/lockout"
    mkdir -p "$D"
    obeying shy "$D/W"
    shy=$LAST
    obeying asker "$D/P"
    asker=$LAST
    until_is "$D/W" role none 20
    tell shy "alliance:accept on"
    until_is "$D/W" listening true 10
    for n in 1 2 3; do
        tell asker "alliance:add 127.0.0.1"
        until_code "$D/W" 10
        tell asker "alliance:refuse"
        until_absent "$D/W" code 10
    done
    check "after three requests that did not finish, the worker says it takes no more" until_holds "$D/W" problem "takes no more" 10
    tell asker "alliance:add 127.0.0.1"
    check "the next one is turned away" until_holds "$D/P" problem "That machine did not accept" 10
    check "and is not shown" absent "$D/W" code
    tell shy "alliance:accept off"
    tell shy "alliance:accept on"
    sleep 1
    tell asker "alliance:add 127.0.0.1"
    check "switched off and on, the worker takes requests again" until_code "$D/W" 10
    tell asker quit
    tell shy quit
    finish "$asker" 15
    finish "$shy" 15
}

# A worker leaves, and the same prime forms the alliance again.
leaving() {
    echo "Leaving, and forming again"
    D="$WORK/leaving"
    mkdir -p "$D"
    PORTDIR="$WORK/port"
    P="$D/P"
    W="$D/W"
    releases example/lead v0.9.1 v0.9.0
    releases example/port v0.9.1
    obeying worker "$W"
    worker=$LAST
    sleep 2
    obeying prime "$P"
    prime=$LAST
    until_is "$P" workers.0.connected true 20
    tell prime "switch:1"
    sleep 3
    tell prime "alliance:counterpart $PORTDIR"
    until_hosts "$W" "$PORTDIR" 10
    tell prime "pane:alliance"
    tell prime "pane:remoteClaude"
    sleep 4
    tell prime "alliance:savelayout"
    tell worker "alliance:leave"
    check "a worker that leaves forgets its prime" until_absent "$W" prime.name 10
    check "and its counterparts" test "$(count "$W" hosted)" = 0
    check "the prime sees the link go" until_is "$P" workers.0.connected false 10
    tell prime "alliance:add 127.0.0.1"
    check "asked again, the worker shows a request as it would for anybody" until_code "$W" 10
    tell worker "alliance:allow"
    check "allowed, the two are allied again" until_is "$P" workers.0.connected true 10
    check "the prime still has the one worker" test "$(count "$P" workers)" = 1
    check "and the worker has its counterpart back" until_hosts "$W" "$PORTDIR" 10
    tell prime quit
    tell worker quit
    finish "$prime" 15
    finish "$worker" 15
    plutil -extract defaultLayout json -o "$D/layout.json" "$WORK/prime/state.json" 2>/dev/null
    check "a layout saved for new workspaces keeps its ordinary panes" grep -q explorer "$D/layout.json"
    check "but not the Alliance panes, which an older Utopia could not read" sh -c "! grep -qE 'alliance|remoteClaude' '$D/layout.json'"
}

fresh() {
    echo "A copy that was never in an alliance"
    D="$WORK/fresh"
    mkdir -p "$D"
    start fresh "pane:alliance;wait:2;alliance:dump $D/F;quit"
    copy=$LAST
    sleep 3
    check "its port is closed" sh -c "! nc -z 127.0.0.1 $PORT"
    finish "$copy" 30
    check "it shows the Alliance pane though it has no workspace" is "$D/F" showing alliance
    check "showing the Alliance pane gives it no role" is "$D/F" role none
    check "it is not listening" is "$D/F" listening false
    check "it has made no key" test ! -e "$WORK/fresh/alliance-key.json"
}

# "forming" leaves what the phases after it need, so it always runs first.
forming
wanted again && again
wanted stranger && stranger
wanted unreachable && unreachable
wanted switch_off && switch_off
wanted fresh && fresh
wanted hosting && hosting
wanted counterparts && counterparts
wanted standing && standing
wanted runs && runs
wanted announcing && announcing
wanted lockout && lockout
wanted leaving && leaving

echo
if [ "$FAILED" -gt 0 ]; then
    echo "$FAILED of $COUNT checks failed"
    exit 1
fi
echo "all $COUNT checks passed"
