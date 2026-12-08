# CGA character ROM

`cga_font.mem`: the CGA's default ("thick") 8x8 font, 256 glyphs of 8 bytes, one byte per line
in hex. Byte `8 * glyph + row` is a glyph row, top row first; bit 7 is the leftmost pixel.

Source: bytes 1800h to 1FFFh of the IBM CGA character ROM (part 5788005, 8192 bytes,
MD5 `3bc052db30ce58620a7b1fc3b25e3212`), which holds the MDA font, the thin CGA font and this
font. The ROM image is distributed with the XTCE-Blue emulator (https://github.com/dbalsom/XTCE-Blue),
whose ROM notes cite US legal precedent that character-generator ROM contents (typeface data) are
not subject to copyright.
