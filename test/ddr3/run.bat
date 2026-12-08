@echo off
rem Self-checking simulation of the DDR3 adapter with a behavioral MIG (about a minute).
rem Run from a shell with Vivado's settings64.bat applied. Output goes to build\.
setlocal
cd /d "%~dp0" || exit /b 1
if not exist build mkdir build
cd build
call xvlog --nolog -sv ../../../rtl/mem/pcxt_mem_ddr3.sv ../mig_model.sv ../tb_mem_ddr3.sv || exit /b 1
rem The XPM primitives refer to the global module glbl
call xvlog --nolog "%XILINX_VIVADO%\data\verilog\src\glbl.v" || exit /b 1
call xelab --nolog tb_mem_ddr3 glbl -L xpm -s tb_mem_ddr3 --timescale 1ns/1ps || exit /b 1
call xsim --nolog tb_mem_ddr3 -R
