#!/bin/sh
# shellcheck shell=sh
# aok-wl-accel — rootfs inspection

# aokwl_detect_root ROOT : fills DISTRO, PKG, ROOT_ARCH, ROOT_LIBC
aokwl_detect_root() {
    _root=${1:-}
    _root=${_root%/}
    DISTRO=unknown
    if [ -r "$_root/etc/os-release" ]; then
        # shellcheck disable=SC1090
        DISTRO=$(. "$_root/etc/os-release" 2>/dev/null; echo "${ID:-unknown}")
    elif [ -r "$_root/etc/alpine-release" ]; then
        DISTRO=alpine
    elif [ -r "$_root/etc/debian_version" ]; then
        DISTRO=debian
    elif [ -r "$_root/etc/arch-release" ]; then
        DISTRO=arch
    fi
    case "$DISTRO" in
        alpine)                    PKG=apk ;;
        devuan|debian|ubuntu|*)    PKG="" ;;
    esac
    # package manager: presence of the binary in the root wins over os-release
    if [ -x "$_root/sbin/apk" ] || [ -x "$_root/usr/sbin/apk" ] || [ -x "$_root/bin/apk" ]; then
        PKG=apk
    elif [ -x "$_root/usr/bin/pacman" ]; then
        PKG=pacman
    elif [ -x "$_root/usr/bin/apt-get" ]; then
        PKG=apt
    fi
    [ -n "$PKG" ] || PKG=none

    # architecture: ELF header of the root's ld.so or first /bin program
    ROOT_ARCH=""
    for _f in "$_root/bin/busybox" "$_root/usr/bin/env" "$_root/bin/sh" "$_root/usr/bin/apt-get" \
              "$_root/lib/ld-musl-"*.so.1 "$_root/lib/ld-linux"*.so.* "$_root/lib64/ld-linux"*.so.*; do
        [ -e "$_f" ] || continue
        ROOT_ARCH=$(aokwl_elf_arch "$_f") && [ -n "$ROOT_ARCH" ] && break
    done
    [ -n "$ROOT_ARCH" ] || ROOT_ARCH=$(arch_name)
    ROOT_LIBC=$(libc_name "$_root")
    : "$ROOT_LIBC"
}

# aokwl_elf_arch FILE : e_machine of an ELF file as an arch_name.
# Reads the header into a shell variable with od, never into a pipeline (GNU
# grep on piped input hangs on some iSH builds).
aokwl_elf_arch() {
    [ -r "$1" ] || return 1
    [ "$(od -N 4 -An -tx1 -v "$1" 2>/dev/null | tr -d ' \n')" = 7f454c46 ] || return 1
    # e_machine: 16-bit word at offset 18. od -tu2 decodes in host byte order;
    # this runs on the target (or on a host of the same endianness) so the
    # target's own header reads correctly either way.
    m=""
    m=$(od -j 18 -N 2 -An -tu2 -v "$1" 2>/dev/null | tr -dc '0-9')
    case "$m" in ""|*[!0-9]*) return 1 ;; esac
    case "$m" in
        183) echo aarch64 ;;
        62)  echo x86_64 ;;
        3)   echo i386 ;;
        243) echo riscv64 ;;
        40)  echo armhf ;;
        *)   echo "elf$m" ;;
    esac
}

# aokwl_has_bin ROOT NAME : a program exists in the root's PATH dirs
aokwl_has_bin() {
    _root=${1%/}; _n=$2
    for _d in "$_root/usr/local/bin" "$_root/usr/bin" "$_root/bin" "$_root/usr/sbin" "$_root/sbin"; do
        [ -x "$_d/$_n" ] && return 0
    done
    return 1
}

aokwl_distro_label() {
    case "$PKG" in
        apt)    echo "Devuan/Debian (apt)" ;;
        apk)    echo "Alpine (apk)" ;;
        pacman) echo "Arch (pacman)" ;;
        *)      echo "generic root ($DISTRO)" ;;
    esac
}
