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
`--shims-only`, `--no-shims`, `--force`, `--dry-run`, `--quiet`, `--uninstall`.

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
| `/usr/local/bin/aok-wl-present` | client-side frame/input bridge to the AOK display channel |
| `/usr/local/bin/aok-wl-doctor` | reports stack state, GPU probe, shim availability |
| `/etc/profile.d/aok-wl.sh` | PATH/LD_PRELOAD for interactive shells |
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

## Layout

```
lib/common.sh        libc/arch detection, logging, path helpers
lib/detect.sh        rootfs inspection: distro, arch, libc, package manager
lib/packages.sh      per-distro package sets and install commands
lib/accelerate.sh    shim build/install, GPU probe, renderer selection
lib/session.sh       compositor env construction and launch
bin/aokwl-install    installer/uninstaller
bin/aok-wl-session   session launcher
bin/aok-wl-doctor    diagnostics
src/pixman_shim.c    portable pixman interposer (accelerator when present, pass-through otherwise)
src/wl_release_guard.c  libwayland-client release guard
tests/               shell test suite (no network, no root required)
```

The pixman shim falls back to pass-through whenever `ISH_SYS_PIXOP` is
unavailable, so installing it is always safe on stock iSH, a plain Linux box,
or with the accelerator switched off.

## Tests

```sh
sh tests/run.sh
```
