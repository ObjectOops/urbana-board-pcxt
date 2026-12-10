# Reproducing the Area 5150 run (2026-12-10)

The partyversion of Area 5150 ran to completion ("We thank you for dropping by at
AREA 5150 ... See ya!") on the Urbana board with the artifacts in `prebuilt/`, which
were built from this commit's sources. This note records everything needed to repeat
that run on another board, or to rebuild the artifacts from source.

Hardware: RealDigital Urbana (XC7S50), HDMI monitor, USB keyboard on the MAX3421E
host port, serial console on the board's USB-UART at 115200 8N1 (start-up messages,
disk tracing, typed characters reach the PC as keystrokes).

## Prebuilt artifacts

| File | SHA-256 (first 16) | Contents |
|---|---|---|
| `prebuilt/download.bit` | `FF4DEC321EA47662` | DDR3-build bitstream (register block version 4) with the firmware ELF merged into the MicroBlaze BRAM |
| `prebuilt/mb_usb_flash.elf` | `3E4895AEC5F90379` | MicroBlaze firmware (`sw/src`) |
| `prebuilt/pcxt_top.mmi` | `1F8EC4152F01E527` | BRAM map matching `download.bit`, for updatemem |
| `prebuilt/pcxt_disks.bin` | `115B22EB0AE7B8EA` | Flash disk area (directory + 5 images), loads at flash 2F0000h |

## Flash layout (16 MB MT25QL128)

| Flash address | Content | Floppy slot (SW3:SW2) |
|---|---|---|
| 000000h | `download.bit` | |
| 2F0000h | image directory (`PCXTDISK`, 5 entries) | |
| 300000h | fd13boot.img, 720 KB, FreeDOS 1.3 boot floppy | 0 (off off) |
| 3C0000h | hdtest.img, 360 KB, disk test floppy | 1 (off on) |
| 420000h | hdd.img, 10080 KB hard disk, FAT16, demos preinstalled | SW8 |
| E00000h | sv86-360.img, 360 KB, Svarog86 (not needed for the run) | 2 (on off) |
| E60000h | svardos-d1.img, 360 KB, SvarDOS 20250427 disk 1 | 3 (on on) |

svardos-d1.img is `svdos-360K-disk-1.img` from
<http://svardos.org/download/20250427/svardos-20250427-floppy-360K.zip>, unmodified.
It was appended to the mkflash output by patching the directory (entry count and one
32-byte entry; the format is described at the top of `scripts/disk/mkflash.py`).

## Programming the flash

In Vivado (2022.2) Tcl:

```tcl
write_cfgmem -force -format mcs -size 16 -interface SPIx4 \
    -loadbit {up 0x00000000 "prebuilt/download.bit"} \
    -loaddata {up 0x002F0000 "prebuilt/pcxt_disks.bin"} \
    -file pcxt.mcs
```

then program `pcxt.mcs` into the `mt25ql128-spi-x1_x2_x4` configuration memory
(hardware manager, erase + program + verify) and reconfigure (`boot_hw_device` or a
power cycle). Note: programming rewrites the disk area, so the one-time DOS setup
below must be redone afterwards. Close any program holding the board's COM port
while programming; sharing the FTDI between JTAG and the UART can abort the
operation mid-write.

## One-time DOS setup on C:

The hard disk image ships without MBR boot code and with no system on C:; FreeDOS
(FreeCom keeps ~69 KB resident without XMS) leaves only 506 KB free, which is why
the demo's loader used to die with "error allocating memory" after the shrine
picture. SvarDOS (EDR-DOS kernel + SvarCOM) leaves 583 KB free. Setup:

1. Switches: SW0 on, SW2 on, SW3 on (floppy A = SvarDOS), SW8 on (hard disk),
   everything else off. Press BTN3.
2. In the SvarDOS installer choose **Quit to DOS** (do not install).
3. At `A:\>`:

   ```
   FDISK /MBR
   SYS C:
   C:
   COPY CON CONFIG.SYS
   FILES=15
   BUFFERS=10
   SHELL=C:\COMMAND.COM /P
   ```

   End COPY CON with F6, Enter.
4. Wait two seconds (flash write-back), switch SW0 off, press BTN0. C: now boots
   the EDR-DOS kernel; `MEM` reports 583 KB free (597,328 bytes largest executable).

## Running the demo

```
CD \AREA5150
AREA5150
```

Keep SW14 and SW15 off during the run (serial disk tracing slows the loads between
parts). BTN0 resets the PC, BTN3 resets everything. Other preinstalled programs:
`C:\DOOM\D8088CGA`, `C:\STILLALI\STILLALI`, `C:\8088MPH\8088MPH` (composite-color
parts look wrong on RGB), `C:\ZONE\ZONE`.

Known quirks:

- The green landscape section is interactive (steer with the cursor keys) and
  waits indefinitely; press ESC to move on to the next part. In 8088 MPH, the
  opening burst-calibration screen likewise waits for Enter.
- After a crash inside the demo, reboot (BTN0) before starting it again; the
  loader leaves its allocations behind.
- A transient MAX3421E SPI error makes the lw_usb code assert and halt the whole
  firmware, including disk service (seen once); BTN3 recovers. Making
  `customAssert` recover instead of halting is an open task.
- Some monitors need their HDMI input re-selected or the cable replugged after the
  FPGA is reprogrammed.

## Rebuilding the artifacts from source

1. **Bitstream**: Vivado 2022.2, project from `scripts/recreate_project`
   (DDR3 build: `PCXT_MEM_DDR3` defined in `rtl/pcxt_config.svh`), run synthesis,
   implementation and bitstream. Export the BRAM map from the routed design:
   `write_mem_info -force pcxt_top.mmi`.
2. **Firmware**: Vitis 2022.2 workspace (platform from the exported XSA,
   application `mb_usb_flash` over `sw/src`), or `make` in the application's
   Debug directory.
3. **Merge**: `updatemem -force -meminfo pcxt_top.mmi -data mb_usb_flash.elf
   -proc u_mb/microblaze_0 -bit pcxt_top.bit -out download.bit`
4. **Disk area**: `scripts/disk/mkflash.py -o pcxt_disks.bin --fd <boot floppy>
   --fd <...> --hd <hdd image>`, then optionally append extra floppies as above.

The serial console prints the mounted images and, with SW15 (hard disk) or SW14
(floppy) on, every disk command and sector, which is how the XT-IDE byte-order and
task-file bugs fixed in this commit series were found.
