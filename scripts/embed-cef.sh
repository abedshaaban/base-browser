#!/bin/bash
# Xcode build phase: puts Chromium inside Base.app.
#   Contents/Frameworks/Chromium Embedded Framework.framework   the engine itself
#   Contents/Frameworks/Base Helper*.app                          the programs Chromium starts for
#                                                                 pages, graphics and so on
#   Contents/Frameworks/libBaseHelperStart.dylib                  what each of those loads first: it
#                                                                 turns their sandbox on
# Both are copied or built only when they changed, and signed here because Xcode signs the app
# afterwards and expects everything inside it to be signed already.
set -euo pipefail

CEF="$SRCROOT/Vendor/cef"
VERSION="$(cat "$CEF/.version")"
DEST="$BUILT_PRODUCTS_DIR/$FRAMEWORKS_FOLDER_PATH"
FRAMEWORK="$DEST/Chromium Embedded Framework.framework"
HELPER_SOURCE="$SRCROOT/ChromiumHelper"
# Signed with whatever Xcode signs the app with: ad hoc ("-") unless a build names a certificate
# (SIGN_IDENTITY in the Makefile; the release workflow does).
SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
SIGN_ARGS=(--force --sign "$SIGN_IDENTITY" --timestamp=none)
HARDENED=0
if [ "${ENABLE_HARDENED_RUNTIME:-NO}" = "YES" ]; then
    HARDENED=1
fi

mkdir -p "$DEST" "$DERIVED_FILE_DIR"
# Notes on what was put in the bundle last time. They live outside it: a file added to a signed
# bundle breaks its signature.
FRAMEWORK_STAMP="$DERIVED_FILE_DIR/cef-framework-$CONFIGURATION.version"

# The framework: 300 MB, so only when the version changed. CEF ships it flat; macOS (and Xcode's
# bundle check) want the versioned layout Chrome and Electron use, so it is laid out that way here.
#
# Chromium's own words (the menu on a text field, a form's "fill out this field", its error pages)
# come in 220 language folders, 51 MB of them. Chromium picks among them by the languages the app
# itself is in, and Base is in English only, so the rest were never read: only English is copied.
# Which language a site answers in is another matter (the Accept-Language header) and doesn't change.
LANGUAGES="en"
FRAMEWORK_CONTENT="$VERSION languages=$LANGUAGES signed=$SIGN_IDENTITY"
if [ ! -d "$FRAMEWORK/Versions/A" ] || [ "$(cat "$FRAMEWORK_STAMP" 2>/dev/null)" != "$FRAMEWORK_CONTENT" ]; then
    rm -rf "$FRAMEWORK"
    mkdir -p "$FRAMEWORK/Versions/A"
    # "en" and its variants (en_GB, and the forms of address: en_FEMININE and so on).
    rsync -a --include="Resources/$LANGUAGES.lproj/***" --include="Resources/${LANGUAGES}_*.lproj/***" --exclude='Resources/*.lproj/' \
        "$CEF/Release/Chromium Embedded Framework.framework/" "$FRAMEWORK/Versions/A/"
    [ -f "$FRAMEWORK/Versions/A/Resources/$LANGUAGES.lproj/locale.pak" ] \
        || { echo "error: embed-cef: Chromium's $LANGUAGES language file wasn't copied; it can't start without it." >&2; exit 1; }
    ln -s "A" "$FRAMEWORK/Versions/Current"
    for item in "Chromium Embedded Framework" Libraries Resources; do
        ln -s "Versions/Current/$item" "$FRAMEWORK/$item"
    done
    for library in "$FRAMEWORK/Versions/A/Libraries/"*.dylib; do
        codesign "${SIGN_ARGS[@]}" "$library"
    done
    codesign "${SIGN_ARGS[@]}" "$FRAMEWORK"
    printf '%s' "$FRAMEWORK_CONTENT" >"$FRAMEWORK_STAMP"
fi

# The helper program and the library it loads first, rebuilt when a source or the framework version
# changed. The helper names its libraries in this order, and the order matters:
#   1. libBaseHelperStart.dylib   turns the sandbox on (ChromiumHelper/start.c says why it is first)
#   2. the Chromium framework     mapped by macOS as the helper starts, which keeps 13 MB of it
#                                 shared between the helpers instead of copied into each
#   3. everything else
# The framework says it is at ../Frameworks from the program that loads it, which is right for
# Base itself; from a helper it is three folders up, so the helper's note of it is rewritten.
BINARY="$DERIVED_FILE_DIR/base-helper-$CONFIGURATION"
START_NAME="libBaseHelperStart.dylib"
START="$DERIVED_FILE_DIR/base-helper-start-$CONFIGURATION.dylib"
STAMP="$BINARY.version"
FRAMEWORK_BINARY="$CEF/Release/Chromium Embedded Framework.framework/Chromium Embedded Framework"
FRAMEWORK_FROM_APP="@executable_path/../Frameworks/Chromium Embedded Framework.framework/Chromium Embedded Framework"
FRAMEWORK_FROM_HELPER="@executable_path/../../../Chromium Embedded Framework.framework/Chromium Embedded Framework"
if [ ! -f "$BINARY" ] || [ ! -f "$START" ] || [ "$HELPER_SOURCE/main.cc" -nt "$BINARY" ] || [ "$HELPER_SOURCE/start.c" -nt "$BINARY" ] \
    || [ "$0" -nt "$BINARY" ] || [ "$(cat "$STAMP" 2>/dev/null)" != "$VERSION" ]; then
    xcrun clang -dynamiclib -O2 -fvisibility=hidden -Wall -Werror \
        -arch arm64 -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" \
        -install_name "@executable_path/../../../$START_NAME" \
        "$HELPER_SOURCE/start.c" -o "$START"
    xcrun clang++ -std=c++20 -fno-rtti -fno-exceptions -fvisibility=hidden -O2 \
        -arch arm64 -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" \
        -I "$CEF" "$HELPER_SOURCE/main.cc" "$CEF/build/libcef_dll_wrapper/libcef_dll_wrapper.a" \
        "$START" "$FRAMEWORK_BINARY" -framework AppKit -o "$BINARY"
    install_name_tool -change "$FRAMEWORK_FROM_APP" "$FRAMEWORK_FROM_HELPER" "$BINARY" 2>/dev/null
    # The order is what puts the sandbox first; a toolchain that wrote another one must not pass.
    loaded="$(otool -L "$BINARY" | sed -n '2,3p' | sed -e 's/^[[:space:]]*//' -e 's/ (compatibility.*//' | tr '\n' '|')"
    if [ "$loaded" != "@executable_path/../../../$START_NAME|$FRAMEWORK_FROM_HELPER|" ]; then
        rm -f "$BINARY"
        echo "error: embed-cef: the helper doesn't load its sandbox library first, then Chromium (got: $loaded)" >&2
        exit 1
    fi
    printf '%s' "$VERSION" >"$STAMP"
fi
START_STAMP="$DERIVED_FILE_DIR/start-$CONFIGURATION.signed"
if [ ! -f "$DEST/$START_NAME" ] || [ "$START" -nt "$DEST/$START_NAME" ] || [ "$(cat "$START_STAMP" 2>/dev/null)" != "$SIGN_IDENTITY" ]; then
    cp "$START" "$DEST/$START_NAME"
    codesign "${SIGN_ARGS[@]}" "$DEST/$START_NAME"
    printf '%s' "$SIGN_IDENTITY" >"$START_STAMP"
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
    signed_with="$HARDENED $SIGN_IDENTITY $(cksum <"$entitlements")"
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
