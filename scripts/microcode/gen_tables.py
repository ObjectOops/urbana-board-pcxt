#!/usr/bin/env python3
"""Generate the 8088 decode-table ROM images from XTCE-Blue's die images.

XTCE-Blue (MIT, reenigne and Daniel Balsom) embeds text images of the real
8088's PLAs in src/core/interpreted_808X/microcode.h. This script decodes them
exactly the way XTCE-Blue's Cpu.h does (initializeCommon()) and writes:

  pla.mem    2048 lines, 2 hex digits: 7-bit ROM block for index {AR[8:0], CR[3:2]}
  xlat.mem    256 lines, 4 hex digits: 14 bits {target AR[8:0], CR[3:0], ea_ss}
  group.mem   512 lines, 6 hex digits: 21 positive-logic group-decode signals
              for index {irq_entry, opcode[7:0]}
  --md FILE   Markdown tables of the three ROMs (PLA blocks with routine names,
              translation ROM entries, and the group signals per opcode).

Optional --rom <hex>: also decode XTCE-Blue's 8088 microcode ROM image and compare
it, row by row, with an existing ROM image (ucode_8088.mem from gen_ucode.py).

Usage (from the repo root):
  python3 scripts/microcode/gen_tables.py reference/XTCE-Blue rtl/cpu/roms \
      --md temp/tables.md --rom rtl/cpu/roms/ucode_8088.mem
"""
import argparse
import os
import re
import sys

# ---------------------------------------------------------------- input parsing


def load_strings(xtce_dir):
    path = os.path.join(xtce_dir, "src", "core", "interpreted_808X", "microcode.h")
    text = open(path).read()
    out = {}
    for m in re.finditer(r'inline constexpr std::string_view (\w+)\s*=\s*R"\((.*?)\)"', text, re.S):
        out[m.group(1)] = m.group(2)
    return out


def rows_of(s, width):
    rows = [r for r in s.split("\n") if r != ""]
    for r in rows:
        assert len(r) >= width, (len(r), width, r)
    return rows


# ---------------------------------------------------------------- microcode ROM


def decode_rom(S):
    left = rows_of(S["MICROCODE_ROM_LEFT_8088"], 64)
    right = rows_of(S["MICROCODE_ROM_RIGHT_8088"], 64)
    words = [0] * 512
    for y in range(84):
        for half in range(2):
            s = left if half == 1 else right
            for x in range(64):
                b = 1 if s[y][63 - x] == "0" else 0
                words[x * 8 + half * 4 + y % 4] |= b << (20 - (y >> 2))
    return words


# ---------------------------------------------------------------- PLA (stage 1)

BA = [7, 2, 1, 0, 5, 6, 8, 9, 10, 3, 4]


def decode_pla(S):
    stage1 = [0] * 128
    for h, name in enumerate(["MICROCODE_DECODER_TOP", "MICROCODE_DECODER_BOTTOM"]):
        dec = rows_of(S[name], 128)
        for y in range(11):
            for x in range(128):
                if dec[y][x] == "0":
                    stage1[127 - x] |= 1 << (y * 2 + (h ^ (1 if y <= 2 else 0)))
    # Pattern per block: char for input bit 10 (AR[8]) down to bit 0 (CR[2]).
    patterns = {}
    for j in range(128):
        s1 = stage1[j]
        if s1 == 0:
            continue
        p = ""
        for b in range(11):
            x = (s1 >> (BA[b] * 2)) & 3
            p += {0: "?", 1: "1", 2: "0", 3: "X"}[x]
        patterns[j] = p
    index = [None] * 2048
    for i in range(2048):
        for j in range(128):
            if j not in patterns:
                continue
            p = patterns[j]
            if all(c == "?" or (c == "1" and (i >> (10 - b)) & 1) or (c == "0" and not (i >> (10 - b)) & 1)
                   for b, c in enumerate(p)):
                index[i] = j
                break
    return patterns, index


# ---------------------------------------------------------------- translation ROM


def decode_xlat(S):
    rows = [r for r in S["MICROCODE_TRANSLATION_8088"].split("\n") if r.strip()]
    table = [None] * 256
    entries = []
    for r in rows[:33]:
        mask_s = r[:8]
        bits = "".join(c for c in r[8:] if c in "01")[:14]
        out = int(bits, 2)
        entries.append((mask_s, out, r.split()[-1]))   # last token: routine name
        for j in range(256):
            ok = all(c == "?" or int(c) == ((j >> (7 - k)) & 1) for k, c in enumerate(mask_s))
            if ok:
                if table[j] is not None and table[j] != out:
                    print(f"note: translation index {j:02x} overwritten", file=sys.stderr)
                table[j] = out
    return entries, table


# ---------------------------------------------------------------- group decode PLA

# Positive-logic output order of group.mem (bit k). (name, source, invert)
# source: int = PLA output row (XTCE GroupDecodeFlags bit), str = extra column.
GROUP_SIGNALS = [
    ("g_mem",      0,  False),  # bus ops are memory (else I/O)                 groupMemory
    ("g_ea_read",  1,  False),  # EA routine reads the operand (EALOAD)          groupInitialEARead
    ("g_ar_modrm", 2,  True),   # AR[2:0] from ModR/M reg, AR[8] from opcode[0]  ~groupMicrocodePointerFromOpcode
    ("g_prefix",   3,  True),   # prefix byte                                    ~groupNonPrefix
    ("g_modrm",    4,  False),  # has a ModR/M byte                              groupEffectiveAddress
    ("g_alu_top",  5,  True),   # XI: ALU op bit 4 = 1                           ~groupAddSubBooleanRotate
    ("g_flag_op",  6,  True),   # CLC/STC/CLI/STI/CLD/STD                        ~groupNonFlagSet
    ("g_m_acc",    7,  True),   # M is AL/AX                                     ~groupMNotAccumulator
    ("g_r_sreg",   8,  True),   # ModR/M reg names a segment register            ~groupNonSegregEA
    ("g_dir",      9,  True),   # opcode[1] is a direction bit                   ~groupNoDirectionBit
    ("g_1bl",      10, True),   # one-byte logic, no microcode                   ~groupMicrocoded
    ("g_w_bit0",   11, True),   # opcode[0] is the width bit                     ~groupNoWidthInOpcodeBit0
    ("g_byte",     12, True),   # operation is always byte                       ~groupByteOrWordAccess
    ("g_f1zz_rep", 13, False),  # F1ZZ compares ZF with the REP prefix type      groupF1ZZFromPrefix
    ("g_incdec",   14, False),  # carry flag protected (INC/DEC)                 groupIncDec
    ("g_mov_imm",  "c10", False),  # MOV r,imm (B0-BF): byte if opcode[3]=0
    # Column 12 (XTCE-Blue "groupWidthInOpcodeBit3") only matches opcodes that have a
    # ModR/M byte, where XTCE-Blue never reads it. It is dead and is not emitted.
    ("g_cmc",      "c13", False),
    ("g_hlt",      "c14", False),
    ("g_rep",      "c31", False),
    ("g_segovr",   "c32", False),
    ("g_lock",     "c33", False),
]

GROUP_MEANING = {
    "g_mem": "bus µops make memory cycles (0: I/O cycles)",
    "g_ea_read": "the EA routine reads the operand (EALOAD; 0: EADONE)",
    "g_ar_modrm": "`AR` comes from ModR/M reg (group F6/F7/FE/FF)",
    "g_prefix": "prefix byte",
    "g_modrm": "a ModR/M byte follows the opcode",
    "g_alu_top": "XI: ALU-op bit 4 = 1",
    "g_flag_op": "CLC/STC/CLI/STI/CLD/STD",
    "g_m_acc": "M is AL/AX",
    "g_r_sreg": "ModR/M reg names a segment register",
    "g_dir": "opcode bit 1 is a direction bit",
    "g_1bl": "one-byte logic: no microcode",
    "g_w_bit0": "opcode bit 0 is the width bit",
    "g_byte": "operation is always byte",
    "g_f1zz_rep": "F1ZZ compares ZF with the REP type (else with opcode bit 0)",
    "g_incdec": "carry protected (INC/DEC)",
    "g_mov_imm": "MOV r,imm: M is a byte register if opcode bit 3 = 0",
    "g_cmc": "CMC",
    "g_hlt": "HLT",
    "g_rep": "REP/REPNE prefix",
    "g_segovr": "segment-override prefix",
    "g_lock": "LOCK prefix",
}

GROUP_YY = [1, 0, 3, 2, 4, 6, 5, 7, 11, 10, 12, 13, 8, 9, 15, 14, 16, 17]


def decode_group(S):
    g = rows_of(S["MICROCODE_GROUP_DECODER"], 38)
    gin = [[0] * 38 for _ in range(18)]
    gout = [[0] * 38 for _ in range(15)]
    for x in range(38):
        for y in range(15):
            gout[y][x] = 0 if g[y][x] == "0" else 1
        for y in range(18):
            c = g[(y // 2) + 15][x]
            if y & 1 == 0:
                gin[y][x] = 1 if c in "*0" else 0
            else:
                gin[y][x] = 1 if c in "*1" else 0
    raw = [None] * 512
    cols = [None] * 512
    for i in range(512):
        for x in range(34):
            if x == 11:
                continue
            found = True
            for j in range(9):
                y0 = gin[GROUP_YY[j * 2]][x]
                y1 = gin[GROUP_YY[j * 2 + 1]][x]
                b = (i >> j) & 1
                if (y0 == 1 and b == 1) or (y1 == 1 and b == 0):
                    found = False
                    break
            if found:
                # XTCE-Blue keeps the LAST matching column (later columns overwrite).
                raw[i] = sum(gout[k][x] << k for k in range(15))
                cols[i] = x
    vals = []
    for i in range(512):
        r = raw[i] if raw[i] is not None else 0
        c = cols[i]
        v = 0
        for k, (name, src, inv) in enumerate(GROUP_SIGNALS):
            if isinstance(src, int):
                bit = (r >> src) & 1
                if inv:
                    bit ^= 1
            else:
                bit = 1 if c == int(src[1:]) else 0
            v |= bit << k
        vals.append(v if raw[i] is not None else None)
    return vals


# ---------------------------------------------------------------- names for routines


def listing_labels(listing):
    """Row -> label text from reenigne's listing (column after the PLA pattern)."""
    labels = {}
    if not listing or not os.path.exists(listing):
        return labels
    for n, line in enumerate(open(listing)):
        line = line.rstrip("\r\n")
        tail = line[86:].strip() if len(line) > 86 else ""   # routine name or entry label
        if tail:
            labels[n] = tail
    return labels


def ranges(ops):
    out, start, prev = [], None, None
    for o in ops + [None]:
        if start is None:
            start = prev = o
        elif o is not None and o == prev + 1:
            prev = o
        else:
            out.append(f"{start:02X}" if start == prev else f"{start:02X}-{prev:02X}")
            start = prev = o
    return ", ".join(out) if out else "(none)"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("xtce_dir")
    ap.add_argument("out_dir")
    ap.add_argument("--md")
    ap.add_argument("--rom")
    ap.add_argument("--listing", default="temp/microcode/8086_microcode_v2/microcode_8088.txt")
    a = ap.parse_args()

    S = load_strings(a.xtce_dir)
    patterns, pla = decode_pla(S)
    xentries, xlat = decode_xlat(S)
    group = decode_group(S)

    os.makedirs(a.out_dir, exist_ok=True)
    with open(os.path.join(a.out_dir, "pla.mem"), "w") as f:
        f.write("\n".join(f"{(v if v is not None else 0):02X}" for v in pla) + "\n")
    with open(os.path.join(a.out_dir, "xlat.mem"), "w") as f:
        f.write("\n".join(f"{(v if v is not None else 0x3FFF):04X}" for v in xlat) + "\n")
    with open(os.path.join(a.out_dir, "group.mem"), "w") as f:
        f.write("\n".join(f"{(v if v is not None else 0):06X}" for v in group) + "\n")

    if a.rom:
        rom = decode_rom(S)
        other = [int(x, 16) for x in open(a.rom).read().split()]
        diff = [i for i in range(512) if other[i] != rom[i]]
        print(f"ROM check vs {a.rom}: {len(diff)} rows differ", " ".join(f"{i:03x}" for i in diff))

    if a.md:
        labels = listing_labels(a.listing)
        md = []
        md.append("### PLA blocks\n")
        md.append("| Rows | `AR[8:0].CR[3:2]` | Routine (label at the block's first row) |")
        md.append("|---|---|---|")
        for j in sorted(patterns):
            p = patterns[j]
            lab = labels.get(j * 4, "(continued)")
            extra = [f"`{j*4+k:03x}` {labels[j*4+k]}" for k in range(1, 4) if (j * 4 + k) in labels]
            if extra:
                lab += "; labels: " + ", ".join(extra)
            md.append(f"| `{j*4:03x}-{j*4+3:03x}` | `{p[:9]}.{p[9:]}` | {lab} |")
        md.append("\n### Translation ROM\n")
        md.append("| Input `[7:0]` | Use | Target `AR.CR` | Row | `ea_ss` | Name |")
        md.append("|---|---|---|---|---|---|")
        for mask_s, out, name in xentries:
            addr = out >> 1
            ar, cr = addr >> 4, addr & 15
            row = (pla[addr >> 2] << 2) | (addr & 3) if pla[addr >> 2] is not None else None
            if mask_s[6] == "1":
                use = "EA entry"
            else:
                idx = int(mask_s[1:5], 2)
                use = f"{'call' if mask_s[0] == '1' else 'jump'} {idx}"
            md.append(f"| `{mask_s}` | {use} | `{ar:09b}.{cr:04b}` | `{row:03x}` | {out & 1} | {name} |")
        md.append("\n### Group decode signals\n")
        md.append("| Bit | Signal | Meaning | Opcodes where 1 | Interrupt entry (index 100h) |")
        md.append("|---|---|---|---|---|")
        for k, sig in enumerate(GROUP_SIGNALS):
            name = sig[0]
            ops = [o for o in range(256) if group[o] is not None and (group[o] >> k) & 1]
            irq = (group[0x100] >> k) & 1
            md.append(f"| {k} | `{name}` | {GROUP_MEANING[name]} | {ranges(ops)} | {irq} |")
        open(a.md, "w").write("\n".join(md) + "\n")

    missing = [o for o in range(257) if group[o] is None]
    if missing:
        print("group: no column matched for", " ".join(f"{o:03x}" for o in missing))


if __name__ == "__main__":
    main()
