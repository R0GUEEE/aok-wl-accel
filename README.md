# aok-wl-accel — standalone Wayland accelerator framework

A rootfs-independent installer and runtime bundle that puts a full accelerated
Wayland stack into any Linux rootfs image used by AOK-Workstation: Devuan,
Alpine, Arch (pacman), and the native/compat roots. It installs the stack, and
it installs the pieces that only make sense on AOK: the host-side pixman
accelerator shim, the wlroots buffer release guard, a `wl-present`-capable
session launcher that speaks the AOK display channel, and platform mapping
(Venus/zink over `/dev/dri/renderD128`, software pixman fallback).

There is no build dependency on the AOK app or kernel headers. Arches are
`aarch64`, `x86_64`, `i386`, `riscv64`; libcs `glibc` and `musl`.

## Standalone installer (single file)

`dist/aokwl-install.sh` is a self-contained installer: the runtime scripts, the
two C sources, the launchers and the licence are embedded (base64 + gzip), so
the file works on its own with no checkout and no network:

```sh
sh aokwl-install.sh --rootfs /path/to/unpacked-rootfs      # a rootfs image
sh aokwl-install.sh --rootfs /                             # this root (chroot / device)
sh aokwl-install.sh --app /path/to/existing-app-dir        # inside an app tree
sh aokwl-install.sh --rootfs / --uninstall
sh aokwl-install.sh --list                                 # what is embedded
```

Options: `--prefix DIR` (default `/usr/local`, layout `<prefix>/lib/aok-wl`,
`<prefix>/bin`), `--arch aarch64|x86_64|i386|riscv64`, `--no-packages`,
`--shims-only`, `--no-shims`, `--aok-bridge`/`--no-bridge`, `--force`,
`--dry-run`, `--quiet`, `--uninstall`. The repo installer `bin/aokwl-install`
takes the same options (without `--dry-run`/`--list`).

**Existing application directory.** With `--app DIR` (or any tree that has
`bin/`, `lib/`, `usr/` or `lib64/` but no `etc/`) the framework is installed
into the application's own tree and nothing outside it:

```
DIR/bin/aok-wl-session, DIR/bin/aok-wl-doctor
DIR/lib/aok-wl/*.sh, DIR/lib/aok-wl/libaok-*.so, DIR/lib/aok-wl/aok-wl.sh
DIR/lib/aok-wl-accel.marker/manifest
DIR/share/aok-wl/LICENSE, PROVENANCE
```

No `/etc` directories are created; the profile snippet is
`DIR/lib/aok-wl/aok-wl.sh`. `--uninstall` reads the manifest and removes
exactly the files the installer wrote, leaving the application's own files
(the manifest is also present for rootfs installs at `/etc/aok-wl-accel`).

The script needs only a POSIX shell, `base64`, `gzip` and `install`; a C
compiler is optional (used when the root has none and no prebuilt
`/AOK/bundled/<libc>-<arch>` exists — then the shims are skipped with a
warning). `--dry-run` writes nothing.

Rebuild the file after changing anything in `lib/`, `bin/`, `src/`:

```sh
sh tools/build-installer.sh          # writes dist/aokwl-install.sh
```

## Install into a rootfs

```sh
# rootfs directory is any unpacked image, booted or not
sh aokwl-install /path/to/rootfs                 # native run (chroot when root)
sh aokwl-install --arch aarch64 --rootfs /mnt/rootfs
sh aokwl-install --uninstall /mnt/rootfs
```

`aokwl-install` detects the root's package manager (`apt-get`, `apk`, `pacman`)
and libc, installs the stack through the root's own package manager (Devuan:
labwc, foot, waybar, wayvnc, mesa, libwayland, libinput, xkbcommon; Alpine:
labwc, foot, waybar, wayvnc, mesa-vulkan-virtio, mesa-dri-gallium, ...; Arch:
equivalent), then builds/installs the accelerator objects with the root's
compiler, or takes the prebuilt ones from `/AOK/bundled/<libc>-<arch>/`.

What it installs into the rootfs:

| Path | What |
|---|---|
| `/usr/local/lib/aok-wl/libaok-pixman.so` | LD_PRELOAD pixman accelerator shim (`ISH_SYS_PIXOP`) |
| `/usr/local/lib/aok-wl/libaok-wl-release-guard.so` | wlroots duplicate shm-buffer release guard |
| `/usr/local/bin/aok-wl-session` | compositor launcher: wayland display, session bus, GPU probe and software fallback |
| `/usr/local/bin/aok-wl-doctor` | reports stack state, GPU probe, shim availability, bridge state |
| `/usr/local/bin/aok-wl-compositor` | bridge launcher: a compositor under the session env (AOK bridge only) |
| `/etc/profile.d/aok-wl.sh` | `AOK_WL_LIBDIR` for login shells |
| `/usr/local/share/aok-wl/` | licence and provenance |

## Runtime

```sh
aok-wl-session --compositor labwc --renderer auto   # auto: gpu if Venus/zink check passes, else pixman
aok-wl-doctor --json                               # machine readable state
```

`aok-wl-session` writes a ready file (`$XDG_RUNTIME_DIR/aok-wl.ready`), starts
the compositor with the AOK env (`WLR_RENDERER`, `LD_PRELOAD`), and starts
`aok-wl-present` when compositing on the GPU so frames reach the app through
the AOK display channel instead of VNC. The same script runs under a normal
distro session: with no AOK present it degrades to a plain compositor launch.

## AOK bridge

AOK-Workstation runs its desktop from `/AOK/tools/start-wayland.sh`, which
lives in the app's read-only filesystem, not in the rootfs. The bridge routes
that start through the installed `aok-wl-session` from the rootfs side:

- **Compositor wrappers** — `<prefix>/bin/aok-wl-compositor` and symlinks
  `labwc`, `sway`, `wayfire` (only where that compositor is installed) in
  `<prefix>/bin`. AOK starts the compositor by name on PATH and
  `/usr/local/bin` comes before `/usr/bin` in the session PATH, so the wrapper
  runs `aok-wl-session --compositor <name> -- "$@"`, which exports the
  renderer/accelerator environment and execs the real binary (found past the
  wrapper directory). AOK's own desktop choice, seeding, panel and `wl-present`
  logic are untouched.
- **start-wayland.sh patch** — if the rootfs carries a copy of
  `start-wayland.sh` (any of `/AOK/tools`, `/usr/local/bin`,
  `/usr/local/share/aok/tools`, `/usr/local/lib/aok/tools`, `/opt/AOK/tools`,
  `/usr/share/aok/tools`), the line `set -- $COMPOSITOR_CMD` in
  `start_compositor()` is wrapped so the spawn is
  `<prefix>/bin/aok-wl-session --compositor <name> -- <argv>` — it works even
  with `--prefix /opt/x`, whose bin directory is not on AOK's session PATH.
  The original is kept as `<file>.aokwl-orig`; `--uninstall` restores it byte
  for byte.
- **Auto-detection** — enabled when the rootfs has `/AOK/tools`, any
  `/etc/aok-*` marker (`aok-desktop.conf`, `aok-binds`, `aok-companion-root`,
  `aok-wayland-root`, `aok-locale`, `aok-gpu.conf`, `aok-games.conf`), or a
  `start-wayland.sh` copy. `--aok-bridge` forces it, `--no-bridge` disables it.
- `AOK_WL_BRIDGE_OFF=1` in the session environment makes both the wrapper and
  the patched script stand aside and run AOK's stock command.
- `aok-wl-doctor --json` reports `bridge_wrappers` and `bridge_patched`;
  state lives in `<prefix>/lib/aok-wl/aok-bridge.state`.

Shims already in `LD_PRELOAD` (AOK's own `libish-pixman.so`,
`libish-wl-release-guard.so`) are not added a second time by the session.

## Native Darwin host (`darwin/`, AOKWayland)

A native Wayland server framework for iOS/Darwin, so Wayland clients in **any
installed rootfs** get a display from the app process itself — no guest
compositor, no VNC:

- the portable C11 core (`darwin/Sources/AOKWaylandCore`) is a Wayland server:
  `wl_display`/`wl_registry`/`wl_callback`, `wl_compositor`/`wl_surface`,
  `wl_shm` (ARGB8888/XRGB8888), `wl_seat`+`wl_pointer`+`wl_keyboard` (xkb
  keymap over a passed fd), `wl_output`, `xdg_wm_base`/`xdg_surface`/
  `xdg_toplevel`. One fullscreen output, `wl_shm` buffers scaled to it.
- `darwin/Sources/AOKWaylandDarwin` is the Objective-C layer: `AWLHost` (owns
  the core, frame delegate, input methods) and `AWLView` (UIView +
  CAMetalLayer, aspect-fit blit, touch → pointer, two-finger pan → scroll,
  hardware HID keys → evdev codes, software keyboard → key presses).
- clients in the rootfs connect over a unix socket; `aok-wl-session` points
  them at it when a native host is configured:

  ```sh
  aokwl-install --rootfs DIR --host-socket /tmp/aokwl-darwin.sock   # writes /etc/aok-wl-host
  aok-wl-session -- my-app      # exports WAYLAND_DISPLAY=<socket>; no guest compositor
  # or: AOK_WL_HOST_SOCKET=/tmp/aokwl-darwin.sock aok-wl-session --dry-run
  ```

Protocol coverage: `wl_compositor`/`wl_surface`, `wl_shm`, `wl_seat` +
pointer/keyboard/touch, `wl_output`, `xdg_wm_base`, `wl_data_device_manager`
clipboard (client selections + host clipboard source) and drag and drop,
`wl_subcompositor`/`wl_subsurface`.

`darwin/README.md` covers the protocol subset, the C API, the Objective-C /
Swift API, building (SwiftPM local package, `xtool` example app,
`Tools/build-xcframework.sh`, and a pure-Python `xip-extract-sdk.py` +
clang/ld64.lld `build-objc-demo.sh` path that needs no Xcode) and the limits.
The C core is tested by `tests/test-darwin-core.sh` (real libwayland client,
where SCM_RIGHTS works), `tests/test-darwin-core-nofd.sh` (raw wire-protocol
client, runs everywhere), `tests/test-darwin-selftest.sh` (the demo app's own
loopback self-test client), `tests/test-darwin-robust.sh` (malformed wire
input), `tests/test-darwin-dnd.sh` (drag and drop) and, opt-in,
`tests/test-darwin-qemu-fd.sh`
(`AOKWL_QEMU_FD=1`: boots a small Alpine kernel in qemu-system-aarch64 to
exercise the fd-passing paths with a real kernel).

## Layout

```
lib/common.sh        logging, arch/libc helpers, program lookup
lib/detect.sh        rootfs inspection: distro, arch, libc, package manager
lib/packages.sh      per-distro package sets and install commands
lib/accelerate.sh    shim build/install, GPU probe, renderer selection
lib/session.sh       compositor env construction and launch
lib/bridge.sh        AOK bridge: wrappers, start-wayland.sh patch, state
bin/aokwl-install    installer/uninstaller
bin/aok-wl-session   session launcher (--compositor NAME [-- ARGS...])
bin/aok-wl-compositor  bridge launcher (symlinked as labwc/sway/wayfire)
bin/aok-wl-doctor    diagnostics
src/pixman_shim.c    portable pixman interposer (accelerator when present, pass-through otherwise)
src/wl_release_guard.c  libwayland-client release guard
tools/               standalone installer builder and body
dist/aokwl-install.sh  generated single-file installer
darwin/Sources/AOKWaylandCore/    portable C11 Wayland server core (aokwl.h API)
darwin/Sources/AOKWaylandDarwin/  Objective-C/Metal/UIKit host framework (AWLHost, AWLView)
darwin/Tests/        C test server, libwayland test client, raw protocol client
darwin/ExampleApp/   SwiftUI demo host app (xtool.yml)
darwin/Tools/        keymap generator, xcframework script
tests/               shell test suite (no network; chroot parts need root + busybox)
```

The pixman shim falls back to pass-through whenever `ISH_SYS_PIXOP` is
unavailable, so installing it is always safe on stock iSH, a plain Linux box,
or with the accelerator switched off.

## Tests

```sh
sh tests/run.sh
```
