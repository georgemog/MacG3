#!/bin/bash
# MacG3 Phase 1b T4.1: guest images for the bare-metal firmware.
#
# Usage: sw/g3cpu/tools/mk_guest_image.sh <ppc-testelf> <pearpc-tree> <out-dir> [test ...]
#
# Runs the Linux testelf build of PearPC on each test config until the
# first guest instruction, i.e. after the HLE PROM's mapped_load_elf() put
# the ELF at 0x100000/0x200000, built the 1:1 page table at 0x300000 and set
# SDR1/MSR/stack, and writes that state plus every non-zero RAM page
# (MACG3_SNAPSHOT_OUT, patch 0017). The firmware (and, for checking, the
# Linux build with MACG3_SNAPSHOT_IN) then starts from exactly that state.
# Default tests: the 11 of test/run_tests.sh plus test_bench.
set -euo pipefail
PPC="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
TREE="$(cd "$2" && pwd)"
OUT="$(mkdir -p "$3" && cd "$3" && pwd)"
shift 3
TESTS=("$@")
[ ${#TESTS[@]} -gt 0 ] || TESTS=(test_loop test_alu test_mem test_dsi test_branch_loop test_fpu_exc
	test_fpu_arith test_altivec test_crlogical test_defflags test_mid_block test_bench)
cd "$TREE"
for t in "${TESTS[@]}"; do
	MACG3_SNAPSHOT_OUT="$OUT/$t.g3gi" "$PPC" --headless "test/$t.cfg" 2>&1 | grep "guest image" || {
		echo "mk_guest_image: $t failed" >&2; exit 1; }
done
