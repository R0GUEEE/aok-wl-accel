#!/bin/sh
# aokwl-install.sh — standalone installer for aok-wl-accel (single file, no repo)
#
# Installs the Wayland accelerator framework into a rootfs image, a chroot, a
# Termux prefix, or any directory that looks like a Linux root (has etc/ and
# a bin/ or usr/bin/). Does not need the aok-wl-accel source tree: the runtime
# scripts, the two C sources and the launchers are embedded below.
#
#   sh aokwl-install.sh --rootfs /path/to/rootfs [options]
#   sh aokwl-install.sh --app /var/minis/workspace/myapp   # inside an app dir
#   sh aokwl-install.sh                                     # this root
#   sh aokwl-install.sh --rootfs / --uninstall
#   sh aokwl-install.sh --list                              # what is inside
#
# Options:
#   --rootfs DIR      target root (default: / — the root you are in)
#   --prefix DIR      prefix inside the root for bin/lib/share (default /usr/local)
#   --app DIR         an existing application directory: its own bin/ and lib/
#                     receive the framework (equivalent to --rootfs DIR --prefix /)
#   --arch ARCH       aarch64|x86_64|i386|riscv64 (default: read from the root's ELF)
#   --no-packages     do not run the root's package manager
#   --shims-only      install only the accelerators + runtime, not the stack
#   --no-shims        skip building the accelerator objects
#   --aok-bridge      install the AOK bridge even if the rootfs is not marked as
#                     an AOK root: compositor wrappers (labwc/sway/wayfire ->
#                     aok-wl-compositor -> aok-wl-session) and a patch to a
#                     rootfs copy of start-wayland.sh so AOK's desktop start
#                     runs through the installed aok-wl-session
#   --no-bridge       do not install the AOK bridge (auto: when the rootfs has
#                     /AOK/tools, /etc/aok-*, or a start-wayland.sh)
#   --host-socket PATH  record a native Darwin Wayland host socket (AOKWayland
#                     framework on iOS) in /etc/aok-wl-host: aok-wl-session then
#                     exports WAYLAND_DISPLAY=PATH for clients in this rootfs
#                     instead of starting a guest compositor
#   --force           rebuild shims even when present, reinstall packages
#   --uninstall       remove everything this script installed into the root
#   --dry-run         print what would happen
#   --quiet           less output
#   --list            print the embedded file list and exit
#   --help
#
# Environment: AOK_WL_PREFIX, AOK_WL_ROOTFS, AOK_WL_ARCH, AOK_WL_DRY_RUN=1
set -u

# ===== aok-wl-accel: lib/common.sh =====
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

# ===== aok-wl-accel: lib/detect.sh =====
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

# ===== aok-wl-accel: lib/packages.sh =====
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

# ===== aok-wl-accel: lib/accelerate.sh =====
# aok-wl-accel — accelerator objects: pixman shim, release guard, GPU probe

AOKWL_SRC_DIR=${AOKWL_SRC_DIR:-$(aokwl_dir "$0")/src}
AOKWL_SH_SRC=${AOKWL_SH_SRC:-$(aokwl_dir "$0")/lib}

# aokwl_build_so ROOT OUT SRC [FLAGS...] : build a shared object with the root's
# compiler (via chroot) when it has one, else the host's compiler. A host build
# is tagged with its own arch so the doctor can tell the two apart.
aokwl_build_so() {
    _root=${1%/}; _out=$2; _src=$3; shift 3
    _cc=$(aokwl_cc_in_root "$_root" || true)
    if [ -n "$_root" ] && [ -n "$_cc" ] && [ "$ROOT_ARCH" = "$(arch_name)" ]; then
        _bn=$(basename "$_src")
        _rc=$(run_in_root "$_root" "$_cc" -O2 -fPIC -shared -o "$_out.tmp" "/usr/local/lib/aok-wl/src/$_bn" "$@" 2>&1) || {
            warn "in-root build failed: $_rc"; return 1; }
        mv "$_out.tmp" "$_out"; return 0
    fi
    _cc=$(command -v cc || command -v gcc || command -v clang || true)
    [ -n "$_cc" ] || { warn "no C compiler available to build $(basename "$_src")"; return 1; }
    if [ "$ROOT_ARCH" != "$(arch_name)" ]; then
        if ! command -v zig >/dev/null 2>&1; then
            warn "cross-build for $ROOT_ARCH needs zig (or build inside the root); skipping $(basename "$_src")"
            return 1
        fi
        "$_cc" -target "${ROOT_ARCH}-linux-musl" -O2 -fPIC -shared -o "$_out.tmp" "$_src" "$@"             || { rm -f "$_out.tmp"; return 1; }
    else
        "$_cc" -O2 -fPIC -shared -o "$_out.tmp" "$_src" "$@" || { rm -f "$_out.tmp"; return 1; }
    fi
    mv "$_out.tmp" "$_out"
    return 0
}

# aokwl_build_shims ROOT : build pixman shim + release guard into WL_DIR
aokwl_build_shims() {
    _root=${1%/}
    rc=0
    log "building the pixman accelerator shim"
    if aokwl_build_so "$_root" "$WL_DIR/libaok-pixman.so" "$AOKWL_SRC_DIR/pixman_shim.c" -ldl -lpthread; then
        :
    else
        warn "pixman shim did not build"
        rc=1
    fi
    log "building the Wayland buffer release guard"
    if aokwl_build_so "$_root" "$WL_DIR/libaok-wl-release-guard.so" "$AOKWL_SRC_DIR/wl_release_guard.c" -ldl -lpthread; then
        :
    else
        warn "release guard did not build"
        rc=1
    fi
    return $rc
}

# aokwl_install_bundled ROOT : take prebuilt shims from /AOK/bundled/<libc>-<arch> when the root cannot compile
aokwl_install_bundled() {
    _root=${1%/}
    _b=$_root/AOK/bundled/$ROOT_LIBC-$ROOT_ARCH
    [ -d "$_b" ] || return 1
    _got=0
    for _p in "libaok-pixman.so:libish-pixman.so" "libaok-wl-release-guard.so:libish-wl-release-guard.so"; do
        _dst=${_p%%:*}; _src=${_p##*:}
        if [ -f "$_b/$_src" ]; then cp "$_b/$_src" "$WL_DIR/$_dst" && _got=1; fi
    done
    [ "$_got" = 1 ]
}

# aokwl_gpu_probe ROOT : prints "gpu" when /dev/dri/renderD128 answers a Vulkan probe, else "software"
aokwl_gpu_probe() {
    _root=${1%/}
    [ -c "$_root/dev/dri/renderD128" ] || { echo "software"; return 0; }
    if aokwl_has_bin "$_root" eglinfo; then
        _out=$(LIBGL_ALWAYS_SOFTWARE=0 MESA_LOADER_DRIVER_OVERRIDE=zink \
            run_in_root "$_root" eglinfo -B -p surfaceless 2>/dev/null || true)
        case "$_out" in
            *llvmpipe*|*softpipe*) echo "software" ;;
            *Mesa*) echo "gpu" ;;
            *) echo "software" ;;
        esac
    else
        echo "gpu"   # render node present, no probe tool: let the compositor try the GPU
    fi
}

# aokwl_select_renderer ROOT WANT : "auto" resolved from the probe
aokwl_select_renderer() {
    _want=${2:-auto}
    case "$_want" in
        gpu)      echo gpu ;;
        pixman|software) echo pixman ;;
        auto|*)
            [ "$(aokwl_gpu_probe "${1:-}")" = gpu ] && echo gpu || echo pixman ;;
    esac
}

# aokwl_session_env RENDERER [ROOT] : print the env assignments a session uses
aokwl_session_env() {
    _r=$1; _root=${2:-}
    echo "AOK_WL_RENDERER=$_r"
    if [ "$_r" = gpu ]; then
        echo "WLR_RENDERER=gles2"
        echo "MESA_LOADER_DRIVER_OVERRIDE=zink"
        echo "LIBGL_ALWAYS_SOFTWARE=0"
    else
        echo "WLR_RENDERER=pixman"
        echo "LIBGL_ALWAYS_SOFTWARE=1"
    fi
    # $ORIGIN-relative preload path: works in any rootfs at any prefix
    echo "LD_PRELOAD=\$AOK_WL_LIBDIR/libaok-wl-release-guard.so:\$AOK_WL_LIBDIR/libaok-pixman.so"
}

# ===== aok-wl-accel: lib/session.sh =====
# aok-wl-accel — session launcher logic (used by bin/aok-wl-session)

# aokwl_session_setup RENDERER : export the session env; returns the renderer used
aokwl_session_setup() {
    _r=${1:-auto}
    : "${AOK_WL_LIBDIR:=/usr/local/lib/aok-wl}"
    _uid=$(id -u 2>/dev/null || echo 0)
    : "${XDG_RUNTIME_DIR:=/tmp/aok-wl-$_uid}"
    mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
    export XDG_RUNTIME_DIR
    export XDG_SESSION_TYPE=wayland
    export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0}
    export AOK_WL_LIBDIR

    case "$_r" in
        auto) : ;;
        gpu)  AOK_WL_RENDERER=gpu ;;
        pixman|software) AOK_WL_RENDERER=pixman ;;
    esac
    : "${AOK_WL_RENDERER:=pixman}"
    export AOK_WL_RENDERER

    if [ "$AOK_WL_RENDERER" = gpu ]; then
        export WLR_RENDERER=${WLR_RENDERER:-gles2}
        export MESA_LOADER_DRIVER_OVERRIDE=${MESA_LOADER_DRIVER_OVERRIDE:-zink}
        export LIBGL_ALWAYS_SOFTWARE=0
    else
        export WLR_RENDERER=${WLR_RENDERER:-pixman}
        export LIBGL_ALWAYS_SOFTWARE=1
    fi

    # preload the accelerator objects when they exist; never fail a session on
    # a missing one. A shim already in LD_PRELOAD (AOK's bundled libish-*.so,
    # or ours from an enclosing session) is not added a second time: two
    # interposers of pixman/wl_proxy in one process only duplicate the work.
    _pre=""
    case ":${LD_PRELOAD:-}:" in
        *ish-wl-release-guard*|*aok-wl-release-guard*) ;;
        *) [ -f "$AOK_WL_LIBDIR/libaok-wl-release-guard.so" ] && _pre="$_pre:$AOK_WL_LIBDIR/libaok-wl-release-guard.so" ;;
    esac
    case ":${LD_PRELOAD:-}:" in
        *ish-pixman*|*aok-pixman*) ;;
        *) [ -f "$AOK_WL_LIBDIR/libaok-pixman.so" ] && _pre="$_pre:$AOK_WL_LIBDIR/libaok-pixman.so" ;;
    esac
    _pre=${_pre#:}
    if [ -n "$_pre" ] && [ "${AOK_WL_DISABLE_SHIMS:-0}" != 1 ]; then
        export LD_PRELOAD="$_pre${LD_PRELOAD:+:$LD_PRELOAD}"
    fi
    printf '%s\n' "$AOK_WL_RENDERER"
}

# aokwl_host_socket : the native Darwin Wayland host's socket path, when the
# app/rootfs provides one. AOK_WL_HOST_SOCKET wins; then the first line of
# AOK_WL_HOST_CONF (/etc/aok-wl-host, written by aokwl-install --host-socket).
aokwl_host_socket() {
    if [ -n "${AOK_WL_HOST_SOCKET:-}" ]; then
        printf '%s\n' "$AOK_WL_HOST_SOCKET"
        return 0
    fi
    _hc=${AOK_WL_HOST_CONF:-/etc/aok-wl-host}
    if [ -r "$_hc" ]; then
        _hs=$(sed -n '1p' "$_hc" 2>/dev/null | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^SOCKET=//')
        if [ -n "$_hs" ]; then
            printf '%s\n' "$_hs"
            return 0
        fi
    fi
    return 1
}

# aokwl_session_setup_host SOCKET : environment for clients of the native
# Darwin host (any rootfs: nothing but libwayland-client is needed there).
aokwl_session_setup_host() {
    _hsock=$1
    case "$_hsock" in
        /*) ;;
        *) _uid=$(id -u 2>/dev/null || echo 0); : "${XDG_RUNTIME_DIR:=/tmp/aok-wl-$_uid}"; _hsock="$XDG_RUNTIME_DIR/$_hsock" ;;
    esac
    _huid=$(id -u 2>/dev/null || echo 0)
    : "${XDG_RUNTIME_DIR:=/tmp/aok-wl-$_huid}"
    mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
    export XDG_RUNTIME_DIR
    export XDG_SESSION_TYPE=wayland
    export WAYLAND_DISPLAY="$_hsock"
    export AOK_WL_HOST=darwin
    printf '%s\n' "$_hsock"
}

# aokwl_session_ready : write the ready marker the app polls
aokwl_session_ready() {
    _f=${AOK_WL_READY_FILE:-$XDG_RUNTIME_DIR/aok-wl.ready}
    printf '%s\n' "${WAYLAND_DISPLAY:-wayland-0}" > "$_f"
    printf '%s\n' "$_f"
}

# ===== aok-wl-accel: lib/bridge.sh =====
# aok-wl-accel — AOK-Workstation bridge
#
# AOK's /AOK filesystem comes from the app and is read-only, so the desktop
# script the app runs (sh /AOK/tools/start-wayland.sh) cannot be edited in a
# rootfs. The bridge reaches it from the rootfs side instead:
#
#   1. compositor wrappers: <prefix>/bin/aok-wl-compositor, with symlinks
#      labwc/sway/wayfire where those exist. start-wayland.sh runs the
#      compositor by name on PATH (/usr/local/bin is ahead of /usr/bin in the
#      session PATH), so the wrapper runs the installed aok-wl-session, which
#      sets the renderer/accelerator environment and execs the real binary.
#   2. a rootfs copy of start-wayland.sh (if the rootfs carries one) is
#      patched in place: after "set -- $COMPOSITOR_CMD" the spawn is wrapped
#      in the installed aok-wl-session. The original is kept as
#      <file>.aokwl-orig and restored by --uninstall.
#
# State: <prefix>/lib/aok-wl/aok-bridge.state, lines WRAPPER=<name> and
# PATCHED=<path relative to the root>.

AOKWL_BRIDGE_NAMES="labwc sway wayfire"

# aokwl_is_aok_root ROOT : prints what marks the tree as an AOK root
aokwl_is_aok_root() {
    _br=${1%/}
    for _bm in AOK/tools etc/aok-desktop.conf etc/aok-binds etc/aok-companion-root \
               etc/aok-wayland-root etc/aok-locale etc/aok-gpu.conf etc/aok-games.conf; do
        if [ -e "$_br/$_bm" ]; then echo "$_bm"; return 0; fi
    done
    return 1
}

# aokwl_find_startwayland ROOT : relative paths of start-wayland.sh copies
aokwl_find_startwayland() {
    _br=${1%/}
    for _bm in AOK/tools/start-wayland.sh usr/local/bin/start-wayland.sh \
               usr/local/share/aok/tools/start-wayland.sh \
               usr/local/lib/aok/tools/start-wayland.sh \
               opt/AOK/tools/start-wayland.sh usr/share/aok/tools/start-wayland.sh; do
        [ -f "$_br/$_bm" ] && echo "$_bm"
    done
}

# aokwl_bridge_patch_file FILE SESSION_PATH : idempotent insertion after the
# "set -- $COMPOSITOR_CMD" line of AOK's start_compositor(). One awk pass does
# both the detection and the rewrite (GNU grep on a file has hung in iSH's
# fakefs before, so the shell tools here are only awk and test).
#   exit 0 patched, 4 already patched, 3 anchor not found
aokwl_bridge_patch_file() {
    _bp_f=$1; _bp_s=$2
    awk -v sp="$_bp_s" -v tmp="$_bp_f.aokwl-new" '
        BEGIN { tab = sprintf("%c", 9) }
        {
            n++; lines[n] = $0
            if (index($0, "# >>> aok-wl-accel bridge >>>") > 0) seen = 1
            t = $0; gsub(tab, " ", t); sub(/^ +/, "", t); sub(/ +$/, "", t)
            if (t == "set -- $COMPOSITOR_CMD") anchor = n
        }
        END {
            if (seen) exit 4
            if (anchor == 0) exit 3
            for (i = 1; i <= n; i++) {
                print lines[i] > tmp
                if (i != anchor) continue
                ind = substr(lines[i], 1, index(lines[i], "set -- ") - 1)
                print ind "# >>> aok-wl-accel bridge >>>" > tmp
                print ind "if [ -x \"" sp "\" ] && [ \"${AOK_WL_BRIDGE_OFF:-0}\" != 1 ]; then" > tmp
                print ind "    _aokwl_prog=${1:-labwc}" > tmp
                print ind "    [ $# -gt 0 ] && shift" > tmp
                print ind "    set -- \"" sp "\" --compositor \"${_aokwl_prog##*/}\" -- \"$@\"" > tmp
                print ind "fi" > tmp
                print ind "# <<< aok-wl-accel bridge <<<" > tmp
            }
            close(tmp)
            exit 0
        }' "$_bp_f" 2>/dev/null
    _bp_rc=$?
    case "$_bp_rc" in
        0)
            [ -f "$_bp_f.aokwl-orig" ] || cp -p "$_bp_f" "$_bp_f.aokwl-orig" || { rm -f "$_bp_f.aokwl-new"; return 1; }
            mv -f "$_bp_f.aokwl-new" "$_bp_f" && return 0
            return 1 ;;
        4)
            rm -f "$_bp_f.aokwl-new"; return 0 ;;
        *)
            rm -f "$_bp_f.aokwl-new"
            warn "no 'set -- \$COMPOSITOR_CMD' in $_bp_f: not an AOK start-wayland.sh, or changed; not patched"
            return 1 ;;
    esac
}

# aokwl_bridge_install ROOT COMPOSITOR_SRC : install wrappers and patch copies
aokwl_bridge_install() {
    _bi_r=${1%/}; _bi_src=$2
    _bi_st="$WL_DIR/aok-bridge.state"
    _bi_session="${PREFIX:-}/bin/aok-wl-session"
    [ -f "$_bi_src" ] || { warn "bridge: $_bi_src missing; wrappers not installed"; return 1; }
    install -m 0755 "$_bi_src" "$WL_BIN/aok-wl-compositor" || return 1
    : > "$_bi_st"
    _bi_w=""
    for _bi_n in $AOKWL_BRIDGE_NAMES; do
        _bi_real=0
        for _bi_d in usr/bin bin usr/games usr/local/games; do
            [ -x "$_bi_r/$_bi_d/$_bi_n" ] && { _bi_real=1; break; }
        done
        [ "$_bi_real" = 1 ] || continue
        if [ -e "$WL_BIN/$_bi_n" ] && [ ! -L "$WL_BIN/$_bi_n" ]; then
            warn "bridge: $WL_BIN/$_bi_n exists and is not a wrapper; left alone"
            continue
        fi
        ln -sf aok-wl-compositor "$WL_BIN/$_bi_n" && echo "WRAPPER=$_bi_n" >> "$_bi_st" && _bi_w="$_bi_w $_bi_n"
    done
    [ -n "$_bi_w" ] && log "bridge: compositor wrappers:$_bi_w"
    _bi_p=0
    for _bi_rel in $(aokwl_find_startwayland "$_bi_r"); do
        if aokwl_bridge_patch_file "$_bi_r/$_bi_rel" "$_bi_session"; then
            echo "PATCHED=$_bi_rel" >> "$_bi_st"
            log "bridge: patched $_bi_rel (spawns through $_bi_session)"
            _bi_p=$((_bi_p + 1))
        fi
    done
    [ "$_bi_p" = 0 ] && note "bridge: no start-wayland.sh in the rootfs; AOK's own script uses the wrappers on PATH"
    return 0
}

# aokwl_bridge_remove ROOT : restore patched scripts, remove wrappers and state
aokwl_bridge_remove() {
    _rx_r=${1%/}
    _rx_st="$WL_DIR/aok-bridge.state"
    [ -f "$_rx_st" ] || { rm -f "$WL_BIN/aok-wl-compositor" 2>/dev/null; return 0; }
    while IFS= read -r _rx_l; do
        case "$_rx_l" in
            WRAPPER=*)
                _rx_n=${_rx_l#WRAPPER=}
                if [ -L "$WL_BIN/$_rx_n" ]; then
                    case "$(readlink "$WL_BIN/$_rx_n" 2>/dev/null)" in
                        *aok-wl-compositor*) rm -f "$WL_BIN/$_rx_n" ;;
                    esac
                fi ;;
            PATCHED=*)
                _rx_p=$_rx_r/${_rx_l#PATCHED=}
                if [ -f "$_rx_p.aokwl-orig" ]; then
                    mv -f "$_rx_p.aokwl-orig" "$_rx_p"
                    note "bridge: restored ${_rx_l#PATCHED=}"
                elif [ -f "$_rx_p" ]; then
                    awk '/# >>> aok-wl-accel bridge >>>/{skip=1; next}
                         /# <<< aok-wl-accel bridge <<</{skip=0; next}
                         !skip' "$_rx_p" > "$_rx_p.aokwl-new" && mv -f "$_rx_p.aokwl-new" "$_rx_p"
                fi ;;
        esac
    done < "$_rx_st"
    rm -f "$_rx_st"
    rm -f "$WL_BIN/aok-wl-compositor"
}

# ===== aok-wl-accel: embedded payload =====
aokwl_payload_extract() {
    aokwl_emit() {
        if command -v base64 >/dev/null 2>&1; then
            printf "%s" "$2" | base64 -d 2>/dev/null | gzip -dc > "$AOKWL_PAYLOAD_DIR/$1" 2>/dev/null || {
                echo "aokwl-install: embedded payload $1 could not be decoded" >&2; return 1; }
        else
            echo "aokwl-install: base64 is not available to unpack the embedded payload" >&2; return 1
        fi
    }
    mkdir -p "$AOKWL_PAYLOAD_DIR" || return 1
    aokwl_emit 'setup.sh' 'H4sIAAAAAAACA6VUwW7aQBC9+yumDiIg1RhyK4hIKTk0KlKrpFIPVWStd8dhxbKLdtcBSpD6Ef3CfklnbQJGLb3UJ+/Mm+c3b2d88SbNpU7dLLoAN0Ol+Az5vH4dV1Fm5slKJYxzVPDrx09wUj8pBOeZ9eUSCqlwBM6UlqOAfAN+hqBYqYnJOmC6DqLzrkd0U8MZHSqUkBa5N3YD0jvizRVRw8KIUhFCyWcEqYegce3Bm6qEM6XQEk/H4tLQdzam9EMIPfR6qZJ5923A6QosNYkkvNjjoLO0WMh1wKV1X8SUo5MCYZ8ipiaFwIKVyr9SgQrypdG9iOpXKmO5oy46XdhCBya3n2++fBhfXgIXkCQQtzqU1GyB9WkQd2O4uk4FPqe6JLZ2G5YrAd0R7KKbTx+/TrPbu/txHEeZ649b2/4w2UWygG+QaCqnYAyPoYgC4g/2kCb+x1GlPgJ6CmMh4yT+7+C9ZfE/s3ujzoDiEQhTfSs8tdYiJHlaTQxauu2emx10wbHPVqfpYV20jsmM3CKbj2iyKmJhNEb0XpN/J9yB4ly3aelsGq5KNTrYRw/n/1Ge8XMq93fVlAgvLzQeyGcG4uY2DcEhbRB9g8Zaa+OJi7Yl7AKpPG5HDNftqxFYAlsNg5MJImpcSw+DMEKlJkKgeyEbosqNIrjBzWJhNI2yJz5YMj5nT7Rfxy5Jh3M01AdHTv4FQjqWKxw/TAb9d/0q32t2mLayIvgUVRbU4Yf7SW3U9uQ8TBplNF7O8l00JLIAyyg+vXsfYOMjbBdHuF4a6+EE8tprcbyV6DeGvpkDzAQAAA=='
    aokwl_emit 'session.sh' 'H4sIAAAAAAACA81XX2/bNhB/96e4Kl4dZ1WU9FGGCri12xp148LOlgVpKtASFXGWRYGU4qaJgX2IfcJ9kh0p2pL/pEiAPcwPkXS8+/HuePfj5eCFM2WpI+PGAciYJkkQ02BWvnpaSvjMXiQ2CQKawD9//Q2SSsl4CgkpUtQWkPAbFsBhIWkI0ztQeMbIqLYbJc4i8Y0En3mRwbh/1uuP+2NwgX7PuMghj+l6A5redkCgokilXhA0DanAHdVWjT2Ah224bwD+fOE1709dmxQ5X2qJC1bzvjv65F8M/eHgbW8wdj2nkMJJeEASJ2FT4/TSKhEKFnrNQxaCXcDrN05Ib520SBJ4eAAaxBxO2hXuH70P/vi3s/PB575fIufzbJWEpoIyqPNZyATYGRpt2Vjbm+SioNrGZGZLf3tp0p9MBqMz//zyS99bkLuEpGFd56J7Oeye9dB08mXYvcT0bElc21jZJ8u64UbOGnolIJJiBL6wgKVaon4q123MR6ezFt1kRRtWCKvD9lBaV8rY9zlJHySP8gURtL2jXyqsTKgkwc6JrnRdo2zSvRnCSqkMgkVwhQhbaxZ4ymu47qiKq4JbZXE4rvzCFNY+XfsmofL1ctvkc3/S9YejLir5vfHgd3yM8M940Osjwk9WXfsHS2c7eHgQH4Z+d4jHN/Eno/fnF91x3zsp400kfZbLJltP2+NUq0WszN8BZIImnIS6NTU9UEFyLoBP/6RBLmGBCVSLdwjLZN6BlN5i80aEJUDWXc5TA0dgzlCU3qCIHkMXSYjNgSSCkvAOCw2GPf/LuK+SBYd4bC0J0yINE2Qd7F4mY/voWPJXBk35UQgJkeAIosgkSLhGX5ESMAkpz4GEIUIohwKeYjRsTl3IF9wAsTSnIuOSIhiPTLU6yDyZ4N+1X+gu5oIHiIvvyR2ERZawgORUp2bBxey45BTMmGdZtR5ym/dVVK69dDc66kgFhQyCeaaobt8URIRHD0eGWDbF7XpP4dcV2FFV32X7KprbZ4x5s+AaXr40LjbVw32G7XZvPjm6Mp0mJvPxnEhKk+f4X7PY9lobN+/V48BdVixhp1BCmk2uasyD7Nl9O+z7k4+DzxMXudOCFx6cPkYgVT6Mlxsp+tVtVl+Gw7DfNEsKLMQIWr/Ir2lrD281ltUlG3OZ+5IHM5ojS6oaTEnObin0iFhgwV6URA9KD7vIaGYkj1+tm1aBZZkjOM8jqcr7loVUmtYs9/44mpwjO7z71D8HhJVlxHq/iAmZY1tiZ/AIoeoW70Zn7+HQoXmwuiGVH7izYHmO9jhC6DBshMwJXoa2VrBLN9vHjZ0g19d+dVr3uz5iAVo7x/JIWmtm1lq3HEXgpH4sfhx4m5up8Fx7O7x6NQlVTXGw64wfSxw51BiFMbROs9ZKcWM0wMkA7BBaX0ULP7Q2hZZ0vl1duTIjAXWvr48cp2XEdWmzEn8ro/NQ0l47UKv2WO76ty9hSnFDYSNLtUyZh1k+rdfrxgynDxZMWblqCGSCp3Oa5hAhqQcJw1dNxVVhI5IpbW18SNI7KCvXVRQfK9qfFqogp6shp8TRdwCl6gJANBw+jhuPuVTNlrGqOq95ujELaeEGvzk7RPaEmbLz9IGys/JkZ5Z01u7sMFz8H4618f9xrl0fxZ4BUPWnF+pCaTxSy9pyT2mWQ4irSYqaf0aUZE7EDGcaPQJlGWQ8SWRjj2lVPZFXm1q7vUv//WCIs97OGZZpPtbWy73u/myCt+CNCiiy9gcaqSD/BZjW9zj8DQAA'
    aokwl_emit 'common.sh' 'H4sIAAAAAAACA41XbU/jOBD+3l8x2+0C3SMtXVC1ahV03C7cIhaKCqc7iUWVm7ithfMiO6FwgHQ/4n7h/ZKbsRM3LZSFDyUZP/P2eDyevH/XHou4rWe196BnXMpgxoMb++gbKUtuvLn0WBBwCf/98y+uMcVDCwH8SbnStRrC5nIUCrXVhIca4J9RtTI4P7j8Bt4+ZDMO+M6DLFH3VirFLdcg4m1gGlgMbKwTmWccUpbNjKEt+PKVoP7mJgQheB7UG1toJWYRt2+derMOGxuQzkNo1p5qtdL3RMThKFXJVLEIzg5OD+Hq4uT4/OvxsNVqXUMPJkLpDPgdD/KMjSW3oCS2sc1nieZobBGy0BAnMYdkAoUh2CojbrbgD43MZAmQX5Os4kxCkERpogUaQFtjPqNFBmMlwimHuWIpUogM6IxJifpjrkXIS+I111okcav2PCNH9WiSjogNv9Hp48aISebEiQzFRPuN46MLI8P/fs88aZ6BNzGPk0QZcIhRQOOBcu957VyrtkwCJqlEeubVPODPUx/CxKjS3xV4Me6CsVCHa3h8tNb8loPQe+pbSLtRxuuWxYSMTAojKRnB7UTRXUXUJ0Zjp1Oa1Tci9XeWxGU+VFdo4Nf6UriLsLGOFjXqHH3ab4f8th3nUmJZ+cWCLoJyLjtLBkOsiiWBSalQRTgZ2nkxh3JXGovt6pvN+WXyDJcqEWcT2Pygf8SbLuJnMMWzXMWwQoqorTy6mF9zX9jq0LGSyRRrDh5cHD92dnevOv3dbuT7++ZlJwIrjDBGK7ChfqzD/sanPjzV4iTjVLrOCrkpM1rA5kzFS7DS2W5ESyKe9kqPz5VDwZcjrbax3jMFficy6JAitQ4VzEx59vCsq4hJoTnktttE0MaWQwg65nTCJ0muYJpzbCMk5rrm9N35DBhaqDceOj2vsVVaaj7VsTzdnjBS6+49MhV19zB04MEsKaXQ7zvg3efuiHBRaHEWaKVVnLja9brXn7uPuLTAid3P3SpKCR3cFobAoQppFfixuVJkBvhSUoUS1yywvViKcVAQGuVa0tEwvTFJMphR17fi8B4xIgCZsJCrbeASWZuScs1ZWLQ80vaN96faooUQzWapjSptGXpk2StYbOmk1Ska1FqsJdJBf5QEvKZDpL7JeMHrG61j0q23x+/QyxmsdByzawSzeyTX0CZFnN+9xW93bwFHx55Ff3oLdUbJoV8Dlbx5Mu3uha9lZsulmtrfpcXFpRKCsW6K7rra7n/ClebrnGFDNZWu8ngkYuMOhoPBJXw5/YqTBg4awcwI52gfcBjQAoeNbUjQn5pTf0klw7vKDiJ43dcqlio1v3LBVzN0HNoXHxvVKkN0E1a5wetP4DyVN4vLiejBWSViOJ94t2XIC3qQqo3Ois0CZJ1WHFS4ctKSJezFI7x0acDTliYaxNA+dYViDvJo8iAm4JYpQaOZNtc6g4ypKV5P5LaFxg4GJ39+Hx2cn/sdvLYkzmnYUNJUCqvuLWY3ye6TPKOmDjwL2jTLBTifZTzcJs9oK2LqBkcxyh9HLAyJg44FjmeZGVPLycw0rzzORET3AvYqI0kVn4g7M6e57NzWXR4Mfz+8HFGy1aa1LK68fWhbwPnw8Oj4L1zDNEeYp32vDmcWR5tp14qtp70slOuWfdTGcdWvNypuCh1zHOwN6bC/HZ+9jMXxz4Euvh0MD1+Gmc+EJaNFzT24Het5O08UbudZpeL66cHw5PCn4doLvWU3rl7VPx8Ojo6/U3A28UKhpWcvlOgaf22qk6qjNR5WVYriaYWrTovBC5W/DS4uR18GZ0frPeLHR2bVemCycDpL0iKMuquDguCzwej0BBOvsExFUc6GYL/RQjwYWMs985FSfnZp/AKS98ZgdEOzsZdCyWPdPmF5FE+mBopnS+Kr2/3upf2ueFnL5dJgTq0uUzlf9JX/AbCz2QTKDgAA'
    aokwl_emit 'detect.sh' 'H4sIAAAAAAACA4VW4VLbOBD+n6fYmlyJGZyQkMvRZHIzFNrCHAcd4H61HY9sy9gXRcpIdghDmLmHuCe8J7mVZDs2AZo/SbSfVqtvd7/VzrtekPKeSlo7oBLKWJjQcGZ/Ts0qETPvnnkkDCmD//75F6QQWawg5WpBwywVvGVR98yPaIZLvkbA9dXVLYwhThlTcHp+c3t9tQ9f//iybyz+8fXJWfHz4vzjSWvLQceFxxbgx/ybth/7Y++psWC+f+nZRXvCNOczLu65WUpj+AaeBKdtkD2ahT2hPEkZJYo68GMCWUItVn8aDESpIgGj05uT/sGHgwpTHNPudF91O/i9F9Flj+eMTYCGiUDk4/np2Ctie3Jc446ylwIkbJFy+nqQRQAW9oafiAYp4f6SSoUpetWPhb0VjwyTn0eDILMWp+YrRDB6sVYHS6XaYON24YUP1saULGYwmVRo5DEnfG2DXOdBzrN8veeWaMcpwVSRsGVzuCDhjNxRmBOOX3IMC0kV5SEFEevgAeudyAcMyvwztXqPxQwCuYJNImsltKoYUbpZMEhkAtbrpi1X8k37xvSMxOLijSQ03eqteC+80su7re0nDsgi8+5o9tr5WT2B6ICjA7QUN9EYLrDiCpZ1xlPdq7mkY/h08RkSSiJNYFzRuquARV0lQEj0K1UGOg7Mh7iTZG4cVVKAubTnI9aPdXLqtAW5egjEytm6E+VLp4FUifP6xb+3mhVXAlka9FjkzXPFPGcPI+72n9tYyvOVte3VbaPhc+sEIlGdgzzqRvDjgsZQ8AyxtAJsCGh3rARSFvuaXbvNhffvy2xUWO0MlwNJia2aSBRa8BISj22cgr59TubU3WRAKzCa8D6hMZU3LJRqXLrUOKf1tBH8KtjP5xefEEf9OcHC4KbZCDeFgROAAlH6b3V2Fz1cY8EoUyxF6aQ8E0CsCMOSyFQLMPZmloCI9oHT5Qa0SBdY6XhO58vlX+jsTtIFCG7WIwQt8gwSwu+UXlQCr5TenEGQpyxSbrfVjL4aNYX69QvaJMXy5tAvbE67IyLwLmEI3jEHL1v1wVtafE30YQ2ZBC+CXfjOd10HpvBbPPx1GA5HL7jd2XA2hv7IC1KUIyEjIBlyGCuaQf+oC/rgLB+gIoYionr6QiKwo4KHDLmWSN+kcJclqQKZc3NzzW5GJFY/dLCzcIXYfUWbKp1syiOUV06VcpEqvV66MjuxjXFqlUmSJmuhkBKbnz0AxfTg8j156Jpd87KT51NL198YvyZtUJCGl3iDtBB2D7wPu259jMwdowfOeu/bOzT+wAFQUoj6v9H+OrxqsP7RoWunMNGpHg3r82U0wFlijKujkd+0HeoxY2zp4dGobhkMS5cyVeGyuW14ULokcp7EddNe5dHBytNx1qdXrasSonytlOYJdXn8p+4sUuom0FWqMlWfX5ihr8e3Z/hmkarVcLH9iML30gR8Pm0PNnob1fVWqyYTIWFaO7fEtKG2ztbscxqT0nmuhWYoRb22zwsJK/J40FSxqkGQk+JdiFeWwmckoKy6U5FvM6TqT4xFZl4IlulT84TonZonBHS00aknBQdvDX1snicaNmvC7IR1S5iWvE6x5mzluHJ3RzmVaWgfGZ3iPeQ+z/v/YmhvJ4QLAAA='
    aokwl_emit 'packages.sh' 'H4sIAAAAAAACA7VW/W7bNhD/309xc72uGUY4LoqgkOE/sibbimzO4HUoimIQaJKROFOkSkp2vCTAHmJPuCfZkfqw5dhrAqQGDOmOx/v43ZeefTWcSz10ae8ZuFQoxVLBFtXrJHCpWZCVIpQxoeDfv/+BXFjCpSusgZyyBU0EOFG4XiW7UnHNdTA9/eUcIsit1AUUqWjlFV6HK2MDk5XWChT49eLH4ezy8l18OnvzU6+r6sUR3PQAf/FCaj4Z3Iwi4go8vAtcRp2A/gA1RINWRR+kDqf+R/Mi+vaoJbcuBY0d2eYXDByBYKmBvqLzFUOfTQErup5T6x9LzSATjpJlqRZUE27lUliH8c0TNSLhCHmeFokK9LEnKvGRf0UtimpOuFh6Uuq8LBriejFnJsuMbhg5zY6TQFzX9/owHt9zfF5KxRvHA0GEc4ixpAryRUKY0Vcy8a4bDVrqPykJYvu1IU5H0MAg59xmL0OE82x07wJGyLZ5NF9ElFqWnry69e/Xr0/ik1dfPBFLaQtpoEkASahSsswqBqYCajllKBf2cXl4LPQeP4/6fdAfCneNNvB56R6E+BNX+mEY93r0IBweGftnw8ZJkVH9JSKHbk3VlMXCwTzWlFtZ6sItXxltAXWKpzkluTWFYUY5uDY2IY+oJ4zGlyAO4q0qajB9akR3oKxUtLe8dO9uM/SlRijV1vD3cxgu3k7PcAPUh2Hca5oJvr05kGtNmaTh1CL43zgwK92KYFrxYXv77Ww2g7/qN8PXw7txuydedvZEjFC5yeDFzp5qCqQK+CMQ7Vletg9/wO0t3GDuLDJ1Z+WFDeaXznBr6YzBiqJE4eMxVEaVSaBfuy11ApWxRpGLoDZVG+8Pbk4vL97/HJ/NPsSz36cROb7rwwRG6Mrz5+iKNgXWNLdrsKWOdmHyx/5gjyObLbm7GruZPjv//u3pNP5hdjl9dz49m2iDdVYIS1mB680rxywEuD1M/tn3SkiCkJQ5p+ge+eRhK2wpnkxzU0Nk7bUTog2pWcQK32FCc1dj2THanY3dUA9YXADlvLLBKH4RfUZtNXseoLkSBPKb1y0EF5WRMBGxMf/fyk4/3qvIpgA8GomWfwk+bkHDsxKf626xtb7WhXKot0MHxbkV/huiauwIqBXV55vBFxx31EpsJeQgSZUVlK97e67v7dfAqIRT6mLUtsGsGspY+QfO/bjedpaxFvfa06258gbdzXKphP0O6s/P1ODgNlqEbmbWOFcNXdfb1XfYdX81Zog2MAYJ/hkOdFz1pVMEyTFw0wIurw5Fgi8M2xad0vW0rRibPr6SQQ1Hd3tbiRth/P8BlMTghMkLAAA='
    aokwl_emit 'accelerate.sh' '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'
    aokwl_emit 'bridge.sh' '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'
    aokwl_emit 'aok-wl-session' 'H4sIAAAAAAACA4VWbW/bNhD+rl9xU7wmDio76bfFcDEv9lqjbhzI7rKgDQRaoizCCimQUhw3CbAfsV+4X7Ij9e66rT8kInl3vJfnHt7RL/0V430VWUdAxMbZxo6iSjHB4b9//oWYZNyPgMAN2cWEB+CL+0QolgoJW5ZGkEYURvMPQHyfxlQSPFCWoik4GVoMGargKkt6KoIVDYWkQPgujRhfA40VBaaAPBAWk1VML1BEsYCiVdxWvmRJilZOJE0EnqGfvV4/Zqt+afI1MK5SEsc0uIBE0pA9mvM8kkqs+1r7ydGUdjegIcnitFSFWPgkxYCV5UVU0mHn5HJ8PVq+Hx4fgx+A44DdOQmY5OSe5qszu2vDm7f9gD70eYYmXr2CZBt0rcVk+el62HnCjHg3M88sL5wXi4XwGZyvqGq2bLgb5B4B/jApEKI3eGocaEVoV7tF6Huh2fDFGKl+e+K1XD9Tsq9jjQ/ZKY6/PRhAIKobMAiJN4QYgI65CDfU3ytJycYIBoJTK2RWxjUOjDcWKvJG9PD8DE9A/UiA3UbdBXBRIyYUGQ8GIDOuwYlSRc1sePvqzQDoI0vhfAAvWFkV0Tj2I+pvIGBKo2m4uDw/++3M6lUXW9bl/OP1fDFdzt26SvXehYMw3Povlju5Gk/ciTskWSqssXvruZ+uhmfWNmIxxSx0jsBZp3Cm61ikxycIZrtzbmMlq3w5Tt0vXWhejt6riIUpvIHB4KD88LSt8XR+dDp8KdVaSpLyALOMV1SOf/eCUlabr6V/YDyQOwcL0IUyDecHxbr55iAHQussenYcrE7SLSqeKbLGXt+jm8/N4MEU4k5vlg6DrsXzOsmeE/Z4T7g5LJwz3zBy3y16vd6dXSDjrOkFhhswrFDGN1xsEU9ynd1Tnl6ArlkhSBXxLYNfRNQVssIDhTGRW2zOSCiU1fxBkkQjUjVYUVH5gB5yoxHv4AShVZxpFpTIHFshN13QwtqGFCINFQiOwhFRkApIBONISqkCP2boGNpPjawS/oamPev9fLH0FvPLD5MlcpTpB0975eUCLULC/kplRrsF8+jea6i3+Se3VJTBM71n7O7r1OaNWizWB5o3z5lRL9zq3IxuZ6OrsTeeLq5no1s4wQ5fZxQlGs1hG5vGW7tTIM2GIZy3XNW/RGKeQjj+VX3hx2AXTaw9HXYaCyTOvYuH+57sc6f99/idvnc5/ThBGWyLvQ07F1lMFovp/Mpb3l5Pcpnmjl3ZzEGYczyr42uSRysy+kh9jP53u6lSGMGVVWSn7FqdHt0TLTt1S5+UdY2pn3pVF9m2Ueoai0fItvohRCirbGUoNMc4fUyERAjeZ7qQKdlpIfMqJ1L4WG3rAGpavjXQchApDaLr1DQHFT2VtSwtalZPYrL7topVYr4Lm8OQqVO1t6GhM3Mb581VEzT2bOxdu5PZfDRGCq0X+OSjjY+TxcjTy4nrjd3pX/hvjn/c6RhR8/SDU6PevGX6x7uZN5ph4Avsxj+XNyNXmzi4n9/9cyQ37P+8T8qU4Y3GWmtp7+P0CJaa4iiJG1VGvoeE4MSIGMoUDQBZb41cwQd4sCI4F5r5Ck9jITZ4jngSemTToxioDUsSPTM2JsNj5E8kcpzMEOBC7l7DVs8a2pxkwZrCViJVU6knSPOcgPO2fHSaz/JWZHEAAtGCRI+PuBlakYdpHPYs3T+hh3dUDYXfZgQ8zLfFGFAjupoHTvvmxR3NWngvHh48guKwuEZ74WGzrfHx2DOII17plV3drC2Z56uge22sGNNw57GxgxrmJWy6oWnADFuYc5PxQ0PX4UY2rJUb3yMFRECwaxJBQXC5I4bo/gdiNBZafwwAAA=='
    aokwl_emit 'aok-wl-doctor' 'H4sIAAAAAAACA61W247iRhB976+o9JABpDEe5imBZSUW0A57GSzDZiLtTixjN4ODx21128MmLFI+Il+YL0l1t/GFzMtKgQfsrtNV1XWqTnPxg72OEltuyQX4fGftYyvkQcYF/PPX3yBYykUG2ZaBHwQsZsJXpo3wn9iei11bgsz8jEGUICiSIDjPiGQZWDnxtkywUaszmTrj1e2o3YYgBMsC2uqEkUjQhXm7pl0KN6/tkD3bSR7HcHkJ6T7skuVs9ckZtQ7jxXvv/oOnXwfWkUQb+AzWn7hVL1F4GKoUEwL42aj8VD60pROw42htY0Z52pNbWq72etpgjlyzf9FOys8ZvMLZuRR2zAM/fslPYf6vYQghLyPgIQRG2OAB1JmL427U81owf6eBIU8Y2UQkT1RZdTYENya108O3b3AAFmw50AaHA0g4lDlteJ6EFF5f3gyBfY0y6A/hiLTLLYvjYMuCHYSR9NcxGy0n/eufr0mvDELIu+XibnSNoWnr0EcWKIyQvt8lT0z22t4n5MP8zXTuVqyZ94H1YsGOZID+DISS2/EvM8+Z//pxfDdK+FAXaFPa1Ta1K42+PvlJT/KibPVdfzBpvLz9NHanxsnLXrBGAvvZl8x6zH0Rnvkz+5W7qTsv/FSsBaCbNRSRLVgSMjHt3/xkdiu42jZZfHQWy/lqgaXoBPwJU8bmf1bVKwpTIQZW7K/3wbE5BUiqpjTBBugSx128maErzH0fe49p7qWCrxlQ2iXu7G46c2duaZZ4siDzTG4Me4yCn2ccJ2o1XqGXohRRgsMbx5YeYTKdL1fuAn1IFqr+akv7t2LNttO2agW1++Uk82SX8H3SJauxO7ltOtEr3+MC05s0XeiV73BxAVhkHKIofGQD2As/TZmQ4AsGaeyjOCj1kVeQ+hk2fgibKGbGrARMdYafRc9M2beSvHHn07cz776Z0707dhwsepFWUVPVWyZuT5f1LFHIBLS/JG3Ab3cIlefD6fFHnMni2WkGRBWd3M6m/0dApwroqIC3i+XKWy4m72ersom2XGae5MEOZees2JnIsSWNDtOWmnylBv2GDgd+Bq9eKRs54AJVhaU47Ta9Uq+oNJngaqFlmswsZ754ZJnni2CrbbqdGiac38CYVFMYUwnvqCdPkds1lhLdUU9nFryFaE1/9LJRF09uoydtq6mLARSq4WnVqCBaME4INXZewkNmzufOjQFlIOUyQmHW65UAGHM51NqqB77ukJldp2E3JsO8d+pwjTh1UgNRdHod4BhAjWdznKoXKDlq3deE6ivjWl1FpHHV6D8GYC4cWphAz1GlmQOwoVMQfQWGVfWrKOxWm1QqoChUKh0MoM4nemiQWG4yRFaRyuvkBDCUgqLUAOqcVgkbXkHzWqIMrTWQYgIUtcYVcgudFy6DWn4V60V+Nd5LEHIPRtALkKH/LDAT5SHLNighhuiqDqeeGH2uxOX4cJK82qpzfDijoJh6HehQ64eB1VG30QCLxBBWnax7pORf6fP+o0oKAAA='
    aokwl_emit 'aok-wl-compositor' 'H4sIAAAAAAACA3VU3U7bMBS+z1OcpRXQrUkoN5PSBY3xN7QfJpjEBUKVGzutVdeO7IS2AqQ9xJ5wT7JjuyktlF4kzfH5+77vHLfeJUMuEzMOWkDUJJqJKFfTUhleKQ3//vwFXUsgsGasJWUaqjFbBoBhxnAlgcl7rpWcMlnFQQsTXkhTESEYBWIwx1BzOmJQYI6jy2/RjdITPK8wNLWGXQP4qatoRhaCSBqbsTcYWwzTrfUwXIAkUwZY9dfR76+wJ8hwlnfBYGwX8FFwzTox3PBqjJXNYiq4nGCOT6VmBZ8fOtQuCKLD18i7WJJUvjyMFLMtaFWPxstW+DMyH9pwYA8YoSloZmlCotZY6QLJcyaYJhYDdiIUocYyL6kjVGPoAqZETzAQu0GytJq6o0Ij3hlS1l33Fuuk7BUKtcF0DSslMRV6cgMzTcqSaaSYIjE5ei86GF8Kkjts6FJqhf+NVw7lGNx8H3y5ujg5Px1cnp1lPTATXjopVoLbRnA8zNZufCGxwIRw7LlqTB4Q19gd0aPaUuPk9Imec6QYClvGcqnbNDCsgqgOBoaJIms/7Lda75OngBdwC2HbWUPItiS469tKMsDs6NpuQYRz2YM7eHyEB2D5WEFYGzJi6Zbgn0c/TuH26Or8Oo7juxAOdw76wOa8Anw/uZzLhnp9MGNeVEHBg8EYpyFr7x2fWGmy3V3IKUQR9rmHtLhhdl/7YSeEg8OEsvtE1kLAzg6UM9oJGlgPr7RJo/0ni7O3gavV7JsqitRt8RaVuk7VksuRH4LVdHgYSlBemKx9cXbdB3xkKSKynBfu3G7ygOLMQ/vBokqjpDY6ESonwi5Y6j7dH3w89YEqF+dpj6QViYae9gHN4rVDf5LZtyXOOiERuZIVlzVbOTpOosK5J43izhXN8xfmNXKan8XUXsL00D4UGw5szvLNNGH7c7hyQWHtiyrpe3ozn5+pV8OUbt00u1dSea182Wal3bT5hHbgegcf7WwFTghjhVjylWxeS+HKHsfu5ntxvFLG8+mIM68Za8jAo2h9I1a75iZ4SQ/25Wh5E/mLm1OqCtwFBkNmOGWAq+DQeqTBf8HoZMmqBgAA'
    aokwl_emit 'pixman_shim.c' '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'
    aokwl_emit 'pixman.h' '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'
    aokwl_emit 'pixman-version.h' 'H4sIAAAAAAACA3VUXW/qRhB9Dr9iRF5C6hJa5aG6qqpu7CVsa2xrbcKNVCky9hrvlfEif1zKT+rf6C/rzBpuxG3gxfKcmXNmzox5uB/BPbhmf2z0tuzg33/g59nsF5Aqh0XaOSDqbIoplBWpZqfbVpsadAulatTmCNsmrTuVO1A0SoEpICvTZqsc6Ayk9RH2qmlNTeVm06W61vUWUshQkJK7EplaU3SHtFGYn0PatibTKVJCbrJ+p+ou7fTAUOhKtXDXlQrG8aloPLFSuUor0DUQdobgoLvS9B2VNqrtGp0Rk4N5WdXn1MkpAyq904OOZbBetMTbtzgKdesQy87kujg6sFN2xH2/qXRbOpBrYt/0HQZbCmaqpkIc6ME00KqqIhKtWmtEcdGmTSOtPfnbnRyz6ofS7C5H0pah6JsahZUtyw06aHW/qKyjCFUUpqrMgWbMTJ1rGq39dFpkgni6MV+VnWxYfG067HpohZayf1/2CWrLFMfYKGIYHER9tDz9NhzQrP2m7fAkNO5jbxqr+/3E54NKFhzicJ6smeQgYohk+CI87sGYxfg+dmAtkkW4SgAzJAuSVwjnwIJX+FMEnt0I/xxJHscQShDLyBfcw5MNXH/lieAZnrA0CBPwxVIkyJuEVvPEJjjWzYllyaW7wAh7Er5IXh2YiyQg2jnyMoiYTIS78pmEaCWjMObYhEeFQRiIYC5Riy95kExRG2PAX/AF4gXzfSvIVjiGtF26YfQqxfMigUXoe1zGRPPEsUX25PNBEAd0fSaWDnhsyZ65LQyRSNq0U4/rBbchlGQBsTA3EWFAFrlhkEh8dXBimXyrXouYO8CkiMmcuQxRgdzFCvLPkmBpwAciMv9yR5hF76uYv3fkceYjXUx9YIA4zvnnPbMev7LmE7hpU4E3hTXeRQm/Zgd6/j48pqbZ/obJD6PRrS7qXBUQic9LFry9oEnYztvi7W10i3Fdq4+g78tsOoBqGrzKvf57l9Y/fsVPCw9yWuIxm77KwdTVEU/6/Z7xH23InZajW4UfTjG6Jrpkf6AJs6uwCBB+fLyOuzLE8mt4nNBZwXg2fXyczsZX83jghh6/26VfTIP/TLoeHlljJnB389foBuBuQCe4ip9m+Jvc4A+RHwihAkKAsEvEchCC2GRyrYMrDRHNR445g8JHbl2D0KjJ//bLIoH7vezIxs5bs094uP/gWOjM/gMVb71e+gYAAA=='
    aokwl_emit 'wl_release_guard.c' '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'
    aokwl_emit 'LICENSE' 'H4sIAAAAAAACA11UTW/bMAy961cQvawF3LTbgB22k5ooiTDHNmRnWU+FYiuxNscyJGVZ//1IJ+26AQYMUeR7fPzQSlaQ2tr0wTA2dcOzt/s2wnV9Ax/uP3wCdb9YCyEYK4w/2BCs68EGaI0322fYe91H0ySw88aA20Hdar83CUQHun+GwfiAAW4bte1tvwcNNXIw9IwtwgS3iyftDTo3oENwtdWIB42rjwfTRx2Jb2c7E+A6tgauykvE1c1I0hjdMdsD3b1cwcnG1h0jeBOitzVhJGD7ujs2lMPLdWcP9sJA4aPwwBD0GFAB5ZnAwTV2R38zyhqO286GNoHGEvT2GNEYyDhWMCEdd85DMF3HEMFi3qPWv9mNPpT6QAWNlxIFspxad/hXiQ1sd/Q9UpoxpnFYspHxh6kjWch957rOnUha7frGkqLwmbEKr/TW/TKjlnNfexcx1XMK1IDhb1cvV6HVXQdbcykY8mJ59Rs5nuhDxMZb3cHg/Mj3v8wJ8i8FlPm82nAlQJZQqPybnIkZXPESz1cJbGS1zNcVoIfiWfUI+Rx49ghfZTZLQHwvlChLyBWTqyKVAm0ym6brmcwW8IBxWY7DK1eyQtAqByK8QElREthKqOkSj/xBprJ6TNhcVhlhznMFHAquKjldp1xBsVZFXgqknyFsJrO5QhaxElk1QVa0gfiGByiXPE2JivE1Zq8oP5jmxaOSi2UFyzydCTQ+CMyMP6TiTIWipimXqwRmfMUXYozKEUUxcjtnB5ulIBPxcfymlcwzkjHNs0rhMUGVqnoN3chSJMCVLKkgc5WvEkblxIh8BMG4TJxRqNTwT0fQhc7rUrwCwkzwFLFKCiaJL87YzeJNo4Ov7wb7+6D7p9Daw6RO3pgm7TheZDh1T950RgfztD9q30xqwNFgjfH2Fw7WzuO8m8NP8/z+judfbzfO/wyXjbxeFOntx8n9rfO3Hb4JHrcD3xycMY074x3NP9PD0NFM2hhgXEGc33EnXDDnV+PmyziV/6NfAN69hrE97omnNRxjXzMkjAn7A9HuT3IlBQAA'
}

# ==== MAIN ====
#
# --- options -----------------------------------------------------------------
ROOTFS=${AOK_WL_ROOTFS:-}
PREFIX_OPT=${AOK_WL_PREFIX:-}
ARCH_OPT=${AOK_WL_ARCH:-}
DO_PACKAGES=1
DO_SHIMS=1
FORCE=0
UNINSTALL=0
DRY_RUN=${AOK_WL_DRY_RUN:-0}
QUIET=0
SHOW_LIST=0
APP_DIR=""
BRIDGE=auto
HOST_SOCKET_OPT=""

usage() {
    sed -n '2,31p' "$0" | sed -e 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --rootfs)    ROOTFS=${2:?--rootfs needs a directory}; shift 2 ;;
        --rootfs=*)  ROOTFS=${1#*=}; shift ;;
        --prefix)    PREFIX_OPT=${2:?--prefix needs a directory}; shift 2 ;;
        --prefix=*)  PREFIX_OPT=${1#*=}; shift ;;
        --app)       APP_DIR=${2:?--app needs a directory}; shift 2 ;;
        --app=*)     APP_DIR=${1#*=}; shift ;;
        --arch)      ARCH_OPT=${2:?--arch needs an architecture}; shift 2 ;;
        --arch=*)    ARCH_OPT=${1#*=}; shift ;;
        --no-packages) DO_PACKAGES=0; shift ;;
        --shims-only)  DO_PACKAGES=0; shift ;;
        --no-shims)    DO_SHIMS=0; shift ;;
        --force)       FORCE=1; shift ;;
        --aok-bridge)  BRIDGE=1; shift ;;
        --no-bridge)   BRIDGE=0; shift ;;
        --host-socket) HOST_SOCKET_OPT=$2; shift 2 ;;
        --host-socket=*) HOST_SOCKET_OPT=${1#*=}; shift ;;
        --uninstall)   UNINSTALL=1; shift ;;
        --dry-run)     DRY_RUN=1; shift ;;
        --quiet)       QUIET=1; shift ;;
        --list)        SHOW_LIST=1; shift ;;
        -h|--help)     usage; exit 0 ;;
        *)             die "unknown argument: $1 (try --help)" ;;
    esac
done

if [ "$QUIET" = 1 ]; then
    log() { :; }
    note() { :; }
fi

if [ "$SHOW_LIST" = 1 ]; then
    echo "aok-wl-accel standalone installer — embedded files:"
    echo "  runtime:  setup.sh session.sh common.sh detect.sh packages.sh accelerate.sh bridge.sh"
    echo "  launchers: aok-wl-session aok-wl-doctor aok-wl-compositor"
    echo "  sources:  pixman_shim.c pixman.h pixman-version.h wl_release_guard.c"
    echo "  licence:  LICENSE"
    echo "installed layout (default prefix /usr/local):"
    echo "  <root>/usr/local/lib/aok-wl/        runtime scripts + libaok-*.so"
    echo "  <root>/usr/local/bin/               aok-wl-session, aok-wl-doctor, [aok-wl-compositor]"
    echo "  <root>/etc/aok-wl-host              optional native Darwin host socket (--host-socket)"
    echo "  <root>/etc/aok-wl-accel/            marker + manifest of installed files"
    echo "AOK bridge (--aok-bridge, or auto on an AOK root): <prefix>/bin/{labwc,sway,wayfire}"
    echo "  symlinks to aok-wl-compositor; a rootfs start-wayland.sh is patched in place"
    echo "  (original kept as .aokwl-orig; --uninstall restores it)"
    echo "  <root>/etc/profile.d/aok-wl.sh      AOK_WL_LIBDIR for login shells"
    exit 0
fi

# --- resolve the target --------------------------------------------------------
if [ -n "$APP_DIR" ]; then
    [ -d "$APP_DIR" ] || die "no such application directory: $APP_DIR"
    ROOTFS=${ROOTFS:-$APP_DIR}
    PREFIX_OPT=${PREFIX_OPT:-/}
fi
[ -n "$ROOTFS" ] || ROOTFS=/
ROOTFS=${ROOTFS%/}
[ "$ROOTFS" = "" ] && ROOTFS=/
[ -d "$ROOTFS" ] || die "no such rootfs directory: $ROOTFS"
[ -n "$PREFIX_OPT" ] || PREFIX_OPT=/usr/local
case "$PREFIX_OPT" in /*) ;; *) PREFIX_OPT=/$PREFIX_OPT ;; esac

# an "existing application" target: --app, or a tree that is not a full root
# (no etc/, but has bin/ usr/ lib/ or lib64/). Nothing is written to etc/.
IS_APP=0
if [ -n "$APP_DIR" ]; then
    IS_APP=1
elif [ "$ROOTFS" != / ] && [ ! -d "$ROOTFS/etc" ] && { [ -d "$ROOTFS/bin" ] || [ -d "$ROOTFS/usr" ] || [ -d "$ROOTFS/lib" ] || [ -d "$ROOTFS/lib64" ]; }; then
    IS_APP=1
fi

AOK_WL_PREFIX=$PREFIX_OPT
AOKWL_APP=$IS_APP
AOKWL_NO_MKDIR=$DRY_RUN
aok_wl_paths "$ROOTFS" || die "cannot create install directories under $ROOTFS"

if [ "$DRY_RUN" = 1 ]; then
    log "dry run: nothing will be written"
fi

aokwl_detect_root "$ROOTFS"
[ -n "$ARCH_OPT" ] && ROOT_ARCH=$(arch_name "$ARCH_OPT")

_kind=$( [ "$IS_APP" = 1 ] && echo " (application directory)" || echo "" )
log "target: $ROOTFS$_kind"
note "distro: $DISTRO ($(aokwl_distro_label))  arch: $ROOT_ARCH  libc: $ROOT_LIBC"
note "prefix: $PREFIX_OPT  runtime: $WL_DIR"

# --- uninstall -----------------------------------------------------------------
if [ "$UNINSTALL" = 1 ]; then
    log "removing aok-wl-accel from $ROOTFS"
    [ "$DRY_RUN" = 1 ] && { note "would remove $WL_DIR, $WL_BIN/aok-wl-session, $WL_BIN/aok-wl-doctor, $WL_PROFILE, bridge wrappers, /etc/aok-wl-host"; exit 0; }
    # the bridge first: it restores any patched start-wayland.sh and needs its
    # state file, which the manifest deletion would remove
    aokwl_bridge_remove "$ROOTFS"
    # manifest next (exact files), then the known paths for older installs
    if [ -f "$WL_MARKER/manifest" ]; then
        while IFS= read -r _f; do
            [ -n "$_f" ] && rm -f "$_f"
        done < "$WL_MARKER/manifest"
    else
        rm -f "$WL_DIR"/libaok-pixman.so "$WL_DIR"/libaok-wl-release-guard.so \
              "$WL_DIR"/install-state "$WL_DIR"/*.sh "$WL_BIN"/aok-wl-session "$WL_BIN"/aok-wl-doctor
    fi
    rm -rf "$WL_DIR" "$WL_SHARE" "$WL_MARKER"
    rm -f "$WL_PROFILE" "$WL_HOST_CONF"
    rmdir "$TARGET_ROOT${PREFIX_OPT%/}/bin" "$TARGET_ROOT${PREFIX_OPT%/}/share" 2>/dev/null || true
    note "stack packages (labwc, foot, ...) left in place"
    exit 0
fi

# --- 1. stack packages through the root's own package manager ------------------
if [ "$DO_PACKAGES" = 1 ]; then
    if aokwl_stack_present "$ROOTFS" && [ "$FORCE" != 1 ]; then
        log "Wayland stack already present (labwc, foot); skipping package install"
    elif [ "$DRY_RUN" = 1 ]; then
        log "would install: $(aokwl_packages stack)"
    else
        aokwl_install_packages "$ROOTFS" stack
    fi
fi

# --- 2. unpack the embedded runtime into a scratch directory -------------------
if [ "$DRY_RUN" = 1 ]; then
    note "would unpack embedded runtime + sources"
else
    AOKWL_PAYLOAD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/aokwl-payload.XXXXXX") || die "no temp directory"
    trap 'rm -rf "$AOKWL_PAYLOAD_DIR"' EXIT INT TERM
    aokwl_payload_extract || die "embedded payload is damaged; re-download the script"
    # the runtime scripts go into the install tree
    for _f in setup.sh session.sh common.sh detect.sh packages.sh accelerate.sh bridge.sh; do
        install -m 0644 "$AOKWL_PAYLOAD_DIR/$_f" "$WL_DIR/$_f"
    done
    install -m 0755 "$AOKWL_PAYLOAD_DIR/aok-wl-session" "$WL_BIN/aok-wl-session"
    install -m 0755 "$AOKWL_PAYLOAD_DIR/aok-wl-doctor" "$WL_BIN/aok-wl-doctor"
fi

# --- 3b. AOK bridge ------------------------------------------------------------
if [ "$DRY_RUN" != 1 ]; then
    if [ "$BRIDGE" = auto ]; then
        if _why=$(aokwl_is_aok_root "$ROOTFS"); then
            BRIDGE=1; note "AOK root detected ($_why): installing the AOK bridge"
        elif [ -n "$(aokwl_find_startwayland "$ROOTFS")" ]; then
            BRIDGE=1; note "rootfs start-wayland.sh found: installing the AOK bridge"
        else
            BRIDGE=0
        fi
    fi
    if [ "$BRIDGE" = 1 ]; then
        aokwl_bridge_install "$ROOTFS" "$AOKWL_PAYLOAD_DIR/aok-wl-compositor" \
            || warn "AOK bridge did not install completely"
    else
        rm -f "$WL_DIR/aok-bridge.state" "$WL_BIN/aok-wl-compositor"
    fi
elif [ "$BRIDGE" = 1 ]; then
    note "would install the AOK bridge (compositor wrappers, start-wayland.sh patch)"
fi

# --- 3. accelerator objects ----------------------------------------------------
if [ "$DO_SHIMS" = 1 ] && [ "$DRY_RUN" != 1 ]; then
    if [ "$FORCE" != 1 ] && [ -f "$WL_DIR/libaok-pixman.so" ] && [ -f "$WL_DIR/libaok-wl-release-guard.so" ]; then
        log "accelerator objects already present in $WL_DIR; use --force to rebuild"
    elif aokwl_install_bundled "$ROOTFS" && [ "$FORCE" != 1 ]; then
        log "installed prebuilt shims from /AOK/bundled/$ROOT_LIBC-$ROOT_ARCH"
    else
        # sources for the in-root compiler live at $PREFIX/lib/aok-wl/src
        mkdir -p "$WL_DIR/src"
        for _f in pixman_shim.c pixman.h pixman-version.h wl_release_guard.c; do
            install -m 0644 "$AOKWL_PAYLOAD_DIR/$_f" "$WL_DIR/src/$_f"
        done
        AOKWL_SRC_DIR=$WL_DIR/src ROOT_ARCH=$ROOT_ARCH aokwl_build_shims "$ROOTFS" \
            || warn "some shim builds failed; sessions fall back to pass-through"
        rm -rf "$WL_DIR/src"
    fi
elif [ "$DRY_RUN" = 1 ] && [ "$DO_SHIMS" = 1 ]; then
    note "would build or copy libaok-pixman.so and libaok-wl-release-guard.so into $WL_DIR"
fi

# --- 4. profile snippet, state, manifest --------------------------------------
if [ "$DRY_RUN" != 1 ]; then
    {
        echo "# aok-wl-accel: Wayland session helpers"
        echo "AOK_WL_LIBDIR=${PREFIX_OPT%/}/lib/aok-wl"
        echo "export AOK_WL_LIBDIR"
    } > "$WL_PROFILE"
    {
        echo "DISTRO=$DISTRO"
        echo "PKG=$PKG"
        echo "ARCH=$ROOT_ARCH"
        echo "LIBC=$ROOT_LIBC"
        echo "PREFIX=$PREFIX_OPT"
        echo "INSTALLED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)"
        echo "SHIMS=$([ -f "$WL_DIR/libaok-pixman.so" ] && echo yes || echo no)"
        echo "GUARD=$([ -f "$WL_DIR/libaok-wl-release-guard.so" ] && echo yes || echo no)"
        echo "KIND=$([ "$IS_APP" = 1 ] && echo app || echo root)"
    } > "$WL_DIR/install-state"
    mkdir -p "$WL_SHARE" "$WL_MARKER"
    cp "$AOKWL_PAYLOAD_DIR/LICENSE" "$WL_SHARE/LICENSE" 2>/dev/null || true
    printf 'aok-wl-accel\n' > "$WL_SHARE/PROVENANCE"
    if [ -n "$HOST_SOCKET_OPT" ]; then
        printf '%s\n' "$HOST_SOCKET_OPT" > "$WL_HOST_CONF" \
            || warn "could not write $WL_HOST_CONF"
        note "native host socket recorded: $HOST_SOCKET_OPT (/etc/aok-wl-host)"
    fi
    {
        echo "$WL_BIN/aok-wl-session"
        echo "$WL_BIN/aok-wl-doctor"
        echo "$WL_BIN/aok-wl-compositor"
        [ -f "$WL_HOST_CONF" ] && echo "$WL_HOST_CONF"
        for _f in setup.sh session.sh common.sh detect.sh packages.sh accelerate.sh bridge.sh \
                  libaok-pixman.so libaok-wl-release-guard.so install-state aok-bridge.state; do
            echo "$WL_DIR/$_f"
        done
        [ -f "$WL_DIR/aok-bridge.state" ] && sed -n 's/^WRAPPER=//p' "$WL_DIR/aok-bridge.state" | while IFS= read -r _w; do
            echo "$WL_BIN/$_w"
        done
        echo "$WL_SHARE/LICENSE"; echo "$WL_SHARE/PROVENANCE"
        echo "$WL_PROFILE"
    } > "$WL_MARKER/manifest"

fi

log "done"
if [ "$DRY_RUN" != 1 ]; then
    RENDERER=$(aokwl_select_renderer "$ROOTFS" auto)
    note "renderer for this root: $RENDERER"
    note "session:  ${PREFIX_OPT%/}/bin/aok-wl-session --compositor labwc --renderer auto"
    note "diagnose: ${PREFIX_OPT%/}/bin/aok-wl-doctor"
fi
