#!/bin/sh
# detection: distro, package manager, arch, libc from a rootfs tree
set -u
cd "$(dirname -- "$0")/.." || exit 1
. ./lib/common.sh; . ./lib/detect.sh; . ./lib/packages.sh; . ./lib/accelerate.sh; . ./lib/session.sh
fail=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }
T=$(mktemp -d)
for k in devuan alpine arch native bogus; do
    rm -rf "${T:?}/$k"; sh tests/fixtures/mkrootfs.sh "$T/$k" "$k"
    aokwl_detect_root "$T/$k"
    case "$k" in
      devuan) ck "$k pkg" "$PKG" apt; ck "$k arch" "$ROOT_ARCH" aarch64; ck "$k libc" "$ROOT_LIBC" glibc ;;
      alpine) ck "$k pkg" "$PKG" apk; ck "$k arch" "$ROOT_ARCH" aarch64; ck "$k libc" "$ROOT_LIBC" musl ;;
      arch)   ck "$k pkg" "$PKG" pacman; ck "$k arch" "$ROOT_ARCH" x86_64; ck "$k libc" "$ROOT_LIBC" glibc ;;
      native) ck "$k pkg" "$PKG" none; ck "$k arch" "$ROOT_ARCH" aarch64 ;;
      bogus)  ck "$k pkg" "$PKG" none ;;
    esac
    ck "$k has labwc" "$(aokwl_has_bin "$T/$k" labwc && echo y || echo n)" n
done
ck "arch_name arm64" "$(arch_name arm64)" aarch64
ck "arch_name i686" "$(arch_name i686)" i386
ck "pkg list devuan" "$(PKG=apt ROOT_ARCH=aarch64 aokwl_packages stack | wc -w | tr -d ' ')" "13"
_a64=$(PKG=apk ROOT_ARCH=aarch64 aokwl_packages stack)
case " $_a64 " in *" mesa-vulkan-virtio "*) echo "ok   alpine aarch64 has virtio" ;; *) echo "FAIL alpine aarch64 missing virtio"; fail=$((fail+1)) ;; esac
# riscv64 Alpine has no Venus driver: the list must not carry it
_riscv=$(PKG=apk ROOT_ARCH=riscv64 aokwl_packages stack)
case "$_riscv" in *mesa-vulkan-virtio*) echo "FAIL riscv64 alpine should not ask for virtio"; fail=$((fail+1)) ;; *) echo "ok   alpine riscv64 omits virtio" ;; esac
_pm=$(PKG=pacman ROOT_ARCH=aarch64 aokwl_packages stack)
case " $_pm " in *" mesa "*) echo "ok   pacman has mesa" ;; *) echo "FAIL pacman missing mesa"; fail=$((fail+1)) ;; esac
rm -rf "$T"
[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
