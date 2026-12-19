#!/bin/sh
# test-bridge.sh — the AOK-Workstation bridge (--aok-bridge / auto):
# compositor wrappers and the start-wayland.sh patch, in a chrootable busybox
# root so the installed launchers really run. No network, no package manager.
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
# line count / lines containing a fixed string, with awk (GNU grep on files
# has hung in this iSH fakefs)
cnt() { awk -v p="$1" 'index($0, p) > 0 { n++ } END { print n + 0 }' "$2"; }

if [ "$(id -u)" != 0 ] || [ ! -x /bin/busybox ] || [ ! -e /lib/ld-musl-aarch64.so.1 ] || ! command -v chroot >/dev/null 2>&1; then
    echo "skip: bridge test needs root, busybox, the musl loader and chroot"
    exit 0
fi
CHROOT=$(command -v chroot)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM

# The accelerator objects: from AOKWL_TEST_PREBUILT, a local cache, or built
# here when there is room; without them the session runs with --no-shims.
sh tools/build-installer.sh >/dev/null 2>&1 || { echo "FAIL build-installer"; exit 1; }
SO=""
for d in "${AOKWL_TEST_PREBUILT:-}" /tmp/aokwl-prebuilt; do
    if [ -n "$d" ] && [ -f "$d/libish-pixman.so" ] && [ -f "$d/libish-wl-release-guard.so" ]; then SO=$d; break; fi
done
if [ -z "$SO" ] && command -v cc >/dev/null 2>&1; then
    mkdir -p "$T/so"
    if cc -O1 -fPIC -shared -o "$T/so/libish-pixman.so" src/pixman_shim.c -ldl -lpthread 2>/dev/null \
       && cc -O1 -fPIC -shared -o "$T/so/libish-wl-release-guard.so" src/wl_release_guard.c -ldl -lpthread 2>/dev/null; then
        SO=$T/so
    fi
fi
SHIMS_FLAG="--no-shims"; SHIMS=0
[ -n "$SO" ] && { SHIMS_FLAG=""; SHIMS=1; }

# The fake AOK start-wayland.sh: the structure the patch keys on.
write_startwayland() {
    cat > "$1" <<'S'
#!/bin/sh
# fake AOK start-wayland.sh for the bridge test
COMPOSITOR_CMD=labwc
AOK_DESKTOP_CMD_FROM=
start_compositor() {
    if [ -n "$AOK_DESKTOP_CMD_FROM" ]; then
        set -- /bin/sh -c "$COMPOSITOR_CMD"
    else
        # shellcheck disable=SC2086 # one word per argument
        set -- $COMPOSITOR_CMD
    fi
    "$@"
}
start_compositor
S
    chmod +x "$1"
}

# A compositor stub that reports how it was reached.
write_comp() {
    printf '#!/bin/sh\necho "REAL-%s args=[$*] WLR=$WLR_RENDERER PRELOAD=$LD_PRELOAD"\n' "$(echo "$1" | tr 'a-z' 'A-Z')" > "$2"
    chmod +x "$2"
}

# run in the chroot with a chosen PATH: crun PATH ARGS...
crun() {
    _p=$1; shift
    timeout 30 env -i PATH="$_p" HOME=/root "$CHROOT" "$T/cr" "$@"
}

# ---- 1. a root that looks like an AOK root --------------------------------
sh tests/fixtures/mkchroot.sh "$T/cr"
mkdir -p "$T/cr/AOK/tools" "$T/cr/usr/bin" "$T/cr/AOK/bundled/musl-aarch64"
write_startwayland "$T/cr/AOK/tools/start-wayland.sh"
cp "$T/cr/AOK/tools/start-wayland.sh" "$T/swl.orig"
write_comp labwc "$T/cr/usr/bin/labwc"
write_comp sway "$T/cr/usr/bin/sway"
printf 'AOK_DESKTOP=labwc\n' > "$T/cr/etc/aok-desktop.conf"
if [ "$SHIMS" = 1 ]; then
    cp "$SO/libish-pixman.so" "$SO/libish-wl-release-guard.so" "$T/cr/AOK/bundled/musl-aarch64/"
fi
out=$(timeout 200 sh dist/aokwl-install.sh --rootfs "$T/cr" --no-packages $SHIMS_FLAG 2>&1) || { echo "$out" | tail -15; fail=$((fail+1)); }
has "$out" "AOK root detected" && echo "ok   auto-detected as AOK root" || { echo "FAIL auto-detection"; fail=$((fail+1)); }
has "$out" "compositor wrappers: labwc sway" && echo "ok   wrappers: labwc sway" || { echo "FAIL wrappers message: $out"; fail=$((fail+1)); }
has "$out" "patched AOK/tools/start-wayland.sh" && echo "ok   patch reported" || { echo "FAIL patch message"; fail=$((fail+1)); }

st="$T/cr/usr/local/lib/aok-wl/aok-bridge.state"
ck "state: wrapper labwc" "$(awk '/^WRAPPER=/{n++} END{print n+0}' "$st")" 2
ck "state: no wayfire wrapper" "$(cnt 'WRAPPER=wayfire' "$st")" 0
ck "state: patched file" "$(sed -n 's/^PATCHED=//p' "$st")" "AOK/tools/start-wayland.sh"
ck "wrapper: labwc is a symlink" "$([ -L "$T/cr/usr/local/bin/labwc" ] && echo y || echo n)" y
ck "wrapper: labwc -> aok-wl-compositor" "$(readlink "$T/cr/usr/local/bin/labwc")" aok-wl-compositor
ck "wrapper: sway is a symlink" "$([ -L "$T/cr/usr/local/bin/sway" ] && echo y || echo n)" y
ck "wrapper: compositor installed" "$([ -x "$T/cr/usr/local/bin/aok-wl-compositor" ] && echo y || echo n)" y
ck "patch: two sentinel lines" "$(cnt 'aok-wl-accel bridge' "$T/cr/AOK/tools/start-wayland.sh")" 2
ck "patch: backup is the original" "$(cmp -s "$T/cr/AOK/tools/start-wayland.sh.aokwl-orig" "$T/swl.orig" && echo y || echo n)" y
timeout 30 "$CHROOT" "$T/cr" /bin/sh -n /AOK/tools/start-wayland.sh
ck "patch: patched script parses (sh -n)" "$?" 0
ck "patch: session path in block" "$(cnt '/usr/local/bin/aok-wl-session' "$T/cr/AOK/tools/start-wayland.sh")" 2

# the wrapper reaches the real labwc once, under the session env
r=$(crun /usr/local/bin:/usr/bin:/bin /usr/local/bin/labwc --version 2>&1)
has "$r" "REAL-LABWC args=[--version]" && echo "ok   wrapper: runs real labwc with args" || { echo "FAIL wrapper run: $r"; fail=$((fail+1)); }
has "$r" "aok-wl-session: exec /usr/bin/labwc" && echo "ok   wrapper: went through aok-wl-session" || { echo "FAIL wrapper did not use session: $r"; fail=$((fail+1)); }
has "$r" "WLR=pixman" && echo "ok   wrapper: WLR_RENDERER=pixman on software" || { echo "FAIL wrapper WLR: $r"; fail=$((fail+1)); }
if [ "$SHIMS" = 1 ]; then
    has "$r" "PRELOAD=/usr/local/lib/aok-wl/libaok-wl-release-guard.so:/usr/local/lib/aok-wl/libaok-pixman.so" \
        && echo "ok   wrapper: preloads the installed shims" || { echo "FAIL wrapper preload: $r"; fail=$((fail+1)); }
else
    echo "note: shims not built here; preload assertion skipped"
fi
r=$(crun /usr/local/bin:/usr/bin:/bin /usr/local/bin/sway --help 2>&1)
has "$r" "REAL-SWAY args=[--help]" && echo "ok   wrapper: sway runs real sway" || { echo "FAIL sway wrapper: $r"; fail=$((fail+1)); }

# AOK_WL_BRIDGE_OFF=1: wrapper runs the real compositor without the session
r=$(timeout 30 env -i PATH=/usr/local/bin:/usr/bin:/bin HOME=/root AOK_WL_BRIDGE_OFF=1 "$CHROOT" "$T/cr" /usr/local/bin/labwc 2>&1)
has "$r" "REAL-LABWC" && ! has "$r" "aok-wl-session" && echo "ok   wrapper off: real compositor, no session" || { echo "FAIL wrapper off: $r"; fail=$((fail+1)); }

# the patched script, with a PATH that has NO /usr/local/bin: only the patch
r=$(crun /usr/bin:/bin /bin/sh /AOK/tools/start-wayland.sh 2>&1)
has "$r" "aok-wl-session: exec /usr/bin/labwc" && has "$r" "REAL-LABWC args=[]" \
    && echo "ok   patch: start-wayland.sh spawns through aok-wl-session" || { echo "FAIL patched run: $r"; fail=$((fail+1)); }
if [ "$SHIMS" = 1 ]; then
    has "$r" "PRELOAD=/usr/local/lib/aok-wl/libaok-wl-release-guard.so:/usr/local/lib/aok-wl/libaok-pixman.so" \
        && echo "ok   patch: shims preloaded" || { echo "FAIL patched preload: $r"; fail=$((fail+1)); }
fi
# AOK_WL_BRIDGE_OFF=1 with the same PATH: the patch stands aside
r=$(timeout 30 env -i PATH=/usr/bin:/bin HOME=/root AOK_WL_BRIDGE_OFF=1 "$CHROOT" "$T/cr" /bin/sh /AOK/tools/start-wayland.sh 2>&1)
has "$r" "REAL-LABWC" && ! has "$r" "aok-wl-session" && echo "ok   patch off: bridge stands aside" || { echo "FAIL patch off: $r"; fail=$((fail+1)); }

# doctor reports the bridge
d=$(crun /usr/local/bin:/usr/bin:/bin /usr/local/bin/aok-wl-doctor --json 2>/dev/null)
has "$d" '"bridge_wrappers": "labwc sway"' && echo "ok   doctor: bridge wrappers" || { echo "FAIL doctor wrappers: $d"; fail=$((fail+1)); }
has "$d" '"bridge_patched": "AOK/tools/start-wayland.sh"' && echo "ok   doctor: bridge patched" || { echo "FAIL doctor patched: $d"; fail=$((fail+1)); }

# reinstall is idempotent: still one sentinel pair, backup untouched
out=$(timeout 200 sh dist/aokwl-install.sh --rootfs "$T/cr" --no-packages $SHIMS_FLAG 2>&1) || fail=$((fail+1))
ck "reinstall: sentinel still one pair" "$(cnt 'aok-wl-accel bridge' "$T/cr/AOK/tools/start-wayland.sh")" 2
ck "reinstall: backup still the original" "$(cmp -s "$T/cr/AOK/tools/start-wayland.sh.aokwl-orig" "$T/swl.orig" && echo y || echo n)" y

# ---- 2. uninstall restores everything -------------------------------------
timeout 60 sh dist/aokwl-install.sh --rootfs "$T/cr" --uninstall --quiet >/dev/null 2>&1
ck "uninstall: start-wayland.sh restored byte for byte" "$(cmp -s "$T/cr/AOK/tools/start-wayland.sh" "$T/swl.orig" && echo y || echo n)" y
ck "uninstall: backup removed" "$([ -e "$T/cr/AOK/tools/start-wayland.sh.aokwl-orig" ] && echo y || echo n)" n
ck "uninstall: labwc wrapper removed" "$([ -e "$T/cr/usr/local/bin/labwc" ] && echo y || echo n)" n
ck "uninstall: sway wrapper removed" "$([ -e "$T/cr/usr/local/bin/sway" ] && echo y || echo n)" n
ck "uninstall: compositor removed" "$([ -e "$T/cr/usr/local/bin/aok-wl-compositor" ] && echo y || echo n)" n
ck "uninstall: real labwc kept" "$([ -x "$T/cr/usr/bin/labwc" ] && echo y || echo n)" y
ck "uninstall: state removed" "$([ -e "$T/cr/usr/local/lib/aok-wl/aok-bridge.state" ] && echo y || echo n)" n

# ---- 3. plain root: no bridge unless asked ---------------------------------
sh tests/fixtures/mkchroot.sh "$T/plain"
timeout 200 sh bin/aokwl-install --rootfs "$T/plain" --no-packages --no-shims --quiet >/dev/null 2>&1
ck "plain root: no bridge state" "$([ -e "$T/plain/usr/local/lib/aok-wl/aok-bridge.state" ] && echo y || echo n)" n
ck "plain root: no compositor" "$([ -e "$T/plain/usr/local/bin/aok-wl-compositor" ] && echo y || echo n)" n
mkdir -p "$T/plain/usr/bin"; write_comp labwc "$T/plain/usr/bin/labwc"
timeout 200 sh bin/aokwl-install --rootfs "$T/plain" --no-packages --no-shims --aok-bridge --quiet >/dev/null 2>&1
ck "--aok-bridge: compositor installed" "$([ -x "$T/plain/usr/local/bin/aok-wl-compositor" ] && echo y || echo n)" y
ck "--aok-bridge: labwc wrapper" "$([ -L "$T/plain/usr/local/bin/labwc" ] && echo y || echo n)" y
ck "--aok-bridge: no start-wayland to patch" "$(sed -n 's/^PATCHED=//p' "$T/plain/usr/local/lib/aok-wl/aok-bridge.state" | wc -l | tr -d ' ')" 0

# a rootfs start-wayland.sh alone (no other AOK marker) triggers the bridge
sh tests/fixtures/mkchroot.sh "$T/sw"
mkdir -p "$T/sw/usr/local/bin"
write_startwayland "$T/sw/usr/local/bin/start-wayland.sh"
cp "$T/sw/usr/local/bin/start-wayland.sh" "$T/sw.orig"
timeout 200 sh bin/aokwl-install --rootfs "$T/sw" --no-packages --no-shims --quiet >/dev/null 2>&1
ck "start-wayland.sh alone: patched" "$(sed -n 's/^PATCHED=//p' "$T/sw/usr/local/lib/aok-wl/aok-bridge.state")" "usr/local/bin/start-wayland.sh"
ck "start-wayland.sh alone: session path in block" "$(cnt '/usr/local/bin/aok-wl-session" --compositor' "$T/sw/usr/local/bin/start-wayland.sh")" 1
timeout 60 sh bin/aokwl-install --rootfs "$T/sw" --uninstall --quiet >/dev/null 2>&1
ck "start-wayland.sh alone: restored" "$(cmp -s "$T/sw/usr/local/bin/start-wayland.sh" "$T/sw.orig" && echo y || echo n)" y

# ---- 4. custom prefix: the patch names $PREFIX/bin/aok-wl-session ----------
sh tests/fixtures/mkchroot.sh "$T/pf"
mkdir -p "$T/pf/AOK/tools" "$T/pf/usr/bin"
write_startwayland "$T/pf/AOK/tools/start-wayland.sh"; cp "$T/pf/AOK/tools/start-wayland.sh" "$T/pf.orig"
write_comp labwc "$T/pf/usr/bin/labwc"
timeout 200 sh bin/aokwl-install --rootfs "$T/pf" --prefix /opt/x --no-packages --no-shims --quiet >/dev/null 2>&1
ck "prefix: compositor under /opt/x/bin" "$([ -x "$T/pf/opt/x/bin/aok-wl-compositor" ] && echo y || echo n)" y
ck "prefix: patch names /opt/x/bin/aok-wl-session" "$(cnt '/opt/x/bin/aok-wl-session" --compositor' "$T/pf/AOK/tools/start-wayland.sh")" 1
# invoked by absolute path with a PATH that lacks /opt/x/bin: still runs
r=$(timeout 30 env -i PATH=/usr/bin:/bin HOME=/root "$CHROOT" "$T/pf" /opt/x/bin/labwc --probe 2>&1)
has "$r" "REAL-LABWC args=[--probe]" && echo "ok   prefix: wrapper finds its session by absolute path" || { echo "FAIL prefix wrapper: $r"; fail=$((fail+1)); }
# PATH has no /opt/x/bin: only the patch's absolute session path can run it
r=$(timeout 30 env -i PATH=/usr/bin:/bin HOME=/root "$CHROOT" "$T/pf" /bin/sh /AOK/tools/start-wayland.sh 2>&1)
has "$r" "aok-wl-session: exec /usr/bin/labwc" && has "$r" "REAL-LABWC" && echo "ok   prefix: patched start-wayland.sh runs through /opt/x session" || { echo "FAIL prefix patched: $r"; fail=$((fail+1)); }
timeout 60 sh bin/aokwl-install --rootfs "$T/pf" --prefix /opt/x --uninstall --quiet >/dev/null 2>&1
ck "prefix: restored" "$(cmp -s "$T/pf/AOK/tools/start-wayland.sh" "$T/pf.orig" && echo y || echo n)" y

# ---- 5. --no-bridge on an AOK root installs nothing of the bridge ----------
sh tests/fixtures/mkchroot.sh "$T/nb"
mkdir -p "$T/nb/AOK/tools" "$T/nb/usr/bin"
write_startwayland "$T/nb/AOK/tools/start-wayland.sh"; cp "$T/nb/AOK/tools/start-wayland.sh" "$T/nb.orig"
write_comp labwc "$T/nb/usr/bin/labwc"
timeout 200 sh bin/aokwl-install --rootfs "$T/nb" --no-packages --no-shims --no-bridge --quiet >/dev/null 2>&1
ck "--no-bridge: no state" "$([ -e "$T/nb/usr/local/lib/aok-wl/aok-bridge.state" ] && echo y || echo n)" n
ck "--no-bridge: no wrapper" "$([ -e "$T/nb/usr/local/bin/labwc" ] && echo y || echo n)" n
ck "--no-bridge: script untouched" "$(cmp -s "$T/nb/AOK/tools/start-wayland.sh" "$T/nb.orig" && echo y || echo n)" y

# ---- 6. a non-AOK root carrying an unrelated start-wayland.sh is left alone -
sh tests/fixtures/mkchroot.sh "$T/odd"
mkdir -p "$T/odd/usr/local/bin"
printf '#!/bin/sh\necho something-else\n' > "$T/odd/usr/local/bin/start-wayland.sh"; chmod +x "$T/odd/usr/local/bin/start-wayland.sh"
cp "$T/odd/usr/local/bin/start-wayland.sh" "$T/odd.orig"
out=$(timeout 200 sh bin/aokwl-install --rootfs "$T/odd" --no-packages --no-shims --aok-bridge 2>&1) || fail=$((fail+1))
has "$out" "not an AOK start-wayland.sh" && echo "ok   unrelated start-wayland.sh: warned, not patched" || { echo "FAIL odd script warning: $out"; fail=$((fail+1)); }
ck "unrelated start-wayland.sh: untouched" "$(cmp -s "$T/odd/usr/local/bin/start-wayland.sh" "$T/odd.orig" && echo y || echo n)" y
ck "unrelated start-wayland.sh: no backup left" "$([ -e "$T/odd/usr/local/bin/start-wayland.sh.aokwl-orig" ] && echo y || echo n)" n

[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
