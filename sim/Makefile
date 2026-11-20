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
VERILATOR_FLAGS := --cc --Mdir $(VOBJ_DIR) \
                   -I$(RTL_DIR) \
                   --top-module macg3_top \
                   -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND \
                   -Wno-INITIALDLY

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
    $(RTL_DIR)/mesh.v \
    $(RTL_DIR)/scsi_disk.v \
    $(RTL_DIR)/ata.v \
    $(RTL_DIR)/nvram.v

# C++ sources compiled into the Verilated executable
# (sim_top.cpp plus a minimal main that exercises the model)
CPP_SRCS := sim_top.cpp

.PHONY: all verilate clean sim tb

all: $(VOBJ_DIR)/libVmacg3_top.a $(VOBJ_DIR)/libsimtop.a

verilate: $(VOBJ_DIR)/Vmacg3_top.h

$(VOBJ_DIR)/Vmacg3_top.h: $(RTL_SRCS)
	$(VERILATOR) $(VERILATOR_FLAGS) $(RTL_SRCS)
	@echo "RTL translated to C++ in $(VOBJ_DIR)/"

$(VOBJ_DIR)/libVmacg3_top.a: $(VOBJ_DIR)/Vmacg3_top.h
	$(MAKE) -C $(VOBJ_DIR) -f Vmacg3_top.mk
	@echo "Verilated model built: $(VOBJ_DIR)/libVmacg3_top.a"
	@echo "Headers: $(VOBJ_DIR)/Vmacg3_top.h"

# sim_top.cpp (the C API bus_verilator.cc calls) as its own archive
VERILATOR_ROOT ?= $(shell $(VERILATOR) --getenv VERILATOR_ROOT)
$(VOBJ_DIR)/sim_top.o: sim_top.cpp sim_top.h ragepro/ragepro_bus.h $(VOBJ_DIR)/libVmacg3_top.a
	$(CXX) -std=c++14 -O2 -Wall -I. -I$(VOBJ_DIR) -isystem $(VERILATOR_ROOT)/include \
		-isystem $(VERILATOR_ROOT)/include/vltstd -c -o $@ sim_top.cpp

# ATI Rage Pro C++ model (the PCI target behind macg3_top's pci_* port)
RAGEPRO_SRCS := ragepro/ragepro.cc ragepro/ragepro_2d.cc ragepro/ragepro_fb.cc ragepro/ragepro_bus.cc
RAGEPRO_OBJS := $(patsubst ragepro/%.cc,$(VOBJ_DIR)/rp_%.o,$(RAGEPRO_SRCS))
$(VOBJ_DIR)/rp_%.o: ragepro/%.cc ragepro/ragepro.h ragepro/ragepro_bus.h $(VOBJ_DIR)/Vmacg3_top.h
	$(CXX) -std=c++14 -O2 -Wall -c -o $@ $<

$(VOBJ_DIR)/libsimtop.a: $(VOBJ_DIR)/sim_top.o $(RAGEPRO_OBJS)
	rm -f $@ && ar rcs $@ $^

# P2-1 block checks on the Verilated top (no g3cpu needed)
$(VOBJ_DIR)/tb_blocks: tb/tb_blocks.cpp $(VOBJ_DIR)/libsimtop.a $(VOBJ_DIR)/libVmacg3_top.a
	$(CXX) -std=c++14 -O2 -Wall -I. -o $@ tb/tb_blocks.cpp \
		$(VOBJ_DIR)/libsimtop.a $(VOBJ_DIR)/libVmacg3_top.a $(VOBJ_DIR)/libverilated.a

tb: $(VOBJ_DIR)/tb_blocks
	TB_PRAM_FILE=$(VOBJ_DIR)/tb_pram.bin TB_DISK_FILE=$(VOBJ_DIR)/tb_disk.img $(VOBJ_DIR)/tb_blocks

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
