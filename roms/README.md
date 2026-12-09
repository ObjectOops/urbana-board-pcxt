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

12288 bytes of FFh for the `xub_rom` block memory IP (option ROM at C8000h to CAFFFh) until an XTIDE
Universal BIOS image is configured: without the 55AAh signature the BIOS skips the area.

## XTIDE_UNIVERSAL_BIOS_R631_XTL.BIN

XTIDE Universal BIOS r631 (2025-02-01), large XT build (`ide_xtl.bin`), 12288 bytes, mapped at
C8000h to CAFFFh. Configured for one XT-IDE controller, revision 2 register layout (address bits
0 and 3 swapped), base port 300h, control block 308h, no interrupt; the board's `rtl/periph/xtide.sv`
implements that controller.

- XTIDE Universal BIOS: https://www.xtideuniversalbios.org/ (source and releases).
- License: GNU General Public License v2, full text in `LICENSE-XTIDE-Universal-BIOS.txt`. The GPL
  applies to this ROM image only.
- The image is unmodified. It was taken from the MartyPC emulator's media (https://github.com/dbalsom/martypc),
  which ships it for its XT-IDE emulation.
- MD5: `43f3cf6271b3f7009639b30018d96039`.
- `XTIDE_UNIVERSAL_BIOS_R631_XTL.coe`: the same bytes as a Vivado coefficient file, the init file of
  the `xub_rom` block memory IP (in place of `optrom_blank.coe`).
