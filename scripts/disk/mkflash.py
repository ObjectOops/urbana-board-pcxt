#!/usr/bin/env python3
"""Builds the disk image area of the configuration flash for the PC/XT board.

The firmware (sw/src/pcxt/disk.c) reads a directory at flash address 2F0000h followed by
the images, each at a 64 KB boundary. Floppy images fill the switch-selected slots 0 to 3
in the order given; one hard disk image is optional. It follows the floppies unless
--hd-pos places it earlier. The output ends at the last image (no padding after it).

Directory (little endian): "PCXTDISK", u32 version (1), u32 entry count, then 32-byte
entries: u32 flash address, u32 size, u16 cylinders, u8 heads, u8 sectors per track,
u8 kind (1 = floppy, 2 = hard disk), 3 reserved bytes, 16-byte name.

Examples:
  mkflash.py -o pcxt_disks.bin --fd dos.img --fd games.img --hd hdd.img
  mkflash.py -o pcxt_disks.bin --fd dos.img --hd-blank 10     (empty 10 MB hard disk)
  mkflash.py -o pcxt_disks.bin --fd a.img --fd b.img --fd c.img --hd hdd.img --hd-pos 2
      (hard disk stored between b.img and c.img; floppy slots stay 0, 1, 2)

Then, in Vivado's Tcl console, merge it with the bitstream and program the flash:
  write_cfgmem -format mcs -size 16 -interface SPIx4 -loadbit "up 0x0 download.bit"
      -loaddata "up 0x2F0000 pcxt_disks.bin" -file pcxt.mcs
"""
import argparse
import os
import struct
import sys

BASE = 0x2F0000
FLASH_SIZE = 0x1000000
ALIGN = 0x10000
DIR_SIZE = 0x10000

FLOPPY = {163840: (40, 1, 8), 184320: (40, 1, 9), 327680: (40, 2, 8), 368640: (40, 2, 9),
          737280: (80, 2, 9), 1228800: (80, 2, 15), 1474560: (80, 2, 18)}


def align(n):
    return (n + ALIGN - 1) // ALIGN * ALIGN


def hd_geometry(size, given):
    if given:
        c, h, s = (int(x) for x in given.split(','))
    else:
        h, s = 16, 63
        c = size // (h * s * 512)
        if c == 0:
            h, s = 4, 17
            c = size // (h * s * 512)
    if c == 0 or c > 65535 or h > 16 or s > 255:
        sys.exit(f'hard disk geometry {c}/{h}/{s} does not fit')
    return c, h, s


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('-o', '--output', required=True)
    ap.add_argument('--fd', action='append', default=[], help='raw floppy image (up to 4)')
    ap.add_argument('--hd', help='raw hard disk image')
    ap.add_argument('--hd-blank', type=int, metavar='MB', help='empty hard disk of this size instead')
    ap.add_argument('--hd-geometry', metavar='C,H,S', help='hard disk geometry (default from the size)')
    ap.add_argument('--hd-pos', type=int, metavar='N',
                    help='store the hard disk after the first N floppies (default: after all)')
    a = ap.parse_args()

    if len(a.fd) > 4:
        sys.exit('at most 4 floppy images')
    entries = []  # (data, cyls, heads, sectors, kind, name)
    for path in a.fd:
        data = open(path, 'rb').read()
        if len(data) not in FLOPPY:
            sys.exit(f'{path}: {len(data)} bytes is not a 160K to 1.44M floppy image')
        c, h, s = FLOPPY[len(data)]
        entries.append((data, c, h, s, 1, os.path.basename(path)))
    if a.hd and a.hd_blank:
        sys.exit('--hd and --hd-blank exclude each other')
    if a.hd or a.hd_blank:
        data = open(a.hd, 'rb').read() if a.hd else bytes(a.hd_blank * 1024 * 1024)
        if len(data) % 512 != 0:
            sys.exit('the hard disk image size must be a multiple of 512')
        c, h, s = hd_geometry(len(data), a.hd_geometry)
        pos = len(entries) if a.hd_pos is None else a.hd_pos
        if not 0 <= pos <= len(entries):
            sys.exit(f'--hd-pos must be 0 to {len(entries)}')
        entries.insert(pos, (data, c, h, s, 2, os.path.basename(a.hd) if a.hd else 'blank'))
    elif a.hd_pos is not None:
        sys.exit('--hd-pos needs --hd or --hd-blank')

    out = bytearray(DIR_SIZE)
    directory = bytearray(b'PCXTDISK' + struct.pack('<II', 1, len(entries)))
    for data, c, h, s, kind, name in entries:
        out += bytes(align(len(out)) - len(out))
        addr = BASE + len(out)
        directory += struct.pack('<IIHBBB3x16s', addr, len(data), c, h, s, kind, name.encode()[:16])
        out += data
        print(f'{"floppy" if kind == 1 else "hard disk"} {name}: {len(data) // 1024} KB at '
              f'{addr:06X}h, {c}/{h}/{s}')
    out[0:len(directory)] = directory
    if BASE + len(out) > FLASH_SIZE:
        sys.exit(f'{len(out)} bytes do not fit between {BASE:06X}h and the end of the 16 MB flash')
    open(a.output, 'wb').write(out)
    print(f'{a.output}: {len(out)} bytes for flash address {BASE:06X}h '
          f'({(FLASH_SIZE - BASE - len(out)) // 1024} KB left)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
