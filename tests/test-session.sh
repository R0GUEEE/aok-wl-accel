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

# ---- native Darwin host socket (AOKWayland framework) ---------------------
ck "host socket: none by default" "$(unset AOK_WL_HOST_SOCKET; AOK_WL_HOST_CONF="$T/no-such-conf" aokwl_host_socket || echo none)" none
ck "host socket: env wins" "$(AOK_WL_HOST_SOCKET=/tmp/env.sock aokwl_host_socket)" /tmp/env.sock
printf '/tmp/conf.sock\n' > "$T/hostconf"
ck "host socket: conf file first line" "$(unset AOK_WL_HOST_SOCKET; AOK_WL_HOST_CONF="$T/hostconf" aokwl_host_socket)" /tmp/conf.sock
printf 'SOCKET=/tmp/conf2.sock\n' > "$T/hostconf2"
ck "host socket: conf SOCKET= prefix stripped" "$(unset AOK_WL_HOST_SOCKET; AOK_WL_HOST_CONF="$T/hostconf2" aokwl_host_socket)" /tmp/conf2.sock
ck "host socket: env wins over conf" "$(AOK_WL_HOST_SOCKET=/tmp/env.sock AOK_WL_HOST_CONF="$T/hostconf" aokwl_host_socket)" /tmp/env.sock
( unset WAYLAND_DISPLAY AOK_WL_HOST; XDG_RUNTIME_DIR="$T/rt" aokwl_session_setup_host /tmp/aokwl-darwin.sock >/dev/null
  ck "host setup: WAYLAND_DISPLAY absolute socket" "$WAYLAND_DISPLAY" /tmp/aokwl-darwin.sock
  ck "host setup: AOK_WL_HOST=darwin" "$AOK_WL_HOST" darwin
  ck "host setup: session type wayland" "$XDG_SESSION_TYPE" wayland )
( unset WAYLAND_DISPLAY; XDG_RUNTIME_DIR="$T/rt" aokwl_session_setup_host wayland-host >/dev/null
  ck "host setup: relative name joins XDG_RUNTIME_DIR" "$WAYLAND_DISPLAY" "$T/rt/wayland-host" )
# aok-wl-session in host mode: dry-run prints the host env, no compositor env
out=$(AOK_WL_SETUP="$PWD/lib/setup.sh" AOK_WL_HOST_SOCKET=/tmp/aokwl-darwin.sock XDG_RUNTIME_DIR="$T/rt" sh bin/aok-wl-session --dry-run 2>/dev/null)
ck "session host mode: dry-run WAYLAND_DISPLAY" "$(printf '%s\n' "$out" | sed -n 's/^WAYLAND_DISPLAY=//p')" /tmp/aokwl-darwin.sock
ck "session host mode: dry-run AOK_WL_HOST" "$(printf '%s\n' "$out" | sed -n 's/^AOK_WL_HOST=//p')" darwin
ck "session host mode: no WLR_RENDERER line" "$(printf '%s\n' "$out" | awk '/^WLR_RENDERER=/{n++} END{print n+0}')" 0
out=$(AOK_WL_SETUP="$PWD/lib/setup.sh" AOK_WL_HOST_CONF="$T/hostconf" XDG_RUNTIME_DIR="$T/rt" sh bin/aok-wl-session -- echo RAN 2>/dev/null)
ck "session host mode: runs the command given after --" "$out" RAN
out=$(AOK_WL_SETUP="$PWD/lib/setup.sh" AOK_WL_HOST_SOCKET=/tmp/none.sock XDG_RUNTIME_DIR="$T/rt" sh bin/aok-wl-session 2>/dev/null)
ck "session host mode: no command exits 0" "$?" 0
rm -rf "$T"
[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
