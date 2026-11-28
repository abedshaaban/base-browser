#!/bin/bash
# Downloads the Chromium Embedded Framework (CEF) into Vendor/cef and builds its C++ wrapper library.
# Base's Chromium engine is this framework. It is too big for git (about 400 MB unpacked), so it is
# fetched once per machine: a 140 MB download and about a minute of compiling. After that this
# script, which Xcode runs at the start of every build, returns straight away.
#
# The version is pinned below, together with the SHA-1 of its archive. A download that doesn't
# match is deleted and the build fails; nothing from it is unpacked or run.
#
# MOVING TO A NEWER CHROMIUM
# Base does not update its engine by itself. Chromium gets security fixes about once a week, and
# they only reach Base when the two lines below change. `make cef-update` does steps 1 to 3 (not the
# rebuild); by hand:
#   1. `make cef-latest` prints the newest stable build as two lines ready to paste. (By hand: on
#      https://cef-builds.spotifycdn.com/index.html pick macOS ARM64, the newest Stable build,
#      "Minimal Distribution"; VERSION is the middle of the file name and SHA1 is what its "sha1"
#      link shows.)
#   2. Replace VERSION and SHA1 below with them.
#   3. `make cef` fetches it, then `make clean build` rebuilds Base against it.
#      If CEF changed a call Base uses, the compiler says so in Base/Chromium/Bridge/BaseChromium.mm;
#      the new headers, with their documentation, are in Vendor/cef/include.
#   4. `make check`, then `make release` and browse for a minute: open a few sites, play a video,
#      download a file, quit. Settings → General shows the Chromium version that is running.
# A change within one Chromium major version (158.0.x → 158.0.y) rarely needs code changes.
set -euo pipefail

VERSION="158.0.6+g23f1736+chromium-158.0.8127.89"
SHA1="63faae7ccd6a497430c06d26b17c4cac20dca387"

# The official CEF builds host (linked from the CEF project page). Only ever fetched over https.
HOST="https://cef-builds.spotifycdn.com"
PLATFORM="macosarm64"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/cef"
STAMP="$DEST/.version"
WRAPPER="$DEST/build/libcef_dll_wrapper/libcef_dll_wrapper.a"

# Xcode shows lines that start with "error:" as build errors.
fail() {
    echo "error: fetch-cef: $1" >&2
    exit 1
}

download() {
    local progress="--silent"
    if [ -t 2 ]; then progress="--progress-bar"; fi
    curl --fail --location --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 2 \
        "$progress" --show-error --output "$1" "$2"
}

sha1_of() {
    shasum -a 1 "$1" | cut -d' ' -f1
}

# The newest stable build on the builds site, into LATEST_VERSION and LATEST_SHA1.
find_latest() {
    local build file
    # Not a local: the trap runs when the script ends, after this function has returned.
    BUILD_INDEX="$(mktemp -t cef-index)"
    trap 'rm -f "$BUILD_INDEX"' EXIT
    download "$BUILD_INDEX" "$HOST/index.json" || fail "couldn't read the list of builds from $HOST."
    field() { plutil -extract "$PLATFORM.versions.$1" raw -o - "$BUILD_INDEX" 2>/dev/null; }
    for build in $(seq 0 40); do
        [ "$(field "$build.channel")" = "stable" ] || continue
        for file in $(seq 0 12); do
            [ "$(field "$build.files.$file.type")" = "minimal" ] || continue
            LATEST_VERSION="$(field "$build.cef_version")"
            LATEST_SHA1="$(field "$build.files.$file.sha1")"
            return 0
        done
    done
    fail "no stable $PLATFORM build found in $HOST/index.json."
}

# `fetch-cef.sh --latest`: what the two pinned lines would be for the newest stable build.
if [ "${1:-}" = "--latest" ]; then
    find_latest
    echo "VERSION=\"$LATEST_VERSION\""
    echo "SHA1=\"$LATEST_SHA1\""
    if [ "$LATEST_VERSION" = "$VERSION" ]; then
        echo "fetch-cef: that is the version Base already uses." >&2
    else
        echo "fetch-cef: newer than the pinned $VERSION; 'make cef-update' moves Base to it." >&2
    fi
    exit 0
fi

# `fetch-cef.sh --update`: steps 1 to 3 above in one go. Writes the newest stable build's two lines
# into this file and fetches it. Nothing changes when Base already uses the newest.
if [ "${1:-}" = "--update" ]; then
    find_latest
    if [ "$LATEST_VERSION" = "$VERSION" ]; then
        echo "fetch-cef: Base already uses the newest stable build ($VERSION)."
        exit 0
    fi
    # What comes from the site goes into a script, so it has to look like what it should be.
    [[ "$LATEST_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+g[0-9a-f]+\+chromium-[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || fail "the newest build has a version this script doesn't recognise: $LATEST_VERSION"
    [[ "$LATEST_SHA1" =~ ^[0-9a-f]{40}$ ]] || fail "the newest build's hash isn't a SHA-1: $LATEST_SHA1"
    echo "fetch-cef: moving from $VERSION"
    echo "                    to $LATEST_VERSION"
    # Into a new file that then takes this one's place: bash is still reading the old one.
    updated="$(mktemp "$0.XXXXXX")"
    sed -e "s|^VERSION=\".*\"\$|VERSION=\"$LATEST_VERSION\"|" -e "s|^SHA1=\".*\"\$|SHA1=\"$LATEST_SHA1\"|" "$0" >"$updated"
    if ! grep -q "^VERSION=\"$LATEST_VERSION\"\$" "$updated" || ! grep -q "^SHA1=\"$LATEST_SHA1\"\$" "$updated"; then
        rm -f "$updated"
        fail "couldn't write the new version into $0."
    fi
    chmod "$(stat -f %Lp "$0")" "$updated"
    mv "$updated" "$0"
    # exec doesn't run the trap.
    rm -f "$BUILD_INDEX"
    exec "$0"
fi

# `fetch-cef.sh --age`: a line for whoever just built Base when its Chromium hasn't moved for a
# month. Chromium's fixes come weekly, and nothing else reminds anyone. The date is that of the
# commit that last changed VERSION, so there is nothing to keep up to date; without git history,
# or with a new version not committed yet, it says nothing. It never fails a build.
if [ "${1:-}" = "--age" ]; then
    cd "$ROOT" 2>/dev/null || exit 0
    git diff --quiet HEAD -- scripts/fetch-cef.sh 2>/dev/null || exit 0
    pinned="$(git log -1 --format=%ct -G'^VERSION=' -- scripts/fetch-cef.sh 2>/dev/null || true)"
    [[ "$pinned" =~ ^[0-9]+$ ]] || exit 0
    days=$(( ($(date +%s) - pinned) / 86400 ))
    if [ "$days" -ge 30 ]; then
        echo "Chromium in this build was last updated $days days ago (${VERSION##*chromium-}). 'make cef-update' moves Base to the newest."
    fi
    exit 0
fi

is_ready() {
    [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$VERSION" ] && [ -f "$WRAPPER" ] \
        && [ -d "$DEST/Release/Chromium Embedded Framework.framework" ]
}

# The usual case, on every build: already there.
if is_ready; then
    exit 0
fi

if [ "$(uname -m)" != "arm64" ]; then
    fail "only Apple silicon is set up (add the macosx64 build and its hash to support Intel)."
fi
command -v cmake >/dev/null || fail "cmake is needed (brew install cmake)."

# One fetch at a time: two builds started together would otherwise unpack over each other. The
# second one waits here, then finds everything in place when it starts again from the top.
mkdir -p "$ROOT/Vendor"
if [ "${FETCH_CEF_LOCKED:-}" != "1" ]; then
    FETCH_CEF_LOCKED=1 exec /usr/bin/lockf -k "$ROOT/Vendor/.fetch-cef.lock" "$0" "$@"
fi

NAME="cef_binary_${VERSION}_${PLATFORM}_minimal"
ARCHIVE="$ROOT/Vendor/$NAME.tar.bz2"
URL="$HOST/$(printf '%s' "$NAME" | sed 's/+/%2B/g').tar.bz2"

if [ ! -f "$ARCHIVE" ] || [ "$(sha1_of "$ARCHIVE")" != "$SHA1" ]; then
    echo "fetch-cef: downloading CEF $VERSION (about 140 MB)…"
    download "$ARCHIVE" "$URL" || fail "the download from $HOST failed."
fi
ACTUAL="$(sha1_of "$ARCHIVE")"
if [ "$ACTUAL" != "$SHA1" ]; then
    rm -f "$ARCHIVE"
    fail "the download doesn't match the pinned hash and was deleted (expected $SHA1, got $ACTUAL).
If you just changed VERSION, SHA1 has to change with it; otherwise don't build until you know why."
fi

# Only now, with the archive known to be the right one, is the old copy replaced.
echo "fetch-cef: unpacking…"
rm -rf "$DEST"
mkdir -p "$DEST"
tar -xjf "$ARCHIVE" -C "$DEST" --strip-components 1

echo "fetch-cef: building the C++ wrapper…"
cmake -S "$DEST" -B "$DEST/build" -G "Unix Makefiles" \
    -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=15.4 >"$DEST/cmake.log" 2>&1 \
    || fail "cmake couldn't set up the wrapper build; see Vendor/cef/cmake.log."
cmake --build "$DEST/build" --target libcef_dll_wrapper -j "$(sysctl -n hw.ncpu)" >>"$DEST/cmake.log" 2>&1 \
    || fail "the wrapper library didn't build; see Vendor/cef/cmake.log."

# Written last: a run that was interrupted anywhere above starts over next time.
printf '%s' "$VERSION" >"$STAMP"
rm -f "$ARCHIVE"
echo "fetch-cef: ready in Vendor/cef"
