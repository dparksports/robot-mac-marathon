#!/bin/bash
# Build the SecurityRobotMac GUI app without Xcode — same approach as the
# repo's CLI recorders (swiftc + embedded Info.plist), assembled into a
# proper .app bundle. With Xcode installed, opening SecurityRobotMac.xcodeproj
# builds the same sources normally.
#
# Usage:
#   ./build_app.sh            # build SecurityRobotMac/build/SecurityRobotMac.app
#   ./build_app.sh --check    # typecheck only (fast, used by ci.sh)

set -uo pipefail
cd "$(dirname "$0")"

SRC_DIR="SecurityRobotMac"
APP_NAME="SecurityRobotMac"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"

sources=$(find "$SRC_DIR" -name '*.swift' | sort)

if [ "${1:-}" = "--check" ]; then
    echo "swiftc -typecheck $APP_NAME"
    if ! swiftc -typecheck -target "$(uname -m)-apple-macos14.0" $sources; then
        echo "FAIL: $APP_NAME typecheck"
        exit 1
    fi
    exit 0
fi

mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$BUILD_DIR/logs"

echo "Compiling $APP_NAME.app ($(echo $sources | wc -w | tr -d ' ') sources)…"
if ! swiftc -O -target "$(uname -m)-apple-macos14.0" $sources \
        -o "$APP_DIR/Contents/MacOS/$APP_NAME" \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info-Mac.plist \
        2> "$BUILD_DIR/logs/compile.log"; then
    echo "FAIL: compile errors (see $BUILD_DIR/logs/compile.log)"
    tail -30 "$BUILD_DIR/logs/compile.log"
    exit 1
fi

cp Info-Mac.plist "$APP_DIR/Contents/Info.plist"
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

echo "Built: $APP_DIR"
echo "Run:   open $APP_DIR   (grant Camera + Microphone access on first launch)"
