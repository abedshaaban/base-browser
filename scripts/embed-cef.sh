#!/bin/bash
# Xcode build phase: puts Chromium inside Base.app.
#   Contents/Frameworks/Chromium Embedded Framework.framework   the engine itself
#   Contents/Frameworks/Base Helper*.app                          the programs Chromium starts for
#                                                                 pages, graphics and so on
# Both are copied or built only when they changed, and signed here because Xcode signs the app
# afterwards and expects everything inside it to be signed already.
set -euo pipefail

CEF="$SRCROOT/Vendor/cef"
VERSION="$(cat "$CEF/.version")"
DEST="$BUILT_PRODUCTS_DIR/$FRAMEWORKS_FOLDER_PATH"
FRAMEWORK="$DEST/Chromium Embedded Framework.framework"
HELPER_SOURCE="$SRCROOT/ChromiumHelper"
SIGN_ARGS=(--force --sign - --timestamp=none)
HARDENED=0
if [ "${ENABLE_HARDENED_RUNTIME:-NO}" = "YES" ]; then
    HARDENED=1
fi

mkdir -p "$DEST" "$DERIVED_FILE_DIR"
# Notes on what was put in the bundle last time. They live outside it: a file added to a signed
# bundle breaks its signature.
FRAMEWORK_STAMP="$DERIVED_FILE_DIR/cef-framework-$CONFIGURATION.version"

# The framework: 350 MB, so only when the version changed. CEF ships it flat; macOS (and Xcode's
# bundle check) want the versioned layout Chrome and Electron use, so it is laid out that way here.
if [ ! -d "$FRAMEWORK/Versions/A" ] || [ "$(cat "$FRAMEWORK_STAMP" 2>/dev/null)" != "$VERSION" ]; then
    rm -rf "$FRAMEWORK"
    mkdir -p "$FRAMEWORK/Versions/A"
    rsync -a "$CEF/Release/Chromium Embedded Framework.framework/" "$FRAMEWORK/Versions/A/"
    ln -s "A" "$FRAMEWORK/Versions/Current"
    for item in "Chromium Embedded Framework" Libraries Resources; do
        ln -s "Versions/Current/$item" "$FRAMEWORK/$item"
    done
    for library in "$FRAMEWORK/Versions/A/Libraries/"*.dylib; do
        codesign "${SIGN_ARGS[@]}" "$library"
    done
    codesign "${SIGN_ARGS[@]}" "$FRAMEWORK"
    printf '%s' "$VERSION" >"$FRAMEWORK_STAMP"
fi

# The helper program, rebuilt when its source or the framework version changed.
BINARY="$DERIVED_FILE_DIR/base-helper-$CONFIGURATION"
STAMP="$BINARY.version"
if [ ! -f "$BINARY" ] || [ "$HELPER_SOURCE/main.cc" -nt "$BINARY" ] || [ "$(cat "$STAMP" 2>/dev/null)" != "$VERSION" ]; then
    xcrun clang++ -std=c++20 -fno-rtti -fno-exceptions -fvisibility=hidden -O2 \
        -arch arm64 -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" \
        -I "$CEF" "$HELPER_SOURCE/main.cc" "$CEF/build/libcef_dll_wrapper/libcef_dll_wrapper.a" \
        -framework AppKit -o "$BINARY"
    printf '%s' "$VERSION" >"$STAMP"
fi

# Chromium looks for these four by name, next to the framework. Each gets only the entitlements its
# job needs, as in Chrome: the renderer and the software-drawing GPU helper may create machine code
# as they run (JIT), the other two may not. (Chromium 158 no longer has a fifth, "Helper (Plugin)";
# one left behind by an older build is removed.)
rm -rf "$DEST/$PRODUCT_NAME Helper (Plugin).app"
for entry in "::Helper" " (Alerts):.alerts:Helper" " (GPU):.gpu:Helper-JIT" " (Renderer):.renderer:Helper-JIT"; do
    suffix="${entry%%:*}"
    rest="${entry#*:}"
    id_suffix="${rest%%:*}"
    entitlements="$HELPER_SOURCE/${rest#*:}.entitlements"
    name="$PRODUCT_NAME Helper$suffix"
    app="$DEST/$name.app"
    executable="$app/Contents/MacOS/$name"
    # What the helper was signed with last time; a change to either means signing it again.
    signed_stamp="$DERIVED_FILE_DIR/helper$id_suffix-$CONFIGURATION.signed"
    signed_with="$HARDENED $(cksum <"$entitlements")"
    if [ -f "$executable" ] && [ ! "$BINARY" -nt "$executable" ] && [ ! "$HELPER_SOURCE/Info.plist" -nt "$app/Contents/Info.plist" ] \
        && [ "$(cat "$signed_stamp" 2>/dev/null)" = "$signed_with" ]; then
        continue
    fi
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS"
    cp "$BINARY" "$executable"
    sed -e "s/__NAME__/$name/g" -e "s/__SUFFIX__/$id_suffix/g" "$HELPER_SOURCE/Info.plist" >"$app/Contents/Info.plist"
    if [ "$HARDENED" = "1" ]; then
        codesign "${SIGN_ARGS[@]}" --options runtime --entitlements "$entitlements" "$app"
    else
        codesign "${SIGN_ARGS[@]}" "$app"
    fi
    printf '%s' "$signed_with" >"$signed_stamp"
done
