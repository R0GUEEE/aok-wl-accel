#!/bin/sh
# shellcheck shell=sh
# aok-wl-accel — per-distro package sets

# aokwl_packages NAME : print the package list for the current PKG/ROOT_ARCH
aokwl_packages() {
    _kind=${1:-stack}
    case "$PKG:$ROOT_ARCH" in
        apt:*)
            case "$_kind" in
                stack) echo "labwc foot waybar wayvnc mesa-vulkan-drivers libgl1-mesa-dri libegl-mesa0 libvulkan1 libwayland-dev libinput-dev libxkbcommon-dev libpam0g-dev xwayland" ;;
                build) echo "build-essential pkg-config meson ninja-build" ;;
                base)  echo "libdrm2 libgbm1" ;;
            esac ;;
        apk:aarch64|apk:x86_64)
            case "$_kind" in
                stack) echo "labwc foot waybar wayvnc mesa-vulkan-virtio mesa-dri-gallium mesa-egl vulkan-loader libwayland-dev libinput-dev libxkbcommon-dev xwayland" ;;
                build) echo "build-base pkgconfig meson ninja" ;;
                base)  echo "libdrm libgbm dbus" ;;
            esac ;;
        apk:*)
            case "$_kind" in
                stack) echo "labwc foot waybar mesa-dri-gallium mesa-egl dbus" ;;
                build) echo "build-base pkgconfig" ;;
                base)  echo "libdrm libgbm" ;;
            esac ;;
        pacman:*)
            case "$_kind" in
                stack) echo "labwc foot waybar mesa vulkan-virtio vulkan-radeon vulkan-swrast wayland libinput libxkbcommon wayland-protocols xorg-xwayland" ;;
                build) echo "base-devel meson ninja pkgconf" ;;
                base)  echo "libdrm libgbm" ;;
            esac ;;
        *)
            echo "" ;;
    esac
}

# aokwl_install_packages ROOT KIND : install the named package set through the root's own package manager
aokwl_install_packages() {
    _root=${1%/}; _kind=${2:-stack}
    _pkgs=$(aokwl_packages "$_kind")
    [ -n "$_pkgs" ] || { warn "no package set for $PKG/$ROOT_ARCH"; return 0; }
    log "installing $_kind packages: $_pkgs"
    [ "${AOKWL_DRY_RUN:-0}" = 1 ] && { note "dry run: package manager not run"; return 0; }
    case "$PKG" in
        apt)
            DEBIAN_FRONTEND=noninteractive run_in_root "$_root" apt-get update -q || true
            DEBIAN_FRONTEND=noninteractive run_in_root "$_root" apt-get install -y -q --no-install-recommends $_pkgs
            ;;
        apk)
            run_in_root "$_root" apk add --no-cache $_pkgs
            ;;
        pacman)
            run_in_root "$_root" pacman -S --needed --noconfirm $_pkgs
            ;;
        *)
            warn "no package manager recognized; install manually: $_pkgs"
            return 0 ;;
    esac
}

# aokwl_stack_present ROOT : are the core binaries there already
aokwl_stack_present() {
    _root=${1%/}
    aokwl_has_bin "$_root" labwc && aokwl_has_bin "$_root" foot
}

# aokwl_cc_in_root ROOT : the root's C compiler, or the host one for cross builds
aokwl_cc_in_root() {
    _root=${1%/}
    for _c in cc gcc clang musl-gcc; do
        if aokwl_has_bin "$_root" "$_c"; then echo "$_c"; return 0; fi
    done
    return 1
}
