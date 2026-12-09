@echo off
rem Directed test of the XT-IDE controller (a few seconds). Run from a shell with Vivado's
rem settings64.bat applied; needs the generated sector_buf IP. Output goes to build\.
setlocal
cd /d "%~dp0" || exit /b 1
if not exist build mkdir build
cd build
call xvlog --nolog ../../../ip/sector_buf/sim/sector_buf.v || exit /b 1
call xvlog --nolog -sv ../../../rtl/periph/periph_pkg.sv ../../../rtl/periph/xtide.sv ../tb_xtide.sv || exit /b 1
call xelab --nolog tb_xtide -L blk_mem_gen_v8_4_5 -s tb_xtide --timescale 1ns/1ps || exit /b 1
call xsim --nolog tb_xtide -R
