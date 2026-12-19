#!/bin/sh
# shellcheck shell=sh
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
