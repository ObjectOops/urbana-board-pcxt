#!/usr/bin/env python3
"""FAT12/FAT16 disk images for the PC/XT board, without external tools.

  fat.py ls IMAGE [PATH]              list a directory of a floppy or hard disk image
  fat.py get IMAGE PATH OUT           copy a file out of an image
  fat.py mkhd OUT MB [SRC ...]        make a hard disk image: master boot record with one
                                      FAT16 partition (or FAT12 below 16 MB... see below),
                                      the files and folders SRC copied into its root

A hard disk image from mkhd has a partition table but no boot code (the boot sectors are
empty); make it bootable on the PC with DOS: FDISK /MBR (boot code of the master boot
record) and SYS C: (DOS boot sector and system files). Its geometry is 16 heads and 63
sectors per track, as scripts/disk/mkflash.py assumes by default.

File names must be DOS 8.3 names; they are stored in upper case.
"""
import os
import struct
import sys

SECTOR = 512
HEADS, SPT = 16, 63


class Fat:
    """A FAT12 or FAT16 volume inside an image, starting at byte offset base."""

    def __init__(self, img, base=0):
        self.img = img
        self.base = base
        b = img[base:base + SECTOR]
        self.bps, self.spc = struct.unpack_from('<HB', b, 11)
        self.reserved, self.nfats, self.root_entries, total16 = struct.unpack_from('<HBHH', b, 14)
        self.fat_size = struct.unpack_from('<H', b, 22)[0]
        total32 = struct.unpack_from('<I', b, 32)[0]
        self.total = total16 or total32
        self.fat_start = self.reserved
        self.root_start = self.reserved + self.nfats * self.fat_size
        self.root_sectors = (self.root_entries * 32 + self.bps - 1) // self.bps
        self.data_start = self.root_start + self.root_sectors
        self.clusters = (self.total - self.data_start) // self.spc
        self.fat16 = self.clusters >= 4085

    def sec(self, n):
        return self.base + n * self.bps

    def fat_get(self, c):
        f = self.sec(self.fat_start)
        if self.fat16:
            return struct.unpack_from('<H', self.img, f + 2 * c)[0]
        v = struct.unpack_from('<H', self.img, f + c * 3 // 2)[0]
        return v >> 4 if c & 1 else v & 0xFFF

    def fat_set(self, c, v):
        for k in range(self.nfats):
            f = self.sec(self.fat_start + k * self.fat_size)
            if self.fat16:
                struct.pack_into('<H', self.img, f + 2 * c, v)
            else:
                o = f + c * 3 // 2
                old = struct.unpack_from('<H', self.img, o)[0]
                new = (old & 0x000F) | (v << 4) if c & 1 else (old & 0xF000) | v
                struct.pack_into('<H', self.img, o, new)

    def end(self):
        return 0xFFFF if self.fat16 else 0xFFF

    def chain(self, c):
        out = []
        while 2 <= c < (0xFFF8 if self.fat16 else 0xFF8):
            out.append(c)
            c = self.fat_get(c)
        return out

    def cluster_off(self, c):
        return self.sec(self.data_start + (c - 2) * self.spc)

    def read_chain(self, c):
        n = self.spc * self.bps
        return b''.join(bytes(self.img[self.cluster_off(x):self.cluster_off(x) + n]) for x in self.chain(c))

    # Directories: (offset of the entry area, size); the root is fixed, others are chains
    def dir_areas(self, cluster):
        if cluster == 0:
            return [(self.sec(self.root_start), self.root_sectors * self.bps)]
        return [(self.cluster_off(x), self.spc * self.bps) for x in self.chain(cluster)]

    def entries(self, cluster):
        for off, size in self.dir_areas(cluster):
            for e in range(off, off + size, 32):
                first = self.img[e]
                if first == 0:
                    return
                if first == 0xE5 or self.img[e + 11] & 0x08:  # Deleted, volume label, long name
                    continue
                name = bytes(self.img[e:e + 8]).decode('ascii', 'replace').rstrip()
                ext = bytes(self.img[e + 8:e + 11]).decode('ascii', 'replace').rstrip()
                attr = self.img[e + 11]
                start, size_ = struct.unpack_from('<HI', self.img, e + 26)
                yield (name + ('.' + ext if ext else ''), attr, start, size_)

    def lookup(self, path):
        cluster, attr = 0, 0x10
        for part in [p for p in path.replace('\\', '/').split('/') if p]:
            for name, a, start, size in self.entries(cluster):
                if name.upper() == part.upper():
                    cluster, attr, fsize = start, a, size
                    break
            else:
                sys.exit(f'{path}: not found')
        return cluster, attr, (fsize if attr & 0x10 == 0 else 0)

    def alloc(self, n):
        out = []
        c = 2
        while len(out) < n:
            if c >= self.clusters + 2:
                sys.exit('the image is full')
            if self.fat_get(c) == 0:
                out.append(c)
            c += 1
        for a, b in zip(out, out[1:] + [None]):
            self.fat_set(a, b if b is not None else self.end())
        return out

    def write_data(self, data):
        if not data:
            return 0
        csize = self.spc * self.bps
        chain = self.alloc((len(data) + csize - 1) // csize)
        for i, c in enumerate(chain):
            part = data[i * csize:(i + 1) * csize]
            self.img[self.cluster_off(c):self.cluster_off(c) + len(part)] = part
        return chain[0]

    def add_entry(self, cluster, name, attr, start, size):
        base, _, ext = name.upper().partition('.')
        if len(base) == 0 or len(base) > 8 or len(ext) > 3:
            sys.exit(f'{name}: not a DOS 8.3 name')
        raw = base.ljust(8).encode('ascii') + ext.ljust(3).encode('ascii')
        for off, size_ in self.dir_areas(cluster):
            for e in range(off, off + size_, 32):
                if self.img[e] in (0, 0xE5):
                    # 1 January 1990, 12:00
                    self.img[e:e + 32] = raw + bytes([attr]) + bytes(10) + struct.pack(
                        '<HHHI', 0x6000, 0x1421, start, size)
                    return
        sys.exit(f'directory full adding {name}')

    def add_tree(self, cluster, src):
        if os.path.isdir(src):
            csize = self.spc * self.bps
            entries = len(os.listdir(src)) + 2
            sub = self.write_data(bytes((entries * 32 + csize - 1) // csize * csize))
            # "." and ".."
            dot = lambda n, c: n.ljust(11).encode() + b'\x10' + bytes(10) + struct.pack('<HHHI', 0x6000, 0x1421, c, 0)
            self.img[self.cluster_off(sub):self.cluster_off(sub) + 64] = dot('.', sub) + dot('..', cluster)
            self.add_entry(cluster, os.path.basename(src.rstrip('/\\')), 0x10, sub, 0)
            for f in sorted(os.listdir(src)):
                self.add_tree(sub, os.path.join(src, f))
        else:
            data = open(src, 'rb').read()
            self.add_entry(cluster, os.path.basename(src), 0x20, self.write_data(data), len(data))


def volume_base(img):
    """Offset of the first FAT volume: 0 for a floppy, the first partition for a hard disk."""
    b = img[0:SECTOR]
    if b[510:512] == b'\x55\xAA' and struct.unpack_from('<H', b, 11)[0] != SECTOR:
        for p in range(4):
            e = 446 + 16 * p
            if b[e + 4] in (0x01, 0x04, 0x06, 0x0E):
                return struct.unpack_from('<I', b, e + 8)[0] * SECTOR
    return 0


def mkhd(out, mb, sources):
    total = mb * 1024 * 1024 // SECTOR
    cyls = total // (HEADS * SPT)
    total = cyls * HEADS * SPT
    start = SPT                       # The partition starts at cylinder 0, head 1
    count = total - start
    img = bytearray(total * SECTOR)

    # FAT16 with 4 sectors per cluster keeps at least 4085 clusters from about 8 MB on
    spc = 4 if count >= 4085 * 4 + 100 else 1
    root_entries = 512
    fat_size = ((count // spc + 2) * 2 + SECTOR - 1) // SECTOR
    ptype = 0x04 if count < 65536 else 0x06

    # Master boot record: no code, one active partition
    def chs(lba):
        c, r = divmod(lba, HEADS * SPT)
        h, s = divmod(r, SPT)
        return bytes([h, ((s + 1) & 0x3F) | ((c >> 2) & 0xC0), c & 0xFF])
    entry = bytes([0x80]) + chs(start) + bytes([ptype]) + chs(start + count - 1) + struct.pack('<II', start, count)
    img[446:462] = entry
    img[510:512] = b'\x55\xAA'

    # Partition boot sector: BPB only (SYS C: writes the code)
    b = bytearray(SECTOR)
    b[0:3] = b'\xEB\x3C\x90'
    b[3:11] = b'PCXT1.0 '
    struct.pack_into('<HBHBHHBHHHII', b, 11, SECTOR, spc, 1, 2, root_entries,
                     count if count < 65536 else 0, 0xF8, fat_size, SPT, HEADS, start,
                     count if count >= 65536 else 0)
    b[36] = 0x80                      # Drive number
    b[38] = 0x29                      # Extended boot signature
    struct.pack_into('<I', b, 39, 0x50435854)
    b[43:54] = b'PCXT DISK  '
    b[54:62] = b'FAT16   '
    b[510:512] = b'\x55\xAA'
    base = start * SECTOR
    img[base:base + SECTOR] = b

    fat = Fat(img, base)
    if not fat.fat16:
        sys.exit('the disk is too small for FAT16 (use 10 MB or more)')
    fat.fat_set(0, 0xFFF8)
    fat.fat_set(1, 0xFFFF)
    for src in sources:
        fat.add_tree(0, src)
    with open(out, 'wb') as f:
        f.write(img)
    print(f'{out}: {cyls}/{HEADS}/{SPT}, {len(img) // 1024} KB, FAT16 partition of {count} sectors, '
          f'{(fat.clusters - sum(1 for c in range(2, fat.clusters + 2) if fat.fat_get(c))) * spc // 2} KB free')


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    cmd, path = sys.argv[1], sys.argv[2]
    if cmd == 'mkhd':
        mkhd(path, int(sys.argv[3]), sys.argv[4:])
        return 0
    img = bytearray(open(path, 'rb').read())
    fat = Fat(img, volume_base(img))
    if cmd == 'ls':
        cluster = fat.lookup(sys.argv[3])[0] if len(sys.argv) > 3 else 0
        for name, attr, start, size in fat.entries(cluster):
            print(f'{name:12} {"<DIR>" if attr & 0x10 else size:>9}')
    elif cmd == 'get':
        cluster, attr, size = fat.lookup(sys.argv[3])
        open(sys.argv[4], 'wb').write(fat.read_chain(cluster)[:size])
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main())
