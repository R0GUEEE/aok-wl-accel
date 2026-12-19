#!/bin/sh
# session env: renderer selection and env exports
set -u
cd "$(dirname -- "$0")/.." || exit 1
. ./lib/common.sh; . ./lib/detect.sh; . ./lib/packages.sh; . ./lib/accelerate.sh; . ./lib/session.sh
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
T=$(mktemp -d)
ck "select auto no-node" "$(aokwl_select_renderer "$T" auto)" pixman
ck "select gpu explicit" "$(aokwl_select_renderer "$T" gpu)" gpu
ck "select pixman explicit" "$(aokwl_select_renderer "$T" pixman)" pixman
mkdir -p "$T/dev/dri"; : > "$T/dev/dri/renderD128"   # regular file, not a char device
ck "select auto non-char node" "$(aokwl_select_renderer "$T" auto)" pixman
# env exports
mkdir -p "$T/rt/lib"
XDG_RUNTIME_DIR="$T/rt" aokwl_session_setup pixman >/dev/null
ck "WLR pixman" "$WLR_RENDERER" pixman
ck "LIBGL software" "$LIBGL_ALWAYS_SOFTWARE" 1
( unset WLR_RENDERER MESA_LOADER_DRIVER_OVERRIDE; XDG_RUNTIME_DIR="$T/rt" aokwl_session_setup gpu >/dev/null
  ck "WLR gles2" "$WLR_RENDERER" gles2
  ck "zink override" "$MESA_LOADER_DRIVER_OVERRIDE" zink
  ck "LIBGL gpu" "$LIBGL_ALWAYS_SOFTWARE" 0 )
AOK_WL_LIBDIR="$T/lib" XDG_RUNTIME_DIR="$T/rt" aokwl_session_setup pixman >/dev/null
AOK_WL_DISABLE_SHIMS=1 AOK_WL_LIBDIR="$T/lib0" XDG_RUNTIME_DIR="$T/rt" aokwl_session_setup pixman >/dev/null
ck "no preload when libs absent" "${LD_PRELOAD:-}" ""
mkdir -p "$T/lib"; : > "$T/lib/libaok-pixman.so"; : > "$T/lib/libaok-wl-release-guard.so"
( unset LD_PRELOAD; AOK_WL_LIBDIR="$T/lib" XDG_RUNTIME_DIR="$T/rt" aokwl_session_setup pixman >/dev/null;   ck "preload both in order" "$LD_PRELOAD" "$T/lib/libaok-wl-release-guard.so:$T/lib/libaok-pixman.so" )
AOK_WL_READY_FILE="$T/ready" WAYLAND_DISPLAY=wayland-9 XDG_RUNTIME_DIR="$T/rt" aokwl_session_ready >/dev/null
ck "ready file content" "$(cat "$T/ready")" wayland-9
rm -rf "$T"
[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
