#!/bin/sh
# test-darwin-dnd.sh — drag and drop (wl_data_device.start_drag) event flow:
# data_offer + mime offers + source_actions + enter to the target, motion,
# accept/set_actions negotiation (offer.action + data_source.action), drop +
# dnd_drop_performed on button release, finish -> dnd_finished + leave + the
# drag offer deleted. Raw wire client, hook-mode server (no fds needed).
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
cnt() { awk -v p="$1" 'index($0, p) > 0 { n++ } END { print n + 0 }' "$2"; }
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
AOKWL_TEST_NO_FD=1 AOKWL_TEST_SHM_FILE="$T/shm.bin" timeout 40 \
    python3 darwin/Tests/wldnd_client.py "$T/server" "$T/wl.sock" "$T/shm.bin" > "$T/dnd.out" 2>&1
rc=$?
ck "client ran to the end" "$rc" 0
R=$T/dnd.out
has "$(cat "$R")" "MAPPED" && echo "ok   target toplevel mapped" || { echo "FAIL: toplevel not mapped"; fail=$((fail+1)); }
ck "drag offer announced (data_offer)" "$(cnt 'DATA-OFFER ' "$R")" 1
has "$(cat "$R")" "OFFER text/plain;charset=utf-8" && echo "ok   offer carries the source mime type" || { echo "FAIL: mime offer missing"; fail=$((fail+1)); }
has "$(cat "$R")" "ENTER serial=1 x=0.00 y=0.00 offer=" && echo "ok   enter(serial, surface, 0, 0, offer)" || { echo "FAIL: enter missing"; fail=$((fail+1)); }
has "$(cat "$R")" "OFFER-SOURCE-ACTIONS 1" && echo "ok   offer.source_actions(1) from the source's set_actions" || { echo "FAIL: source_actions missing"; fail=$((fail+1)); }
has "$(cat "$R")" "MOTION x=77.00 y=88.00" && echo "ok   motion follows the pointer" || { echo "FAIL: motion missing"; fail=$((fail+1)); }
has "$(cat "$R")" "OFFER-ACTION 1" && echo "ok   offer.action(1) negotiated" || { echo "FAIL: offer.action missing"; fail=$((fail+1)); }
ck "source action event: once on negotiation, once at finish" "$(cnt 'SOURCE-ACTION 1' "$R")" 2
ck "drop delivered to the target on button release" "$(awk '$0 == "DROP" { n++ } END { print n + 0 }' "$R")" 1
has "$(cat "$R")" "SOURCE-DND-DROP" && echo "ok   dnd_drop_performed at the source" || { echo "FAIL: dnd_drop_performed missing"; fail=$((fail+1)); }
has "$(cat "$R")" "SOURCE-DND-FINISHED" && echo "ok   dnd_finished after the target's finish" || { echo "FAIL: dnd_finished missing"; fail=$((fail+1)); }
has "$(cat "$R")" "LEAVE" && echo "ok   target left after the drag" || { echo "FAIL: leave missing"; fail=$((fail+1)); }
has "$(cat "$R")" "DELETE-ID 4278190080" && echo "ok   drag offer object deleted after finish" || { echo "FAIL: offer not deleted"; fail=$((fail+1)); }
has "$(cat "$R")" "DND-DONE" && echo "ok   client finished the sequence" || { echo "FAIL: client did not finish"; fail=$((fail+1)); }
has "$(cat "$R")" "DISPLAY-ERROR" && { echo "FAIL: protocol error during the drag"; fail=$((fail+1)); }
has "$(cat "$R")" "DONE clients=0" && echo "ok   server shut down cleanly" || { echo "note: server log ended: $(tail -1 "$R")"; }

[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
