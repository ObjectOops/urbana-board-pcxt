@echo off
rem Run the test Makefile with the MinGW make that comes with Vivado.
rem Usage: make.bat [target] [ARGS="..."], for example: make.bat run ARGS="--skip-ram-test"
rem PATH is left unchanged, so the Vivado tools run in the environment of settings64.bat.
rem The Makefile adds MinGW to PATH only for the gcc and g++ commands.
setlocal

if "%XILINX_VIVADO%"=="" (
    echo Error: XILINX_VIVADO is not set. Run Vivado's settings64.bat first.
    exit /b 1
)

cd /d "%~dp0" || exit /b 1
"%XILINX_VIVADO%\tps\mingw\6.2.0\win64.o\nt\bin\mingw32-make.exe" %*
exit /b %ERRORLEVEL%
