#!/bin/sh
# test-darwin-robust.sh — malformed-input robustness of the AOKWayland core.
# One linging test server (built with the core's test hooks, so wl_shm pool
# creation works without a passed fd) is hit by darwin/Tests/wlbad_client.py
# probes: truncated headers, impossible message sizes, unknown object ids,
# opcodes that do not exist, out-of-range shm buffers, wrong formats, double
# destroys, oversized string lengths, unknown global binds. Every protocol
# violation must produce the right wl_display.error, the server must survive
# all of them and still serve a valid client afterwards.
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
command -v python3 >/dev/null 2>&1 || { echo "skip: no python3"; exit 0; }
command -v cc >/dev/null 2>&1 || { echo "skip: no C compiler"; exit 0; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM
CORE=darwin/Sources/AOKWaylandCore
cc -std=c11 -O1 -Wall -Wextra -Werror -DAOKWL_TEST_HOOKS -I "$CORE/include" \
   "$CORE/core.c" "$CORE/protocol.c" "$CORE/xdg_shell.c" "$CORE/data_device.c" "$CORE/subcompositor.c" \
   darwin/Tests/aokwl_test_server.c -o "$T/server" 2>"$T/cc.err" || { cat "$T/cc.err"; echo "FAIL server build"; exit 1; }
echo "ok   hook build of the core + test server"
: > "$T/shm.bin"
AOKWL_TEST_NO_FD=1 AOKWL_TEST_SHM_FILE="$T/shm.bin" \
    "$T/server" --socket "$T/wl.sock" --size 64x64 --linger --timeout 90 > "$T/server.log" 2>&1 &
srv=$!
i=0
while [ $i -lt 100 ]; do [ -S "$T/wl.sock" ] && break; sleep 0.1 2>/dev/null || sleep 1; i=$((i+1)); done
ck "server socket up" "$([ -S "$T/wl.sock" ] && echo y || echo n)" y

probe() { # probe MODE EXPECT_SUBSTRING [must]
    timeout 20 python3 darwin/Tests/wlbad_client.py "$T/wl.sock" "$1" > "$T/$1.out" 2>&1
    if awk -v p="$2" 'index($0, p) > 0 { n++ } END { exit !(n > 0) }' "$T/$1.out"; then
        echo "ok   $1 -> $2"
    else
        echo "FAIL $1: expected '$2' in:"; sed 's/^/       /' "$T/$1.out" | head -12; fail=$((fail+1))
    fi
    if ! kill -0 "$srv" 2>/dev/null; then echo "FAIL $1: server died"; fail=$((fail+1)); fi
}

# --- protocol violations answer with the right wl_display.error ------------
probe badsize      "DISPLAY-ERROR 1 malformed message size"
probe unaligned    "DISPLAY-ERROR 1 malformed message size"
probe unknownid    "DISPLAY-ERROR 0 unknown object"
probe badop        "DISPLAY-ERROR 1 unknown opcode"
probe badbuffer    "DISPLAY-ERROR 1 wl_shm: invalid size/stride"
probe badformat    "DISPLAY-ERROR 0 wl_shm: unsupported format"
probe pooloverflow "DISPLAY-ERROR 1 wl_shm: buffer outside pool"
probe doublefree   "DISPLAY-ERROR 0 unknown object"

# --- inputs that are odd but allowed: no error, no crash --------------------
probe truncated    "CLOSED"
probe badattach    "TIMEOUT"
probe badstr       "CALLBACK-DONE"
probe unknownbind  "CALLBACK-DONE"

# --- after all that, a well-behaved client is still served ------------------
probe survive "GLOBAL wl_compositor"
probe survive "CALLBACK-DONE"
ck "survive: all seven globals still advertised" \
   "$(awk '/^GLOBAL /{n++} END{print n+0}' "$T/survive.out")" 7

# --- the server is still alive and shuts down cleanly -----------------------
ck "server still running after the probes" "$(kill -0 "$srv" 2>/dev/null && echo y || echo n)" y
kill -TERM "$srv" 2>/dev/null
i=0
while kill -0 "$srv" 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1 2>/dev/null || sleep 1; i=$((i+1)); done
if kill -0 "$srv" 2>/dev/null; then kill -9 "$srv" 2>/dev/null; echo "FAIL server did not stop on SIGTERM"; fail=$((fail+1)); fi
wait "$srv" 2>/dev/null
ck "server log shows a clean finish" "$(awk '/^DONE clients=/ { n++ } END { print n+0 }' "$T/server.log")" 1
ck "no crash message in the server log" "$(awk '/Segmentation|Aborted|Bus error|assert/ { n++ } END { print n+0 }' "$T/server.log")" 0

[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
