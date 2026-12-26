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
    $(RTL_DIR)/swim3.v \
    $(RTL_DIR)/bmac.v \
    $(RTL_DIR)/cuda_via.v \
    $(RTL_DIR)/mesh.v \
    $(RTL_DIR)/scsi_disk.v \
    $(RTL_DIR)/ata.v \
    $(RTL_DIR)/atapi_cd.v \
    $(RTL_DIR)/nvram.v

# C++ sources compiled into the Verilated executable
# (sim_top.cpp plus a minimal main that exercises the model)
CPP_SRCS := sim_top.cpp

# ATI Rage Pro RTL (rtl/ragepro*.v) as its own Verilated model (prefix
# Vragepro). Its objects go into libsimtop.a, so the g3cpu link line does not
# change; sim_top.cpp picks model or RTL at run time (MACG3_RAGEPRO_IMPL).
RP_DIR   := $(VOBJ_DIR)/rp
RP_VRAM  ?= 2097152
RP_BURST ?= 32
RP_PIXDYN ?= 1
RP_CAPDEEP ?= 43691
RP_SRCS  := $(RTL_DIR)/ragepro_sys.v $(RTL_DIR)/ragepro.v $(RTL_DIR)/ragepro_2d.v $(RTL_DIR)/ragepro_crtc.v \
            $(RTL_DIR)/ragepro_ram.v $(RTL_DIR)/ragepro_vram.v
RP_VFLAGS := --cc --Mdir $(RP_DIR) --prefix Vragepro --top-module ragepro_sys -I$(RTL_DIR) \
             -GVRAM_SIZE=$(RP_VRAM) -GSCAN_BURST=$(RP_BURST) -GPIX_DYN=$(RP_PIXDYN) -GPIX_CAP_DEEP=$(RP_CAPDEEP) -GVRAM_BASE=0 -O3 -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND -Wno-INITIALDLY

.PHONY: all verilate clean sim tb tb_ragepro tb_blk tb_ps2adb tb_pcix tb_swim3

all: $(VOBJ_DIR)/libVmacg3_top.a $(VOBJ_DIR)/libsimtop.a $(VOBJ_DIR)/tb_ragepro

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
$(RP_DIR)/Vragepro.h: $(RP_SRCS)
	$(VERILATOR) $(RP_VFLAGS) $(RP_SRCS)

$(RP_DIR)/Vragepro__ALL.a: $(RP_DIR)/Vragepro.h
	$(MAKE) -C $(RP_DIR) -f Vragepro.mk Vragepro__ALL.a

$(VOBJ_DIR)/sim_top.o: sim_top.cpp sim_top.h ragepro/ragepro_bus.h $(VOBJ_DIR)/libVmacg3_top.a
	$(CXX) -std=c++14 -O2 -Wall -I. -I$(VOBJ_DIR) -isystem $(VERILATOR_ROOT)/include \
		-isystem $(VERILATOR_ROOT)/include/vltstd -c -o $@ sim_top.cpp

# ATI Rage Pro C++ model (the PCI target behind macg3_top's pci_* port)
RAGEPRO_SRCS := ragepro/ragepro.cc ragepro/ragepro_2d.cc ragepro/ragepro_3d.cc ragepro/ragepro_fb.cc ragepro/ragepro_bus.cc \
                ragepro/ragepro_rtl.cc
RAGEPRO_OBJS := $(patsubst ragepro/%.cc,$(VOBJ_DIR)/rp_%.o,$(RAGEPRO_SRCS))
$(VOBJ_DIR)/rp_%.o: ragepro/%.cc ragepro/ragepro.h ragepro/ragepro_bus.h ragepro/ragepro_rtl.h \
                    $(VOBJ_DIR)/Vmacg3_top.h $(RP_DIR)/Vragepro.h
	$(CXX) -std=c++14 -O2 -Wall -DRAGEPRO_RTL_VRAM=$(RP_VRAM) -I$(RP_DIR) -isystem $(VERILATOR_ROOT)/include \
		-isystem $(VERILATOR_ROOT)/include/vltstd -c -o $@ $<

$(VOBJ_DIR)/libsimtop.a: $(VOBJ_DIR)/sim_top.o $(RAGEPRO_OBJS) $(RP_DIR)/Vragepro__ALL.a
	rm -rf $(RP_DIR)/x && mkdir -p $(RP_DIR)/x && cd $(RP_DIR)/x && ar x ../Vragepro__ALL.a
	rm -f $@ && ar rcs $@ $(VOBJ_DIR)/sim_top.o $(RAGEPRO_OBJS) $(RP_DIR)/x/*.o

# Rage Pro lock-step bench: RTL vs model on synthetic ops and recorded traces
$(VOBJ_DIR)/tb_ragepro: tb/tb_ragepro.cpp $(VOBJ_DIR)/libsimtop.a $(VOBJ_DIR)/libVmacg3_top.a
	$(CXX) -std=c++14 -O2 -Wall -I. -I$(RP_DIR) -isystem $(VERILATOR_ROOT)/include \
		-isystem $(VERILATOR_ROOT)/include/vltstd -o $@ tb/tb_ragepro.cpp \
		$(VOBJ_DIR)/libsimtop.a $(VOBJ_DIR)/libverilated.a

tb_ragepro: $(VOBJ_DIR)/tb_ragepro
	cd $(VOBJ_DIR) && ./tb_ragepro -q -l 24 -b 25 synth 1 3000 && ./tb_ragepro -q -l 5 -b 10 synth 2 3000

# P2-1 block checks on the Verilated top (no g3cpu needed)
$(VOBJ_DIR)/tb_blocks: tb/tb_blocks.cpp $(VOBJ_DIR)/libsimtop.a $(VOBJ_DIR)/libVmacg3_top.a
	$(CXX) -std=c++14 -O2 -Wall -I. -o $@ tb/tb_blocks.cpp \
		$(VOBJ_DIR)/libsimtop.a $(VOBJ_DIR)/libVmacg3_top.a $(VOBJ_DIR)/libverilated.a

tb: $(VOBJ_DIR)/tb_blocks
	TB_PRAM_FILE=$(VOBJ_DIR)/tb_pram.bin TB_DISK_FILE=$(VOBJ_DIR)/tb_disk.img $(VOBJ_DIR)/tb_blocks

# block-device hosts: LW server (fpga/rtl/macg3_blk.v behind macg3_seam.v) + hps_io adapter (macg3_hpsdisk.v)
FPGA_DIR := ../fpga/rtl
BLK_DIR  := $(VOBJ_DIR)/blk
$(BLK_DIR)/Vtb_blk_top: tb/tb_blk.cpp tb/tb_blk_top.v tb/tb_acp_mem.v $(FPGA_DIR)/macg3_acp.v $(FPGA_DIR)/macg3_seam.v $(FPGA_DIR)/macg3_blk.v $(FPGA_DIR)/macg3_hpsdisk.v
	@mkdir -p $(BLK_DIR)
	$(VERILATOR) --cc --exe --build --Mdir $(BLK_DIR) --top-module tb_blk_top -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND \
		-o Vtb_blk_top tb/tb_blk_top.v tb/tb_acp_mem.v $(FPGA_DIR)/macg3_acp.v $(FPGA_DIR)/macg3_seam.v $(FPGA_DIR)/macg3_blk.v $(FPGA_DIR)/macg3_hpsdisk.v $(CURDIR)/tb/tb_blk.cpp

tb_blk: $(BLK_DIR)/Vtb_blk_top
	$(BLK_DIR)/Vtb_blk_top

# ADB input of the board core: hps_io PS/2 translator (fpga/rtl/macg3_ps2adb.v) merged with seam ADB writes
PS2_DIR := $(VOBJ_DIR)/ps2adb
$(PS2_DIR)/Vtb_ps2adb_top: tb/tb_ps2adb.cpp tb/tb_ps2adb_top.v $(FPGA_DIR)/macg3_seam.v $(FPGA_DIR)/macg3_ps2adb.v
	@mkdir -p $(PS2_DIR)
	$(VERILATOR) --cc --exe --build --Mdir $(PS2_DIR) --top-module tb_ps2adb_top -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND \
		-o Vtb_ps2adb_top tb/tb_ps2adb_top.v $(FPGA_DIR)/macg3_seam.v $(FPGA_DIR)/macg3_ps2adb.v $(CURDIR)/tb/tb_ps2adb.cpp

tb_ps2adb: $(PS2_DIR)/Vtb_ps2adb_top
	$(PS2_DIR)/Vtb_ps2adb_top

# macg3_top PCI path when the master abandons an access (H2F timeout on the board)
PCIX_DIR := $(VOBJ_DIR)/pcix
$(PCIX_DIR)/Vtb_pcix: tb/tb_pcix.v $(RTL_SRCS)
	@mkdir -p $(PCIX_DIR)
	$(VERILATOR) --binary --timing --Mdir $(PCIX_DIR) --top-module tb_pcix -I$(RTL_DIR) -Wno-fatal -Wno-lint -Wno-style \
		-o Vtb_pcix tb/tb_pcix.v $(RTL_SRCS)

tb_pcix: $(PCIX_DIR)/Vtb_pcix
	$(PCIX_DIR)/Vtb_pcix

# SWIM3 floppy controller alone (rtl/swim3.v): host image, DBDMA stand-in, Linux-driver register flows
SW3_DIR := $(VOBJ_DIR)/swim3
$(SW3_DIR)/Vswim3: tb/tb_swim3.cpp $(RTL_DIR)/swim3.v
	@mkdir -p $(SW3_DIR)
	$(VERILATOR) --cc --exe --build -O3 --Mdir $(SW3_DIR) --top-module swim3 -GSWAP_US=200 -I$(RTL_DIR) -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND \
		-o Vswim3 $(RTL_DIR)/swim3.v $(CURDIR)/tb/tb_swim3.cpp

tb_swim3: $(SW3_DIR)/Vswim3
	$(SW3_DIR)/Vswim3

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
