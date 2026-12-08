#!/bin/sh
# Self-checking simulation of the DDR3 adapter with a behavioral MIG (about a minute).
# Needs the Vivado environment (settings64.sh). Output goes to build/.
set -e
cd "$(dirname "$0")"
mkdir -p build
cd build
xvlog --nolog -sv ../../../rtl/mem/pcxt_mem_ddr3.sv ../mig_model.sv ../tb_mem_ddr3.sv
# The XPM primitives refer to the global module glbl
xvlog --nolog "$XILINX_VIVADO/data/verilog/src/glbl.v"
xelab --nolog tb_mem_ddr3 glbl -L xpm -s tb_mem_ddr3 --timescale 1ns/1ps
xsim --nolog tb_mem_ddr3 -R
