#!/bin/sh
# mkrootfs.sh DIR KIND : create a minimal fake rootfs tree for detection tests
# KIND: devuan | alpine | arch | native | bogus
set -eu
D=$1; K=$2
mkdir -p "$D/etc" "$D/usr/bin" "$D/bin" "$D/lib"
case "$K" in
  devuan)
    printf 'ID=devuan\nVERSION_ID=6\n' > "$D/etc/os-release"
    cp "$(command -v tcc 2>/dev/null || true)" /dev/null 2>/dev/null || true
    : > "$D/usr/bin/apt-get"; chmod +x "$D/usr/bin/apt-get"
    # aarch64 ELF loader marker
    printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\267\000' > "$D/lib/ld-linux-aarch64.so.1"
    ;;
  alpine)
    printf '3.24.2\n' > "$D/etc/alpine-release"
    printf 'ID=alpine\nVERSION_ID=3.24.2\n' > "$D/etc/os-release"
    mkdir -p "$D/sbin"; : > "$D/sbin/apk"; chmod +x "$D/sbin/apk"
    : > "$D/sbin/apk"; mkdir -p "$D/sbin"; : > "$D/sbin/apk"; chmod +x "$D/sbin/apk"
    printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\267\000' > "$D/lib/ld-musl-aarch64.so.1"
    ;;
  arch)
    printf 'ID=arch\n' > "$D/etc/os-release"
    : > "$D/usr/bin/pacman"; chmod +x "$D/usr/bin/pacman"
    mkdir -p "$D/lib64"
    printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\076\000' > "$D/lib64/ld-linux-x86-64.so.2" 2>/dev/null || { mkdir -p "$D/lib64"; printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\076\000' > "$D/lib64/ld-linux-x86-64.so.2"; }
    ;;
  native)
    printf 'ID=aok-native\n' > "$D/etc/os-release"
    printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\267\000' > "$D/lib/ld-linux-aarch64.so.1"
    ;;
  bogus)
    printf 'ID=weirdos\n' > "$D/etc/os-release"
    ;;
esac
