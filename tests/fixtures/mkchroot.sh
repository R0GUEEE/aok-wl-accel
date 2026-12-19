#!/bin/sh
# mkchroot.sh DIR : a busybox root that can be chrooted into (host musl only)
set -eu
D=$1
mkdir -p "$D/bin" "$D/sbin" "$D/etc" "$D/usr/bin" "$D/lib" "$D/tmp" "$D/proc" "$D/dev"
cp /bin/busybox "$D/bin/busybox"
for a in sh ash ls cat sed grep od tr mkdir rmdir rm cp mv install head tail wc cut sort uniq \
         dirname basename printf echo test env mktemp date id uname chmod ln pwd find; do
    ln -sf busybox "$D/bin/$a"
done
cp /lib/ld-musl-aarch64.so.1 "$D/lib/" 2>/dev/null || true
ln -sf ld-musl-aarch64.so.1 "$D/lib/libc.musl-aarch64.so.1" 2>/dev/null || true
printf '3.24.2\n' > "$D/etc/alpine-release"
printf 'ID=alpine\nVERSION_ID=3.24.2\n' > "$D/etc/os-release"
: > "$D/sbin/apk"; chmod +x "$D/sbin/apk"
