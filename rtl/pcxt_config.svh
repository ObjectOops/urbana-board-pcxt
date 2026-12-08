// Build configuration of the PC/XT board design.
`ifndef PCXT_CONFIG_SVH
`define PCXT_CONFIG_SVH

// Conventional RAM: uncomment for DDR3 (640 KB, needs the MIG and xdc/urbana_ddr3.xdc),
// leave commented out for block RAM (96 KB)
// `define PCXT_MEM_DDR3

// RAM size in 16 KB blocks; the block RAM size must match the ram_bram IP (98304 bytes)
`ifdef PCXT_MEM_DDR3
`define PCXT_RAM_BLOCKS 7'd40
`else
`define PCXT_RAM_BLOCKS 7'd6
`endif

// Motherboard switch block SW1, bit 0 = switch 1, 1 = off: two floppy drives, CGA 80x25
`define PCXT_SWITCHES 8'h6D

`endif
