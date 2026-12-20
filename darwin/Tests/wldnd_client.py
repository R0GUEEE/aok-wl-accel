#!/usr/bin/env python3
"""wldnd_client.py — drag-and-drop (wl_data_device.start_drag) flow test.

  wldnd_client.py SERVER_BIN SOCKET SHM_FILE

Spawns the AOKWayland test server, connects one raw Wayland client (the drag
source and the surface under the pointer, so also the drag target), makes a
toplevel with a shm buffer, and then drives a drag:

  start_drag(source, surface, NULL, serial)
     -> data_offer, offer(mime), source_actions, enter(serial, surface, x, y, offer)
  server stdin: motion 77 88        -> motion(77, 88)
  offer.accept(serial, mime) + offer.set_actions(copy, copy)
     -> offer.action(1), data_source.action(1)
  server stdin: button 272 1 / bit 0-> drop, data_source.dnd_drop_performed
  offer.finish                      -> data_source.action(1), dnd_finished,
                                       device.leave, offer object deleted

Prints one line per event; the shell test checks them."""
import os
import select
import socket
import struct
import subprocess
import sys
import time

SERVER, SOCK, SHMFILE = sys.argv[1], sys.argv[2], sys.argv[3]

W, H = 64, 48


def u32(v):
    return struct.pack('<I', v & 0xffffffff)


def i32(v):
    return struct.pack('<i', v)


def fixed(v):
    return struct.pack('<i', int(round(v * 256)))


def wstr(s):
    b = s.encode() + b'\0'
    return u32(len(b)) + b + b'\0' * ((4 - len(b) % 4) % 4)


def msg(obj, op, payload=b''):
    return struct.pack('<II', obj, ((8 + len(payload)) << 16) | op) + payload


class Cursor:
    def __init__(self, d):
        self.d = d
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


class Client:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.connect(path)
        self.buf = b''
        self.iface = {1: 'wl_display'}
        self.next_id = 20
        self.globals = {}
        self.events = []
        self.deleted = []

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
                return
            self.buf += chunk
            while len(self.buf) >= 8:
                obj, hdr = struct.unpack_from('<II', self.buf, 0)
                size = hdr >> 16
                op = hdr & 0xffff
                if len(self.buf) < size or size < 8:
                    break
                payload = self.buf[8:size]
                self.buf = self.buf[size:]
                self.handle(obj, op, payload)

    def handle(self, obj, op, payload):
        c = Cursor(payload)
        if obj == 1:
            if op == 0:
                oid = c.u32(); code = c.u32(); m = c.string()
                print(f'DISPLAY-ERROR code={code} msg={m}')
            elif op == 1:
                i = c.u32()
                self.deleted.append(i)
                print(f'DELETE-ID {i}')
            return
        iface = self.iface.get(obj, f'obj{obj}')
        if iface == 'wl_registry':
            if op == 0:
                name = c.u32(); s = c.string(); ver = c.u32()
                self.globals[s] = name
            return
        if iface == 'wl_callback':
            if op == 0:
                print('CALLBACK-DONE')
            return
        if iface == 'xdg_surface':
            if op == 0:
                serial = c.u32()
                self.events.append(('xdg_configure', serial))
                print(f'XDG-CONFIGURE {serial}')
            return
        if iface == 'xdg_toplevel':
            if op == 0:
                w = c.i32(); h = c.i32(); c.array()
                self.events.append(('toplevel_configure', (w, h)))
                print(f'TOPLEVEL-CONFIGURE {w} {h}')
            return
        if iface == 'wl_buffer':
            if op == 0:
                print('BUFFER-RELEASE')
            return
        if iface == 'wl_data_device':
            if op == 0:
                oid = c.u32()
                self.iface[oid] = 'wl_data_offer'
                print(f'DATA-OFFER {oid}')
            elif op == 1:
                serial = c.u32(); surf = c.u32(); x = c.fixed(); y = c.fixed(); offer = c.u32()
                print(f'ENTER serial={serial} x={x:.2f} y={y:.2f} offer={offer}')
            elif op == 2:
                print('LEAVE')
            elif op == 3:
                t = c.u32(); x = c.fixed(); y = c.fixed()
                print(f'MOTION x={x:.2f} y={y:.2f}')
            elif op == 4:
                print('DROP')
            elif op == 5:
                c.u32()
            return
        if iface == 'wl_data_offer':
            if op == 0:
                print(f'OFFER {c.string()}')
            elif op == 1:
                print(f'OFFER-SOURCE-ACTIONS {c.u32()}')
            elif op == 2:
                print(f'OFFER-ACTION {c.u32()}')
            return
        if iface == 'wl_data_source':
            if op == 0:
                c.string()
            elif op == 1:
                print(f'SOURCE-SEND {c.string()}')
            elif op == 2:
                print('SOURCE-CANCELLED')
            elif op == 3:
                print('SOURCE-DND-DROP')
            elif op == 4:
                print('SOURCE-DND-FINISHED')
            elif op == 5:
                print(f'SOURCE-ACTION {c.u32()}')
            return


def main():
    env = dict(os.environ)
    proc = subprocess.Popen([SERVER, '--socket', SOCK, '--size', '320x240', '--linger', '--timeout', '40'],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
    i = 0
    while not os.path.exists(SOCK) and i < 100:
        time.sleep(0.05)
        i += 1
    if not os.path.exists(SOCK):
        print('NO-SOCKET')
        proc.kill()
        return 1

    def cmd(line):
        proc.stdin.write((line + '\n').encode())
        proc.stdin.flush()

    c = Client(SOCK)
    reg = c.name('wl_registry')
    c.send(1, 1, u32(reg))
    c.send(1, 0, u32(25))  # sync
    c.pump(0.5)
    need = ('wl_compositor', 'wl_shm', 'wl_seat', 'xdg_wm_base', 'wl_data_device_manager')
    missing = [g for g in need if g not in c.globals]
    if missing:
        print('MISSING-GLOBALS', missing)
        proc.kill()
        return 1
    comp = c.name('wl_compositor')
    c.send(reg, 0, u32(c.globals['wl_compositor']) + wstr('wl_compositor') + u32(4) + u32(comp))
    shm = c.name('wl_shm')
    c.send(reg, 0, u32(c.globals['wl_shm']) + wstr('wl_shm') + u32(1) + u32(shm))
    seat = c.name('wl_seat')
    c.send(reg, 0, u32(c.globals['wl_seat']) + wstr('wl_seat') + u32(5) + u32(seat))
    wm = c.name('xdg_wm_base')
    c.send(reg, 0, u32(c.globals['xdg_wm_base']) + wstr('xdg_wm_base') + u32(1) + u32(wm))
    ddm = c.name('wl_data_device_manager')
    c.send(reg, 0, u32(c.globals['wl_data_device_manager']) + wstr('wl_data_device_manager') + u32(3) + u32(ddm))
    c.pump(0.3)
    dev = c.name('wl_data_device')
    c.send(ddm, 1, u32(dev) + u32(seat))
    c.pump(0.2)

    # toplevel with a 64x48 buffer so the surface is mapped (the server's target)
    surf = c.name('wl_surface')
    c.send(comp, 0, u32(surf))
    xs = c.name('xdg_surface')
    c.send(wm, 2, u32(xs) + u32(surf))
    tl = c.name('xdg_toplevel')
    c.send(xs, 1, u32(tl))
    c.send(surf, 6)
    c.pump(0.4)
    ser = [d for (i, d) in c.events if i == 'xdg_configure']
    if not ser:
        print('NO-CONFIGURE')
        proc.kill()
        return 1
    c.send(xs, 4, u32(ser[-1]))
    with open(SHMFILE, 'wb') as f:
        f.write(b'\x00\x00\xff\xff' * (W * H))
    pool = c.name('wl_shm_pool')
    c.send(shm, 0, u32(pool) + i32(W * H * 4))
    buf = c.name('wl_buffer')
    c.send(pool, 0, u32(buf) + i32(0) + i32(W) + i32(H) + i32(W * 4) + u32(0))
    c.send(surf, 1, u32(buf) + i32(0) + i32(0))
    c.send(surf, 6)
    c.pump(0.5)
    print('MAPPED')

    # the drag source
    src = c.name('wl_data_source')
    c.send(ddm, 0, u32(src))
    c.send(src, 0, wstr('text/plain;charset=utf-8'))
    c.send(src, 2, u32(1) + u32(1))  # set_actions(actions=copy, preferred=copy)
    c.pump(0.2)
    c.send(dev, 0, u32(src) + u32(surf) + u32(0) + u32(1))  # start_drag
    c.pump(0.5)

    # the offer id is the server-created object the client learned from data_offer
    offer_id = None
    for oid, name in c.iface.items():
        if name == 'wl_data_offer':
            offer_id = oid
    print('OFFER-ID', offer_id)

    cmd('motion 77 88')
    c.pump(0.4)

    if offer_id:
        c.send(offer_id, 0, u32(1) + wstr('text/plain;charset=utf-8'))  # accept
        c.send(offer_id, 4, u32(1) + u32(1))  # set_actions(copy, copy)
    c.pump(0.4)

    cmd('button 272 1')
    c.pump(0.15)
    cmd('button 272 0')
    c.pump(0.4)

    if offer_id:
        c.send(offer_id, 3)  # finish
    c.pump(0.6)

    print('DND-DONE')
    c.s.close()
    try:
        proc.stdin.close()
    except OSError:
        pass
    proc.terminate()
    try:
        out = proc.stdout.read()
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
        out = proc.stdout.read() or b''
        proc.wait()
    sys.stdout.write('--- server ---\n' + (out or b'').decode('utf-8', 'replace'))
    return 0


if __name__ == '__main__':
    sys.exit(main())
