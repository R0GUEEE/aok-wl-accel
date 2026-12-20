#!/bin/sh
# test-installer.sh — the single-file dist/aokwl-install.sh, already built.
# Covers: standalone use (no repo), rootfs targets, --prefix, --app, --dry-run,
# --list, --no-shims, manifest-based --uninstall, chroot-run doctor.
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
command -v gzip >/dev/null && command -v base64 >/dev/null || { echo "skip: no gzip/base64"; exit 0; }
sh tools/build-installer.sh >/dev/null || { echo "FAIL build-installer"; exit 1; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM
# copy the single file OUT of the repo and run it with cwd=/ so nothing of the
# source tree can be reached by relative path
cp dist/aokwl-install.sh "$T/aokwl-install.sh"
[ "$(sh "$T/aokwl-install.sh" --list | head -1)" != "" ] && echo "ok   --list runs" || { echo "FAIL --list"; fail=$((fail+1)); }
sh "$T/aokwl-install.sh" --bogus-arg >/dev/null 2>&1
ck "unknown argument exits 1" "$?" 1

# 1. alpine-like root, no packages, from / as cwd
sh tests/fixtures/mkrootfs.sh "$T/c1" alpine
( cd / && sh "$T/aokwl-install.sh" --rootfs "$T/c1" --no-packages --quiet ) || fail=$((fail+1))
ck "root: session installed" "$([ -x "$T/c1/usr/local/bin/aok-wl-session" ] && echo y || echo n)" y
ck "root: doctor installed" "$([ -x "$T/c1/usr/local/bin/aok-wl-doctor" ] && echo y || echo n)" y
ck "root: shim built" "$([ -f "$T/c1/usr/local/lib/aok-wl/libaok-pixman.so" ] && echo y || echo n)" y
ck "root: guard built" "$([ -f "$T/c1/usr/local/lib/aok-wl/libaok-wl-release-guard.so" ] && echo y || echo n)" y
ck "root: runtime scripts" "$([ -f "$T/c1/usr/local/lib/aok-wl/setup.sh" ] && [ -f "$T/c1/usr/local/lib/aok-wl/session.sh" ] && echo y || echo n)" y
ck "root: profile snippet" "$([ -f "$T/c1/etc/profile.d/aok-wl.sh" ] && echo y || echo n)" y
ck "root: state kind" "$(sed -n 's/^KIND=//p' "$T/c1/usr/local/lib/aok-wl/install-state")" root
ck "root: manifest lists session" "$(awk -v f="$T/c1/usr/local/bin/aok-wl-session" '$0==f{n++} END{print n+0}' "$T/c1/etc/aok-wl-accel/manifest")" 1
# keep the built objects for the bundled-copy installs below (c1 is uninstalled next)
mkdir -p "$T/built"
cp "$T/c1/usr/local/lib/aok-wl/libaok-pixman.so" "$T/built/libish-pixman.so"
cp "$T/c1/usr/local/lib/aok-wl/libaok-wl-release-guard.so" "$T/built/libish-wl-release-guard.so"

# uninstall removes exactly the manifest and leaves foreign files
: > "$T/c1/usr/local/bin/other-tool"
sh "$T/aokwl-install.sh" --rootfs "$T/c1" --uninstall --quiet
ck "uninstall: session gone" "$([ -e "$T/c1/usr/local/bin/aok-wl-session" ] && echo y || echo n)" n
ck "uninstall: shim gone" "$([ -e "$T/c1/usr/local/lib/aok-wl/libaok-pixman.so" ] && echo y || echo n)" n
ck "uninstall: runtime dir gone" "$([ -d "$T/c1/usr/local/lib/aok-wl" ] && echo y || echo n)" n
ck "uninstall: marker gone" "$([ -d "$T/c1/etc/aok-wl-accel" ] && echo y || echo n)" n
ck "uninstall: profile gone" "$([ -e "$T/c1/etc/profile.d/aok-wl.sh" ] && echo y || echo n)" n
ck "uninstall: foreign file kept" "$([ -e "$T/c1/usr/local/bin/other-tool" ] && echo y || echo n)" y

# 2. custom prefix on a devuan-like root; --dry-run writes nothing.
# The two .so files built for c1 are seeded as /AOK/bundled/glibc-aarch64 so
# this install takes the bundled-copy path (and tests that path, libc/arch).
sh tests/fixtures/mkrootfs.sh "$T/c2" devuan
mkdir -p "$T/c2/AOK/bundled/glibc-aarch64"
cp "$T/built/libish-pixman.so" "$T/c2/AOK/bundled/glibc-aarch64/libish-pixman.so"
cp "$T/built/libish-wl-release-guard.so" "$T/c2/AOK/bundled/glibc-aarch64/libish-wl-release-guard.so"
sh "$T/aokwl-install.sh" --rootfs "$T/c2" --prefix /opt/x --dry-run --quiet
ck "dry run: no lib dir" "$([ -d "$T/c2/opt/x/lib/aok-wl" ] && echo y || echo n)" n
sh "$T/aokwl-install.sh" --rootfs "$T/c2" --prefix /opt/x --no-packages --quiet || fail=$((fail+1))
ck "bundled: shim copied from /AOK/bundled" "$(cmp -s "$T/built/libish-pixman.so" "$T/c2/opt/x/lib/aok-wl/libaok-pixman.so" && echo y || echo n)" y
ck "prefix: session under /opt/x/bin" "$([ -x "$T/c2/opt/x/bin/aok-wl-session" ] && echo y || echo n)" y
ck "prefix: runtime under /opt/x/lib" "$([ -f "$T/c2/opt/x/lib/aok-wl/libaok-pixman.so" ] && echo y || echo n)" y
ck "prefix: nothing under /usr/local" "$([ -e "$T/c2/usr/local/lib/aok-wl" ] && echo y || echo n)" n

# 2b. --host-socket records the native Darwin host socket for aok-wl-session
sh tests/fixtures/mkrootfs.sh "$T/c2h" alpine
sh "$T/aokwl-install.sh" --rootfs "$T/c2h" --no-packages --no-shims --host-socket /tmp/aokwl-darwin.sock --quiet || fail=$((fail+1))
ck "host-socket: /etc/aok-wl-host written" "$(cat "$T/c2h/etc/aok-wl-host" 2>/dev/null)" /tmp/aokwl-darwin.sock
ck "host-socket: manifest lists it" "$(awk -v f="$T/c2h/etc/aok-wl-host" '$0==f{n++} END{print n+0}' "$T/c2h/etc/aok-wl-accel/manifest")" 1
sh "$T/aokwl-install.sh" --rootfs "$T/c2h" --uninstall --quiet
ck "host-socket: uninstall removes it" "$([ -e "$T/c2h/etc/aok-wl-host" ] && echo y || echo n)" n

# 3. --no-shims
sh tests/fixtures/mkrootfs.sh "$T/c3" arch
sh "$T/aokwl-install.sh" --rootfs "$T/c3" --no-packages --no-shims --quiet || fail=$((fail+1))
ck "no-shims: no pixman .so" "$([ -e "$T/c3/usr/local/lib/aok-wl/libaok-pixman.so" ] && echo y || echo n)" n
ck "no-shims: state says no" "$(sed -n 's/^SHIMS=//p' "$T/c3/usr/local/lib/aok-wl/install-state")" no
ck "arch root: arch from ELF" "$(sed -n 's/^ARCH=//p' "$T/c3/usr/local/lib/aok-wl/install-state")" x86_64

# 4. an existing application directory (--app and auto-detected)
mkdir -p "$T/app1/bin" "$T/app1/lib"; : > "$T/app1/bin/mytool"
sh "$T/aokwl-install.sh" --app "$T/app1" --no-packages --no-shims --quiet || fail=$((fail+1))
ck "app: session in app/bin" "$([ -x "$T/app1/bin/aok-wl-session" ] && echo y || echo n)" y
ck "app: runtime in app/lib/aok-wl" "$([ -f "$T/app1/lib/aok-wl/setup.sh" ] && echo y || echo n)" y
ck "app: no etc created" "$([ -e "$T/app1/etc" ] && echo y || echo n)" n
ck "app: profile beside runtime" "$([ -f "$T/app1/lib/aok-wl/aok-wl.sh" ] && echo y || echo n)" y
ck "app: original tool kept" "$([ -e "$T/app1/bin/mytool" ] && echo y || echo n)" y
sh "$T/aokwl-install.sh" --app "$T/app1" --uninstall --quiet
ck "app uninstall: session gone" "$([ -e "$T/app1/bin/aok-wl-session" ] && echo y || echo n)" n
ck "app uninstall: tool kept" "$([ -e "$T/app1/bin/mytool" ] && echo y || echo n)" y
# auto-detected: a directory with only lib/ is an app tree
mkdir -p "$T/app2/lib"
sh "$T/aokwl-install.sh" --rootfs "$T/app2" --no-packages --no-shims --quiet || fail=$((fail+1))
ck "app auto-detect: kind" "$(sed -n 's/^KIND=//p' "$T/app2/usr/local/lib/aok-wl/install-state")" app

# 5. installed runtime actually runs inside its root (chroot needs root + busybox)
if [ "$(id -u)" = 0 ] && [ -x /bin/busybox ] && [ -e /lib/ld-musl-aarch64.so.1 ] && command -v chroot >/dev/null 2>&1; then
    sh tests/fixtures/mkchroot.sh "$T/cr"
    mkdir -p "$T/cr/AOK/bundled/musl-aarch64"
    cp "$T/built/libish-pixman.so" "$T/cr/AOK/bundled/musl-aarch64/libish-pixman.so"
    cp "$T/built/libish-wl-release-guard.so" "$T/cr/AOK/bundled/musl-aarch64/libish-wl-release-guard.so"
    sh "$T/aokwl-install.sh" --rootfs "$T/cr" --no-packages --quiet || fail=$((fail+1))
    doc=$(chroot "$T/cr" /usr/local/bin/aok-wl-doctor --json 2>/dev/null)
    ck "chroot: doctor pixman_shim" "$(printf '%s' "$doc" | sed -n 's/.*"pixman_shim": "\([a-z]*\)".*/\1/p')" yes
    ck "chroot: doctor renderer" "$(printf '%s' "$doc" | sed -n 's/.*"renderer": "\([a-z0-9]*\)".*/\1/p')" pixman
    ses=$(chroot "$T/cr" /usr/local/bin/aok-wl-session --dry-run 2>/dev/null)
    ck "chroot: session preload" "$(printf '%s\n' "$ses" | sed -n 's/^LD_PRELOAD=//p')" \
        "/usr/local/lib/aok-wl/libaok-wl-release-guard.so:/usr/local/lib/aok-wl/libaok-pixman.so"
    ck "chroot: session WLR_RENDERER" "$(printf '%s\n' "$ses" | sed -n 's/^WLR_RENDERER=//p')" pixman
    sh "$T/aokwl-install.sh" --rootfs "$T/cr" --prefix /opt/x --no-packages --quiet || fail=$((fail+1))
    pfx=$(chroot "$T/cr" /opt/x/bin/aok-wl-session --dry-run 2>/dev/null)
    ck "chroot: custom prefix preload" "$(printf '%s\n' "$pfx" | sed -n 's/^LD_PRELOAD=//p')" \
        "/opt/x/lib/aok-wl/libaok-wl-release-guard.so:/opt/x/lib/aok-wl/libaok-pixman.so"
else
    echo "note: chroot check skipped (needs root + busybox + musl loader)"
fi

[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
