#!/bin/sh
# shellcheck shell=sh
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
