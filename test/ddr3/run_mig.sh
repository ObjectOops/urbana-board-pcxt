#!/bin/sh
# DDR3 adapter test with the generated MIG (simulation variant, fast calibration) and a
# DDR3 memory model. Several minutes. Needs the Vivado environment (settings64.sh).
#
# Usage: run_mig.sh MIG_RTL MODEL_DIR [BUS_CYCLES]
#   MIG_RTL     the MIG's generated user_design/rtl folder
#   MODEL_DIR   the folder with ddr3_model.sv and ddr3_model_parameters.vh (from the MIG
#               example design's simulation files)
#   BUS_CYCLES  bus cycles to run (default 4000); each count builds in its own folder
set -e
if [ -z "$2" ]; then
    echo "Usage: run_mig.sh MIG_RTL MODEL_DIR [BUS_CYCLES]"
    exit 2
fi
CYCLES=${3:-4000}
BUILD=build_mig
[ "$CYCLES" = 4000 ] || BUILD=build_mig_$CYCLES
MIG_RTL=$(cd "$1" && pwd)
MODEL_DIR=$(cd "$2" && pwd)
cd "$(dirname "$0")"
mkdir -p "$BUILD"
cd "$BUILD"
# All MIG sources except the synthesis variant of the controller top
find "$MIG_RTL" -name '*.v' ! -name 'mig_7series_0_mig.v' | sed 's/.*/"&"/' > mig_files.f
xvlog --nolog -f mig_files.f
# The model selects the part itself (x1Gb, sg125, x16)
xvlog --nolog -sv -i "$MODEL_DIR" "$MODEL_DIR/ddr3_model.sv"
xvlog --nolog -sv -d REAL_MIG ../../../rtl/mem/pcxt_mem_ddr3.sv ../tb_mem_ddr3.sv
xvlog --nolog "$XILINX_VIVADO/data/verilog/src/glbl.v"
xelab --nolog tb_mem_ddr3 glbl -L xpm -L unisims_ver -L secureip -s tb_mig --timescale 1ns/1ps
xsim --nolog tb_mig -R -testplusarg "BUS_CYCLES=$CYCLES"
