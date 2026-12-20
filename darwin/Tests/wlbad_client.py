#!/usr/bin/env python3
"""wlbad_client.py — malformed-input probes for the AOKWayland host core.

  wlbad_client.py SOCKET MODE

Each MODE sends something a well-behaved client never would (or a minimal
valid sequence) and prints what came back, one line per event:

  DISPLAY-ERROR <code> <message>   a wl_display.error arrived
  CALLBACK-DONE <data>             a sync callback was answered
  GLOBAL <name>                    a wl_registry.global
  EOF / TIMEOUT                    how the connection ended

Modes: truncated, badsize, unaligned, unknownid, badop, badbuffer, badformat,
pooloverflow, badattach, doublefree, badstr, unknownbind, survive."""
import select
import socket
import struct
import sys

SOCK, MODE = sys.argv[1], sys.argv[2]


def u32(v):
    return struct.pack('<I', v & 0xffffffff)


def wstr(s):
    b = s.encode() + b'\0'
    return u32(len(b)) + b + b'\0' * ((4 - len(b) % 4) % 4)


def msg(obj, op, payload=b''):
    return struct.pack('<II', obj, ((8 + len(payload)) << 16) | op) + payload


def raw(size, op, obj=1, payload=b''):
    """A header claiming `size` even when no payload of that length is sent."""
    return struct.pack('<II', obj, ((size << 16) | op)) + payload


CALLBACK_IDS = {20, 21, 22}


def read_events(s, timeout=1.5):
    """Print events until EOF or timeout. Returns the list of lines seen."""
    lines = []
    buf = b''
    while True:
        r, _, _ = select.select([s], [], [], timeout)
        if not r:
            lines.append('TIMEOUT')
            break
        try:
            chunk = s.recv(65536)
        except OSError as e:
            lines.append('EOF-ERR %s' % e.errno)
            break
        if not chunk:
            lines.append('EOF')
            break
        buf += chunk
        while len(buf) >= 8:
            obj, hdr = struct.unpack_from('<II', buf, 0)
            size = hdr >> 16
            op = hdr & 0xffff
            if size < 8 or len(buf) < size:
                break
            p = buf[8:size]
            buf = buf[size:]
            if obj == 1 and op == 0:  # wl_display.error
                oid, code = struct.unpack_from('<II', p, 0)
                n = struct.unpack_from('<I', p, 8)[0]
                m = p[12:12 + n - 1].decode('utf-8', 'replace')
                lines.append('DISPLAY-ERROR %d %s' % (code, m))
            elif obj == 1 and op == 1:  # delete_id
                lines.append('DELETE-ID %d' % struct.unpack_from('<I', p, 0)[0])
            elif obj == 2 and op == 0:  # wl_registry.global
                name = struct.unpack_from('<I', p, 0)[0]
                ln = struct.unpack_from('<I', p, 4)[0]
                iface = p[8:8 + ln - 1].decode('utf-8', 'replace')
                lines.append('GLOBAL %s' % iface)
            elif obj in CALLBACK_IDS and op == 0:  # wl_callback.done
                lines.append('CALLBACK-DONE %d' % struct.unpack_from('<I', p, 0)[0])
    for l in lines:
        print(l)
    return lines


def get_registry(s, cb_id=20, reg_id=2):
    s.sendall(msg(1, 1, u32(reg_id)))  # wl_display.get_registry
    s.sendall(msg(1, 0, u32(cb_id)))   # wl_display.sync


def bind(s, reg, name, iface, version, new_id):
    s.sendall(msg(reg, 0, u32(name) + wstr(iface) + u32(version) + u32(new_id)))


def main():
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        s.connect(SOCK)
    except OSError as e:
        print('CONNECT-FAIL %s' % e)
        return 2

    if MODE == 'truncated':
        s.sendall(b'\x01\x00\x00\x00')  # half a header, then close
        s.close()
        print('CLOSED')
        return 0
    if MODE == 'badsize':
        s.sendall(raw(4, 0))            # size 4 < 8
        read_events(s)
        return 0
    if MODE == 'unaligned':
        s.sendall(raw(9, 0))            # size not a multiple of 4
        read_events(s)
        return 0
    if MODE == 'unknownid':
        s.sendall(raw(8, 0, obj=999))
        read_events(s)
        return 0
    if MODE == 'doublefree' or MODE == 'badattach' or MODE == 'badop' or MODE == 'badbuffer' \
            or MODE == 'badformat' or MODE == 'pooloverflow' or MODE == 'badstr' or MODE == 'unknownbind':
        # collect globals first
        get_registry(s)
        read_events(s, 0.8)  # discard: prints globals/errors; fine for the log
        # bind what the mode needs
        if MODE in ('badattach', 'doublefree'):
            bind(s, 2, 1, 'wl_compositor', 4, 10)      # wl_compositor id 10
            s.sendall(msg(10, 0, u32(30)))             # create_surface(30)
            if MODE == 'doublefree':
                s.sendall(msg(30, 0))                  # destroy
                s.sendall(msg(30, 0))                  # destroy again -> invalid object
            else:
                # a surface attaching itself as the buffer: not a buffer; the
                # commit treats it as a detach. No crash, no error.
                s.sendall(msg(30, 1, u32(30) + struct.pack('<ii', 0, 0)))
                s.sendall(msg(30, 6))
            read_events(s)
            return 0
        if MODE == 'badop':
            bind(s, 2, 1, 'wl_compositor', 4, 10)
            s.sendall(raw(8, 9, obj=10))               # opcode 9: no such request
            read_events(s)
            return 0
        if MODE in ('badbuffer', 'badformat', 'pooloverflow'):
            bind(s, 2, 2, 'wl_shm', 1, 11)             # wl_shm id 11
            s.sendall(msg(11, 0, u32(12) + struct.pack('<i', 4096)))  # create_pool(12, 4096)
            if MODE == 'badbuffer':
                # stride smaller than width*4
                s.sendall(msg(12, 0, u32(13) + struct.pack('<iiiii', 0, 64, 64, 4, 0) + u32(0)))
            elif MODE == 'badformat':
                s.sendall(msg(12, 0, u32(13) + struct.pack('<iiii', 0, 16, 16, 64) + u32(7)))
            else:  # pooloverflow: 64x64 at offset 4000 in a 4096-byte pool
                s.sendall(msg(12, 0, u32(13) + struct.pack('<iiii', 4000, 64, 64, 256) + u32(0)))
            read_events(s)
            return 0
        if MODE == 'badstr':
            bind(s, 2, 5, 'xdg_wm_base', 1, 14)
            bind(s, 2, 1, 'wl_compositor', 4, 10)
            s.sendall(msg(10, 0, u32(30)))             # surface 30
            s.sendall(msg(14, 2, u32(31) + u32(30)))   # xdg_surface 31
            s.sendall(msg(31, 1, u32(32)))             # xdg_toplevel 32
            # set_title with a string length far past the message
            s.sendall(msg(32, 2, struct.pack('<I', 0xFFFFFF00)))
            s.sendall(msg(1, 0, u32(21)))              # sync: still served?
            read_events(s, 1.0)
            s.close()
            return 0
        if MODE == 'unknownbind':
            bind(s, 2, 99, 'wl_not_a_global', 1, 15)   # unknown name: ignored
            s.sendall(msg(1, 0, u32(22)))
            read_events(s)
            return 0
    if MODE == 'survive':
        get_registry(s, cb_id=20, reg_id=2)
        read_events(s)
        return 0
    print('UNKNOWN-MODE %s' % MODE)
    return 2


if __name__ == '__main__':
    sys.exit(main())
