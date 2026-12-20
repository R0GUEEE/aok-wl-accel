# Design notes

## What this is

`aok-wl-accel` is an installable bundle that adds the AOK-specific Wayland
accelerations to an arbitrary rootfs image plus the detection needed to do it
from outside the image. It follows the accelerator model of AOK-Workstation
(see `opt/AOK/tools/pixman`, `opt/AOK/tools/wayland`, `opt/AOK/tools/setup-gpu.sh`
there) but is independent of that repo: no build steps run inside the app, no
kernel headers are included, and the same tree installs on Devuan, Alpine, Arch
and the native/compat roots.

## Layers

1. **Detect** (`lib/detect.sh`) — rootfs directory -> distro, package manager,
   ELF e_machine, libc loader (musl if `ld-musl-*` exists, else glibc).
2. **Packages** (`lib/packages.sh`) — one list per (pkg manager, arch), aligned
   with `setup-gpu.sh`: Venus Vulkan drivers only where they exist (Alpine
   aarch64/x86_64, Devuan all four, Arch all).
3. **Accelerators** (`lib/accelerate.sh`, `src/`) —
   - `libaok-pixman.so`: LD_PRELOAD interposer for pixman's public API that
     routes bit-exact composite/fill shapes to the host kernel through
     `ISH_SYS_PIXOP` (0xacc1). Probes once at load; when the syscall is absent
     (stock iSH, any normal Linux, accelerator disabled) or `ISH_PIXMAN_SHIM_OFF`
     is set it is a pure pass-through. Only public pixman accessors are used;
     properties with no getter are shadow-tracked from their setters.
   - `libaok-wl-release-guard.so`: LD_PRELOAD for Wayland clients; makes
     wlroots' one-release-per-commit behaviour safe for GTK 3 by counting
     commits on shm buffers and delivering a single release.
4. **Session** (`lib/session.sh`, `bin/aok-wl-session`) — exports the renderer
   environment and the preload list, writes the ready marker the app polls.
   The preload path is computed from the install prefix, not hard-coded to
   `/AOK/bundled`, so the bundle works in any rootfs at any mount point.
5. **Diagnose** (`bin/aok-wl-doctor`) — human and `--json` state.

## Renderer selection

- No `/dev/dri/renderD128` char device -> pixman.
- Device present and `eglinfo` present -> gles2/zink unless the renderer is
  llvmpipe/softpipe.
- Device present without `eglinfo` -> gpu (compositor decides).

## Not shipped in this first cut

`wl-present` (the direct-frame bridge) is a native program compiled into the
AOK app (kernel/native_wlpresent.c) and speaks to the host through private
kernel descriptors; it cannot be built outside that source tree. When a
standalone `wl-present` binary appears under `/AOK/native/`, `aok-wl-session`
will start it with the AOK env.


## The standalone installer

`tools/build-installer.sh` concatenates the shared shell modules with the
launchers, the C sources and the licence (gzip -9n + base64, one
`aokwl_emit 'name' '<blob>'` line per file) and appends the installer body
(`tools/installer.main.sh`). `dist/aokwl-install.sh` is that output; CI
rebuilds it and fails if the committed copy differs.

Two target shapes:

- **rootfs** — a directory that is or looks like a Linux root (has `etc/`):
  files under `<root><prefix>/lib/aok-wl`, launchers under
  `<root><prefix>/bin`, a profile snippet in `<root>/etc/profile.d/aok-wl.sh`,
  a manifest in `<root>/etc/aok-wl-accel/manifest`.
- **application tree** — `--app DIR`, or a directory with `bin/`, `lib/`,
  `usr/` or `lib64/` and no `etc/`: prefix defaults to `/`, nothing is
  written to `/etc`, marker and profile snippet live under
  `DIR/lib` beside the runtime.

`--uninstall` removes the files listed in the manifest and the known
directories; package-manager installs (labwc, Mesa, ...) are left alone.


## AOK bridge (`lib/bridge.sh`, `bin/aok-wl-compositor`)

AOK-Workstation's desktop start is `/AOK/tools/start-wayland.sh`, served by
the app's read-only aokfs and not present in the rootfs, so a rootfs-side
installer cannot edit the script the app actually runs. The bridge hooks the
two places AOK does leave open:

1. **PATH wrapper.** `start_compositor()` spawns `$COMPOSITOR_CMD` split on
   spaces (`labwc`, `labwc --config-dir ...` for Xfce, `sway`, `wayfire -c ...`).
   The session PATH is `/AOK/persist/bin:/usr/local/sbin:/usr/local/bin:...`,
   so symlinks `<prefix>/bin/{labwc,sway,wayfire} -> aok-wl-compositor`
   intercept the launch without touching AOK's desktop choice: `AOK_DESKTOP`
   stays `labwc`, so seeding, menu, panel and wl-present logic run as before.
   `aok-wl-compositor` resolves the real binary on PATH skipping its own
   directory (via `aokwl_find_program`), or execs
   `<prefix>/bin/aok-wl-session --compositor NAME -- ARGS`.
   `aok-wl-session` itself skips its own directory when resolving a bare
   compositor name, so it can never recurse into the wrapper.

2. **Rootfs copy patch.** When a rootfs carries its own `start-wayland.sh`
   (candidate paths in `aokwl_find_startwayland`), `aokwl_bridge_patch_file`
   inserts a sentinel block after the exact line `set -- $COMPOSITOR_CMD`
   (whitespace-normalised compare, indentation preserved):

   ```sh
   # >>> aok-wl-accel bridge >>>
   if [ -x "<prefix>/bin/aok-wl-session" ] && [ "${AOK_WL_BRIDGE_OFF:-0}" != 1 ]; then
       _aokwl_prog=${1:-labwc}
       [ $# -gt 0 ] && shift
       set -- "<prefix>/bin/aok-wl-session" --compositor "${_aokwl_prog##*/}" -- "$@"
   fi
   # <<< aok-wl-accel bridge <<<
   ```

   Detection and rewrite happen in one awk pass (GNU grep on this iSH fakefs
   has hung on files/pipes, busybox/gawk/mawk all run the awk). The original
   is copied to `<file>.aokwl-orig` before the first patch; state lines
   `PATCHED=<root-relative path>` let `--uninstall` restore it, or strip the
   sentinel block if the backup is gone. The patch is idempotent (exit 4 =
   already patched) and an unrelated `start-wayland.sh` without the anchor
   line is left alone with a warning.

Session setup de-duplicates preloads: `aokwl_session_setup` adds
`libaok-wl-release-guard.so` / `libaok-pixman.so` only when `LD_PRELOAD` does
not already contain a guard (`ish-wl-release-guard`/`aok-wl-release-guard`)
or pixman interposer (`ish-pixman`/`aok-pixman`), since AOK preloads its own
`libish-*.so` copies in the same session.

State: `<prefix>/lib/aok-wl/aok-bridge.state` (`WRAPPER=<name>`,
`PATCHED=<path>`). Manifest and doctor read it. `AOK_WL_BRIDGE_OFF=1`
disables both halves at runtime.


## Native Darwin host — AOKWayland (`darwin/`)

The rootfs-side framework (above) assumes a compositor runs inside the rootfs
(labwc and friends). The Darwin host is the alternative: a Wayland server that
runs natively in the iOS app process, so clients in any installed rootfs need
nothing but `WAYLAND_DISPLAY` pointing at its unix socket.

- **Core** (`darwin/Sources/AOKWaylandCore`, C11, no libwayland): own object
  table per client (id → iface → handler), signature-less hand-written request
  handlers (opcodes from wayland.xml 1.23 / xdg-shell stable), event builder
  into a per-client out buffer with SCM_RIGHTS support for the one
  fd-carrying event (wl_keyboard.keymap). `wl_shm` pools are mmap'd read-only
  via the passed fd; commits copy the buffer into an internal BGRA back buffer
  (nearest-neighbour scaled if the buffer is not output-sized), send
  wl_buffer.release and frame callbacks, then call the backend `present` with
  the new serial. Keyboard keymap text is generated once with xkbcommon
  (`Tools/gen-keymap.c`) and embedded (`keymap_us.h`).
- **Round-trips**: xdg toplevels are configured at output size at the initial
  commit; `aokwl_server_resize` re-sends configure to mapped toplevels. Focus
  follows the last mapped toplevel; keyboard enter/leave and modifiers are
  sent alongside.
- **Input**: the core tracks the modifier bit masks of the embedded evdev/us
  keymap (shift 1, lock 2, ctrl 4, alt 8, super 0x40) from injected modifier
  keys and emits wl_keyboard.modifiers with every key event.
- **Darwin layer**: `AWLHost` (ObjC, Foundation only) wraps the C API; the
  backend `ctx` is the host itself and callbacks forward to
  `AWLHostDelegate`. `AWLView` (UIKit + Metal + QuartzCore, ARC) owns a
  CAMetalLayer, compiles two MSL functions at runtime (fullscreen quad +
  texture sample), uploads the BGRA frame with `replaceRegion:` and draws
  aspect-fit; touches become relative pointer events, a two-finger pan becomes
  wl_pointer.axis, HID key usages map to evdev codes, and UIKeyInput
  synthesizes US-layout key presses for the software keyboard. The host is
  stepped from a CADisplayLink on the main thread — the core is single
  threaded and all input methods are main-thread calls.
- **Sandbox testing**: this iSH kernel does not pass SCM_RIGHTS through unix
  sockets, so `wl_shm` fds cannot arrive here. `tests/test-darwin-core.sh`
  probes for fd passing and skips when absent (it runs on ordinary Linux/CI);
  `tests/test-darwin-core-nofd.sh` builds the core with `-DAOKWL_TEST_HOOKS`
  and drives it with a raw wire-protocol Python client: the hook maps the
  missing pool fd to `AOKWL_TEST_SHM_FILE` and drops the fd-carrying keymap
  event. It covers registry/bind, sync, seat capabilities, xdg configure/ack,
  shm commit, buffer release, frame callbacks, pointer/keyboard injection
  (including modifiers), resize, and the presented pixel output.
- **Rootfs hook**: `aok-wl-session` checks `AOK_WL_HOST_SOCKET`, then the
  first line of `/etc/aok-wl-host` (written by `aokwl-install --host-socket`);
  when set it exports `WAYLAND_DISPLAY` (absolute socket path),
  `XDG_SESSION_TYPE=wayland`, `AOK_WL_HOST=darwin` and exits (or execs the
  command after `--`) instead of starting a compositor. `aok-wl-doctor`
  reports the configured host socket.
