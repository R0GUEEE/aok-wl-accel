# AOKWayland — native Darwin Wayland host

A Wayland server that runs natively on iOS/Darwin. Wayland clients in **any
installed rootfs** (Devuan, Alpine, Arch, native — anything with libwayland
clients: foot, GTK, Qt, SDL, …) connect to its unix socket and get a display,
pointer and keyboard; the host draws the output with Metal and feeds input from
UIKit. No Linux compositor, no VNC, no app-private kernel transport: the
rootfs only needs `WAYLAND_DISPLAY` pointing at the socket.

```
rootfs clients (foot, gtk, qt, …)         iOS app
  libwayland-client                         AOKWayland.framework
        │  unix socket (wl_display, wl_shm, wl_seat, xdg-shell)
        ▼                                         │
  /tmp/aokwl-darwin.sock ───────────────►  AOKWaylandCore (C11, portable)
                                                 │ present(frame: BGRA pixels)
                                            AWLHost ──► AWLView
                                                 │          CAMetalLayer + MTLTexture
                                            touch / keys ◄── UIKit
```

## What is in this directory

| path | what |
|---|---|
| `Sources/AOKWaylandCore/` | portable POSIX C11 Wayland server: no libwayland, no dependency beyond libc (`include/aokwl/aokwl.h` is the public C API) |
| `Sources/AOKWaylandDarwin/` | Objective-C framework layer: `AWLHost` (owns the core, delegate for frames, input API), `AWLView` (UIView + CAMetalLayer, aspect-fit, touch/gestures/hardware + software keyboard) |
| `Tests/` | a test server driver (`aokwl_test_server.c`, writes frames as PPM, injects input), a real libwayland client (`wltest_client.c`, xdg-shell + wl_shm) and a raw wire-protocol client (`wlraw_client.py`) |
| `ExampleApp/` | minimal SwiftUI host app (`AWLDemo`) depending on this package; has `xtool.yml` |
| `Tools/` | `gen-keymap.c` (generates the embedded xkb keymap), `build-xcframework.sh` |

Tests live in the repository root: `tests/test-darwin-core.sh` (libwayland
client; needs a kernel that passes SCM_RIGHTS),
`tests/test-darwin-core-nofd.sh` (raw wire client; runs anywhere, including
sandboxes that drop socket ancillary data), `tests/test-darwin-selftest.sh`
(the demo's `AWLSelfTest.c` against the core on Linux via
`darwin/Tests/selftest_harness.c`; fd-passing mode when available, else the
core's test hooks with only the keymap-fd check expected to fail),
`tests/test-darwin-robust.sh` (malformed wire input: truncated headers,
impossible sizes, unknown ids, undefined opcodes, out-of-range shm buffers,
double destroys, oversized strings; the server must answer with the right
`wl_display.error` and keep serving valid clients) and `tests/test-darwin-dnd.sh`
(drag and drop flow: `darwin/Tests/wldnd_client.py` drives the test server's
stdin input channel while a raw client drags).

Real-kernel fd-passing validation without a CI runner:
`tests/test-darwin-qemu-fd.sh` (opt-in, `AOKWL_QEMU_FD=1`) boots a tiny Alpine
virt kernel + custom initramfs (`darwin/Tools/qemu-fd-initramfs.py`) in
`qemu-system-aarch64` (TCG, no KVM), runs the self-test harness and the
libwayland client there, and checks that the keymap fd, the wl_shm fds, the
clipboard `receive`/`send`/echo round-trips and the rest behave on a kernel
whose unix sockets really pass SCM_RIGHTS. The guest also runs the repo's
shell-only tests (`tests/test-session.sh`, `tests/test-detect.sh`) against its
busybox/musl userland (the initramfs carries `lib/`, `bin/`, `tests/` under
`/repo`). About two minutes; downloads the 9.7 MB netboot kernel once
(`/tmp/vmlinuz-virt`, or set `AOKWL_QEMU_KERNEL`). AddressSanitizer is not
usable in the iSH sandbox (its shadow-memory reservation fails there), so the
robustness test relies on protocol assertions rather than a sanitizer.

## Protocol implemented

Source files: `core.c` (server, client I/O, object table, events, input
injection), `protocol.c` (display/registry/compositor/shm/surface/output/seat/
pointer/keyboard/touch), `xdg_shell.c`, `data_device.c` (clipboard + drag and
drop + host clipboard source), `subcompositor.c`. Every interface table
carries its request count: a request opcode the interface does not define is a
`wl_display.error` (invalid method) and the client is disconnected, like any
other protocol violation (malformed size, unknown object id).

- `wl_display` (sync, get_registry, delete_id, error), `wl_registry` (bind)
- `wl_callback` (frame callbacks and sync)
- `wl_compositor` / `wl_surface` / `wl_region`: attach, damage, frame, commit,
  set_buffer_scale, destroy; NULL attach unmaps
- `wl_shm` / `wl_shm_pool` / `wl_buffer`: ARGB8888 and XRGB8888, fd passed with
  SCM_RIGHTS, pool mapped read-only, `wl_buffer.release` after each commit
- `wl_seat` / `wl_pointer` / `wl_keyboard` / `wl_touch` / `wl_output`: seat
  capabilities pointer|keyboard|touch (7) and name; pointer enter/leave/
  motion/button/axis/frame; keyboard keymap (xkb text v1, US layout, 65 KB,
  passed as an fd), enter/leave/key/modifiers/repeat_info; touch down/up/
  motion/frame/cancel on the focused surface; output geometry/mode/scale/done
- `wl_data_device_manager` (v3) clipboard: `create_data_source`,
  `get_data_device`, `set_selection` (cancels the previous owner, clears a
  client selection's cached text), selection broadcast as `data_offer` +
  `wl_data_offer.offer(mime)` per type + `selection`; a client offer is not
  sent to its own owner (owner gets `selection(NULL)`); `wl_data_offer.receive`
  forwards the caller's fd to the selection owner as `wl_data_source.send`.
  The host is a data source too: `aokwl_server_set_clipboard_text()` offers
  text/plain;charset=utf-8, text/plain and UTF8_STRING and fulfils `receive`
  directly from memory; `aokwl_server_fetch_clipboard()` asks a client owner
  for its text into a pipe read while stepping (drained into the cached text,
  `clipboardSerial` bumps). Drag-and-drop requests (`start_drag`, `accept`,
  `set_actions`) are accepted and ignored.
- `xdg_wm_base` / `xdg_surface` / `xdg_toplevel` / `xdg_positioner` /
  `xdg_popup`: toplevel configure at output size (re-sent on resize),
  configure/ack, title/app-id/parent/etc. accepted; popups are created and
  ignored

- `wl_subcompositor` / `wl_subsurface`: `get_subsurface` (role checks: the
  surface must not already be a toplevel or subsurface, and not its own
  parent), `set_position`, `place_above`/`place_below` ordering, `destroy`.
  A commit on a subsurface re-composites its whole tree: the root buffer is
  scaled to the output, each subsurface is copied 1:1 at its offset (clipped),
  children above their parent in list order. `set_sync`/`set_desync` are
  accepted (composition is always immediate).

- drag and drop (v3 actions, single target): `wl_data_device.start_drag(source,
  origin, icon, serial)` sends the surface's client (the target) a drag
  `wl_data_offer` (`data_offer` + one `offer` per mime type), `source_actions`
  when the source set actions, and `enter(serial, surface, x, y, offer)` at the
  pointer position; pointer motion while dragging becomes
  `wl_data_device.motion`; releasing the dragging button sends `drop` to the
  target and `wl_data_source.dnd_drop_performed` to the source; the target's
  `accept`/`set_actions` negotiate the action (`wl_data_offer.action` +
  `wl_data_source.action`), `receive` forwards the fd to the source's
  `wl_data_source.send`, and `finish` sends `wl_data_source.action` +
  `dnd_finished`, `wl_data_device.leave` and deletes the drag offer. A source
  destroyed, target device gone or offer destroyed mid-drag cancels it
  (`wl_data_source.cancelled`, `leave`). The icon surface is accepted and not
  drawn; drags begin only with `start_drag`.

Not implemented: multi-client drag targets (a drag's target is the client
owning the mapped toplevel under the pointer; DnD icons are not drawn),
dmabuf buffers, EGL/Vulkan buffer sharing, multiple outputs or windows (one
fullscreen output; a committed surface is scaled to it), server-side
decorations and popup positioning, non-US keymaps.

## C API (`aokwl/aokwl.h`)

```c
aokwl_server *s = aokwl_server_create(1179, 2556);
aokwl_backend be = { .ctx = self, .present = on_frame, .resized = on_resize };
aokwl_server_set_backend(s, &be);
aokwl_server_listen(s, "/path/to/aokwl-darwin.sock");
for (;;) aokwl_server_step(s, 16);        /* or aokwl_server_run(s) */
aokwl_server_pointer_motion(s, 100, 200);
aokwl_server_pointer_button(s, 0x110, 1);   /* left down */
aokwl_server_keyboard_key(s, 30, 1);        /* KEY_A down */
aokwl_server_resize(s, 828, 1792);
```

`present` receives a borrowed `aokwl_frame` (BGRA8888, stride in pixels, new
`serial` per frame). The core is single-threaded: call `step` and all input
functions on one thread (the main thread in `AWLView`).

## Objective-C / Swift

```objc
AWLHost *host = [[AWLHost alloc] initWithSocketPath:@"/tmp/aokwl-darwin.sock"
                                               width:1179 height:2556];
host.delegate = self;
[host startWithError:&error];
AWLView *view = [[AWLView alloc] initWithFrame:self.view.bounds host:host];
[self.view addSubview:view];        // steps the host on a CADisplayLink
```

`AWLView` presents the newest frame aspect-fit (nearest-neighbour scaled),
maps one-finger drags to the left pointer button, a two-finger pan to the
scroll axis, a two-finger tap to the right button; hardware keys become evdev
key codes through the HID usage table; the on-screen keyboard (`UIKeyInput`)
types US-layout characters as key presses.

From Swift: `import AOKWaylandDarwin` (product `AOKWayland`).

`AWLView` input modes: `sendsTouches = NO` (default) — one finger is the
pointer (left button), a two-finger pan is `wl_pointer.axis`, a two-finger tap
the right button. `sendsTouches = YES` — every finger becomes a `wl_touch`
point (`touchDown/Move/Up` with an id that stays with that finger until it
lifts; `touchCancel` on system cancellation, ids from 10 up) and the pointer
gestures are disabled. With `pinchSendsTwoPointTouch = YES` as well, a
two-finger pinch becomes one two-point touch sequence — `down` on ids 2 and 3
when the pinch begins, `move` for both as it changes, `up` on both when it
ends (`touchCancel` if the system cancels it) — while a single finger stays
one touch point.

Clipboard and touch on `AWLHost`: `-setClipboardText:` / `-clipboardText` /
`-fetchClipboard` / `clipboardSerial` (the host clipboard source, and pulling
text from a client selection), and `-touchDownWithId:x:y:` /
`-touchMoveWithId:x:y:` / `-touchUpWithId:` / `-touchCancel` (`wl_touch`).
The C API has the same calls (`aokwl_server_set_clipboard_text`,
`aokwl_server_get_clipboard_text`, `aokwl_server_fetch_clipboard`,
`aokwl_server_clipboard_serial`, `aokwl_server_touch_*`).

Status properties on `AWLHost` (for overlays and diagnostics):
`clientCount` (connected Wayland clients), `frameSerial` (frames presented so
far), `outputWidth`/`outputHeight`, `lastProtocolError` and
`protocolErrorCount` — the last `wl_display.error` the host sent to a client
(the client is disconnected after one) and how many were sent in total
(`aokwl_server_last_protocol_error()` / `aokwl_server_protocol_error_count()`
in the C API).

### Demo app (`ObjCDemo/`)

Objective-C-only host app (`main.m`, `AppDelegate`, `DemoViewController`,
`SettingsViewController`) used by `Tools/build-objc-demo.sh`:

- the screen is the host's `AWLView` (full-screen output);
- a translucent status bar (top-left, refreshed 4×/s) shows
  `clients N   frames M   WxH` and the socket path; below it a red
  `DISPLAY-ERROR ×N: <message>` line appears when the host has sent a
  `wl_display.error` (and disappears when the host is restarted without one);
- **⚙ Settings** (bottom-right) opens a panel with the socket path and the
  output width × height. *Done* validates (path non-empty, 16–8192 px), saves
  them in `NSUserDefaults` and restarts the host: the old socket is unlinked,
  the new one bound, and the view re-attached; *Cancel* leaves everything as
  it was. The panel also shows the `export WAYLAND_DISPLAY=…` hint for the
  rootfs side and notes that the socket path may be a host path inside the
  rootfs tree.
- **Clipboard** (Settings → CLIPBOARD): a text field with **Copy to clients**
  (`[host setClipboardText:]` — the text becomes the Wayland selection offered
  to every client) and **Paste from client** (`[host fetchClipboard]`, the
  host asks the selection owner for its text and shows what arrived). The
  settings panel also has **TOUCH INPUT → Send touches as wl_touch**, stored
  in `NSUserDefaults` (`awl.touchMode`) and applied to `AWLView.sendsTouches`,
  and **Pinch = two-point touch (ids 2, 3)** (`awl.pinchTouch`,
  `AWLView.pinchSendsTwoPointTouch`). Recent clipboard texts (up to 8, kept in
  `NSUserDefaults` `awl.clipboardHistory` as the clipboard serial changes)
  appear as tappable chips under the buttons; the status bar shows the
  clipboard serial (`clip N`).
- **Self-test** (bottom-left) runs `AWLSelfTest.c`, a loopback Wayland wire
  client on a background thread against this host's own socket: it binds the
  globals, creates a toplevel, waits for the configure, acks it, allocates a
  64×48 ARGB8888 wl_shm buffer (fd passed with SCM_RIGHTS — Darwin has no
  memfd, so it is an unlinked file in `$TMPDIR`), attaches, commits a frame,
  then asks the app to inject pointer/keyboard input and checks the events it
  gets back. The report view shows one line per check
  (`connect`, `globals`, `seat capabilities`, `keymap via SCM_RIGHTS fd`,
  `xdg configure`, `frame committed`, `keyboard enter`, pointer enter/motion/
  button/axis, `keyboard key 30`, `keyboard modifiers`, `pointer frame`,
  `no wl_display.error`, `no unknown events`) and a `PASSED`/`FAILED (N
  failed)` heading; the same report goes to NSLog. **Copy report** (top-right
  of the panel) puts the report text on the pasteboard. Injecting input is
  dispatched to the main thread (where the host is stepped); the test thread
  only reads and writes its own socket. Beyond pointer/keyboard it checks:
  `wl_touch` down/motion/up/frame from an injected touch sequence; the host
  clipboard source (the app sets "aokwl-self-test" before the run: the data
  device must get its `data_offer` + mime offers + `selection`, and a
  `wl_data_offer.receive` must return that text); and the other direction —
  the test client makes its own selection, the app fetches it
  (`fetchClipboard`), and the echoed text comes back through a second
  `receive`. With `AOKWL_SELFTEST_NO_FD` set the two fd-carrying round-trips
  are reported as `skip` lines (for sandboxes whose kernels drop SCM_RIGHTS).

## Building

The framework is a SwiftPM package (iOS 15+, ARC), usable as a local package
from Xcode, or with `xtool`:

```sh
# Xcode: File > Add Package Dependencies > Add Local… → this directory,
#        link product AOKWayland, or open Package.swift.
# xtool (example app):
cd ExampleApp && xtool dev           # needs xtool setup + Darwin Swift SDK + a device
# XCFramework (macOS + Xcode):
sh Tools/build-xcframework.sh        # writes dist/AOKWayland.xcframework
```

### Without Xcode or xtool: pure-Python SDK extraction + clang/ld64.lld

If a genuine `Xcode.xip` is available but xtool cannot run (its Subprocess
calls hang in some emulated environments, e.g. iSH), the SDK can be pulled out
of the xip with Python alone and the demo app cross-compiled with clang and
`ld64.lld` from the `lld` package:

```sh
# 1. extract just the iPhoneOS SDK (streams the pbzx Content, parses cpio,
#    resolves xbs NULLcanary hardlink placeholders, normalises tbd targets)
python3 Tools/xip-extract-sdk.py /path/Xcode.xip /tmp/ios-sdk
# -> /tmp/ios-sdk/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk

# 2. cross-compile the Objective-C demo host app into an unsigned IPA
sh Tools/build-objc-demo.sh /tmp/ios-sdk/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk \
   /tmp/AOKWaylandDemo.ipa
```

`build-objc-demo.sh` compiles `AOKWaylandCore` (C11), `AWLHost.m`, `AWLView.m`
and `ObjCDemo/` (`main.m`, `AppDelegate.m`, `DemoViewController.m`,
`SettingsViewController.m`, `AWLSelfTest.c`, `Info.plist`) for
`arm64-apple-ios15.0`, links with `ld64.lld -adhoc_codesign` against the
extracted SDK's `.tbd` stubs and zips `Payload/AOKWaylandDemo.app`. The result
is an unsigned/adhoc-signed IPA (install with SideStore/AltStore, which
re-signs it). Needs Alpine packages `clang lld llvm` (or any clang 19+ with
`ld64.lld`), `python3`. The extracted SDK is ~230 MB.

The portable core builds and is tested without any Apple toolchain:

```sh
cc -std=c11 -O2 -fPIC -shared -I Sources/AOKWaylandCore/include \
   Sources/AOKWaylandCore/{core,protocol,xdg_shell,data_device,subcompositor}.c -o libaokwl.so
```

## Rootfs side (any installed filesystem)

Nothing has to be installed in the rootfs beyond what its Wayland clients
already use. Point `WAYLAND_DISPLAY` at the socket:

```sh
export WAYLAND_DISPLAY=/tmp/aokwl-darwin.sock     # absolute path is used as-is
foot                                               # or any xdg-shell client
```

With `aok-wl-accel` installed in the rootfs, record the socket once and
`aok-wl-session` exports it for every session instead of starting a guest
compositor:

```sh
aokwl-install --rootfs /path/to/rootfs --host-socket /tmp/aokwl-darwin.sock
# writes /etc/aok-wl-host; also: AOK_WL_HOST_SOCKET=... aok-wl-session
aok-wl-session -- my-program
```

In AOK-Workstation's layout the socket lives at a host path inside the booted
rootfs (e.g. `<rootfs>/tmp/aokwl-darwin.sock`), and the guest sees it as
`/tmp/aokwl-darwin.sock`; `AWLHost` is given the host path.

## Limits of the sandbox tests

This repository's CI and the iSH sandbox have no Apple SDK, so the Objective-C
files are compiled by SwiftPM/Xcode on a Mac, not here. The C core is built
with `-Wall -Wextra -Werror` and driven end to end by `tests/test-darwin-core.sh`
(libwayland-client + wl_shm fds) on kernels that pass SCM_RIGHTS, and by
`tests/test-darwin-core-nofd.sh` (raw wire client, `-DAOKWL_TEST_HOOKS`) on
kernels that do not.
