# Interactive BIOS simulation

`tb_pcxt.sv` runs the whole PC/XT system (`rtl/periph/pcxt_system.sv`: 8088 core, system bus, and peripherals) with testbench RAM and the BIOS ROM, plus the CGA card (`rtl/video/cga.sv`) and the capture side of the scan converter (`rtl/video/cga_scan.sv`). `run_bios.cpp` drives it through XSI: it loads the ROM, runs the system in batches of CPU cycles, draws the CGA text screen in the console with ANSI colors, and sends host keystrokes to the keyboard as XT scancodes.

The default ROM is `roms/GLABIOS_0.4.0_8X.ROM` (GLaBIOS, GPLv3, see `roms/README.md`).

## Running

```
make[.bat]                                    build
make[.bat] run ARGS="--skip-ram-test"         boot without the memory test
make[.bat] run                                boot with the memory test
make[.bat] run ARGS="--headless --cycles 2000000"   speed check, prints the final screen
make[.bat] run ARGS="--vcd 100000 2000"       waveform of the batches around cycles 100000 to 102000
make[.bat] run ARGS="--wdb pcxt.wdb --cycles 50000"   Vivado waveform database of a short run
make[.bat] run ARGS="--headless --cycles 6000000 --frame boot.ppm"   picture of the CGA output at the end
make[.bat] run ARGS="--skip-ram-test --fda dos.img"    boot from a floppy image
python mkfloppy.py build/floppy_test.img              360K test floppy (see below)
make[.bat] run ARGS="--skip-ram-test --ram 256 --fda floppy_test.img"   floppy DMA test
```

Ctrl+] quits. The console must support ANSI escape codes (Windows Terminal or Windows 10+ console).

## Options

| Option | Meaning |
|---|---|
| `--bios FILE` | BIOS image (at most 8 KB), placed at the top of FE000h to FFFFFh |
| `--skip-ram-test` | Writes the warm-boot flag 1234h at 0040:0072 before reset, so the BIOS skips the memory test |
| `--ram KB` | Conventional RAM, a multiple of 16 up to 736 (default 640) |
| `--switches HEX` | Configuration switches SW1, bit 0 = switch 1, 1 = off (default 6D: no 8087, all memory banks, CGA 80x25, two floppy drives) |
| `--cycles N` | Stop after N CPU cycles |
| `--batch N` | CPU cycles between screen updates (default 20000) |
| `--headless` | No live screen; prints the final screen and speed at exit |
| `--io-log FILE` | Logs accesses to unmapped I/O ports (cycle, direction, port, data) |
| `--io-log-all` | With `--io-log`: logs every I/O access |
| `--vcd FROM N` | Dumps `pcxt.vcd` for the batches that overlap cycles FROM to FROM+N (debug snapshot) |
| `--no-cga-waits` | No CGA video RAM wait states (for comparisons with emulators that have none) |
| `--fda FILE`, `--fdb FILE` | Raw floppy image in drive A or B (160K to 1.44M, geometry from the size); the testbench serves its sectors as the MicroBlaze does on the board. Writes change only the loaded copy. |
| `--xub FILE` | Option ROM image at C8000h (at most 12 KB), e.g. `roms/XTIDE_UNIVERSAL_BIOS_R631_XTL.BIN` |
| `--hd FILE` | Raw hard disk image (up to 16 MB) on the XT-IDE controller; the testbench answers as the MicroBlaze firmware does (ATA). Writes change only the loaded copy. |
| `--hd-geometry C,H,S` | Its geometry (default 16 heads, 63 sectors per track, cylinders from the size) |
| `--frame FILE` | At exit, writes the captured CGA picture as a 640x480 PPM, as the board's HDMI output shows it |
| `--wdb FILE` | Writes a Vivado waveform database of every signal for the whole run (debug snapshot); keep the run short with `--cycles` |

## Test floppy

`mkfloppy.py` writes a 360K image whose boot sector checks the floppy path through the BIOS
(INT 13h): it reads 8 sectors in one call and checks their contents, then writes a sector
and reads it back, and reads the first sector of hard disk 80h (through an option ROM such as
the XTIDE Universal BIOS). The screen shows `BOOT OK`, `READ OK`, `WRITE OK`, `HDD OK` (or
`... ERROR`; `HDD ERROR` also without a hard disk).

Hard disk test: `make[.bat] run ARGS="--skip-ram-test --ram 256 --fda floppy_test.img --xub
../../../roms/XTIDE_UNIVERSAL_BIOS_R631_XTL.BIN --hd hdd.img"` with a hard disk image whose first
sector ends in 55AAh (for example from `scripts/disk/fat.py mkhd`).
