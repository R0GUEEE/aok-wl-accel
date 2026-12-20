#!/bin/sh
# test-darwin-qemu-fd.sh — real-kernel fd-passing validation.
#
# Boots a tiny Alpine virt kernel + a custom initramfs in QEMU (TCG, no KVM
# needed) running the selftest harness and the libwayland client + test server,
# where unix-socket SCM_RIGHTS really works: keymap fd, wl_shm pool fd, the
# clipboard receive/send/echo round-trips and the wl_subcompositor are all
# exercised end to end. Opt-in (downloads the 9.7 MB netboot kernel and
# emulates a VM, about 2 minutes):
#
#   AOKWL_QEMU_FD=1 sh tests/test-darwin-qemu-fd.sh
#
# AOKWL_QEMU_KERNEL overrides the cached vmlinuz-virt path (default
# /tmp/vmlinuz-virt).
set -u
cd "$(dirname -- "$0")/.." || exit 1
[ "${AOKWL_QEMU_FD:-0}" = 1 ] || { echo "skip: set AOKWL_QEMU_FD=1 to boot the QEMU validation VM (about 2 minutes)"; exit 0; }
for t in qemu-system-aarch64 cc wayland-scanner python3 curl; do
    command -v "$t" >/dev/null 2>&1 || { echo "skip: $t not available"; exit 0; }
done
[ -f /lib/ld-musl-aarch64.so.1 ] && [ -f /bin/busybox ] || { echo "skip: needs a musl host (busybox + ld-musl)"; exit 0; }
[ -f /usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml ] || { echo "skip: no xdg-shell.xml (wayland-protocols)"; exit 0; }
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM
CORE=darwin/Sources/AOKWaylandCore
mkdir -p "$T/bin"
cc -std=c11 -O1 -I "$CORE/include" -I darwin/ObjCDemo darwin/Tests/selftest_harness.c \
   darwin/ObjCDemo/AWLSelfTest.c "$CORE/core.c" "$CORE/protocol.c" "$CORE/xdg_shell.c" "$CORE/data_device.c" "$CORE/subcompositor.c" -lpthread -o "$T/bin/harness_norm" || { echo "FAIL harness build"; exit 1; }
cc -std=c11 -O1 -I "$CORE/include" "$CORE/core.c" "$CORE/protocol.c" "$CORE/xdg_shell.c" "$CORE/data_device.c" "$CORE/subcompositor.c" darwin/Tests/aokwl_test_server.c -o "$T/bin/server_s" || { echo "FAIL server build"; exit 1; }
wayland-scanner client-header /usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml "$T/xdg-shell-client-protocol.h" || exit 1
wayland-scanner private-code /usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml "$T/xdg.c" || exit 1
cc -O1 -I "$T" darwin/Tests/wltest_client.c "$T/xdg.c" -lwayland-client -o "$T/bin/client_s" || { echo "FAIL client build"; exit 1; }

cat > "$T/init" <<'INIT'
#!/bin/sh
export PATH=/bin:/test
echo "=== AOKWL QEMU VALIDATION START ==="
mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
cd /tmp || exit 1
/test/harness_norm /tmp/st.sock
echo "HARNESS-RC=$?"
/test/server_s --socket /tmp/wl.sock --size 320x240 --frame-out /tmp/frame --inject --resize 400x300 --timeout 25 > /tmp/server.log 2>&1 &
SRV=$!
i=0
while [ ! -S /tmp/wl.sock ] && [ $i -lt 100 ]; do sleep 1; i=$((i+1)); done
/test/client_s /tmp/wl.sock > /tmp/client.log 2>&1
echo "CLIENT-RC=$?"
wait $SRV 2>/dev/null
echo "--- server.log"
cat /tmp/server.log
echo "--- client.log"
cat /tmp/client.log
if [ -d /repo/tests ]; then
    echo "=== GUEST SHELL SUITE ==="
    cd /repo || exit 1
    for t in tests/test-session.sh tests/test-detect.sh; do
        sh "$t" > /tmp/suite.out 2>&1
        grc=$?
        echo "GUEST-TEST $t rc=$grc"
        if [ $grc -ne 0 ]; then cat /tmp/suite.out; else tail -1 /tmp/suite.out; fi
    done
    echo "=== GUEST SHELL SUITE END ==="
fi
echo "=== AOKWL QEMU VALIDATION END ==="
poweroff -f
INIT
chmod +x "$T/init"
mkdir -p "$T/extra"
cp -r lib bin tests "$T/extra/" 2>/dev/null || true
python3 darwin/Tools/qemu-fd-initramfs.py "$T/init" "$T/bin" "$T/initramfs.cpio.gz" "$T/extra" >/dev/null || { echo "FAIL initramfs"; exit 1; }

KERNEL=${AOKWL_QEMU_KERNEL:-/tmp/vmlinuz-virt}
if [ ! -s "$KERNEL" ]; then
    echo "downloading the Alpine virt kernel to $KERNEL"
    curl -fsSL -o "$KERNEL" https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/aarch64/netboot/vmlinuz-virt || { echo "skip: kernel download failed"; exit 0; }
fi
echo "booting the validation VM (TCG)..."
timeout 700 qemu-system-aarch64 -M virt -cpu cortex-a57 -m 256 -smp 1 -nographic -no-reboot \
    -kernel "$KERNEL" -initrd "$T/initramfs.cpio.gz" \
    -append "console=ttyAMA0 rdinit=/init panic=-1" > "$T/qemu.log" 2>&1
L=$(cat "$T/qemu.log")
has "$L" "AOKWL QEMU VALIDATION END" || { echo "FAIL: the VM did not finish"; tail -20 "$T/qemu.log"; exit 1; }
echo "ok   VM booted and finished"
if ! has "$L" 'HARNESS-RC=0'; then
    echo "--- selftest report (from the VM serial log):"
    printf '%s\n' "$L" | sed -n '/--- report/,/HARNESS-RC/p' | head -40
fi
ck "selftest harness exit code" "$(has "$L" 'HARNESS-RC=0' && echo 0 || echo x)" 0
ck "selftest report all ok" "$(has "$L" '--- report (fails=0) ---' && echo y || echo n)" y
ck "keymap fd read over SCM_RIGHTS (selftest)" "$(has "$L" 'keymap via SCM_RIGHTS fd: format=1 size=65131 xkb=1' && echo y || echo n)" y
ck "host clipboard receive round-trip" "$(has "$L" 'receive host clipboard text: "aokwl-self-test" (15 bytes)' && echo y || echo n)" y
ck "client selection fetched by host (wl_data_source.send fd)" "$(has "$L" 'client selection: host fetch arrived as wl_data_source.send, text written' && echo y || echo n)" y
ck "echo: cancelled + new offer + selection" "$(has "$L" 'echo: cancelled=1 data_offers=2 selections=3' && echo y || echo n)" y
ck "receive echoed clipboard text" "$(has "$L" 'receive echoed clipboard text: "aokwl-selftest-clip" (19 bytes)' && echo y || echo n)" y
ck "libwayland client exit code" "$(has "$L" 'CLIENT-RC=0' && echo 0 || echo x)" 0
ck "libwayland client: keymap fd + xkb head" "$(has "$L" 'keymap format=1 size=65131 head=xkb_keymap' && echo y || echo n)" y
ck "libwayland client: pointer input" "$(has "$L" 'pointer-enter x=40.00 y=30.00' && echo y || echo n)" y
ck "libwayland client: resize configure" "$(has "$L" 'toplevel-configure w=400 h=300' && echo y || echo n)" y
ck "test server: two frames, injection, resize" "$(has "$L" 'DONE clients=0 frames=2 injected=1 resized=1' && echo y || echo n)" y
# the repo's shell-only tests, run by the guest kernel
ck "guest suite: test-session.sh passed on a real kernel" "$(has "$L" 'GUEST-TEST tests/test-session.sh rc=0' && echo y || echo n)" y
ck "guest suite: test-detect.sh passed on a real kernel" "$(has "$L" 'GUEST-TEST tests/test-detect.sh rc=0' && echo y || echo n)" y
ck "guest suite: two 'all passed' from the guest" "$(printf '%s\n' "$L" | tr -d '\r' | awk '/^all passed$/ { n++ } END { print n + 0 }')" 2
ck "guest suite: completed" "$(has "$L" '=== GUEST SHELL SUITE END ===' && echo y || echo n)" y

[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
