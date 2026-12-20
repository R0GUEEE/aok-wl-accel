#!/usr/bin/env python3
"""wlraw_client.py — a raw Wayland wire-protocol client for the AOKWayland
host core, for sandboxes whose unix sockets do not pass file descriptors
(so libwayland + wl_shm fds cannot be used; see test-darwin-core-nofd.sh).

  wlraw_client.py SOCKET SHM_FILE

Writes a 160x120 ARGB8888 test pattern into SHM_FILE (the server is built
with AOKWL_TEST_HOOKS and opens AOKWL_TEST_SHM_FILE as the wl_shm pool when
the protocol fd is missing), drives the full create/configure/draw/input
sequence, and prints one line per protocol event it received."""
import os
import select
import socket
import struct
import sys
import time

SOCK, SHMFILE = sys.argv[1], sys.argv[2]

OUT_W, OUT_H = 320, 240          # server output size
BUF_W, BUF_H = 160, 120          # client buffer (smaller: exercises scaling)


def pad4(n):
    return (4 - n % 4) % 4


def u32(v):
    return struct.pack('<I', v & 0xffffffff)


def i32(v):
    return struct.pack('<i', v)


def fixed(v):
    return struct.pack('<i', int(round(v * 256)))


def wstr(s):
    b = s.encode() + b'\0'
    return u32(len(b)) + b + b'\0' * pad4(len(b))


def msg(obj, op, payload=b''):
    size = 8 + len(payload)
    assert size % 4 == 0, (obj, op, size)
    return struct.pack('<II', obj, (size << 16) | op) + payload


class Cursor:
    def __init__(self, data):
        self.d = data
        self.p = 0

    def u32(self):
        v = struct.unpack_from('<I', self.d, self.p)[0]
        self.p += 4
        return v

    def i32(self):
        v = struct.unpack_from('<i', self.d, self.p)[0]
        self.p += 4
        return v

    def fixed(self):
        return self.i32() / 256.0

    def string(self):
        n = self.u32()
        s = self.d[self.p:self.p + n - 1].decode('utf-8', 'replace')
        self.p += (n + 3) & ~3
        return s

    def array(self):
        n = self.u32()
        a = self.d[self.p:self.p + n]
        self.p += (n + 3) & ~3
        return a


class Conn:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.connect(path)
        self.buf = b''
        self.iface = {}
        self.next_id = 20
        self.events = []      # (iface, opcode_name, decoded dict)
        self.done_ids = []    # ids from wl_display.delete_id
        self.serial_seen = []

    def name(self, iface):
        self.next_id += 1
        self.iface[self.next_id] = iface
        return self.next_id

    def send(self, obj, op, payload=b''):
        self.s.sendall(msg(obj, op, payload))

    def pump(self, timeout=0.4):
        end = time.time() + timeout
        while time.time() < end:
            r, _, _ = select.select([self.s], [], [], max(0, end - time.time()))
            if not r:
                continue
            chunk = self.s.recv(65536)
            if not chunk:
                return False
            self.buf += chunk
            while len(self.buf) >= 8:
                obj, hdr = struct.unpack_from('<II', self.buf, 0)
                size = hdr >> 16
                op = hdr & 0xffff
                if len(self.buf) < size:
                    break
                payload = self.buf[8:size]
                self.buf = self.buf[size:]
                self.handle(obj, op, payload)
        return True

    # ---- event dispatch ---------------------------------------------------
    def handle(self, obj, op, payload):
        c = Cursor(payload)
        if obj == 1:  # wl_display
            if op == 0:  # error
                oid = c.u32(); code = c.u32(); m = c.string()
                print(f"DISPLAY-ERROR obj={oid} code={code} msg={m}")
            elif op == 1:  # delete_id
                i = c.u32(); self.done_ids.append(i)
                print(f"DELETE-ID {i}")
            return
        iface = self.iface.get(obj, f"obj{obj}")
        if iface == 'wl_registry':
            if op == 0:
                name = c.u32(); s = c.string(); ver = c.u32()
                print(f"GLOBAL {name} {s} v{ver}")
                self.events.append((s, 'global', (name, ver)))
            elif op == 1:
                c.u32()
            return
        if iface == 'wl_callback':
            if op == 0:
                t = c.u32()
                print(f"CALLBACK-DONE {t}")
                self.events.append(('wl_callback', 'done', t))
            return
        if iface == 'wl_shm':
            if op == 0:
                f = c.u32()
                print(f"SHM-FORMAT {f}")
                self.events.append(('wl_shm', 'format', f))
            return
        if iface == 'wl_seat':
            if op == 0:
                caps = c.u32(); print(f"SEAT-CAPABILITIES {caps}")
            elif op == 1:
                n = c.string(); print(f"SEAT-NAME {n}")
            return
        if iface == 'wl_keyboard':
            if op == 0:
                # keymap: format(uint), fd(h), size(uint) -- fd has no wire bytes
                fmt = c.u32(); size = c.u32()
                print(f"KEYMAP fmt={fmt} size={size}")
                self.events.append(('wl_keyboard', 'keymap', (fmt, size)))
            elif op == 1:
                serial = c.u32(); surf = c.u32(); keys = c.array()
                print("KEYBOARD-ENTER")
                self.events.append(('wl_keyboard', 'enter', serial))
            elif op == 2:
                print("KEYBOARD-LEAVE")
            elif op == 3:
                serial = c.u32(); t = c.u32(); key = c.u32(); st = c.u32()
                print(f"KEY {key} {st}")
                self.events.append(('wl_keyboard', 'key', (key, st)))
            elif op == 4:
                serial = c.u32(); dep = c.u32(); lat = c.u32(); lock = c.u32(); grp = c.u32()
                print(f"MODIFIERS {dep} {lat} {lock} {grp}")
                self.events.append(('wl_keyboard', 'modifiers', (dep, lat, lock, grp)))
            elif op == 5:
                rate = c.i32(); delay = c.i32()
                print(f"REPEAT-INFO {rate} {delay}")
            return
        if iface == 'wl_pointer':
            if op == 0:
                serial = c.u32(); surf = c.u32(); x = c.fixed(); y = c.fixed()
                print(f"POINTER-ENTER {x:.2f} {y:.2f}")
                self.events.append(('wl_pointer', 'enter', (x, y)))
            elif op == 1:
                print("POINTER-LEAVE")
            elif op == 2:
                t = c.u32(); x = c.fixed(); y = c.fixed()
                print(f"POINTER-MOTION {x:.2f} {y:.2f}")
                self.events.append(('wl_pointer', 'motion', (x, y)))
            elif op == 3:
                serial = c.u32(); t = c.u32(); b = c.u32(); st = c.u32()
                print(f"POINTER-BUTTON {b} {st}")
                self.events.append(('wl_pointer', 'button', (b, st)))
            elif op == 4:
                t = c.u32(); axis = c.u32(); v = c.fixed()
                print(f"POINTER-AXIS {axis} {v:.2f}")
                self.events.append(('wl_pointer', 'axis', (axis, v)))
            elif op == 5:
                print("POINTER-FRAME")
                self.events.append(('wl_pointer', 'frame', None))
            return
        if iface == 'wl_buffer':
            if op == 0:
                print("BUFFER-RELEASE")
                self.events.append(('wl_buffer', 'release', None))
            return
        if iface == 'xdg_toplevel':
            if op == 0:
                w = c.i32(); h = c.i32(); states = c.array()
                print(f"TOPLEVEL-CONFIGURE {w} {h}")
                self.events.append(('xdg_toplevel', 'configure', (w, h)))
            elif op == 1:
                print("TOPLEVEL-CLOSE")
            return
        if iface == 'xdg_surface':
            if op == 0:
                serial = c.u32()
                print(f"XDG-CONFIGURE {serial}")
                self.events.append(('xdg_surface', 'configure', serial))
            return
        if iface == 'wl_touch':
            if op == 0:
                serial = c.u32(); t = c.u32(); surf = c.u32(); tid = c.i32()
                x = c.fixed(); y = c.fixed()
                print(f"TOUCH-DOWN id={tid} x={x:.2f} y={y:.2f}")
                self.events.append(('wl_touch', 'down', tid))
            elif op == 1:
                serial = c.u32(); t = c.u32(); tid = c.i32()
                print(f"TOUCH-UP id={tid}")
                self.events.append(('wl_touch', 'up', tid))
            elif op == 2:
                t = c.u32(); tid = c.i32(); x = c.fixed(); y = c.fixed()
                print(f"TOUCH-MOTION id={tid} x={x:.2f} y={y:.2f}")
                self.events.append(('wl_touch', 'motion', tid))
            elif op == 3:
                print("TOUCH-FRAME")
                self.events.append(('wl_touch', 'frame', None))
            elif op == 4:
                print("TOUCH-CANCEL")
            return
        if iface == 'wl_data_device':
            if op == 0:
                oid = c.u32()
                self.iface[oid] = 'wl_data_offer'
                print(f"DATA-OFFER {oid}")
                self.events.append(('wl_data_device', 'data_offer', oid))
            elif op == 5:
                oid = c.u32()
                print(f"SELECTION {oid}")
                self.events.append(('wl_data_device', 'selection', oid))
            return
        if iface == 'wl_data_offer':
            if op == 0:
                m = c.string()
                print(f"OFFER {m}")
                self.events.append(('wl_data_offer', 'offer', m))
            return
        if iface == 'wl_data_source':
            if op == 2:
                print("SOURCE-CANCELLED")
                self.events.append(('wl_data_source', 'cancelled', None))
            return
        print(f"UNKNOWN-EVENT {iface} op={op}")


def write_shm():
    """320x240 output scaling test: 160x120 ARGB8888 buffer, left red, right green."""
    px = bytearray()
    red = struct.pack('<I', 0xFFFF0000)   # premultiplied ARGB8888
    green = struct.pack('<I', 0xFF00FF00)
    for y in range(BUF_H):
        px += red * (BUF_W // 2) + green * (BUF_W - BUF_W // 2)
    with open(SHMFILE, 'wb') as f:
        f.write(px)
    return len(px)


def main():
    c = Conn(SOCK)
    c.iface[1] = 'wl_display'

    # get_registry -> id 2
    reg = 2
    c.iface[reg] = 'wl_registry'
    c.send(1, 1, u32(reg))
    c.pump(0.5)

    globals_seen = {name: (gname, ver) for (name, _, (gname, ver)) in c.events if name == 'wl_registry'}
    # order of tuple above: events store (iface, 'global', (gname, ver)); rebuild cleanly
    globals_seen = {}
    for (iface, ev, data) in c.events:
        if iface in ('wl_compositor', 'wl_shm', 'wl_seat', 'wl_output', 'xdg_wm_base', 'wl_data_device_manager', 'wl_subcompositor') and ev == 'global':
            globals_seen[iface] = data
    for want in ('wl_compositor', 'wl_shm', 'wl_seat', 'xdg_wm_base', 'wl_data_device_manager', 'wl_subcompositor'):
        if want not in globals_seen:
            print(f"MISSING-GLOBAL {want}")
            return 1

    comp = c.name('wl_compositor')
    c.send(reg, 0, u32(globals_seen['wl_compositor'][0]) + wstr('wl_compositor') + u32(4) + u32(comp))
    shm = c.name('wl_shm')
    c.send(reg, 0, u32(globals_seen['wl_shm'][0]) + wstr('wl_shm') + u32(1) + u32(shm))
    seat = c.name('wl_seat')
    c.send(reg, 0, u32(globals_seen['wl_seat'][0]) + wstr('wl_seat') + u32(5) + u32(seat))
    wm = c.name('xdg_wm_base')
    c.send(reg, 0, u32(globals_seen['xdg_wm_base'][0]) + wstr('xdg_wm_base') + u32(1) + u32(wm))
    ddm = c.name('wl_data_device_manager')
    c.send(reg, 0, u32(globals_seen['wl_data_device_manager'][0]) + wstr('wl_data_device_manager') + u32(3) + u32(ddm))
    subc = c.name('wl_subcompositor')
    c.send(reg, 0, u32(globals_seen['wl_subcompositor'][0]) + wstr('wl_subcompositor') + u32(1) + u32(subc))
    c.pump(0.4)

    kb = c.name('wl_keyboard')
    c.send(seat, 1, u32(kb))          # wl_seat.get_keyboard
    ptr = c.name('wl_pointer')
    c.send(seat, 0, u32(ptr))         # wl_seat.get_pointer
    touch = c.name('wl_touch')
    c.send(seat, 2, u32(touch))       # wl_seat.get_touch
    ddev = c.name('wl_data_device')
    c.send(ddm, 1, u32(ddev) + u32(seat))  # get_data_device
    cb = c.name('wl_callback')
    c.send(1, 0, u32(cb))             # wl_display.sync
    c.pump(0.4)

    surf = c.name('wl_surface')
    c.send(comp, 0, u32(surf))        # wl_compositor.create_surface
    xs = c.name('xdg_surface')
    c.send(wm, 2, u32(xs) + u32(surf))  # xdg_wm_base.get_xdg_surface
    tl = c.name('xdg_toplevel')
    c.send(xs, 1, u32(tl))            # xdg_surface.get_toplevel
    c.send(tl, 2, wstr('rawtest'))    # set_title
    c.send(tl, 3, wstr('aokwl.raw'))  # set_app_id
    c.send(surf, 6)                   # initial commit
    c.pump(0.5)

    conf_serials = [d for (i, e, d) in c.events if i == 'xdg_surface' and e == 'configure']
    if not conf_serials:
        print("NO-CONFIGURE")
        return 1
    c.send(xs, 4, u32(conf_serials[-1]))  # ack_configure

    size = write_shm()
    pool = c.name('wl_shm_pool')
    c.send(shm, 0, u32(pool) + i32(size))   # create_pool (fd has no wire bytes)
    buf = c.name('wl_buffer')
    c.send(pool, 0, u32(buf) + i32(0) + i32(BUF_W) + i32(BUF_H) + i32(BUF_W * 4) + u32(0))
    c.send(surf, 1, u32(buf) + i32(0) + i32(0))     # attach
    c.send(surf, 2, i32(0) + i32(0) + i32(BUF_W) + i32(BUF_H))  # damage
    fcb = c.name('wl_callback')
    c.send(surf, 3, u32(fcb))                       # frame callback
    c.send(surf, 6)                                 # commit
    c.pump(1.2)                                     # frame + injected input + touch + host clipboard + resize

    # a second client takes the selection: this client must be offered it
    run_peer()
    c.pump(0.8)
    print("CLIPBOARD-SECOND-SELECTION-DONE")

    # subsurface: a 40x40 all-red buffer at (210,150) above the scaled frame
    child = c.name('wl_surface')
    c.send(comp, 0, u32(child))
    sub = c.name('wl_subsurface')
    c.send(subc, 1, u32(sub) + u32(child) + u32(surf))  # get_subsurface
    c.send(sub, 1, i32(210) + i32(150))                 # set_position
    pool2 = c.name('wl_shm_pool')
    # stride 640 = a full source row: 40 px from its red left half, every row
    c.send(shm, 0, u32(pool2) + i32(640 * 40))          # second pool (same backing file in hook mode)
    cbuf = c.name('wl_buffer')
    c.send(pool2, 0, u32(cbuf) + i32(0) + i32(40) + i32(40) + i32(640) + u32(0))
    c.send(child, 1, u32(cbuf) + i32(0) + i32(0))       # attach
    c.send(child, 6)                                    # commit
    c.pump(0.6)
    print("SUBSURFACE-COMMITTED")
    c.send(cbuf, 0)
    c.send(sub, 0)
    c.send(child, 0)
    c.pump(0.2)

    # destroy the buffer and the surface, then leave
    c.send(buf, 0)
    c.send(surf, 0)
    c.pump(0.2)
    c.s.close()
    return 0


def run_peer():
    """Second connection: bind seat + data_device_manager, offer mimes on a
    wl_data_source and set it as the selection."""
    p = Conn(SOCK)
    p.iface[1] = 'wl_display'
    reg = 2
    p.iface[reg] = 'wl_registry'
    p.send(1, 1, u32(reg))
    p.pump(0.5)
    g2 = {}
    for (iface, ev, data) in p.events:
        if ev == 'global':
            g2[iface] = data
    if 'wl_seat' not in g2 or 'wl_data_device_manager' not in g2:
        print("PEER-MISSING-GLOBALS")
        return
    pseat = p.name('wl_seat')
    p.send(reg, 0, u32(g2['wl_seat'][0]) + wstr('wl_seat') + u32(5) + u32(pseat))
    pddm = p.name('wl_data_device_manager')
    p.send(reg, 0, u32(g2['wl_data_device_manager'][0]) + wstr('wl_data_device_manager') + u32(3) + u32(pddm))
    p.pump(0.3)
    pdev = p.name('wl_data_device')
    p.send(pddm, 1, u32(pdev) + u32(pseat))
    psrc = p.name('wl_data_source')
    p.send(pddm, 0, u32(psrc))                 # create_data_source
    p.send(psrc, 0, wstr('text/plain;charset=utf-8'))  # offer
    p.send(psrc, 0, wstr('text/plain'))
    p.send(pdev, 1, u32(psrc) + u32(0))        # set_selection(source, serial)
    p.pump(0.3)
    p.s.close()


if __name__ == '__main__':
    sys.exit(main())
