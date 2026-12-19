#!/bin/sh
# build: the C sources compile against planted headers and export the expected symbols
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
T=$(mktemp -d)
CC=${CC:-cc}
command -v "$CC" >/dev/null || { echo "skip: no compiler"; exit 0; }
# planted pixman API header: every type/function the shim needs, no library
mkdir -p "$T/inc"
PIX_INC=""
if pkg-config --exists pixman-1 2>/dev/null; then PIX_INC="-I$(pkg-config --variable=includedir pixman-1)/pixman-1"; fi
if [ -n "${PIX_INC:-}" ]; then
    $CC -O2 -fPIC -shared -o "$T/libaok-pixman.so" src/pixman_shim.c $PIX_INC -ldl -lpthread 2>"$T/err" || { cat "$T/err"; }
else
    $CC -O2 -fPIC -shared -o "$T/libaok-pixman.so" src/pixman_shim.c -Isrc -ldl -lpthread 2>"$T/err" || { cat "$T/err"; }
fi
ck "pixman shim builds" "$([ -f "$T/libaok-pixman.so" ] && echo y || echo n)" y
if [ -f "$T/libaok-pixman.so" ]; then
    nm -D "$T/libaok-pixman.so" 2>/dev/null | awk '$2=="T"{print $3}' | sort > "$T/syms"
    for f in pixman_image_composite32 pixman_fill pixman_blt; do
        if busybox grep -qx "$f" "$T/syms"; then echo "ok   exports $f"; else echo "FAIL shim missing $f"; fail=$((fail+1)); fi
    done
    # every undefined symbol must be satisfiable by libc/libdl: no pixman_ symbols undefined
    if nm -D --undefined-only "$T/libaok-pixman.so" 2>/dev/null | busybox grep -q ' U pixman_'; then echo "FAIL shim needs pixman library"; fail=$((fail+1)); else echo "ok   shim has no link dependency on libpixman"; fi
fi
$CC -O2 -fPIC -shared -o "$T/libaok-wl-release-guard.so" src/wl_release_guard.c -ldl -lpthread 2>"$T/err2" || { cat "$T/err2"; }
ck "release guard builds" "$([ -f "$T/libaok-wl-release-guard.so" ] && echo y || echo n)" y
if [ -f "$T/libaok-wl-release-guard.so" ]; then
    nm -D "$T/libaok-wl-release-guard.so" 2>/dev/null | sed -n 's/.* T \(wl_proxy_\w*\)$/\1/p' | sort > "$T/g"
    ck "guard interposes 7 entry points" "$(wc -l < "$T/g" | tr -d ' ')" 7
    for f in wl_proxy_marshal_flags wl_proxy_marshal_array_flags wl_proxy_add_listener wl_proxy_marshal wl_proxy_marshal_array wl_proxy_get_user_data wl_proxy_set_user_data; do
        case " $(cat "$T/g" | tr '\n' ' ') " in *" $f "*) echo "ok   guard exports $f" ;; *) echo "FAIL guard missing $f"; fail=$((fail+1)) ;; esac
    done
    ck "guard has no undefined wl_ symbols" "$(nm -D --undefined-only "$T/libaok-wl-release-guard.so" 2>/dev/null | busybox grep -c ' U wl_')" 0
fi
rm -rf "$T"
[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
