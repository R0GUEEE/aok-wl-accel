#!/bin/sh
# differential: the shim loaded into a real pixman program must be a pure
# pass-through when the accelerator syscall is absent or switched off.
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
# only the runtime library is needed: the program compiles against the
# vendored header and links -lpixman-1 directly
PIXLIB=""
for d in /usr/lib /lib /usr/local/lib; do
    [ -e "$d/libpixman-1.so.0" ] && PIXLIB=$d && break
done
[ -n "$PIXLIB" ] || { echo "skip: no libpixman-1 runtime"; exit 0; }
PIXCFLAGS="-Isrc"
PIXLIBS="-L$PIXLIB -l:libpixman-1.so.0"
T=$(mktemp -d)
cat > "$T/probe.c" <<'C'
#include <pixman.h>
#include <stdio.h>
#include <string.h>
static unsigned hash(const uint32_t *p, int n) { unsigned h = 2166136261u; for (int i=0;i<n;i++){ h^=p[i]; h*=16777619u; } return h; }
int main(void) {
    uint32_t dst[16*16], src[16*16], mask[16*16];
    for (int i=0;i<256;i++){ dst[i]=0x10203040u^i; src[i]=0xff000000u|(i*0x010305u); mask[i]=0x80u; }
    pixman_image_t *d = pixman_image_create_bits(PIXMAN_a8r8g8b8, 16, 16, dst, 16*4);
    pixman_image_t *s = pixman_image_create_bits(PIXMAN_x8r8g8b8, 16, 16, src, 16*4);
    pixman_image_t *m = pixman_image_create_bits(PIXMAN_a8, 16, 16, mask, 16);
    pixman_image_composite32(PIXMAN_OP_OVER, s, NULL, d, 0,0,0,0, 0,0,16,16);
    pixman_image_composite32(PIXMAN_OP_SRC, s, m, d, 0,0,0,0, 0,0,16,16);
    pixman_fill(dst, 16, 0, 0, 0, 16, 16, 0xdeadbeefu);
    printf("%08x %08x\n", hash(dst,256), hash(src,256));
    return 0;
}
C
cc -O1 -o "$T/probe" "$T/probe.c" $PIXCFLAGS $PIXLIBS 2>"$T/err" || { cat "$T/err"; echo skip; exit 0; }
. lib/accelerate.sh
mkdir -p "$T/lib"
# build shim the same way the installer does
cc -O2 -fPIC -shared -o "$T/lib/libaok-pixman.so" src/pixman_shim.c $PIXCFLAGS -ldl -lpthread 2>"$T/err" || { cat "$T/err"; fail=$((fail+1)); }
[ -f "$T/lib/libaok-pixman.so" ] && echo "ok   shim built"
plain=$("$T/probe")
shim=$(LD_PRELOAD="$T/lib/libaok-pixman.so" "$T/probe")
ck "plain vs shim output" "$shim" "$plain"
shimoff=$(ISH_PIXMAN_SHIM_OFF=1 LD_PRELOAD="$T/lib/libaok-pixman.so" "$T/probe")
ck "shim with ISH_PIXMAN_SHIM_OFF" "$shimoff" "$plain"
# on a non-iSH host the accelerator is absent; the shim must have declined
if [ -d /proc/ish ]; then echo "note: running on iSH"; fi
rm -rf "$T"
[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
