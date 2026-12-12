# urbana-board-pcxt

IBM PC/XT port for the Urbana Board (Spartan-7 FPGA).

<p align="center">
    <img alt="Boot" src="./media/boot.png" height="200" />
    <img alt="Area 5150 Title" src="./media/area5150_title.png" height="200" />
    <img alt="Area 5150 Credits and Lake" src="./media/area5150_credits_lake.png" height="200" />
    <img alt="DOOM" src="./media/doom.png" height="200" />
</p>

> Area 5150 demo by CRTC and Hornet  
> [DOOM 8088 port](https://github.com/FrenkelS/Doom8088)

---

This port was developed using AMD (Xilinx) Vivado ML / Vitis 2022.2 and targets the XC7S50CSGA324-1 FPGA. It supports the following features:
- A cycle-accurate Intel 8088 CPU using the original microcode
- 640 KB DDR3 or 96 KB BRAM memory
- CGA graphics via the RealDigital VGA-to-HDMI/DVI converter
- Peripherals: DMA, FDC, PIC, PIT, PPI, XT-IDE
- Hard disk and floppy emulation with 16 MB QSPI flash through MicroBlaze
- Keyboard emulation with the MAX3421E USB host, also through MicroBlaze
- PWM audio jack output

IPs for the following are required:
- AMD / Xilinx: MicroBlaze + supporting IPs, Clocking Wizard, LogiCORE Block Memory Generator, MIG 7 Series
- RealDigital: HDMI/DVI Encoder

GLaBIOS with the XT-IDE option ROM is the default BIOS. See [`roms/`](./roms/) for more information.

Simulations use Vivado XSIM with XSI and cover the complete [8088 test suite](https://github.com/SingleStepTests/8088), BIOS boot, the option ROM, and DDR3 calibration / latency analysis. C++ test harnesses are compiled with g++ (MINGW64 distribution included with Vivado on Windows). If you intend to run the simulations, you'll need to configure your environment: `settings64.sh` or `C:\Xilinx\Vivado\2022.2\settings64.bat`. zlib is required to decompress the test suite. See simulations under [`test/`](./test/).

> Note to self: add top-level block diagram and additional links later.

Credit goes to the authors whose work this project is based on:
- Daniel Balsom for the [XTCE-Blue](https://github.com/dbalsom/XTCE-Blue) and [MartyPC](https://github.com/dbalsom/martypc) emulators (and the test suite)
- reenigne and Ken Shirriff for the [8088 microcode](https://www.reenigne.org/blog/8086-microcode-disassembled/) reverse-engineering

---

> With the exception of simulation scripts, all other scripts (i.e. those under `scripts/`) should be run from the project root.  
> See `bin/` for prebuilt binaries if you so wish to use them.

Source:
- If you downloaded this project as an archive file, you'll need to obtain the Git submodules `realdigital/` and (optionally) `test/suite/` (2 GB) and `test/zlib/` for CPU simulations
- Otherwise, use `git submodule update --init --depth 1 -- <path to submodule>` after cloning this repo
- Refer to `.gitmodules` for URLs

Build steps:
1. `tcl/urbana_board_pcxt.tcl` is a Vivado-generated script that has been hand-edited. Use the utility `scripts/recreate_project[.sh|.bat]` to auto-generate and set up the project in `xilinx/`.
   > 1.1. By default, DDR3 (640 KB memory) will be used. To choose BRAM (96 KB), comment out the macro definition for `PCXT_MEM_DDR3` in `rtl/pcxt_config.svh` and disable the constraints file `xdc/urbana_ddr3.xdc`.
2. Export the XSA hardware platform (include bitstream): synthesis -> implementation -> bitstream -> export
3. Open Vitis and create the workspace as `xilinx/workspace/`
4. Configure the project as an application named `mb_usb_flash`
5. Delete the existing `src/` folder. Right click on `mb_usb_flash` > Import Sources, and import `<repo path>/sw/src/` like this:
   ![Vitis Source](./media/vitis_source.png)
6. Right click > C/C++ Build Settings, and change the linker script location:
   ![Linker Script](./media/linker_script.png)
7. Build the ELF. Generate the bitstream with the ELF data using Xilinx > Program Device:
   ![Program Device](./media/program_device.png)
8. Obtain your desired floppy disk images and generate your own `pcxt_disks.bin` file using the scripts in `scripts/disk/`
9. In Vivado, create a memory configuration file using Tools > Generate Memory Configuration File.  
   This window can get squashed depending on your vertical screen size, so just use this Tcl command instead:
   ```tcl
   write_cfgmem -format mcs -size 16 -interface SPIx4 -loadbit {up 0x00000000 "<repo path>/xilinx/workspace/mb_usb_flash/_ide/bitstream/download.bit" } -loaddata {up 0x002F0000 "<path to>/pcxt_disks.bin" } -file "<path to>/pcxt.mcs"
   ```

Run steps. Follow the [RealDigital reference manual](https://www.realdigital.org/doc/496fed57c6b275735fe24c85de5718c2). In summary:
1. Load the jumper at J14
2. Turn on the board, open the hardware manager, and connect
3. Add Configuration Memory Device (`mt25ql128-spi-x1_x2_x4`)
4. Program Configuration Memory Device, using the built MCS file

Operation tables:

| Button | Action |
| --- | --- |
| BTN0 | PC reset. Resets the 8088 and every PC peripheral (a "cold boot" of the PC). MicroBlaze keeps running, so the disks stay mounted. |
| BTN1, BTN2 | Unused |
| BTN3 | System reset. Resets the MicroBlaze and AXI peripherals and the DDR3 controller. Then resets the PC. |

| Switch | Meaning | Timing |
| --- | --- | --- |
| SW0 | Floppy A: disk inserted | at once |
| SW1 | Floppy A: write protected | at once |
| SW3:SW2 | Floppy A: image slot 0 to 3 (SW3 is the high bit) | at once |
| SW4 | Floppy B: disk inserted | at once |
| SW5 | Floppy B: write protected | at once |
| SW7:SW6 | Floppy B: image slot 0 to 3 | at once |
| SW8 | Hard disk present | the BIOS looks once at boot |
| SW9 to SW13 | Unused | |
| SW14 | Trace floppy sectors on the serial console (UART) | at once |
| SW15 | Trace hard disk commands and sectors on the serial console (UART) | at once |

> Keep SW14 and SW15 off for performance.

| LED | Meaning |
|---|---|
| LED0 | System clock locked |
| LED1 | PC clock locked |
| LED2 | HDMI clocks locked |
| LED3 | Memory ready (DDR3 calibrated) (always on if using BRAM) |
| LED4 | PC in reset |
| LED5 | Speaker drive (flickers with PC sound) |
| LED6 to LED15 | Unused |

> Nominal: LED0 to LED3 on, LED4 off.

| Seven-segment Display | Description |
| --- | --- |
| Display 1 | CPU bus address bits 19 to 4, captured at every T1 (a frozen value means the CPU is stuck). |
| Display 0 | Count of late DDR3 RAM reads (always 0 for BRAM). The DDR3 simulation showed that about one in 2784 reads is late, but after some fixes that's more like 9 per boot. We accepted this instead of manually scheduling DDR3 refreshes. It doesn't seem to cause any issue. |

Note that the current embedded C code is written so that the firmware halts when a MAX3421E SPI error occurs. Press BTN3 to recover.
