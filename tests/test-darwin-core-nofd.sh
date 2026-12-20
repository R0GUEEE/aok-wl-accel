#!/bin/sh
# test-darwin-core-nofd.sh — the AOKWayland host core against a raw Wayland
# wire-protocol client (darwin/Tests/wlraw_client.py). For sandboxes whose
# unix sockets do not carry SCM_RIGHTS (so libwayland's wl_shm fds cannot be
# passed): the core is built with -DAOKWL_TEST_HOOKS, which maps the missing
# pool fd to AOKWL_TEST_SHM_FILE and skips the fd-carrying keymap event.
# The full libwayland + fd test is tests/test-darwin-core.sh.
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
hasf() { awk -v p="$1" 'index($0, p) > 0 { n++ } END { exit !(n > 0) }' "$2"; }
cntf() { awk -v p="$1" 'index($0, p) > 0 { n++ } END { print n + 0 }' "$2"; }

command -v python3 >/dev/null 2>&1 || { echo "skip: no python3"; exit 0; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM
CORE=darwin/Sources/AOKWaylandCore

cc -std=c11 -O1 -Wall -Wextra -Werror -DAOKWL_TEST_HOOKS -I "$CORE/include" \
   "$CORE/core.c" "$CORE/protocol.c" "$CORE/xdg_shell.c" "$CORE/data_device.c" "$CORE/subcompositor.c" darwin/Tests/aokwl_test_server.c -o "$T/server" 2>"$T/cc.err" \
   || { cat "$T/cc.err"; echo "FAIL server build"; exit 1; }
echo "ok   core built with test hooks"

AOKWL_TEST_NO_FD=1 AOKWL_TEST_SHM_FILE="$T/shm.bin" \
    "$T/server" --socket "$T/wl.sock" --size 320x240 --frame-out "$T/frame" \
    --inject --resize 400x300 --timeout 20 > "$T/server.log" 2>&1 &
srv=$!
i=0
while [ $i -lt 100 ]; do
    [ -S "$T/wl.sock" ] && break
    sleep 0.1 2>/dev/null || sleep 1
    i=$((i + 1))
done
ck "server: socket created" "$([ -S "$T/wl.sock" ] && echo y || echo n)" y

timeout 30 python3 darwin/Tests/wlraw_client.py "$T/wl.sock" "$T/shm.bin" > "$T/client.log" 2>&1
ck "client: exit code" "$?" 0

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

# globals
for g in "GLOBAL 1 wl_compositor v4" "GLOBAL 2 wl_shm v1" "GLOBAL 3 wl_seat v5" "GLOBAL 4 wl_output v2" "GLOBAL 5 xdg_wm_base v2"; do
    ck "client: $g" "$(hasf "$g" "$C" && echo y || echo n)" y
done
ck "client: wl_shm formats ARGB8888 + XRGB8888" "$(hasf 'SHM-FORMAT 0' "$C" && hasf 'SHM-FORMAT 1' "$C" && echo y || echo n)" y
ck "client: seat capabilities=7 (pointer+keyboard+touch)" "$(hasf 'SEAT-CAPABILITIES 7' "$C" && echo y || echo n)" y
ck "client: seat name" "$(hasf 'SEAT-NAME seat0' "$C" && echo y || echo n)" y
ck "client: repeat_info 25/400" "$(hasf 'REPEAT-INFO 25 400' "$C" && echo y || echo n)" y
ck "client: keymap skipped in no-fd mode (no protocol error)" "$(hasf 'KEYMAP' "$C" && echo y || echo n)" n
ck "client: sync callback done + delete_id" "$(hasf 'CALLBACK-DONE 1' "$C" && [ "$(cntf 'DELETE-ID ' "$C")" -ge 1 ] && echo y || echo n)" y

# xdg-shell
ck "client: toplevel configure 320x240" "$(hasf 'TOPLEVEL-CONFIGURE 320 240' "$C" && echo y || echo n)" y
ck "client: xdg_surface configure" "$(hasf 'XDG-CONFIGURE ' "$C" && echo y || echo n)" y
ck "client: wl_buffer.release after commit" "$(hasf 'BUFFER-RELEASE' "$C" && echo y || echo n)" y
ck "client: frame callback done" "$(hasf 'CALLBACK-DONE' "$C" && echo y || echo n)" y
ck "client: keyboard enter on mapped toplevel" "$(hasf 'KEYBOARD-ENTER' "$C" && echo y || echo n)" y

# injected input
ck "client: pointer enter (40,30)" "$(hasf 'POINTER-ENTER 40.00 30.00' "$C" && echo y || echo n)" y
ck "client: pointer motion 41.5,31.5" "$(hasf 'POINTER-MOTION 41.50 31.50' "$C" && echo y || echo n)" y
ck "client: pointer button 272 press+release" "$(hasf 'POINTER-BUTTON 272 1' "$C" && hasf 'POINTER-BUTTON 272 0' "$C" && echo y || echo n)" y
ck "client: pointer axis 1.00" "$(hasf 'POINTER-AXIS 0 1.00' "$C" && echo y || echo n)" y
ck "client: pointer frame (v5) sent" "$([ "$(cntf 'POINTER-FRAME' "$C")" -ge 4 ] && echo y || echo n)" y
ck "client: key 30 press+release" "$(hasf 'KEY 30 1' "$C" && hasf 'KEY 30 0' "$C" && echo y || echo n)" y
ck "client: modifiers shift then cleared" "$(hasf 'MODIFIERS 1 ' "$C" && hasf 'MODIFIERS 0 ' "$C" && echo y || echo n)" y

# touch (wl_touch)
ck "client: touch down id=1 at 30,40" "$(hasf 'TOUCH-DOWN id=1 x=30.00 y=40.00' "$C" && echo y || echo n)" y
ck "client: touch motion id=1 to 31.5,41.5" "$(hasf 'TOUCH-MOTION id=1 x=31.50 y=41.50' "$C" && echo y || echo n)" y
ck "client: touch up id=1" "$(hasf 'TOUCH-UP id=1' "$C" && echo y || echo n)" y
ck "client: touch frame events (down+motion+up)" "$([ "$(cntf 'TOUCH-FRAME' "$C")" -ge 3 ] && echo y || echo n)" y

# clipboard (wl_data_device_manager)
ck "server: host clipboard set" "$(hasf 'CLIPBOARD-SET 0' "$S" && echo y || echo n)" y
ck "client: data_offer from the host clipboard" "$([ "$(cntf 'DATA-OFFER ' "$C")" -ge 1 ] && echo y || echo n)" y
ck "client: offer text/plain;charset=utf-8" "$(hasf 'OFFER text/plain;charset=utf-8' "$C" && echo y || echo n)" y
ck "client: offer text/plain" "$(hasf 'OFFER text/plain' "$C" && echo y || echo n)" y
ck "client: offer UTF8_STRING" "$(hasf 'OFFER UTF8_STRING' "$C" && echo y || echo n)" y
ck "client: selection event for host clipboard" "$(hasf 'SELECTION ' "$C" && echo y || echo n)" y
ck "client: second client took selection" "$(hasf 'CLIPBOARD-SECOND-SELECTION-DONE' "$C" && echo y || echo n)" y
ck "client: second data_offer after peer selection" "$([ "$(cntf 'DATA-OFFER ' "$C")" -ge 2 ] && echo y || echo n)" y
ck "client: second selection event" "$([ "$(cntf 'SELECTION ' "$C")" -ge 2 ] && echo y || echo n)" y
ck "client: peer's offer (text/plain) arrived after host offers" "$([ "$(cntf 'OFFER text/plain' "$C")" -ge 4 ] && echo y || echo n)" y
ck "client: old offer deleted (delete_id of a server-created id)" "$(awk '/^DELETE-ID /{if ($2+0 >= 4278190080) n++} END{print (n>0)?"y":"n"}' "$C")" y

# resize
ck "client: resize configure 400x300" "$(hasf 'TOPLEVEL-CONFIGURE 400 300' "$C" && echo y || echo n)" y
ck "client: second xdg_surface configure" "$([ "$(cntf 'XDG-CONFIGURE ' "$C")" -ge 2 ] && echo y || echo n)" y
ck "client: no protocol errors or unknown events" "$(hasf 'DISPLAY-ERROR' "$C" || hasf 'UNKNOWN-EVENT' "$C" || hasf 'MISSING-GLOBAL' "$C" || echo y)" y

# server
ck "server: keymap API size>60k, xkb header" "$(hasf 'KEYMAP size=' "$S" && hasf 'head=xkb_keymap' "$S" && echo y || echo n)" y
kmsize=$(awk '/^KEYMAP size=/{sub(/.*size=/, ""); sub(/ .*/, ""); print; exit}' "$S")
ck "server: keymap length > 60000" "$([ "${kmsize:-0}" -gt 60000 ] && echo y || echo n)" y
ck "server: frame 1 320x240" "$(hasf 'FRAME 1 320x240' "$S" && echo y || echo n)" y
ck "server: resized 400x300" "$(hasf 'RESIZED 400 300' "$S" && echo y || echo n)" y
ck "server: frame 2 400x300" "$(hasf 'FRAME 2 400x300' "$S" && echo y || echo n)" y
ck "server: done after last client left" "$(hasf 'DONE clients=0 frames=3 injected=1 resized=1' "$S" && echo y || echo n)" y

# pixels: the 160x120 buffer scaled to 320x240 by the core
pix=$(python3 - "$T/frame.1.ppm" "$T/frame.2.ppm" <<'PIXPY'
import sys
def readppm(p):
    d=open(p,'rb').read()
    parts=d.split(b'\n',3)
    w,h=map(int,parts[1].split())
    return w,h,parts[3]
w,h,px=readppm(sys.argv[1])
def at(px,w,x,y): return tuple(px[(y*w+x)*3:(y*w+x)*3+3])
w2,h2,_=readppm(sys.argv[2])
print(w,h,at(px,w,0,0),at(px,w,159,0),at(px,w,160,0),at(px,w,319,0),at(px,w,0,239),at(px,w,319,239),w2,h2)
PIXPY
)
ck "frame pixels: 160x120 buffer scaled to 320x240, red left / green right" "$pix" \
   "320 240 (255, 0, 0) (255, 0, 0) (0, 255, 0) (0, 255, 0) (255, 0, 0) (0, 255, 0) 400 300"

# ---- wl_subcompositor: 40x40 red subsurface at (210,150) over the 400x300 frame
ck "client: subsurface committed" "$(hasf 'SUBSURFACE-COMMITTED' "$C" && echo y || echo n)" y
ck "server: frame 3 400x300 (after subsurface commit)" "$(hasf 'FRAME 3 400x300' "$S" && echo y || echo n)" y
if command -v python3 >/dev/null 2>&1 && [ -s "$T/frame.3.ppm" ]; then
    subpix=$(python3 - "$T/frame.3.ppm" <<'SUBPY'
import sys
d=open(sys.argv[1],'rb').read()
parts=d.split(b'\n',3)
w,h=map(int,parts[1].split())
px=parts[3]
def at(x,y): return tuple(px[(y*w+x)*3:(y*w+x)*3+3])
print(w,h,at(5,5),at(205,160),at(215,160),at(245,185),at(255,160),at(300,100),at(215,149),at(215,190))
SUBPY
)
    ck "subsurface pixels: red patch 210..249 x 150..189 over the green half, main untouched around it" "$subpix" \
       "400 300 (255, 0, 0) (0, 255, 0) (255, 0, 0) (255, 0, 0) (0, 255, 0) (0, 255, 0) (0, 255, 0) (0, 255, 0)"
else
    echo "note: python3 missing or frame.3.ppm absent; subsurface pixel check skipped"
fi

[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
