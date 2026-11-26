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
# they only reach Base when the two lines below change. To do that:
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

# `fetch-cef.sh --latest`: what the two pinned lines would be for the newest stable build.
if [ "${1:-}" = "--latest" ]; then
    index="$(mktemp -t cef-index)"
    trap 'rm -f "$index"' EXIT
    download "$index" "$HOST/index.json" || fail "couldn't read the list of builds from $HOST."
    field() { plutil -extract "$PLATFORM.versions.$1" raw -o - "$index" 2>/dev/null; }
    for build in $(seq 0 40); do
        [ "$(field "$build.channel")" = "stable" ] || continue
        for file in $(seq 0 12); do
            [ "$(field "$build.files.$file.type")" = "minimal" ] || continue
            latest="$(field "$build.cef_version")"
            echo "VERSION=\"$latest\""
            echo "SHA1=\"$(field "$build.files.$file.sha1")\""
            if [ "$latest" = "$VERSION" ]; then
                echo "fetch-cef: that is the version Base already uses." >&2
            else
                echo "fetch-cef: newer than the pinned $VERSION; see the top of scripts/fetch-cef.sh." >&2
            fi
            exit 0
        done
    done
    fail "no stable $PLATFORM build found in $HOST/index.json."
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
