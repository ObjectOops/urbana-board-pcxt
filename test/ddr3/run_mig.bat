@echo off
rem DDR3 adapter test with the generated MIG (simulation variant, fast calibration) and a
rem DDR3 memory model. Several minutes. Run from a shell with Vivado's settings64.bat applied.
rem
rem Usage: run_mig.bat MIG_RTL MODEL_DIR [BUS_CYCLES]
rem   MIG_RTL     the MIG's generated user_design\rtl folder
rem   MODEL_DIR   the folder with ddr3_model.sv and ddr3_model_parameters.vh (from the MIG
rem               example design's simulation files)
rem   BUS_CYCLES  bus cycles to run (default 4000); each count builds in its own folder, so
rem               runs of different lengths can go at the same time
setlocal
if "%~2"=="" (
    echo Usage: run_mig.bat MIG_RTL MODEL_DIR [BUS_CYCLES]
    exit /b 2
)
set "CYCLES=%~3"
if "%CYCLES%"=="" set "CYCLES=4000"
set "BUILD=build_mig"
if not "%CYCLES%"=="4000" set "BUILD=build_mig_%CYCLES%"
set "MIG_RTL=%~f1"
set "MODEL_DIR=%~f2"
cd /d "%~dp0" || exit /b 1
if not exist %BUILD% mkdir %BUILD%
cd %BUILD%
rem All MIG sources except the synthesis variant of the controller top
if exist mig_files.f del mig_files.f
for /r "%MIG_RTL%" %%f in (*.v) do (
    if /i not "%%~nxf"=="mig_7series_0_mig.v" echo "%%f">>mig_files.f
)
call xvlog --nolog -f mig_files.f || exit /b 1
rem The model selects the part itself (x1Gb, sg125, x16)
call xvlog --nolog -sv -i "%MODEL_DIR%" "%MODEL_DIR%\ddr3_model.sv" || exit /b 1
call xvlog --nolog -sv -d REAL_MIG ../../../rtl/mem/pcxt_mem_ddr3.sv ../tb_mem_ddr3.sv || exit /b 1
call xvlog --nolog "%XILINX_VIVADO%\data\verilog\src\glbl.v" || exit /b 1
call xelab --nolog tb_mem_ddr3 glbl -L xpm -L unisims_ver -L secureip -s tb_mig --timescale 1ns/1ps || exit /b 1
call xsim --nolog tb_mig -R -testplusarg "BUS_CYCLES=%CYCLES%"
