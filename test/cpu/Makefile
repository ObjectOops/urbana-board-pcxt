# Build and run the XSI simulation of tb_cpu8088 against the SingleStepTests 8088 suite.
# Needs the Vivado environment (XILINX_VIVADO) and the generated ucode_rom IP.
# On Windows, run make.bat, which uses the MinGW make and compilers that come with Vivado.
#
#   make                                   build everything into build/
#   make run ARGS="--limit 100 90 88 89"   run opcodes, or the whole suite without opcodes
#   make run ARGS="--test 17 -v 38"        one test, printed in full
#   make run ARGS="--vcd --test 17 38"     one test, waveform in build/cpu8088.vcd
#   make irq                               interrupt and HLT tests (irq/irq.MOO.gz with irq/irq.pins)
#   make irq ARGS="--test 3 -v"            one of them, printed in full
#   make clean

ifeq ($(OS),Windows_NT)
    SHELL := cmd.exe
    .SHELLFLAGS := /c
    EXE := .exe
    LIB := dll
    TOOL := call
    LDLIBS := -static
    ZLIB_DEFS :=
    RUN_ENV := set "PATH=$(XILINX_VIVADO)\lib\win64.o;%PATH%" &&
    # MinGW on PATH only for the compilers. run_moo is linked statically, so it needs no MinGW DLLs.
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
    ZLIB_DEFS := -DHAVE_UNISTD_H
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

# Paths are relative to test/cpu. Tools run inside build/, one level deeper (R).
ROOT := ../..
R := ../../..
B := build

SV := \
    $(ROOT)/rtl/cpu/cpu8088_pkg.sv \
    $(ROOT)/rtl/cpu/cpu8088_alu.sv \
    $(ROOT)/rtl/cpu/cpu8088_eu.sv \
    $(ROOT)/rtl/cpu/cpu8088_biu.sv \
    $(ROOT)/rtl/cpu/cpu8088_core.sv \
    cpu8088_pins.sv \
    tb_cpu8088.sv
IP_SIM := $(ROOT)/ip/ucode_rom/sim/ucode_rom.v
ROM_FILES := $(B)/pla.mem $(B)/xlat.mem $(B)/group.mem $(B)/ucode_rom.mif
# xelab optimization level. Run "make clean" after changing it, the snapshots do not
# depend on it. Vivado 2022.2 xelab crashes at --O1 and above (EXCEPTION_ACCESS_VIOLATION,
# exit code 0) on some constructs, which the RTL avoids: a cast of a vector to a local enum
# variable, a field of a variable-indexed array of structs, and a variable-index bit select
# inside a concatenation.
OPT ?= --O2
XELAB_FLAGS := tb_cpu8088 -L blk_mem_gen_v8_4_5 --timescale 1ns/1ps -dll --nolog $(OPT)

ZLIB := adler32 compress crc32 deflate gzclose gzlib gzread gzwrite infback inffast inflate inftrees trees uncompr zutil
ZLIB_OBJ := $(addprefix $(B)/obj/,$(addsuffix .o,$(ZLIB)))

.PHONY: all run irq clean

all: $(B)/cpu_fast.stamp $(B)/cpu_debug.stamp $(ROM_FILES) $(B)/run_moo$(EXE)

run: all
	cd $(B) && $(RUN_ENV) $(RUN_DIR)run_moo$(EXE) --suite $(R)/test/suite/v2_binary $(ARGS)

irq: all
	cd $(B) && $(RUN_ENV) $(RUN_DIR)run_moo$(EXE) $(ARGS) $(R)/test/cpu/irq/irq.MOO.gz

clean:
	$(call RMDIR,$(B))

$(B) $(B)/obj:
	$(call MKDIR,$@)

# HDL: compile, then one fast snapshot and one with debug visibility for waveforms.
# xelab exits with 0 even when it crashes, so each snapshot library is checked.
$(B)/xvlog.stamp: $(SV) $(IP_SIM) | $(B)
	cd $(B) && $(TOOL) xvlog --nolog $(R)/ip/ucode_rom/sim/ucode_rom.v
	cd $(B) && $(TOOL) xvlog --nolog -sv -d CPU_TESTPORT $(addprefix ../,$(SV))
	$(call TOUCH,$@)

$(B)/cpu_fast.stamp: $(B)/xvlog.stamp
	cd $(B) && $(TOOL) xelab $(XELAB_FLAGS) -s cpu_fast -debug off
	$(call EXISTS,$(B)/xsim.dir/cpu_fast/xsimk.$(LIB))
	$(call TOUCH,$@)

$(B)/cpu_debug.stamp: $(B)/xvlog.stamp
	cd $(B) && $(TOOL) xelab $(XELAB_FLAGS) -s cpu_debug -debug typical
	$(call EXISTS,$(B)/xsim.dir/cpu_debug/xsimk.$(LIB))
	$(call TOUCH,$@)

# $readmemh and the ROM model read their files from the run directory
$(B)/%.mem: $(ROOT)/rtl/cpu/roms/%.mem | $(B)
	$(call COPY,$<,$@)

$(B)/ucode_rom.mif: $(ROOT)/ip/ucode_rom/ucode_rom.mif | $(B)
	$(call COPY,$<,$@)

# Driver: zlib is compiled once
$(B)/obj/%.o: $(ROOT)/test/zlib/%.c | $(B)/obj
	$(CC_ENV) gcc -O2 $(ZLIB_DEFS) -c $< -o $@

$(B)/run_moo$(EXE): run_moo.cpp xsi_loader.h mooreader.h $(ZLIB_OBJ)
	$(CC_ENV) g++ -std=c++14 -O2 -DMOO_USE_ZLIB -I"$(XILINX_VIVADO)/data/xsim/include" -I$(ROOT)/test/zlib \
	    run_moo.cpp $(ZLIB_OBJ) $(LDLIBS) -o $@
