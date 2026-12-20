#!/bin/sh
# build-xcframework.sh — macOS + Xcode: build AOKWayland.xcframework from this
# SwiftPM package for iOS devices and the iOS simulator.
#
#   sh darwin/Tools/build-xcframework.sh [OUTDIR]      (default: darwin/dist)
#
# Needs xcodebuild (macOS with Xcode). The primary way to use the framework is
# still a local SwiftPM package; this script is for projects that want a
# prebuilt .xcframework.
set -eu
cd "$(dirname -- "$0")/.."
OUT=${1:-dist}
command -v xcodebuild >/dev/null 2>&1 || { echo "xcodebuild not found: run this on macOS with Xcode" >&2; exit 1; }
WORK=$(mktemp -d "${TMPDIR:-/tmp}/aokwl-xcframework.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

build_sdk() {
    sdk=$1; dest=$2; archs=$3
    echo "==> building AOKWayland for $sdk ($archs)"
    xcodebuild -scheme AOKWayland -configuration Release -sdk "$sdk" \
        -destination "$dest" -derivedDataPath "$WORK/$sdk" \
        ARCHS="$archs" ONLY_ACTIVE_ARCH=NO SKIP_INSTALL=NO \
        BUILD_LIBRARY_FOR_DISTRIBUTION=YES build
    find "$WORK/$sdk/Build/Products" -maxdepth 4 -name 'AOKWayland.framework' -type d | head -n 1
}

DEV=$(build_sdk iphoneos "generic/platform=iOS" "arm64")
SIM=$(build_sdk iphonesimulator "generic/platform=iOS Simulator" "arm64 x86_64")
[ -n "$DEV" ] && [ -d "$DEV" ] || { echo "no device framework produced (is product 'AOKWayland' a framework in this Xcode?)" >&2; exit 1; }
[ -n "$SIM" ] && [ -d "$SIM" ] || { echo "no simulator framework produced" >&2; exit 1; }

mkdir -p "$OUT"
rm -rf "$OUT/AOKWayland.xcframework"
xcodebuild -create-xcframework -framework "$DEV" -framework "$SIM" -output "$OUT/AOKWayland.xcframework"
echo "built $OUT/AOKWayland.xcframework"
