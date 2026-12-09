# ROMs

## GLABIOS_0.4.0_8X.ROM

GLaBIOS 0.4.0, build `8X` (IBM PC/XT 5160, 8088), dated 07/17/25. 8192 bytes, mapped at FE000h to FFFFFh.

- GLaBIOS is a clean-room, open-source replacement for the IBM PC/XT BIOS, (C) 2022-25 640KB.
- Source and releases: https://github.com/640-KB/GLaBIOS (project site https://glabios.org/).
- License: GNU General Public License v3, full text in `LICENSE-GLaBIOS.txt`. The GPL applies to this ROM image only, not to the rest of this repository.
- The image is unmodified. It was taken from the last 8 KB of the `1501512.u18` file of XTCE-Blue (https://github.com/dbalsom/XTCE-Blue), which distributes GLaBIOS 0.4 in place of the IBM ROM.
- MD5: `b36b45775279960fa8aea142f1b07087`.

## GLABIOS_0.4.0_8X.coe

The same 8192 bytes as a Vivado coefficient file, for the `bios_rom` block memory IP. Same license
(GPLv3) as the image.

## optrom_blank.coe

8192 bytes of FFh for the `xub_rom` block memory IP (option ROM at C8000h) until an XTIDE
Universal BIOS image is configured: without the 55AAh signature the BIOS skips the area.
