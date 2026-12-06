#!/usr/bin/env python3
"""Disassemble a 512 x 21-bit microcode hex image into reenigne-style text.

Use it to check that a ROM image (and your own decoder RTL) agrees with the
listing. Fields of a word: dst uc[20:16] (bit-reversed), src {uc[15], uc[14],
uc[12], uc[11], uc[13]}, F flag uc[10], type (uc[9] ? uc[9:7] : uc[8]), and
the type-dependent operand field uc[7:0].

Usage: python3 scripts/microcode/ucode_disasm.py rtl/cpu/roms/ucode_8088.mem
"""
import sys

SRC = ["RA", "RC", "RS", "RD", "PC", "IND", "OPR", "Q",
       "A", "C", "E", "L", "tmpa", "tmpb", "tmpc", "F",
       "X", "B", "M", "R", "SIGMA", "ONES", "CR", "ZERO",
       "XA", "BC", "DE", "HL", "SP", "MP", "IJ", "IK"]
DST = list(SRC)
DST[7], DST[20], DST[21], DST[22], DST[23] = "no dest", "tmpaL", "tmpbL", "tmpaH", "tmpbH"
ALU = ["ADD", "OR", "ADC", "SBB", "AND", "SUBT", "XOR", "CMP",
       "ROL", "ROR", "LRCY", "RRCY", "SHL", "SHR", "SETMO", "SAR",
       "PASS", "XI", "?12", "?13", "DAA", "DAS", "AAA", "AAS",
       "INC", "DEC", "COM1", "NEG", "INC2", "DEC2", "?1e", "?1f"]
COND = ["F1ZZ", "MOD1", "L8", "Z", "NCZ", "TEST", "OF", "CY",
        "UNC", "NF1", "NZ", "X0", "NCY", "F1", "INT", "XC"]
JMP5 = ["FARCALL", "NEARCALL", "RELJMP", "EAOFFSET", "EAFINISH",
        "FARCALL2", "INTR", "INT0", "RPTI", "AAEND"]
JMP7 = ["FARRET", "RPTS", "CORX", "CORD", "PREIMUL", "NEGATE",
        "IMULCOF", "MULCOF", "PREIDIV", "POSTIDIV"]
OPQR = {0: "MAXC", 1: "FLUSH", 2: "CF1", 3: "CITF", 4: "RCY",
        6: "CCOF", 7: "SCOF", 8: "WAIT", 15: "none"}
STU = {0: "RNI", 1: "WB,NX", 2: "CORR", 3: "SUSP", 4: "RTN", 5: "NX", 7: "none"}
BUSOP = {0: "R", 2: "IRQ", 4: "w", 5: "W,RNI"}
SEG = ["DA", "D0", "DS", "DD"]
IND = ["P2", "BL", "M2", "P0"]


def fields(u):
    d = (u >> 16) & 31
    dst = int(f"{d:05b}"[::-1], 2)                      # bits 20..16 are reversed
    src = (((u >> 13) & 1) | (((u >> 11) & 1) << 1) | (((u >> 12) & 1) << 2)
           | (((u >> 14) & 1) << 3) | (((u >> 15) & 1) << 4))
    return src, dst, (u >> 10) & 1, (u >> 7) & 7


def disasm(u):
    if u == 0:
        return ""
    src, dst, f, typ = fields(u)
    move = "" if (src == 21 and dst == 7) else f"{SRC[src]:5} -> {DST[dst]:7}"
    if typ in (0, 1):
        act = f"{COND[(u >> 4) & 15]:5} {u & 15}"
    elif typ in (2, 3):
        act = f"{ALU[(u >> 3) & 31]:5} {['tmpa', 'tmpb', 'tmpc', '?'][(u >> 1) & 3]}" + (", NX" if u & 1 else "")
    elif typ == 4:
        act = f"{OPQR.get((u >> 3) & 15, '?'):5} {STU.get(u & 7, '?')}"
        if act.strip() == "none  none":
            act = ""
    elif typ == 5:
        n = u & 15
        act = f"{COND[8 + ((u >> 4) & 7)]:5} {JMP5[n] if n < 10 else n}"
    elif typ == 7:
        n = u & 15
        act = f"{COND[8 + ((u >> 4) & 7)]:5} {JMP7[n] if n < 10 else n}"
    else:
        act = f"{BUSOP.get((u >> 4) & 7, '?'):5} {SEG[(u >> 2) & 3]},{IND[u & 3]}"
    return f"{move:16} | {act:18} {'F' if f else ''}"


def main():
    words = [int(x, 16) for x in open(sys.argv[1]).read().split()]
    for i, u in enumerate(words):
        print(f"{i:03x} {u:06x}  {disasm(u)}")


if __name__ == "__main__":
    main()
