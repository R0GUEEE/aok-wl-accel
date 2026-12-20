#!/usr/bin/env python3
"""qemu-fd-initramfs.py — assemble the initramfs for the QEMU fd-passing test.

  qemu-fd-initramfs.py INIT_SCRIPT BIN_DIR OUT.cpio.gz [EXTRA_DIR]

BIN_DIR holds harness_norm, server_s and client_s (built for the host arch,
musl). The initramfs carries busybox + the musl loader + libwayland-client +
libffi + the three binaries + /dev/console and /dev/null nodes, so the VM
boots straight into INIT_SCRIPT (rdinit=/init) with no root filesystem.
EXTRA_DIR, when given, is copied under /repo inside the guest (used to run
the repo's shell-only test scripts there)."""
import gzip
import os
import sys

INIT = sys.argv[1]
BINDIR = sys.argv[2]
OUT = sys.argv[3]
EXTRA = sys.argv[4] if len(sys.argv) > 4 else None

entries = []


def add(name, mode, data=b'', rdev=None):
    entries.append((name, mode, data, rdev))


def read(p):
    with open(p, 'rb') as f:
        return f.read()


add('.', 0o040755)
add('bin', 0o040755)
add('lib', 0o040755)
add('test', 0o040755)
add('tmp', 0o041777)
add('proc', 0o040755)
add('sys', 0o040755)
add('dev', 0o040755)
add('init', 0o100755, read(INIT))
add('bin/busybox', 0o100755, read('/bin/busybox'))
for app in ('sh', 'ash', 'mount', 'mkdir', 'rmdir', 'cat', 'ls', 'sleep', 'echo', 'poweroff', 'rm',
            'true', 'false', 'pwd', 'ln', 'chmod', 'cp', 'mv', 'sed', 'awk', 'grep', 'tr', 'od',
            'head', 'tail', 'cut', 'sort', 'uniq', 'find', 'wc', 'mktemp', 'install', 'dirname',
            'basename', 'env', 'printf', 'test', '[', 'date', 'id', 'uname', 'readlink', 'stat',
            'gzip', 'base64', 'timeout'):
    add('bin/' + app, 0o120777, ('busybox\0').encode())
add('lib/ld-musl-aarch64.so.1', 0o100755, read('/lib/ld-musl-aarch64.so.1'))
add('lib/libc.musl-aarch64.so.1', 0o120777, b'ld-musl-aarch64.so.1\0')
add('lib/libwayland-client.so.0', 0o100644, read('/usr/lib/libwayland-client.so.0'))
add('lib/libffi.so.8', 0o100644, read('/usr/lib/libffi.so.8'))
for name in ('harness_norm', 'server_s', 'client_s'):
    add('test/' + name, 0o100755, read(BINDIR + '/' + name))
add('dev/console', 0o020600, b'', (5, 1))
add('dev/null', 0o020600, b'', (1, 3))

if EXTRA:
    add('repo', 0o040755)
    for root, dirs, files in os.walk(EXTRA):
        dirs.sort()
        rel = os.path.relpath(root, EXTRA)
        for dname in dirs:
            r = os.path.normpath(os.path.join(rel, dname))
            add('repo/' + r, 0o040755)
        for fname in sorted(files):
            full = os.path.join(root, fname)
            r = os.path.normpath(os.path.join(rel, fname))
            mode = 0o100755 if os.access(full, os.X_OK) else 0o100644
            add('repo/' + r, mode, read(full))

out = bytearray()
ino = 1
for name, mode, data, rdev in entries:
    nameb = name.encode() + b'\0'
    data = data or b''
    fields = [ino, mode, 0, 0, 1, 0, len(data), 0, 0,
              rdev[0] if rdev else 0, rdev[1] if rdev else 0, len(nameb), 0]
    out += b'070701' + b''.join(b'%08x' % f for f in fields) + nameb
    out += b'\0' * ((4 - len(out) % 4) % 4) + data
    out += b'\0' * ((4 - len(out) % 4) % 4)
    ino += 1
nameb = b'TRAILER!!!\0'
fields = [0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, len(nameb), 0]
out += b'070701' + b''.join(b'%08x' % f for f in fields) + nameb
out += b'\0' * ((4 - len(out) % 4) % 4)

with gzip.open(OUT, 'wb', compresslevel=6) as f:
    f.write(out)
print('initramfs:', OUT, len(out), 'bytes raw')
