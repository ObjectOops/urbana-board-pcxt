# Build and run the interactive XSI simulation of the PC/XT system (tb_pcxt) with a BIOS.
# Needs the Vivado environment (XILINX_VIVADO) and the generated ucode_rom, cga_vram,
# cga_fb, and sector_buf IPs.
# On Windows, run make.bat, which uses the MinGW make and compilers that come with Vivado.
#
#   make                                     build everything into build/
#   make run                                 boot the BIOS, live screen and keyboard
#   make run ARGS="--skip-ram-test"          skip the BIOS memory test
#   make run ARGS="--headless --cycles 2000000"   speed measurement, final screen only
#   make run ARGS="--vcd 100000 2000"        waveform of a cycle window in build/pcxt.vcd
#   make run ARGS="--wdb pcxt.wdb --cycles 50000"   Vivado waveform database of a short run
#   make OPT=--O0                            build with another xelab optimization level
#   make clean

ifeq ($(OS),Windows_NT)
    SHELL := cmd.exe
    .SHELLFLAGS := /c
    EXE := .exe
    LIB := dll
    TOOL := call
    LDLIBS := -static
    RUN_ENV := set "PATH=$(XILINX_VIVADO)\lib\win64.o;%PATH%" &&
    # MinGW on PATH only for the compiler. run_bios is linked statically.
    CC_ENV := set "PATH=$(subst /,\,$(XILINX_VIVADO))\tps\mingw\6.2.0\win64.o\nt\bin;%PATH%" &&
    RUN_DIR :=
    win = $(subst /,\,$(1))
    MKDIR = if not exist $(call win,$(1)) mkdir $(call win,$(1))
    RMDIR = if exist $(call win,$(1)) rmdir /s /q $(call win,$(1))
    COPY = copy /y $(call win,$(1)) $(call win,$(2)) >nul
    TOUCH = type nul > $(call win,$(1))
    EXISTS = if not exist $(call win,$(1)) (echo Error: $(1) was not built & exit 1)
else
    EXE :=
    LIB := so
    TOOL :=
    LDLIBS := -ldl
    RUN_ENV := LD_LIBRARY_PATH="$(XILINX_VIVADO)/lib/lnx64.o:$$LD_LIBRARY_PATH"
    CC_ENV :=
    RUN_DIR := ./
    MKDIR = mkdir -p $(1)
    RMDIR = rm -rf $(1)
    COPY = cp $(1) $(2)
    TOUCH = touch $(1)
    EXISTS = test -f $(1) || { echo "Error: $(1) was not built"; exit 1; }
endif

ifeq ($(XILINX_VIVADO),)
    $(error XILINX_VIVADO is not set, source the Vivado settings script first)
endif

# Paths are relative to test/bios. Tools run inside build/, one level deeper (R).
ROOT := ../..
R := ../../..
B := build

SV := \
    $(ROOT)/rtl/cpu/cpu8088_pkg.sv \
    $(ROOT)/rtl/cpu/cpu8088_alu.sv \
    $(ROOT)/rtl/cpu/cpu8088_eu.sv \
    $(ROOT)/rtl/cpu/cpu8088_biu.sv \
    $(ROOT)/rtl/cpu/cpu8088_core.sv \
    $(ROOT)/rtl/periph/periph_pkg.sv \
    $(ROOT)/rtl/periph/pcxt_bus.sv \
    $(ROOT)/rtl/periph/dma8237.sv \
    $(ROOT)/rtl/periph/fdc765.sv \
    $(ROOT)/rtl/periph/pic8259.sv \
    $(ROOT)/rtl/periph/pit8253.sv \
    $(ROOT)/rtl/periph/ppi8255.sv \
    $(ROOT)/rtl/periph/fdc_disk_bridge.sv \
    $(ROOT)/rtl/periph/xtide.sv \
    $(ROOT)/rtl/periph/pcxt_system.sv \
    $(ROOT)/rtl/video/video_pkg.sv \
    $(ROOT)/rtl/video/vga_timing.sv \
    $(ROOT)/rtl/video/cga.sv \
    $(ROOT)/rtl/video/cga_scan.sv \
    tb_pcxt.sv
IP_SIM := $(ROOT)/ip/ucode_rom/sim/ucode_rom.v $(ROOT)/ip/cga_vram/sim/cga_vram.v $(ROOT)/ip/cga_fb/sim/cga_fb.v $(ROOT)/ip/sector_buf/sim/sector_buf.v
ROM_FILES := $(B)/pla.mem $(B)/xlat.mem $(B)/group.mem $(B)/cga_font.mem $(B)/ucode_rom.mif
# xelab optimization level. Run "make clean" after changing it, the snapshots do not
# depend on it. Vivado 2022.2 xelab crashes at --O1 and above (EXCEPTION_ACCESS_VIOLATION,
# exit code 0) on some constructs, which the RTL avoids: a cast of a vector to a local enum
# variable, a field of a variable-indexed array of structs, and a variable-index bit select
# inside a concatenation.
OPT ?= --O2
XELAB_FLAGS := tb_pcxt -L blk_mem_gen_v8_4_5 --timescale 1ns/1ps -dll --nolog $(OPT)

.PHONY: all run clean

all: $(B)/bios_fast.stamp $(B)/bios_debug.stamp $(ROM_FILES) $(B)/run_bios$(EXE)

run: all
	cd $(B) && $(RUN_ENV) $(RUN_DIR)run_bios$(EXE) $(ARGS)

clean:
	$(call RMDIR,$(B))

$(B):
	$(call MKDIR,$@)

# HDL: compile, then one fast snapshot and one with debug visibility for waveforms.
# xelab exits with 0 even when it crashes, so each snapshot library is checked.
$(B)/xvlog.stamp: $(SV) $(IP_SIM) | $(B)
	cd $(B) && $(TOOL) xvlog --nolog $(addprefix ../,$(IP_SIM))
	cd $(B) && $(TOOL) xvlog --nolog -sv $(addprefix ../,$(SV))
	$(call TOUCH,$@)

$(B)/bios_fast.stamp: $(B)/xvlog.stamp
	cd $(B) && $(TOOL) xelab $(XELAB_FLAGS) -s bios_fast -debug off
	$(call EXISTS,$(B)/xsim.dir/bios_fast/xsimk.$(LIB))
	$(call TOUCH,$@)

$(B)/bios_debug.stamp: $(B)/xvlog.stamp
	cd $(B) && $(TOOL) xelab $(XELAB_FLAGS) -s bios_debug -debug typical
	$(call EXISTS,$(B)/xsim.dir/bios_debug/xsimk.$(LIB))
	$(call TOUCH,$@)

# $readmemh and the ROM model read their files from the run directory
$(B)/%.mem: $(ROOT)/rtl/cpu/roms/%.mem | $(B)
	$(call COPY,$<,$@)

$(B)/cga_font.mem: $(ROOT)/rtl/video/roms/cga_font.mem | $(B)
	$(call COPY,$<,$@)

$(B)/ucode_rom.mif: $(ROOT)/ip/ucode_rom/ucode_rom.mif | $(B)
	$(call COPY,$<,$@)

# The driver includes the XSI loader of the CPU testbench
$(B)/run_bios$(EXE): run_bios.cpp ../cpu/xsi_loader.h | $(B)
	$(CC_ENV) g++ -std=c++14 -O2 -I"$(XILINX_VIVADO)/data/xsim/include" -I../cpu run_bios.cpp $(LDLIBS) -o $@
