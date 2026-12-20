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
