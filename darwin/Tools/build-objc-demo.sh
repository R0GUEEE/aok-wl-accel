#!/bin/sh
# build-objc-demo.sh — cross-compile the Objective-C demo host app into an
# unsigned IPA with clang + ld64.lld and an iPhoneOS SDK extracted from
# Xcode.xip (darwin/Tools/xip-extract-sdk.py). No Xcode, no xtool, no Mac.
#
#   build-objc-demo.sh SDK_DIR OUT_IPA
#
# Needs: clang (with Mach-O support for arm64-apple-ios), ld64.lld, python3.
# The linked binary gets an ad-hoc code signature (-adhoc_codesign); an
# installer like SideStore re-signs it with the device's certificate.
set -eu

[ $# -ge 2 ] || { echo "usage: $0 SDK_DIR OUT_IPA" >&2; exit 2; }
SDK=$1
OUT=$2
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)   # .../darwin
SRC=$HERE/Sources
[ -f "$SDK/SDKSettings.json" ] || [ -d "$SDK/System/Library/Frameworks" ] || {
    echo "not an iPhoneOS SDK directory: $SDK" >&2; exit 1; }

command -v clang >/dev/null 2>&1 || { echo "clang not found" >&2; exit 1; }
command -v ld64.lld >/dev/null 2>&1 || { echo "ld64.lld not found (lld package)" >&2; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/aokwl-objcdemo.XXXXXX")
trap 'rm -rf "$WORK"' EXIT INT TERM
APP=$WORK/Payload/AOKWaylandDemo.app
mkdir -p "$APP"

TARGET=arm64-apple-ios15.0
CFLAGS="-target $TARGET -isysroot $SDK -O2 -fobjc-arc -fblocks -Wall -Wno-unused-parameter \
 -F$SDK/System/Library/Frameworks -F$SDK/System/Library/SubFrameworks -F$SDK/System/Library/PrivateFrameworks \
 -I$SRC/AOKWaylandCore/include -I$SRC/AOKWaylandDarwin/include/AOKWayland -I$HERE/ObjCDemo"

echo "==> compiling core"
for f in core protocol xdg_shell data_device subcompositor; do
    clang $CFLAGS -std=c11 -c "$SRC/AOKWaylandCore/$f.c" -o "$WORK/$f.o"
done
echo "==> compiling framework (Objective-C)"
clang $CFLAGS -c "$SRC/AOKWaylandDarwin/AWLHost.m" -o "$WORK/AWLHost.o"
clang $CFLAGS -c "$SRC/AOKWaylandDarwin/AWLView.m" -o "$WORK/AWLView.o"
echo "==> compiling demo app"
clang $CFLAGS -std=c11 -c "$HERE/ObjCDemo/AWLSelfTest.c" -o "$WORK/AWLSelfTest.o"
clang $CFLAGS -c "$HERE/ObjCDemo/AppDelegate.m" -o "$WORK/AppDelegate.o"
clang $CFLAGS -c "$HERE/ObjCDemo/DemoViewController.m" -o "$WORK/DemoViewController.o"
clang $CFLAGS -c "$HERE/ObjCDemo/SettingsViewController.m" -o "$WORK/SettingsViewController.o"
clang $CFLAGS -c "$HERE/ObjCDemo/main.m" -o "$WORK/main.o"

echo "==> linking"
ld64.lld -arch arm64 -platform_version ios 15.0 15.0 \
    -o "$APP/AOKWaylandDemo" \
    -syslibroot "$SDK" \
    -F "$SDK/System/Library/Frameworks" \
    -L "$SDK/usr/lib" \
    -framework UIKit -framework Foundation -framework Metal -framework QuartzCore \
    -framework CoreGraphics \
    -lSystem \
    -adhoc_codesign \
    "$WORK/core.o" "$WORK/protocol.o" "$WORK/xdg_shell.o" "$WORK/data_device.o" "$WORK/subcompositor.o" \
    "$WORK/AWLHost.o" "$WORK/AWLView.o" \
    "$WORK/AppDelegate.o" "$WORK/DemoViewController.o" "$WORK/SettingsViewController.o" \
    "$WORK/AWLSelfTest.o" "$WORK/main.o"

cp "$HERE/ObjCDemo/Info.plist" "$APP/Info.plist"
echo "==> packaging IPA"
python3 - "$WORK/Payload" "$OUT" <<'PY'
import os, sys, zipfile
payload, out = sys.argv[1], sys.argv[2]
os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for root, _dirs, files in os.walk(payload):
        for f in sorted(files):
            full = os.path.join(root, f)
            arc = os.path.relpath(full, os.path.dirname(payload))
            z.write(full, arc)
print('wrote', out, os.path.getsize(out), 'bytes')
PY

echo "==> done: $OUT"
