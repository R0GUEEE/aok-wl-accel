#!/bin/sh
# shellcheck shell=sh
# aok-wl-accel — shared shell helpers

aokwl_dir() {
    # aokwl_dir PATH -> the directory PATH lives in, as an absolute path
    ( CDPATH='' cd -- "$(dirname -- "$1")" && pwd )
}

# aokwl_find_program NAME [SKIPDIR...] : first executable NAME on PATH whose
# directory is none of SKIPDIR (absolute). Used to find the real compositor
# behind a bridge wrapper installed beside aok-wl-session.
aokwl_find_program() {
    _fp_name=$1; shift
    _fp_oldifs=$IFS
    IFS=:
    set -f
    for _fp_d in ${PATH:-/usr/local/bin:/usr/bin:/bin}; do
        [ -n "$_fp_d" ] || _fp_d=.
        _fp_p=$_fp_d/$_fp_name
        if [ -f "$_fp_p" ] && [ -x "$_fp_p" ]; then
            _fp_skip=0
            for _fp_s in "$@"; do
                [ "$(aokwl_dir "$_fp_p" 2>/dev/null)" = "$_fp_s" ] && _fp_skip=1
            done
            if [ "$_fp_skip" = 0 ]; then
                IFS=$_fp_oldifs; set +f
                printf '%s\n' "$_fp_p"
                return 0
            fi
        fi
    done
    IFS=$_fp_oldifs; set +f
    return 1
}

log()  { printf '\033[1;36m==>\033[0m \033[1m%s\033[0m\n' "$*" >&2; }
note() { printf '    %s\n' "$*" >&2; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf 'aok-wl-accel: %s\n' "$*" >&2; exit 1; }

# arch_name: normalise uname -m / --arch to the four guest arches
arch_name() {
    case "${1:-$(uname -m)}" in
        aarch64|arm64)   echo aarch64 ;;
        x86_64|amd64)    echo x86_64 ;;
        i[3-6]86|x86)    echo i386 ;;
        riscv64)         echo riscv64 ;;
        *)               echo "${1:-$(uname -m)}" ;;
    esac
}

# libc_name: musl if the root has a musl dynamic loader, else glibc
libc_name() {
    _root=${1:-}
    if [ -e "$_root/lib/ld-musl-aarch64.so.1" ] || [ -e "$_root/lib/ld-musl-x86_64.so.1" ] \
       || [ -e "$_root/lib/ld-musl-i386.so.1" ] || [ -e "$_root/lib/ld-musl-riscv64.so.1" ] \
       || [ -e "$_root/lib/libc.musl-aarch64.so.1" ] || [ -e "$_root/lib/libc.musl-x86_64.so.1" ]; then
        echo musl
    elif [ -e "$_root/lib/ld-linux-aarch64.so.1" ] || [ -e "$_root/lib64/ld-linux-x86-64.so.2" ] \
       || [ -e "$_root/lib/ld-linux.so.2" ] || [ -e "$_root/lib/ld-linux-riscv64-lp64d.so.1" ]; then
        echo glibc
    elif [ -z "$_root" ] && [ -d /lib/musl ] 2>/dev/null; then
        echo musl
    else
        echo glibc
    fi
}

# run_in_root ROOT CMD... : chroot when possible, otherwise plain execution
run_in_root() {
    _r=$1; shift
    if [ -z "$_r" ] || [ "$_r" = / ]; then
        "$@"
    elif [ "$(id -u)" = 0 ] && command -v chroot >/dev/null 2>&1; then
        chroot "$_r" "$@"
    else
        "$@"
    fi
}

# aok_wl_paths ROOT : fill the install-location variables for a target root.
# AOKWL_APP=1 selects application-directory layout: no etc/ is created, the
# marker and profile snippet live beside the runtime under the prefix.
aok_wl_paths() {
    TARGET_ROOT=${1:-}
    TARGET_ROOT=${TARGET_ROOT%/}
    PREFIX=${AOK_WL_PREFIX:-/usr/local}
    [ "$PREFIX" = / ] && PREFIX=""
    WL_DIR="$TARGET_ROOT$PREFIX/lib/aok-wl"
    WL_BIN="$TARGET_ROOT$PREFIX/bin"
    WL_SHARE="$TARGET_ROOT$PREFIX/share/aok-wl"
    if [ "${AOKWL_APP:-0}" = 1 ]; then
        WL_MARKER="$TARGET_ROOT$PREFIX/lib/aok-wl-accel.marker"
        WL_PROFILE="$WL_DIR/aok-wl.sh"
    else
        WL_MARKER="$TARGET_ROOT/etc/aok-wl-accel"
        WL_PROFILE="$TARGET_ROOT/etc/profile.d/aok-wl.sh"
    fi
    WL_HOST_CONF="$TARGET_ROOT/etc/aok-wl-host"
    : "$WL_HOST_CONF"
    : "$WL_PROFILE"
    [ "${AOKWL_NO_MKDIR:-0}" = 1 ] && return 0     # dry run: compute paths only
    mkdir -p "$WL_DIR" "$WL_BIN" "$WL_SHARE" "$WL_MARKER"
    if [ "${AOKWL_APP:-0}" != 1 ]; then
        mkdir -p "$TARGET_ROOT/etc/profile.d" 2>/dev/null || true
    fi
}
