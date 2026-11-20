#!/usr/bin/env bash
# build_x86.sh -- build g3cpu (rom flavour) with the Verilator backend on the
# host (macOS arm64/x86_64 or Linux x86_64). Phase 2 co-sim.
#
# Usage:
#   sw/g3cpu/build_x86.sh [BUILD_DIR]
#
#   BUILD_DIR  where the patched tree is built (default: sw/g3cpu/build-x86).
#              The binary ends up at BUILD_DIR/ppc.
#
#   PEARPC=<dir>  pristine PearPC 2e27a1f source (default: sw/g3cpu/pearpc;
#                 in a worktree the submodule is empty, so pass a copy made
#                 with  git -C <main>/sw/g3cpu/pearpc archive 2e27a1f | tar -x -C <dir>)
#   SIM=<dir>     the sim/ directory (default: ../../sim from this script);
#                 built here with "make" if needed.
#
# Applies patches phase0 -> phase1 -> phase1b -> phase2 -> phase5 (jit/ is not applied:
# this is a --enable-cpu=generic build), configures with
#   --enable-cpu=generic --enable-ui=none --enable-macg3=rom
# and CPPFLAGS=-DMACG3_VERILATOR, which turns bus_verilator.cc from a stub
# into the real backend and makes the CPU core call gBus->poll_irq() every
# 64 instructions. Links sim/obj_dir/libsimtop.a + libVmacg3_top.a +
# libverilated.a.
#
# Run (ROM is user-supplied, never committed):
#   cp sw/g3cpu/tools/nvram_ab_false.bin /scratch/nvram.bin   # written back at exit
#   BUILD_DIR/ppc --bus-backend=verilator --rom-file=/path/to/rom \
#       --bus-nvram-file=/scratch/nvram.bin --bus-trace=40000
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/build-x86}"
PEARPC="${PEARPC:-$HERE/pearpc}"
SIM="$(cd "${SIM:-$HERE/../../sim}" && pwd)"
OBJ="$SIM/obj_dir"

if [[ ! -f "$PEARPC/configure.ac" ]]; then
	echo "ERROR: no PearPC source at $PEARPC (set PEARPC=<dir>)" >&2
	exit 1
fi

make -C "$SIM"
VROOT="$(verilator --getenv VERILATOR_ROOT)"

mkdir -p "$OUT"
rm -rf "$OUT/src"
cp -a "$PEARPC" "$OUT/src"
rm -rf "$OUT/src/.git"
cd "$OUT/src"
for p in "$HERE"/patches/phase0/*.patch "$HERE"/patches/phase1/*.patch \
	 "$HERE"/patches/phase1b/*.patch "$HERE"/patches/phase2/*.patch "$HERE"/patches/phase5/*.patch; do
	[ -e "$p" ] || continue
	echo "applying $(basename "$p")"
	patch -p1 -s --no-backup-if-mismatch < "$p"
done

./autogen.sh >/dev/null 2>&1 || autoreconf -fi >/dev/null 2>&1
NCPU="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
./configure -q --enable-cpu=generic --enable-ui=none --enable-macg3=rom \
	--enable-release --disable-debug \
	CPPFLAGS="-DMACG3_VERILATOR -DMACG3_RAGEPRO -I$SIM -I$OBJ -isystem $VROOT/include -isystem $VROOT/include/vltstd" \
	LIBS="$OBJ/libsimtop.a $OBJ/libVmacg3_top.a $OBJ/libverilated.a"
make -s -j"$NCPU" >build.log 2>&1 || { tail -40 build.log; exit 1; }
cp src/ppc "$OUT/ppc"
echo "=== built $OUT/ppc (bus backend 'verilator' live) ==="
