#!/bin/bash
# Compares Base with Google Chrome on this Mac: launch time, memory and idle cost with the same
# pages open, and Speedometer when asked. `make bench` runs this; --help lists the options.
#
# Each browser is started on a new, empty profile inside one temporary folder, so the profiles you
# use are never read or changed, and a Base, Chrome or Arc you have open is left alone. Whatever
# way this script ends (finished, failed, Ctrl-C), it stops the browsers it started, and only
# those, stops its web server and removes the temporary folder. Nothing here needs sudo.

set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1

TOOL="build/bench/basebench"
SOURCES="scripts/bench/Sources"
WORK=""
TOOL_PID=""

# True when a process carries this run's temporary folder in its command line. Every browser the
# benchmark starts does, and so does every helper process of theirs; nothing else on the Mac can.
ours() {
    ps -ww -o command= -p "$1" 2>/dev/null | grep -qF -- "$WORK"
}

# Stops the browsers this run started, if any are still going: each main process written to the
# pids file and the helpers it started. A process number that now belongs to something else
# doesn't carry the folder, and is skipped.
stop_browsers() {
    [ -f "$WORK/pids" ] || return 0
    local pids=() pid child alive
    while read -r pid; do
        case "$pid" in '' | *[!0-9]*) continue ;; esac
        ours "$pid" || continue
        pids+=("$pid")
        for child in $(pgrep -P "$pid"); do pids+=("$child"); done
    done <"$WORK/pids"
    [ ${#pids[@]} -gt 0 ] || return 0
    for pid in "${pids[@]}"; do ours "$pid" && kill -TERM "$pid" 2>/dev/null; done
    for _ in $(seq 50); do
        alive=0
        for pid in "${pids[@]}"; do ours "$pid" && alive=1; done
        [ "$alive" -eq 0 ] && return 0
        sleep 0.1
    done
    for pid in "${pids[@]}"; do ours "$pid" && kill -KILL "$pid" 2>/dev/null; done
    return 0
}

cleanup() {
    local status=$?
    trap - EXIT INT TERM HUP
    # The tool first, so that it starts nothing more; its web server goes with it.
    if [ -n "$TOOL_PID" ] && kill -0 "$TOOL_PID" 2>/dev/null; then
        kill -TERM "$TOOL_PID" 2>/dev/null
        wait "$TOOL_PID" 2>/dev/null
    fi
    if [ -n "$WORK" ] && [ -d "$WORK" ]; then
        stop_browsers
        rm -rf "$WORK"
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# The tool is a few Swift files, built on first use and again when one of them changes.
if [ ! -x "$TOOL" ] || [ -n "$(find "$SOURCES" -name '*.swift' -newer "$TOOL")" ]; then
    echo "Building the benchmark tool…"
    mkdir -p "$(dirname "$TOOL")"
    if ! xcrun swiftc -O -swift-version 5 -o "$TOOL" "$SOURCES"/*.swift; then
        echo "The benchmark tool didn't build (see above). It needs Xcode's command-line tools: xcode-select --install" >&2
        exit 1
    fi
fi

case " $* " in
*" --help "* | *" -h "*)
    "$TOOL" --help
    exit 0
    ;;
esac

# Say so when the Release build isn't of the code checked out: the figures would be for older code.
RELEASE="build/Build/Products/Release/Base.app"
# Not when another Base was pointed at with --base-app: that one is what gets measured.
if [ -d "$RELEASE" ] && command -v git >/dev/null && [[ " $* " != *" --base-app "* ]]; then
    built="$(defaults read "$ROOT/$RELEASE/Contents/Info" CFBundleVersion 2>/dev/null)"
    current="$(git rev-list --count HEAD 2>/dev/null)"
    if [ -n "$built" ] && [ -n "$current" ] && [ "$built" != "$current" ]; then
        echo "Note: the Release build is build $built and the checkout is at $current. 'make release' builds the current code."
    fi
fi

# The physical path (no symlinks in it), so it reads the same wherever a process reports it.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/base-bench.XXXXXX")" || exit 1
WORK="$(cd "$WORK" && pwd -P)"

# In the background, so that a signal reaches the cleanup above at once and not when the tool ends.
"$TOOL" --work "$WORK" --pid-file "$WORK/pids" --pages "$ROOT/scripts/bench/pages" "$@" &
TOOL_PID=$!
wait "$TOOL_PID"
exit $?
