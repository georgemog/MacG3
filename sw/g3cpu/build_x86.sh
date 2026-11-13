#!/usr/bin/env bash
# build_x86.sh -- build g3cpu with the Verilator backend on macOS (x86_64 or arm64)
#
# Usage:
#   ./build_x86.sh [SIM_DIR] [ROM_PATH]
#
#   SIM_DIR   path to the sim/ directory containing the already-built
#             sim/obj_dir/ from "make" in that directory.
#             Default: ../../sim  (relative to this script)
#
#   ROM_PATH  path to the Beige G3 ROM image (not committed; never hardcode).
#             If supplied the build embeds the path as the default rom_file.
#             Default: (empty; must be set at runtime via bus_rom_file= config key)
#
# Prerequisites:
#   1. Verilator 5.x (brew install verilator)
#   2. sim/ built:  cd sim && make
#   3. PearPC patches applied:
#        cd pearpc && git am ../patches/phase0/*.patch
#                   git am ../patches/phase1/*.patch
#                   git am ../patches/phase2/*.patch
#        autoreconf -fi && ./configure CC=clang CXX=clang++ \
#          --enable-macg3-rom --disable-jit --disable-gui
#
# This script then compiles the patched PearPC interpreter against the
# Verilated model library so "verilator" is a valid --bus_backend choice.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SIM_DIR="${1:-$SCRIPT_DIR/../../sim}"
ROM_PATH="${2:-}"

SIM_DIR="$(cd "$SIM_DIR" && pwd)"
PEARPC_DIR="$SCRIPT_DIR/pearpc"
OBJ_DIR="$SIM_DIR/obj_dir"

VERILATOR_ROOT="$(verilator --getenv VERILATOR_ROOT)"

if [[ ! -f "$OBJ_DIR/libVmacg3_top.a" ]]; then
    echo "ERROR: $OBJ_DIR/libVmacg3_top.a not found." >&2
    echo "       Run:  cd '$SIM_DIR' && make" >&2
    exit 1
fi

if [[ ! -f "$PEARPC_DIR/configure" ]]; then
    echo "ERROR: $PEARPC_DIR/configure not found." >&2
    echo "       Apply patches and run autoreconf -fi first." >&2
    exit 1
fi

echo "=== Building g3cpu with verilator backend ==="
echo "  SIM_DIR      = $SIM_DIR"
echo "  PEARPC_DIR   = $PEARPC_DIR"
echo "  VERILATOR_ROOT = $VERILATOR_ROOT"

# Extra CPPFLAGS so bus_verilator.cc can find sim_top.h and Vmacg3_top.h
VCPPFLAGS="-I$SIM_DIR -I$OBJ_DIR -I$VERILATOR_ROOT/include"

# Extra LDFLAGS / LIBS to link the Verilated model
VLDADD="$OBJ_DIR/libVmacg3_top.a $OBJ_DIR/libverilated.a"

cd "$PEARPC_DIR"

# Configure only if Makefile doesn't exist or configure.ac is newer
if [[ ! -f Makefile ]] || [[ configure -nt Makefile ]]; then
    echo "--- running configure ---"
    ./configure \
        CC=clang CXX=clang++ \
        --enable-macg3-rom \
        --disable-jit \
        --disable-gui \
        CPPFLAGS="$VCPPFLAGS" \
        LDFLAGS="-L$OBJ_DIR" \
        LIBS="$VLDADD" \
        ${ROM_PATH:+CPPFLAGS="$VCPPFLAGS -DDEFAULT_ROM_FILE='\"$ROM_PATH\"'"}
fi

echo "--- building ---"
make -j"$(sysctl -n hw.logicalcpu)" ppc

echo ""
echo "=== Build done: $PEARPC_DIR/ppc ==="
echo ""
echo "Run the sim:"
echo "  $PEARPC_DIR/ppc --bus_backend=verilator \\"
echo "    --bus_rom_file=/path/to/beige.rom \\"
echo "    --bus_trace=200 \\"
echo "    --ram_size=\$((128 * 1024 * 1024))"
echo ""
echo "To use auto-boot?=false, also pass:"
echo "  --bus_nvram_file=/path/to/nvram_ab_false.bin"
