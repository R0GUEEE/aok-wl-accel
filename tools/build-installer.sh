#!/bin/sh
# build-installer.sh — assemble the single-file dist/aokwl-install.sh from the repo
set -eu
cd "$(dirname -- "$0")/.."
OUT=${1:-dist/aokwl-install.sh}
mkdir -p "$(dirname -- "$OUT")"
emit() {   # emit FILE : print an aokwl_emit line with FILE's base64 gzip
    printf "    aokwl_emit '%s' '%s'\n" "$(basename -- "$1")" \
        "$(gzip -9n < "$1" | base64 | tr -d '\n')"
}
{
    sed -e '/^#@PAYLOAD@$/d' tools/installer.head.sh
    for f in lib/common.sh lib/detect.sh lib/packages.sh lib/accelerate.sh lib/session.sh lib/bridge.sh; do
        printf '\n# ===== aok-wl-accel: %s =====\n' "$f"
        sed -e '/^#!/d' -e '/^# shellcheck shell=sh$/d' "$f"
    done
    printf '\n# ===== aok-wl-accel: embedded payload =====\n'
    printf 'aokwl_payload_extract() {\n'
    printf '    aokwl_emit() {\n'
    printf '        if command -v base64 >/dev/null 2>&1; then\n'
    printf '            printf "%%s" "$2" | base64 -d 2>/dev/null | gzip -dc > "$AOKWL_PAYLOAD_DIR/$1" 2>/dev/null || {\n'
    printf '                echo "aokwl-install: embedded payload $1 could not be decoded" >&2; return 1; }\n'
    printf '        else\n'
    printf '            echo "aokwl-install: base64 is not available to unpack the embedded payload" >&2; return 1\n'
    printf '        fi\n'
    printf '    }\n'
    printf '    mkdir -p "$AOKWL_PAYLOAD_DIR" || return 1\n'
    for f in setup.sh session.sh common.sh detect.sh packages.sh accelerate.sh bridge.sh; do emit "lib/$f"; done
    emit bin/aok-wl-session
    emit bin/aok-wl-doctor
    emit bin/aok-wl-compositor
    for f in src/pixman_shim.c src/pixman.h src/pixman-version.h src/wl_release_guard.c LICENSE; do emit "$f"; done
    printf '}\n'
    printf '\n# ==== MAIN ====\n'
    cat tools/installer.main.sh
} > "$OUT"
printf 'built %s (%s bytes)\n' "$OUT" "$(wc -c < "$OUT" | tr -d ' ')"
