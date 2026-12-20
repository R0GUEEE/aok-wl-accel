#!/bin/sh
# test-darwin-selftest.sh — the demo app's loopback self-test client
# (darwin/ObjCDemo/AWLSelfTest.c) run against the core on Linux in a thread.
# Normal mode expects fd passing (SCM_RIGHTS) to work; where the kernel drops
# ancillary data the core is built with its test hooks and only the keymap-fd
# check may fail.
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
command -v cc >/dev/null 2>&1 || { echo "skip: no C compiler"; exit 0; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM
CORE=darwin/Sources/AOKWaylandCore
SRC="darwin/Tests/selftest_harness.c darwin/ObjCDemo/AWLSelfTest.c $CORE/core.c $CORE/protocol.c $CORE/xdg_shell.c $CORE/data_device.c $CORE/subcompositor.c"
INC="-I $CORE/include -I darwin/ObjCDemo"

cc -std=c11 -O1 -Wall -Wextra -Werror $INC $SRC -lpthread -o "$T/harness" 2>"$T/cc.err" || { cat "$T/cc.err"; echo "FAIL harness build"; exit 1; }
echo "ok   self-test client + harness build clean"

# Does this kernel pass fds over unix sockets? (decides which mode runs)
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
    printf(CMSG_FIRSTHDR(&rmh) ? "FDOK\n" : "NOFD\n");
    return 0;
}
FDPROBE
fdok=0
if cc -O1 -o "$T/fdcheck" "$T/fdcheck.c" 2>/dev/null; then
    [ "$(timeout 10 "$T/fdcheck" 2>/dev/null || true)" = "FDOK" ] && fdok=1
fi

# 1. normal mode (fd passing) when the kernel passes fds
if [ "$fdok" = 1 ]; then
    timeout 90 "$T/harness" "$T/selftest.sock" > "$T/normal.log" 2>&1
    nrc=$?
    cat "$T/normal.log" | tail -30
    ck "fd-passing mode: harness exit code" "$nrc" 0
    has "$(cat "$T/normal.log")" "ok   keymap via SCM_RIGHTS fd" && echo "ok   keymap fd read over SCM_RIGHTS" || { echo "FAIL keymap check"; fail=$((fail+1)); }
    has "$(cat "$T/normal.log")" "ok   receive host clipboard text" && echo "ok   receive host clipboard text over a pipe fd" || { echo "FAIL clipboard receive"; fail=$((fail+1)); }
    has "$(cat "$T/normal.log")" "ok   receive echoed clipboard text" && echo "ok   receive echoed clipboard text" || { echo "FAIL clipboard echo"; fail=$((fail+1)); }
else
    echo "note: unix sockets here do not pass SCM_RIGHTS; using the core's test hooks"
    cc -std=c11 -O1 -DAOKWL_TEST_HOOKS $INC $SRC -lpthread -o "$T/harness_h" 2>"$T/cc2.err" || { cat "$T/cc2.err"; fail=$((fail+1)); }
    AOKWL_TEST_NO_FD=1 AOKWL_TEST_SHM_FILE="$T/shm.bin" AOKWL_SELFTEST_SHM_FILE="$T/shm.bin" \
        AOKWL_SELFTEST_NO_FD=1 timeout 40 "$T/harness_h" "$T/selftest.sock" > "$T/hook.log" 2>&1
    hrc=$?
    hreport=$(cat "$T/hook.log")
    echo "$hreport" | tail -26
    # every non-keymap check must pass; the keymap fd cannot arrive here
    fails=$(printf '%s\n' "$hreport" | awk '/^FAIL/{n++} END{print n+0}')
    ck "hook mode: at most the keymap-fd check fails" "$([ "$fails" -le 1 ] && echo y || echo n)" y
    for line in "ok   connect " "ok   registry sync done+delete_id (globals=7)" \
                "ok   globals: compositor=1 shm=2 seat=3 wm_base=5 data_device_manager=6" \
                "ok   seat capabilities=7" "ok   xdg configure:" "ok   frame committed: wl_buffer.release=1 frame-callback=1" \
                "ok   keyboard enter on mapped toplevel=1" "ok   pointer enter (24.00,18.00) motion (25.50,19.50)" \
                "ok   pointer button 272 press=1 release=1" "ok   pointer axis value=1.00" \
                "ok   keyboard key 30 press=1 release=1" "ok   keyboard modifiers events=" "ok   pointer frame events=" \
                "ok   touch down/motion/up id=1" "ok   host clipboard offered:" \
                "skip clipboard receive/fetch round-trip" \
                "ok   no wl_display.error" "ok   no unknown events"; do
        has "$hreport" "$line" && echo "ok   report: $line" || { echo "FAIL report missing: $line"; fail=$((fail+1)); }
    done
    # the touch report carries the last injected coordinates (motion to 33.5,43.5)
    has "$hreport" "(33.50,43.50)" && echo "ok   report: touch coordinates 33.5,43.5" || { echo "FAIL touch coordinates"; fail=$((fail+1)); }
    ck "hook mode: harness exit code (1 expected while keymap check fails)" "$([ "$hrc" = 0 ] || [ "$hrc" = 1 ] && echo ok || echo bad)" ok
fi

# 2. a self-test against a missing socket reports failure instead of hanging
timeout 15 "$T/harness" "$T/no-such.sock" noserver > "$T/missing.log" 2>&1
mrc=$?
ck "missing socket: fails fast with exit 1" "$mrc" 1
has "$(cat "$T/missing.log")" "FAIL connect" && echo "ok   missing socket: report says FAIL connect" || { echo "FAIL missing-socket report"; fail=$((fail+1)); }

[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
