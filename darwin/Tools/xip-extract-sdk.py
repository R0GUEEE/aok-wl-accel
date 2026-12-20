#!/usr/bin/env python3
"""xip-extract-sdk.py — pull the iPhoneOS SDK out of an Xcode.xip, pure Python.

No Xcode, no xtool, no subprocess: reads the xar TOC, streams the pbzx
(xz/raw-chunked) Content member, parses the cpio (odc, 070707) archive inside
and writes only the entries under the requested prefix (by default the
iPhoneOS platform's SDKs directory).

xbs cpio stores hardlinked files (nlink > 1) as one entry with the real data
and sibling entries filled with a "NULLcanary" placeholder. A first, cheap
pass records which inodes hold wanted placeholders and which entry carries
the real data; the second pass extracts wanted entries and links/copies the
real data into the placeholders (the real entry may live outside the prefix).

  xip-extract-sdk.py Xcode.xip OUTDIR [--prefix P]... [--strip S] [--list]

  --prefix P   archive path prefix to extract (repeatable)
  --strip S    strip this leading path from extracted names
               (default: Xcode.app/Contents/Developer/)
  --list       only list entry names (first 200) and exit
"""
import argparse
import lzma
import os
import stat
import struct
import sys
import zlib

CPIO_MAGIC = b'070707'
CPIO_FIELDS = [('dev', 6), ('ino', 6), ('mode', 6), ('uid', 6), ('gid', 6),
               ('nlink', 6), ('rdev', 6), ('mtime', 11), ('namesize', 6), ('filesize', 11)]
CANARY = b'NULLcanary'


def read_xar_content(path):
    """Returns (file offset, length) of the xar member named Content."""
    with open(path, 'rb') as f:
        hdr = f.read(28)
        if hdr[:4] != b'xar!':
            raise SystemExit('not a xar file: %r' % hdr[:4])
        hdr_size, _ver = struct.unpack('>HH', hdr[4:8])
        toc_c, _toc_u = struct.unpack('>QQ', hdr[8:24])
        toc = zlib.decompress(f.read(toc_c))
    heap = hdr_size + toc_c
    i = toc.rfind(b'<name>Content</name>')
    if i < 0:
        raise SystemExit('xar has no Content member')
    start = toc.rfind(b'<file', 0, i)
    seg = toc[start:i]
    off = seg.rfind(b'<offset>')
    ln = seg.rfind(b'<length>')
    if off < 0 or ln < 0:
        raise SystemExit('cannot find Content offset/length in TOC')
    off_v = int(seg[off + 8:].split(b'<', 1)[0])
    len_v = int(seg[ln + 8:].split(b'<', 1)[0])
    return heap + off_v, len_v


def pbzx_chunks(path, off, length):
    """Yields uncompressed-data byte strings from the pbzx member."""
    with open(path, 'rb') as f:
        f.seek(off + 4)  # after 'pbzx'
        _stream_flags = struct.unpack('>Q', f.read(8))[0]
        read = 0
        while read < length:
            hdr = f.read(16)
            if len(hdr) < 16:
                break
            flag, size = struct.unpack('>QQ', hdr)
            if size == 0 or read + 16 + size > length:
                break
            data = f.read(size)
            if len(data) < size:
                break
            read += 16 + size
            if data[:6] == b'\xfd7zXZ\x00':
                try:
                    yield lzma.decompress(data)
                except lzma.LZMAError as e:
                    print('\nlzma error: %s' % e, file=sys.stderr)
                    return
            elif data[:1] == b'\x5d':
                try:
                    yield lzma.decompress(data, format=lzma.FORMAT_ALONE)
                except lzma.LZMAError:
                    yield data
            else:
                yield data


def _parse_header(b, pos):
    hdr = bytes(b[pos:pos + 76])
    if hdr[:6] != CPIO_MAGIC:
        raise SystemExit('bad cpio magic: %r' % hdr[:24])
    vals = {}
    o = 6
    for fname, flen in CPIO_FIELDS:
        vals[fname] = int(hdr[o:o + flen], 8)
        o += flen
    return vals


def _clean_name(raw):
    name = raw.split(b'\0', 1)[0].decode('utf-8', 'surrogateescape')
    return name[2:] if name.startswith('./') else name


class LinkScanner:
    """Pass 1: hardlink bookkeeping without writing anything."""

    def __init__(self, prefixes):
        self.prefixes = prefixes
        self.buf = bytearray()
        self.state = None
        self.real = {}            # (dev, ino) -> archive name with real data
        self.wanted_ph = set()    # (dev, ino) that have a wanted placeholder
        self.entries = 0
        self.done = False

    def feed(self, data):
        self.buf += data
        b = self.buf
        n = len(b)
        pos = 0
        while pos < n and not self.done:
            st = self.state
            if st is None:
                if n - pos < 76:
                    break
                vals = _parse_header(b, pos)
                ns = vals['namesize']
                if n - pos - 76 < ns:
                    break
                name = _clean_name(bytes(b[pos + 76:pos + 76 + ns]))
                pos += 76 + ns
                if name == 'TRAILER!!!':
                    self.done = True
                    break
                self.entries += 1
                st = {'name': name, 'v': vals, 'fs': vals['filesize'], 'head': b''}
                self.state = st
                if st['fs'] == 0:
                    self._complete(st)
                    self.state = None
                    continue
            take = min(st['fs'], n - pos)
            if take > 0:
                if len(st['head']) < 10:
                    st['head'] += bytes(b[pos:pos + min(take, 10 - len(st['head']))])
                pos += take
                st['fs'] -= take
            if st['fs'] > 0:
                break
            self._complete(st)
            self.state = None
        del self.buf[:pos]

    def _complete(self, st):
        v = st['v']
        if v['nlink'] <= 1:
            return
        key = (v['dev'], v['ino'])
        if st['head'].startswith(CANARY):
            if any(st['name'].startswith(p) for p in self.prefixes):
                self.wanted_ph.add(key)
        else:
            self.real[key] = st['name']


class CpioExtractor:
    """Pass 2: streaming cpio (odc) parser with prefix filtering."""

    HDR = 76

    def __init__(self, outdir, prefixes, strip, wanted_ph, linkdir):
        self.outdir = outdir
        self.prefixes = prefixes
        self.strip = strip
        self.wanted_ph = wanted_ph
        self.linkdir = linkdir
        self.buf = bytearray()
        self.name = None
        self.filesize = 0
        self.skipping = True
        self.out = None
        self.link_target = None
        self.pending_file = None
        self.pending_check = False
        self.pending_vals = None
        self.pending_kind = None
        self.cur_real = None
        self.ino_real = {}
        self.ino_pending = {}
        self.headers_done = 0
        self.extracted = 0
        self.extracted_bytes = 0
        self.linked = 0
        self.missing_links = 0
        self.done = False

    # ---- hardlink bookkeeping -------------------------------------------
    def _link_or_copy(self, src, dst):
        try:
            if os.path.lexists(dst):
                os.unlink(dst)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            try:
                os.link(src, dst)
            except OSError:
                with open(src, 'rb') as fi, open(dst, 'wb') as fo:
                    while True:
                        c = fi.read(1 << 20)
                        if not c:
                            break
                        fo.write(c)
            self.linked += 1
        except OSError as e:
            print('\nwarning: hardlink %s -> %s: %s' % (src, dst, e), file=sys.stderr)

    def _add_placeholder(self, key, path):
        real = self.ino_real.get(key)
        if real:
            self._link_or_copy(real, path)
        else:
            self.ino_pending.setdefault(key, []).append(path)

    def _add_real(self, key, path):
        self.ino_real[key] = path
        for p in self.ino_pending.pop(key, []):
            self._link_or_copy(path, p)

    def finish_fixups(self):
        for key, paths in list(self.ino_pending.items()):
            if paths:
                self.missing_links += len(paths)
                print('\nwarning: %d placeholder(s) for inode %s had no real data' %
                      (len(paths), key), file=sys.stderr)
        self.ino_pending.clear()
        # temp copies of real data (from outside the prefix) can go now: their
        # links keep the content alive
        if os.path.isdir(self.linkdir):
            for fn in os.listdir(self.linkdir):
                try:
                    os.unlink(os.path.join(self.linkdir, fn))
                except OSError:
                    pass
            try:
                os.rmdir(self.linkdir)
            except OSError:
                pass

    # ---- streaming parse -------------------------------------------------
    def feed(self, data):
        self.buf += data
        b = self.buf
        n = len(b)
        pos = 0
        while pos < n and not self.done:
            if self.name is None:
                if n - pos < self.HDR:
                    break
                vals = _parse_header(b, pos)
                ns = vals['namesize']
                if n - pos - self.HDR < ns:
                    break
                raw = bytes(b[pos + self.HDR:pos + self.HDR + ns])
                pos += self.HDR + ns
                name = _clean_name(raw)
                if name == 'TRAILER!!!':
                    self.done = True
                    break
                if not self._begin(name, vals):
                    continue
            if self.pending_check and self.filesize > 0:
                if n - pos < 10 and n - pos < self.filesize:
                    break
                head = bytes(b[pos:pos + min(10, n - pos)])
                vals = self.pending_vals
                key = (vals['dev'], vals['ino']) if vals['nlink'] > 1 else None
                path = self.pending_file
                if head.startswith(CANARY):
                    if self.pending_kind == 'wanted':
                        if key is not None:
                            self._add_placeholder(key, path)
                        else:
                            self._open_write(path, None)
                else:
                    self._open_write(path, key)
                self.pending_check = False
                self.pending_file = None
            if self.filesize > 0:
                take = min(self.filesize, n - pos)
                if take > 0:
                    if not self.skipping:
                        if self.out is not None:
                            self.out.write(b[pos:pos + take])
                        elif self.link_target is not None:
                            self.link_target += b[pos:pos + take]
                        self.extracted_bytes += take
                    pos += take
                    self.filesize -= take
                if self.filesize > 0:
                    break
            self._finish()
            self.headers_done += 1
        del self.buf[:pos]

    def _open_write(self, path, key):
        try:
            self.out = open(path, 'wb')
            self.skipping = False
            if key is not None:
                self.cur_real = (key, path)
        except OSError as e:
            print('\nwarning: %s: %s' % (path, e), file=sys.stderr)
            self.skipping = True

    def _begin(self, name, vals):
        mode = vals['mode']
        size = vals['filesize']
        w = any(name.startswith(p) for p in self.prefixes)
        self.name = name
        self.filesize = size
        self.out = None
        self.link_target = None
        self.pending_file = None
        self.pending_check = False
        self.pending_kind = None
        self.cur_real = None
        self.skipping = True
        if not w:
            # a real entry outside the prefix may still carry the data for a
            # wanted placeholder
            if stat.S_IFMT(mode) == stat.S_IFREG and vals['nlink'] > 1 and size > 0:
                key = (vals['dev'], vals['ino'])
                if key in self.wanted_ph and key not in self.ino_real:
                    os.makedirs(self.linkdir, exist_ok=True)
                    self.pending_file = os.path.join(self.linkdir, '%d_%d' % key)
                    self.pending_vals = vals
                    self.pending_check = True
                    self.pending_kind = 'temp'
                    return True
            return size > 0
        rel = name[len(self.strip):] if name.startswith(self.strip) else name
        target = os.path.join(self.outdir, rel)
        ftype = stat.S_IFMT(mode)
        if ftype == stat.S_IFDIR:
            os.makedirs(target, exist_ok=True)
            self.extracted += 1
            return size > 0
        if ftype == stat.S_IFLNK:
            self.skipping = False
            self.link_target = bytearray()
            self._link_path = target
            self.extracted += 1
            return size > 0
        if ftype == stat.S_IFREG:
            os.makedirs(os.path.dirname(target), exist_ok=True)
            self.extracted += 1
            if size == 0:
                try:
                    open(target, 'wb').close()
                except OSError as e:
                    print('\nwarning: %s: %s' % (target, e), file=sys.stderr)
                return False
            self.pending_file = target
            self.pending_vals = vals
            self.pending_check = True
            self.pending_kind = 'wanted'
            return True
        return size > 0

    def _finish(self):
        if self.out is not None:
            self.out.close()
            self.out = None
            if self.cur_real is not None:
                self._add_real(self.cur_real[0], self.cur_real[1])
                self.cur_real = None
        elif self.link_target is not None:
            try:
                if os.path.lexists(self._link_path):
                    os.unlink(self._link_path)
                os.makedirs(os.path.dirname(self._link_path), exist_ok=True)
                os.symlink(self.link_target.decode('utf-8', 'surrogateescape'), self._link_path)
            except OSError as e:
                print('\nwarning: symlink %s: %s' % (self._link_path, e), file=sys.stderr)
            self.link_target = None
        self.skipping = True
        self.name = None


def normalize_tbd(outdir):
    """The iOS 27 SDK's .tbd stubs list a new target token (arm64e.x1-ios)
    that LLVM 19's TAPI reader does not know. Fold it into arm64e-ios; ld
    accepts arm64e stubs for arm64 links."""
    n = 0
    for root, _dirs, files in os.walk(outdir):
        for fn in files:
            if not fn.endswith('.tbd'):
                continue
            p = os.path.join(root, fn)
            try:
                with open(p, 'rb') as fh:
                    d = fh.read()
            except OSError:
                continue
            if b'arm64e.x1-ios' in d:
                with open(p, 'wb') as fh:
                    fh.write(d.replace(b'arm64e.x1-ios', b'arm64e-ios'))
                n += 1
    return n


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('xip')
    ap.add_argument('outdir')
    ap.add_argument('--prefix', action='append', default=[])
    ap.add_argument('--strip', default='Xcode.app/Contents/Developer/')
    ap.add_argument('--list', action='store_true')
    a = ap.parse_args()
    if not a.prefix:
        a.prefix = ['Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/']
    off, length = read_xar_content(a.xip)
    print('Content at file offset %d, %d bytes' % (off, length), flush=True)
    if a.list:
        sc = LinkScanner(a.prefix)
        sc.print_names = True
        shown = [0]

        class _Listing(LinkScanner):
            pass

        # simple listing: print the first 200 entry names
        buf = bytearray()
        for out in pbzx_chunks(a.xip, off, length):
            buf += out
            pos = 0
            n = len(buf)
            while n - pos >= 76 and shown[0] < 200:
                try:
                    vals = _parse_header(buf, pos)
                except SystemExit:
                    shown[0] = 200
                    break
                ns = vals['namesize']
                if n - pos - 76 < ns:
                    break
                nm = _clean_name(bytes(buf[pos + 76:pos + 76 + ns]))
                print(nm)
                shown[0] += 1
                pos += 76 + ns + vals['filesize']
                if pos > n:
                    pos = pos  # incomplete data: stop this round
                    break
            if pos > 0:
                del buf[:min(pos, len(buf))]
            if shown[0] >= 200:
                break
        return 0
    # pass 1: hardlink bookkeeping (cached in OUTDIR/.links1.json)
    import json
    cache = os.path.join(a.outdir, '.links1.json')
    os.makedirs(a.outdir, exist_ok=True)
    wanted_ph = None
    if os.path.exists(cache):
        try:
            with open(cache) as fh:
                wanted_ph = set(tuple(x) for x in json.load(fh)['wanted_ph'])
            print('pass 1/2: using cached scan (%d wanted placeholders)' % len(wanted_ph), flush=True)
        except Exception as e:
            print('cache unreadable (%s); rescanning' % e)
            wanted_ph = None
    if wanted_ph is None:
        print('pass 1/2: scanning hardlink entries...', flush=True)
        sc = LinkScanner(a.prefix)
        n = 0
        for out in pbzx_chunks(a.xip, off, length):
            sc.feed(out)
            n += 1
            if n % 32 == 0 or sc.done:
                print('\rpass 1: chunk %d, entries %d, wanted placeholders %d, real entries %d' % (
                    n, sc.entries, len(sc.wanted_ph), len(sc.real)), end='', flush=True)
            if sc.done:
                break
        print('\npass 1 done: entries=%d wanted placeholders=%d' % (sc.entries, len(sc.wanted_ph)), flush=True)
        wanted_ph = sc.wanted_ph
        try:
            with open(cache, 'w') as fh:
                json.dump({'wanted_ph': [list(x) for x in sorted(wanted_ph)]}, fh)
        except OSError:
            pass
    # pass 2: extract
    os.makedirs(a.outdir, exist_ok=True)
    linkdir = os.path.join(a.outdir, '.wlhardlinks')
    ex = CpioExtractor(a.outdir, a.prefix, a.strip, wanted_ph, linkdir)
    n = 0
    for out in pbzx_chunks(a.xip, off, length):
        ex.feed(out)
        n += 1
        if n % 16 == 0 or ex.done:
            print('\rpass 2: chunk %d, entries %d, extracted %d (%.1f MB) linked %d' % (
                n, ex.headers_done, ex.extracted, ex.extracted_bytes / 1e6, ex.linked),
                end='', flush=True)
        if ex.done:
            break
    ex.finish_fixups()
    nfix = normalize_tbd(a.outdir)
    print('\ndone: entries=%d extracted=%d bytes=%d linked=%d missing_links=%d tbd_fixed=%d' % (
        ex.headers_done, ex.extracted, ex.extracted_bytes, ex.linked, ex.missing_links, nfix))
    print('output: %s' % a.outdir)
    return 0


if __name__ == '__main__':
    sys.exit(main())
