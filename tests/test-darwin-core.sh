#!/bin/sh
# test-darwin-core.sh — the portable AOKWayland host core (darwin/Sources/
# AOKWaylandCore) run against a real libwayland-client program: wl_shm frames,
# xdg-shell configure/ack, pointer/keyboard injection, resize, fd passing.
# Needs wayland-client dev + wayland-scanner + xdg-shell.xml; skips otherwise.
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
hasf() { awk -v p="$1" 'index($0, p) > 0 { n++ } END { exit !(n > 0) }' "$2"; }
cntf() { awk -v p="$1" 'index($0, p) > 0 { n++ } END { print n + 0 }' "$2"; }

command -v pkg-config >/dev/null 2>&1 || { echo "skip: no pkg-config"; exit 0; }
pkg-config --exists wayland-client || { echo "skip: no wayland-client dev package"; exit 0; }
command -v wayland-scanner >/dev/null 2>&1 || { echo "skip: no wayland-scanner"; exit 0; }
XSDG=""
for f in /usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml /usr/share/xdg-shell/xdg-shell.xml; do
    [ -f "$f" ] && XSDG=$f && break
done
[ -n "$XSDG" ] || { echo "skip: no xdg-shell.xml (wayland-protocols)"; exit 0; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM
CORE=darwin/Sources/AOKWaylandCore

# This test needs unix-socket SCM_RIGHTS (wl_shm pools arrive as passed fds).
# Some sandbox kernels drop ancillary data; skip cleanly there.
cat > "$T/fdcheck.c" <<'FDPROBE'
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#include <fcntl.h>
int main(void) {
    int sv[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv)) return 2;
    int fd = open("/etc/hostname", O_RDONLY); if (fd < 0) return 2;
    char b[4] = "x", ctl[CMSG_SPACE(sizeof(int))]; struct iovec iov = {b, 1};
    struct msghdr mh; memset(&mh, 0, sizeof mh); mh.msg_iov = &iov; mh.msg_iovlen = 1;
    mh.msg_control = ctl; mh.msg_controllen = sizeof ctl;
    struct cmsghdr *c = CMSG_FIRSTHDR(&mh); c->cmsg_level = SOL_SOCKET; c->cmsg_type = SCM_RIGHTS;
    c->cmsg_len = CMSG_LEN(sizeof(int)); memcpy(CMSG_DATA(c), &fd, sizeof fd);
    if (sendmsg(sv[0], &mh, 0) < 0) return 3;
    char rb[4], rctl[CMSG_SPACE(sizeof(int))]; struct iovec riov = {rb, 1};
    struct msghdr rmh; memset(&rmh, 0, sizeof rmh); rmh.msg_iov = &riov; rmh.msg_iovlen = 1;
    rmh.msg_control = rctl; rmh.msg_controllen = sizeof rctl;
    if (recvmsg(sv[1], &rmh, 0) < 0) return 4;
    if (!CMSG_FIRSTHDR(&rmh)) { printf("NOFD\n"); return 1; }
    printf("FDOK\n");
    return 0;
}
FDPROBE
if cc -O1 -o "$T/fdcheck" "$T/fdcheck.c" 2>/dev/null; then
    fdout=$(timeout 10 "$T/fdcheck" 2>/dev/null || true)
    if [ "$fdout" != "FDOK" ]; then
        echo "skip: unix sockets here do not carry SCM_RIGHTS ($fdout); wl_shm fds cannot arrive (see test-darwin-core-nofd.sh)"
        exit 0
    fi
fi

# generate the client-side xdg-shell protocol
wayland-scanner client-header "$XSDG" "$T/xdg-shell-client-protocol.h" || exit 1
wayland-scanner private-code "$XSDG" "$T/xdg-shell-protocol.c" || exit 1

# the core must compile warning-free as strict C11
core_ok=1
for f in core protocol xdg_shell data_device subcompositor; do
    cc -std=c11 -O1 -Wall -Wextra -Werror -I "$CORE/include" -c "$CORE/$f.c" -o "$T/$f.o" 2>>"$T/cc.err" || core_ok=0
done
if [ "$core_ok" = 1 ]; then
    echo "ok   core compiles as C11 -Wall -Wextra -Werror (5 files)"
else
    cat "$T/cc.err"; fail=$((fail+1))
fi

cc -std=c11 -O1 -I "$CORE/include" "$CORE/core.c" "$CORE/protocol.c" "$CORE/xdg_shell.c" "$CORE/data_device.c" "$CORE/subcompositor.c" darwin/Tests/aokwl_test_server.c -o "$T/server" 2>"$T/cc2.err" || { cat "$T/cc2.err"; echo "FAIL server build"; exit 1; }
# shellcheck disable=SC2046
cc -O1 -I "$T" darwin/Tests/wltest_client.c "$T/xdg-shell-protocol.c" $(pkg-config --cflags --libs wayland-client) -o "$T/client" 2>"$T/cc3.err" || { cat "$T/cc3.err"; echo "FAIL client build"; exit 1; }
echo "ok   test server and libwayland client built"

"$T/server" --socket "$T/wl.sock" --size 320x240 --frame-out "$T/frame" --inject --resize 400x300 --timeout 20 > "$T/server.log" 2>&1 &
srv=$!
i=0
while [ $i -lt 100 ]; do
    [ -S "$T/wl.sock" ] && break
    sleep 0.1 2>/dev/null || sleep 1
    i=$((i + 1))
done
ck "server: socket created" "$([ -S "$T/wl.sock" ] && echo y || echo n)" y

timeout 30 "$T/client" "$T/wl.sock" > "$T/client.log" 2>&1
crc=$?
ck "client: exit code" "$crc" 0

# wait for the server to notice the client left
i=0
while kill -0 "$srv" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1 2>/dev/null || sleep 1; i=$((i + 1)); done
if kill -0 "$srv" 2>/dev/null; then kill "$srv" 2>/dev/null; fi
wait "$srv" 2>/dev/null

C=$T/client.log
S=$T/server.log
echo "--- client events"
cat "$C"
echo "--- server log"
cat "$S"

# --- client side: globals and bindings
ck "client: connected" "$(hasf 'connected' "$C" && echo y || echo n)" y
for g in "global 1 wl_compositor v4" "global 2 wl_shm v1" "global 3 wl_seat v5" "global 4 wl_output v2" "global 5 xdg_wm_base v2"; do
    ck "client: $g" "$(hasf "$g" "$C" && echo y || echo n)" y
done
ck "client: seat capabilities pointer+keyboard+touch" "$(hasf 'seat capabilities=7' "$C" && echo y || echo n)" y
ck "client: seat name seat0" "$(hasf 'seat name=seat0' "$C" && echo y || echo n)" y
ck "client: keymap format xkb_v1 + xkb_keymap head" "$(hasf 'keymap format=1 size=' "$C" && hasf 'head=xkb_keymap' "$C" && echo y || echo n)" y
kmsize=$(awk '/^keymap format=1 size=/{sub(/.*size=/, ""); sub(/ .*/, ""); print}' "$C")
ck "client: keymap size > 60k bytes (full xkb text via passed fd)" "$([ "${kmsize:-0}" -gt 60000 ] && echo y || echo n)" y
ck "client: repeat_info" "$(hasf 'repeat-info rate=25 delay=400' "$C" && echo y || echo n)" y

# --- client side: xdg-shell handshake
ck "client: toplevel configured at output size" "$(hasf 'toplevel-configure w=320 h=240' "$C" && echo y || echo n)" y
ck "client: xdg_surface.configure arrived" "$(hasf 'surface-configure serial=' "$C" && echo y || echo n)" y
ck "client: drew a 320x240 shm frame" "$(hasf 'drew 320x240' "$C" && echo y || echo n)" y
ck "client: frame callback done" "$(hasf 'frame-done' "$C" && echo y || echo n)" y
ck "client: wl_buffer.release" "$(hasf 'buffer-release' "$C" && echo y || echo n)" y

# --- client side: injected input
ck "client: keyboard enter on mapped toplevel" "$(hasf 'keyboard-enter' "$C" && echo y || echo n)" y
ck "client: pointer enter at (40,30)" "$(hasf 'pointer-enter x=40.00 y=30.00' "$C" && echo y || echo n)" y
ck "client: pointer motion fixed 41.5,31.5" "$(hasf 'pointer-motion x=41.50 y=31.50' "$C" && echo y || echo n)" y
ck "client: pointer button 272 press+release" "$(hasf 'pointer-button button=272 state=1' "$C" && hasf 'pointer-button button=272 state=0' "$C" && echo y || echo n)" y
ck "client: pointer axis value 1.00" "$(hasf 'pointer-axis axis=0 value=1.00' "$C" && echo y || echo n)" y
ck "client: pointer frame events (v5)" "$(hasf 'pointer-frame' "$C" && echo y || echo n)" y
ck "client: key 30 press and release" "$(hasf 'key code=30 state=1' "$C" && hasf 'key code=30 state=0' "$C" && echo y || echo n)" y
ck "client: modifiers shift depressed then clear" "$(hasf 'modifiers dep=1' "$C" && hasf 'modifiers dep=0' "$C" && echo y || echo n)" y

# --- client side: resize arrives as a new configure
ck "client: resize toplevel-configure 400x300" "$(hasf 'toplevel-configure w=400 h=300' "$C" && echo y || echo n)" y
ck "client: second xdg_surface.configure" "$([ "$(cntf 'surface-configure serial=' "$C")" -ge 2 ] && echo y || echo n)" y
ck "client: clean exit" "$(hasf 'client-done' "$C" && echo y || echo n)" y

# --- server side
ck "server: READY line" "$(hasf 'READY ' "$S" && echo y || echo n)" y
ck "server: frame 1 at 320x240" "$(hasf 'FRAME 1 320x240' "$S" && echo y || echo n)" y
ck "server: injected input after first frame" "$(hasf 'injected=1' "$S" && echo y || echo n)" y
ck "server: resize applied" "$(hasf 'RESIZED 400 300' "$S" && echo y || echo n)" y
ck "server: frame 2 at 400x300" "$(hasf 'FRAME 2 400x300' "$S" && echo y || echo n)" y
ck "server: client left and server finished" "$(hasf 'DONE clients=0' "$S" && echo y || echo n)" y

# --- the frame the backend received has the client's pixels
ck "frame.1.ppm written" "$([ -s "$T/frame.1.ppm" ] && echo y || echo n)" y
ck "frame.2.ppm written" "$([ -s "$T/frame.2.ppm" ] && echo y || echo n)" y
if command -v python3 >/dev/null 2>&1 && [ -s "$T/frame.1.ppm" ]; then
    pix=$(python3 - "$T/frame.1.ppm" "$T/frame.2.ppm" <<'PY'
import sys
def readppm(p):
    d=open(p,'rb').read()
    parts=d.split(b'\n',3)
    w,h=map(int,parts[1].split())
    return w,h,parts[3]
w,h,px=readppm(sys.argv[1])
def at(px,w,x,y): return tuple(px[(y*w+x)*3:(y*w+x)*3+3])
w2,h2,_=readppm(sys.argv[2])
print(w,h,at(px,w,0,0),at(px,w,w-1,0),at(px,w,w//2-1,h-1),w2,h2)
PY
)
    case "$pix" in
        "320 240 (255, 0, 0) (0, 255, 0) (255, 0, 0) 400 300") echo "ok   frame.1 pixels: left red, right green (BGRA -> RGB correct), frame 2 is 400x300" ;;
        *) echo "FAIL frame pixels: $pix"; fail=$((fail+1)) ;;
    esac
else
    echo "note: python3 not available; pixel check skipped"
fi

[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
