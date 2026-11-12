# sim/Makefile -- build the Verilated MacG3 model and the g3cpu sim binary
#
# Prerequisites:
#   verilator (5.x) in PATH  -- macOS: brew install verilator
#   g3cpu patches applied to sw/g3cpu/pearpc (via build_armhf.sh or manually)
#   For ARM cross-build (Linux board): skip this Makefile; the ARM binary
#   uses the null/pearpc_legacy backend.  This Makefile is for the x86/macOS sim.
#
# Usage:
#   make           -- build everything (verilator + g3cpu with verilator backend)
#   make verilate  -- re-generate obj_dir from RTL
#   make clean     -- remove obj_dir and g3cpu-sim binary
#   make sim       -- run the sim (requires beige.rom next to g3cpu-sim)
#
# Configuration:
#   ROMFILE   path to the Beige G3 ROM image (default: ../beige.rom)
#   NVRAMFILE path to an NVRAM image (optional, enables auto-boot?=false)

RTL_DIR  := ../rtl
VOBJ_DIR := obj_dir
SIM_BIN  := g3cpu-sim

VERILATOR ?= verilator
VERILATOR_FLAGS := --cc --exe --build --Mdir $(VOBJ_DIR) \
                   -I$(RTL_DIR) \
                   --top-module macg3_top \
                   -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND \
                   -Wno-INITIALDLY \
                   -CFLAGS "-I$(CURDIR) -I$(VOBJ_DIR)" \
                   -CFLAGS "-std=c++14" \
                   --clk clk

# RTL sources (order matters for Verilog `include resolution)
RTL_SRCS := \
    $(RTL_DIR)/macg3_top.v \
    $(RTL_DIR)/grackle.v \
    $(RTL_DIR)/heathrow_top.v \
    $(RTL_DIR)/heathrow_pic.v \
    $(RTL_DIR)/dbdma.v \
    $(RTL_DIR)/escc.v \
    $(RTL_DIR)/awacs.v \
    $(RTL_DIR)/swim3_stub.v \
    $(RTL_DIR)/cuda_via.v \
    $(RTL_DIR)/mesh_stub.v \
    $(RTL_DIR)/nvram.v \
    $(RTL_DIR)/ragepro_stub.v

# C++ sources compiled into the Verilated executable
# (sim_top.cpp plus a minimal main that exercises the model)
CPP_SRCS := sim_top.cpp

.PHONY: all verilate clean sim

all: verilate

verilate: $(VOBJ_DIR)/Vmacg3_top.h

$(VOBJ_DIR)/Vmacg3_top.h: $(RTL_SRCS) sim_top.cpp
	$(VERILATOR) $(VERILATOR_FLAGS) \
	    $(RTL_SRCS) \
	    $(CPP_SRCS) \
	    -o $(CURDIR)/$(SIM_BIN)
	@echo "Verilated model built in $(VOBJ_DIR)/"
	@echo "Headers: $(VOBJ_DIR)/Vmacg3_top.h"

clean:
	rm -rf $(VOBJ_DIR) $(SIM_BIN)

# --------------------------------------------------------------------
# g3cpu with verilator backend
# Build the PearPC interpreter linked against the Verilated model.
# This requires the g3cpu patches to be applied first (see
# sw/g3cpu/build_armhf.sh with HOST=native for a local x86/macOS build).
#
# Variables:
#   G3CPU_SRC  path to the patched g3cpu source tree
#   G3CPU_BIN  path to the built ppc-rom binary
# --------------------------------------------------------------------
G3CPU_SRC ?= ../sw/g3cpu/pearpc
G3CPU_OBJ := g3cpu_obj

# See sw/g3cpu/README.md for the patch apply and configure steps.
# This target is a reminder; the actual build is in build_x86.sh.
.PHONY: g3cpu_sim
g3cpu_sim: verilate
	@echo "To build g3cpu with the verilator backend:"
	@echo "  cd ../sw/g3cpu && ./build_x86.sh $(CURDIR) rom"
	@echo "Then run: ./ppc-rom --bus_backend=verilator ..."
