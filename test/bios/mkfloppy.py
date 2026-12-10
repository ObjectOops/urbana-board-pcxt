#!/usr/bin/env python3
"""Writes a 360K test floppy image for the BIOS testbench (run_bios --fda FILE).

The boot sector (8086 code, hand-assembled below) prints "BOOT OK", then uses the BIOS
disk services (INT 13h, so the floppy controller and DMA):
  1. reads sectors 2 to 9 of track 0 (8 sectors in one call) to 0000:8000 and checks that
     sector k is filled with byte k: "READ OK", else "READ ERROR";
  2. writes 512 bytes of A5h to cylinder 0, head 1, sector 9, reads them back to
     0000:A000, and compares: "WRITE OK", else "WRITE ERROR";
  3. hard disk 80h (served by an option ROM such as the XTIDE Universal BIOS): prints the
     drive parameters (INT 13h AH=08h), reads cylinder 0 head 1 sector 1 (the partition boot
     sector of a disk from scripts/disk/fat.py) and then the master boot record, printing the
     status and the first and last 16 bytes of each in hex, and checks the master boot
     record's 55AAh signature: "HDD OK", else "HDD ERROR" (also when there is no hard disk);
then halts. The screen shows the results.

Usage: mkfloppy.py OUTPUT
"""
import sys

ORG = 0x7C00


class Asm:
    """A few 8086 instructions with byte or word immediates and labels."""

    def __init__(self):
        self.items = []  # bytes, or (kind, label) fixups
        self.labels = {}

    def b(self, *v):
        self.items.append(bytes(v))

    def w(self, v):
        self.items.append(bytes([v & 0xFF, v >> 8]))

    def label(self, name):
        self.items.append(('label', name))

    def jcc(self, opcode, name):  # Short jump: opcode, rel8
        self.items.append(('rel8', opcode, name))

    def jfar(self, opcode, name):  # Conditional jump of any distance: inverted jcc over a near jmp
        self.b(opcode ^ 1, 0x03)
        self.items.append(('rel16', 0xE9, name))

    def call(self, name):  # Near call: E8, rel16
        self.items.append(('rel16', 0xE8, name))

    def addr(self, name):  # Absolute 16-bit address of a label
        self.items.append(('abs16', name))

    def assemble(self):
        # Pass 1: label offsets (every item has a fixed size)
        pos = 0
        for it in self.items:
            if isinstance(it, bytes):
                pos += len(it)
            elif it[0] == 'label':
                self.labels[it[1]] = pos
            elif it[0] == 'rel8':
                pos += 2
            elif it[0] == 'rel16':
                pos += 3
            else:
                pos += 2
        # Pass 2
        out = bytearray()
        for it in self.items:
            if isinstance(it, bytes):
                out += it
            elif it[0] == 'label':
                pass
            elif it[0] == 'rel8':
                rel = self.labels[it[2]] - (len(out) + 2)
                assert -128 <= rel <= 127, it
                out += bytes([it[1], rel & 0xFF])
            elif it[0] == 'rel16':
                rel = (self.labels[it[2]] - (len(out) + 3)) & 0xFFFF
                out += bytes([it[1], rel & 0xFF, rel >> 8])
            else:
                a = ORG + self.labels[it[1]]
                out += bytes([a & 0xFF, a >> 8])
        return bytes(out)


def boot_sector():
    a = Asm()
    JC, JNE, JZ, JMP8, LOOP = 0x72, 0x75, 0x74, 0xEB, 0xE2

    a.b(0xFA)                    # cli
    a.b(0xFC)                    # cld
    a.b(0x31, 0xC0)              # xor ax, ax
    a.b(0x8E, 0xD8)              # mov ds, ax
    a.b(0x8E, 0xC0)              # mov es, ax
    a.b(0x8E, 0xD0)              # mov ss, ax
    a.b(0xBC); a.w(0x7C00)       # mov sp, 7C00h
    a.b(0xFB)                    # sti
    a.b(0xBE); a.addr('m_boot')  # mov si, m_boot
    a.call('print')

    # Read 8 sectors: cylinder 0, head 0, sectors 2 to 9, to 0000:8000
    a.b(0xB8); a.w(0x0208)       # mov ax, 0208h
    a.b(0xB9); a.w(0x0002)       # mov cx, 0002h
    a.b(0x31, 0xD2)              # xor dx, dx
    a.b(0xBB); a.w(0x8000)       # mov bx, 8000h
    a.b(0xCD, 0x13)              # int 13h
    a.jfar(JC, 'rd_err')
    a.b(0xBE); a.w(0x8000)       # mov si, 8000h
    a.b(0xB2, 0x02)              # mov dl, 2
    a.label('v_sec')
    a.b(0xB9); a.w(512)          # mov cx, 512
    a.label('v_byte')
    a.b(0xAC)                    # lodsb
    a.b(0x38, 0xD0)              # cmp al, dl
    a.jfar(JNE, 'rd_err')
    a.jcc(LOOP, 'v_byte')
    a.b(0xFE, 0xC2)              # inc dl
    a.b(0x80, 0xFA, 0x0A)        # cmp dl, 10
    a.jcc(JNE, 'v_sec')
    a.b(0xBE); a.addr('m_read')  # mov si, m_read
    a.call('print')

    # Write 512 bytes of A5h to cylinder 0, head 1, sector 9, then read them back
    a.b(0xBF); a.w(0x9000)       # mov di, 9000h
    a.b(0xB9); a.w(512)          # mov cx, 512
    a.b(0xB0, 0xA5)              # mov al, 0A5h
    a.b(0xF3, 0xAA)              # rep stosb
    a.b(0xB8); a.w(0x0301)       # mov ax, 0301h
    a.b(0xB9); a.w(0x0009)       # mov cx, 0009h
    a.b(0xBA); a.w(0x0100)       # mov dx, 0100h
    a.b(0xBB); a.w(0x9000)       # mov bx, 9000h
    a.b(0xCD, 0x13)              # int 13h
    a.jfar(JC, 'wr_err')
    a.b(0xB8); a.w(0x0201)       # mov ax, 0201h
    a.b(0xB9); a.w(0x0009)       # mov cx, 0009h
    a.b(0xBA); a.w(0x0100)       # mov dx, 0100h
    a.b(0xBB); a.w(0xA000)       # mov bx, 0A000h
    a.b(0xCD, 0x13)              # int 13h
    a.jfar(JC, 'wr_err')
    a.b(0xBE); a.w(0xA000)       # mov si, 0A000h
    a.b(0xB9); a.w(512)          # mov cx, 512
    a.label('w_byte')
    a.b(0xAC)                    # lodsb
    a.b(0x3C, 0xA5)              # cmp al, 0A5h
    a.jfar(JNE, 'wr_err')
    a.jcc(LOOP, 'w_byte')
    a.b(0xBE); a.addr('m_write') # mov si, m_write
    a.call('print')

    # Hard disk 80h. The results also go to the screen in hex, for checks on the board:
    #   line 1: INT 13h AH=08h: CL CH DL DH (last sector and cylinder, drives, last head)
    #   line 2: AH (status) and the carry of reading cylinder 0, head 0, sector 1
    #   lines 3, 4: its first and last 16 bytes (EEh: not written)
    #   lines 5 to 7: the same for cylinder 0, head 1, sector 1 (the partition boot sector)
    a.b(0xB4, 0x08)              # mov ah, 08h
    a.b(0xB2, 0x80)              # mov dl, 80h
    a.b(0xCD, 0x13)              # int 13h
    a.b(0x89, 0x0E); a.w(0xD000) # mov [0D000h], cx
    a.b(0x89, 0x16); a.w(0xD002) # mov [0D002h], dx
    a.b(0xBE); a.w(0xD000)       # mov si, 0D000h
    a.b(0xB9); a.w(4)            # mov cx, 4
    a.call('dump')
    for buf, dx in [(0xC000, 0x0180), (0xB000, 0x0080)]:
        a.b(0xBF); a.w(buf)          # mov di, buf
        a.b(0xB9); a.w(512)          # mov cx, 512
        a.b(0xB0, 0xEE)              # mov al, 0EEh
        a.b(0xF3, 0xAA)              # rep stosb
        a.b(0xB8); a.w(0x0201)       # mov ax, 0201h
        a.b(0xB9); a.w(0x0001)       # mov cx, 0001h
        a.b(0xBA); a.w(dx)           # mov dx, dx
        a.b(0xBB); a.w(buf)          # mov bx, buf
        a.b(0xCD, 0x13)              # int 13h
        a.b(0x9C)                    # pushf
        a.b(0x88, 0xE0)              # mov al, ah
        a.call('hexb')
        a.b(0x9D)                    # popf
        a.b(0xB0, 0x00)              # mov al, 0
        a.b(0x14, 0x00)              # adc al, 0
        a.call('hexb')
        a.call('crlf')
        a.b(0xBE); a.w(buf)          # mov si, buf
        a.b(0xB9); a.w(16)           # mov cx, 16
        a.call('dump')
        a.b(0xBE); a.w(buf + 0x1F0)  # mov si, buf + 1F0h
        a.b(0xB9); a.w(16)           # mov cx, 16
        a.call('dump')
    # The master boot record (read last, at 0000:B000) must end with the 55AAh signature
    a.b(0x81, 0x3E); a.w(0xB1FE); a.w(0xAA55)  # cmp word [0B1FEh], 0AA55h
    a.jfar(JNE, 'hd_err')
    a.b(0xBE); a.addr('m_hd')    # mov si, m_hd
    a.call('print')
    a.jcc(JMP8, 'halt')
    a.label('hd_err')
    a.b(0xBE); a.addr('m_hderr') # mov si, m_hderr
    a.call('print')
    a.jcc(JMP8, 'halt')

    a.label('rd_err')
    a.b(0xBE); a.addr('m_rderr') # mov si, m_rderr
    a.call('print')
    a.jcc(JMP8, 'halt')
    a.label('wr_err')
    a.b(0xBE); a.addr('m_wrerr') # mov si, m_wrerr
    a.call('print')
    a.label('halt')
    a.b(0xF4)                    # hlt
    a.jcc(JMP8, 'halt')

    # Prints the zero-terminated string at DS:SI (teletype output)
    a.label('print')
    a.b(0xAC)                    # lodsb
    a.b(0x08, 0xC0)              # or al, al
    a.jcc(JZ, 'p_ret')
    a.b(0xB4, 0x0E)              # mov ah, 0Eh
    a.b(0xBB); a.w(0x0007)       # mov bx, 0007h
    a.b(0xCD, 0x10)              # int 10h
    a.jcc(JMP8, 'print')
    a.label('p_ret')
    a.b(0xC3)                    # ret

    # Prints CX bytes from DS:SI in hex, then a new line
    a.label('dump')
    a.b(0xAC)                    # lodsb
    a.b(0x51)                    # push cx
    a.b(0x56)                    # push si
    a.call('hexb')
    a.b(0xB0, 0x20)              # mov al, ' '
    a.call('tty')
    a.b(0x5E)                    # pop si
    a.b(0x59)                    # pop cx
    a.jcc(LOOP, 'dump')
    a.label('crlf')
    a.b(0xB0, 0x0D)              # mov al, 0Dh
    a.call('tty')
    a.b(0xB0, 0x0A)              # mov al, 0Ah
    a.jcc(JMP8, 'tty')
    # Prints AL in hex
    a.label('hexb')
    a.b(0x50)                    # push ax
    a.b(0xB1, 0x04)              # mov cl, 4
    a.b(0xD2, 0xE8)              # shr al, cl
    a.call('nib')
    a.b(0x58)                    # pop ax
    a.label('nib')
    a.b(0x24, 0x0F)              # and al, 0Fh
    a.b(0x04, 0x90)              # add al, 90h
    a.b(0x27)                    # daa
    a.b(0x14, 0x40)              # adc al, 40h
    a.b(0x27)                    # daa
    # Teletype output of AL
    a.label('tty')
    a.b(0xB4, 0x0E)              # mov ah, 0Eh
    a.b(0xBB); a.w(0x0007)       # mov bx, 0007h
    a.b(0xCD, 0x10)              # int 10h
    a.b(0xC3)                    # ret

    for name, text in [('m_boot', 'BOOT OK'), ('m_read', 'READ OK'), ('m_write', 'WRITE OK'),
                       ('m_rderr', 'READ ERROR'), ('m_wrerr', 'WRITE ERROR'), ('m_hd', 'HDD OK'),
                       ('m_hderr', 'HDD ERROR')]:
        a.label(name)
        a.items.append(text.encode() + b'\r\n\0')

    code = a.assemble()
    assert len(code) <= 510, len(code)
    return code + bytes(510 - len(code)) + b'\x55\xAA'


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    img = bytearray(368640)  # 40 cylinders, 2 heads, 9 sectors of 512 bytes
    img[0:512] = boot_sector()
    for k in range(2, 10):   # Sectors 2 to 9 of track 0 hold their own number
        img[(k - 1) * 512:k * 512] = bytes([k]) * 512
    with open(sys.argv[1], 'wb') as f:
        f.write(img)
    return 0


if __name__ == '__main__':
    sys.exit(main())
