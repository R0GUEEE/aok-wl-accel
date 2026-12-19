#!/bin/sh
# shellcheck shell=sh
# aok-wl-accel — single startup file; call as: . /path/to/setup.sh
# The directory is taken from the caller ($1 is not used; BASH_SOURCE is not
# portable) so the file works sourced from any shell.
# Locate the directory this file's siblings live in: the caller's location
# first (bin/aok-wl-* -> ../lib), then the installed location.
aokwl_absdir() { ( CDPATH='' cd -- "$(dirname -- "$1")" 2>/dev/null && pwd ); }
AOKWL_DIR=""
_s0=${0:-}
if [ -n "$_s0" ] && [ -d "$(dirname -- "$_s0")" ]; then
    for _c in "$(dirname -- "$_s0")/../lib" "$(dirname -- "$_s0")"; do
        if [ -f "$_c/accelerate.sh" ]; then AOKWL_DIR=$(aokwl_absdir "$_c/x"); break; fi
    done
fi
if [ -z "$AOKWL_DIR" ]; then
    if [ -f /usr/local/lib/aok-wl/accelerate.sh ]; then AOKWL_DIR=/usr/local/lib/aok-wl; fi
fi
[ -n "$AOKWL_DIR" ] || { echo "aok-wl-accel: setup.sh cannot find its lib directory" >&2; return 1 2>/dev/null || exit 1; }
unset _s0 _c
for _f in common detect packages accelerate session; do
    # shellcheck disable=SC1090
    . "$AOKWL_DIR/$_f.sh"
done
AOKWL_SRC_DIR=${AOKWL_SRC_DIR:-$AOKWL_DIR/../src}
unset _f AOKWL_DIR
