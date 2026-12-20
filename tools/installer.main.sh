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
