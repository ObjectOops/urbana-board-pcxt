#!/bin/sh
# Directed test of the XT-IDE controller (a few seconds). Needs the Vivado environment
# (settings64.sh) and the generated sector_buf IP. Output goes to build/.
set -e
cd "$(dirname "$0")"
mkdir -p build
cd build
xvlog --nolog ../../../ip/sector_buf/sim/sector_buf.v
xvlog --nolog -sv ../../../rtl/periph/periph_pkg.sv ../../../rtl/periph/xtide.sv ../tb_xtide.sv
xelab --nolog tb_xtide -L blk_mem_gen_v8_4_5 -s tb_xtide --timescale 1ns/1ps
xsim --nolog tb_xtide -R
