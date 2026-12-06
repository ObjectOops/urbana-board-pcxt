#!/usr/bin/env python3
"""Build the 8088 microcode ROM image from reenigne's disassembly.

Input : microcode_8088.txt from reenigne's 8086_microcode_v2.zip
        (each line: 3-hex-digit row address, then 21 bit positions A..U;
        a letter present means that bit is 1. A = bit 20 ... U = bit 0).
Output: 512 lines of 6 hex digits, one 21-bit word per ROM row, for $readmemh.

Optional --coe <path>: also write the same words as a Vivado COE file, the
init file of the Block Memory Generator IP ucode_rom (21 bits x 512).

Optional --check <hex>: compare against another ROM image and list the rows
that differ. (gen_tables.py --rom separately checks the image against
XTCE-Blue's die image of the ROM.)

Usage (from the repo root):
  python3 scripts/microcode/gen_ucode.py \
      temp/microcode/8086_microcode_v2/microcode_8088.txt \
      rtl/cpu/roms/ucode_8088.mem --coe rtl/cpu/roms/ucode_8088.coe
"""
import argparse


def load_listing(path):
    words = []
    with open(path) as f:
        for line in f:
            line = line.rstrip("\n")
            field = line[4:26] if len(line) > 4 else ""
            w = 0
            for c in field:
                if "A" <= c <= "U":
                    w |= 1 << (20 - (ord(c) - ord("A")))
            words.append(w)
    if len(words) != 512:
        raise SystemExit(f"expected 512 rows, got {len(words)}")
    return words


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("listing")
    ap.add_argument("out_hex")
    ap.add_argument("--check", help="hex image to diff against")
    ap.add_argument("--coe", help="also write a Vivado COE file")
    a = ap.parse_args()

    words = load_listing(a.listing)
    with open(a.out_hex, "w") as f:
        f.write("\n".join(f"{w:06X}" for w in words) + "\n")

    if a.coe:
        with open(a.coe, "w") as f:
            f.write("memory_initialization_radix=16;\nmemory_initialization_vector=\n")
            f.write(",\n".join(f"{w:06X}" for w in words) + ";\n")

    if a.check:
        other = [int(x, 16) for x in open(a.check).read().split()]
        diff = [i for i in range(512) if other[i] != words[i]]
        print(f"{len(diff)} rows differ:", " ".join(f"{i:03x}" for i in diff))


if __name__ == "__main__":
    main()
