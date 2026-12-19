#!/bin/sh
# shellcheck shell=sh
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
