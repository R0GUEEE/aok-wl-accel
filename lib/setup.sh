#!/bin/sh
# shellcheck shell=sh
# aok-wl-accel — single startup file; sourced by the launchers and by tests.
# Locates the directory its sibling modules live in: next to the caller
# (repo layout: bin/../lib), then the installed layout (prefix/lib/aok-wl
# beside prefix/bin), then the default install location.
aokwl_absdir() { ( CDPATH='' cd -- "$(dirname -- "$1")" 2>/dev/null && pwd ); }
AOKWL_DIR=""
_s0=${0:-}
if [ -n "$_s0" ] && [ -d "$(dirname -- "$_s0")" ]; then
    for _c in "$(dirname -- "$_s0")/../lib" "$(dirname -- "$_s0")/../lib/aok-wl" "$(dirname -- "$_s0")"; do
        if [ -f "$_c/accelerate.sh" ]; then AOKWL_DIR=$(aokwl_absdir "$_c/x"); break; fi
    done
fi
if [ -z "$AOKWL_DIR" ]; then
    for _c in /usr/local/lib/aok-wl /usr/lib/aok-wl; do
        if [ -f "$_c/accelerate.sh" ]; then AOKWL_DIR=$_c; break; fi
    done
fi
[ -n "$AOKWL_DIR" ] || { echo "aok-wl-accel: setup.sh cannot find its lib directory" >&2; return 1 2>/dev/null || exit 1; }
unset _s0 _c
for _f in common detect packages accelerate session; do
    # shellcheck disable=SC1090
    . "$AOKWL_DIR/$_f.sh"
done
AOKWL_SRC_DIR=${AOKWL_SRC_DIR:-$AOKWL_DIR/../src}
: "${AOK_WL_LIBDIR:=$AOKWL_DIR}"
export AOK_WL_LIBDIR
unset _f AOKWL_DIR
