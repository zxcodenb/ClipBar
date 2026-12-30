#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build"
APP="$BUILD/ClipBar.app"
BLOOD_BIN="${BLOOD_BIN:-}"

if [[ -z "$BLOOD_BIN" ]]; then
    if command -v blood >/dev/null 2>&1; then
        BLOOD_BIN="$(command -v blood)"
    elif [[ -x "$HOME/.blood/bin/blood" ]]; then
        BLOOD_BIN="$HOME/.blood/bin/blood"
    else
        echo "Blood compiler not found. Install it from https://blood-lang.org/ and add ~/.blood/bin to PATH." >&2
        exit 1
    fi
fi

mkdir -p "$BUILD" "$APP/Contents/MacOS"
"$BLOOD_BIN" check
"$BLOOD_BIN" test
"$BLOOD_BIN" build clipbar --release --emit staticlib --emit-header "$BUILD/clipbar.h" -o "$BUILD/libclipbar.a"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
swiftc -O -target arm64-apple-macos15.0 \
    -import-objc-header "$ROOT/Native/ClipBar-Bridging-Header.h" \
    -I "$BUILD" \
    "$ROOT"/Sources/ClipBar/*.swift \
    -L "$BUILD" -lclipbar \
    -framework AppKit -framework ServiceManagement -framework ImageIO \
    -o "$APP/Contents/MacOS/ClipBar"

codesign --force --deep --sign "${CODESIGN_IDENTITY:--}" --timestamp=none "$APP"
echo "Built $APP"
echo "Run: open \"$APP\""
