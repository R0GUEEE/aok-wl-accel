#!/bin/sh
# install/uninstall into a fake rootfs tree (no package manager runs)
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
T=$(mktemp -d)
sh tests/fixtures/mkrootfs.sh "$T/c1" alpine
sh tests/fixtures/mkrootfs.sh "$T/c2" devuan
out=$(sh bin/aokwl-install --rootfs "$T/c1" --no-packages 2>&1) || { echo "$out"; fail=$((fail+1)); }
echo "$out" | tail -4
ck "alpine: session installed" "$([ -x "$T/c1/usr/local/bin/aok-wl-session" ] && echo y || echo n)" y
ck "alpine: doctor installed" "$([ -x "$T/c1/usr/local/bin/aok-wl-doctor" ] && echo y || echo n)" y
ck "alpine: runtime lib copied" "$([ -f "$T/c1/usr/local/lib/aok-wl/session.sh" ] && echo y || echo n)" y
ck "alpine: state arch" "$(sed -n 's/^ARCH=//p' "$T/c1/usr/local/lib/aok-wl/install-state")" aarch64
ck "alpine: state libc" "$(sed -n 's/^LIBC=//p' "$T/c1/usr/local/lib/aok-wl/install-state")" musl
ck "alpine: pixman built" "$([ -f "$T/c1/usr/local/lib/aok-wl/libaok-pixman.so" ] && echo y || echo n)" y
ck "alpine: guard built" "$([ -f "$T/c1/usr/local/lib/aok-wl/libaok-wl-release-guard.so" ] && echo y || echo n)" y
ck "alpine: profile snippet" "$([ -f "$T/c1/etc/profile.d/aok-wl.sh" ] && echo y || echo n)" y
# uninstall
sh bin/aokwl-install --rootfs "$T/c1" --uninstall >/dev/null 2>&1
ck "uninstall removes session" "$([ -e "$T/c1/usr/local/bin/aok-wl-session" ] && echo y || echo n)" n
ck "uninstall removes shims" "$([ -e "$T/c1/usr/local/lib/aok-wl/libaok-pixman.so" ] && echo y || echo n)" n
# devuan: glibc + arch override
sh bin/aokwl-install --rootfs "$T/c2" --no-packages --no-shims --arch riscv64 >/dev/null 2>&1
ck "devuan: override arch" "$(sed -n 's/^ARCH=//p' "$T/c2/usr/local/lib/aok-wl/install-state")" riscv64
ck "devuan: no shims when skipped" "$([ -f "$T/c2/usr/local/lib/aok-wl/libaok-pixman.so" ] && echo y || echo n)" n
sh bin/aokwl-install --rootfs "$T/nonesuch" --no-packages >/dev/null 2>&1
ck "missing rootfs rejected" "$?" 1
rm -rf "$T"
[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
