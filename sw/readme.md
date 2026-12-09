# MicroBlaze firmware

`src/lw_usb/` and `src/lw_usb_main.c`: lightweight USB host for the MAX3421E, adapted from
https://github.com/felis/lightweight-usb-host (the starter's demo `main` is disabled; define
`LW_USB_DEMO_MAIN` to build it instead of the board firmware).

`src/pcxt/`: the board firmware.

| File | Purpose |
|---|---|
| `pcxt_main.c` | Start-up and main loop |
| `pcxt_hw.h` | PC/XT register block (`rtl/board/pcxt_mmio.sv`) |
| `kbd.c` | USB boot keyboard reports and serial console characters to XT scancodes, typematic repeat |
| `flash.c` | Configuration flash: reads, 4 KB write-back cache, writes only above 2F0000h |
| `disk.c` | Image directory, floppy sector server, ATA command handling for the XT-IDE controller |

## Using the board

- Serial console (115200 8N1 on the USB-UART): start-up messages; typed characters reach the
  PC as key presses (Enter, Esc, Backspace, Tab, Ctrl+letter, printable ASCII).
- Switches: SW0 / SW4 floppy A / B inserted, SW1 / SW5 write protected, SW3-2 / SW7-6 image
  slot (0 to 3), SW8 hard disk present (takes effect at the next PC reset).
- Buttons: BTN0 resets the PC, BTN3 resets the MicroBlaze (and the DDR3 controller).
- Disk images live in the configuration flash from 2F0000h, built by
  `scripts/disk/mkflash.py` and merged with the bitstream by `write_cfgmem` (see the script).
  Writes go back to the flash about a second after the last write.
