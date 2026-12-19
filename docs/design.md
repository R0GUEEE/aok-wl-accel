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
