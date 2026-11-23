#!/bin/bash
# Make the standard J1-D differential ELF set (gen_jit_diff_elf.py) with
# PearPC cfgs, for sw/g3cpu/tests/run_jit_diff.sh on the board.
#
# Usage: sw/g3cpu/tests/mk_jit_diff_set.sh <out-dir> <board-dir> [nseeds]
#   <board-dir> is where the files will live on the board, relative to
#   /media/fat/macg3 (the cfgs name the ELF by that path), e.g. ls/diff.
#   Copy <out-dir>/* there, then on the board:
#     cd /media/fat/macg3 && sh ls/run_jit_diff.sh <generic> <jit> <jit-lockstep> ls/diff
#
# Set:
#   jd_bcl    bc/bclr/bcctr x LK 0/1, taken and not taken, self-checking
#             (gen_bcl_elf.py, exit code = failed cases): phase2/0024 +
#             jit/0123, LR set by a not-taken bcl (both cores had the bug,
#             so the register diff alone could not see it)
#   jd_div    divw/divwu x OE x Rc, by zero and 0x80000000 / -1, rD/XER/CR
#             checked, self-checking (gen_div_elf.py): phase2/0026 + jit/0129
#   jd_smc    self-modifying code next to data (stw/sth/stb into translated
#             and never-translated words, a page-crossing stw), self-checking
#             (gen_smc_elf.py): jit/0120 + jit/0143
#   jd_srawi  srawi./cmpi/mfcr only: regression for the jit/0117 srawi. CR0
#             bug (SH >= 9 left CR0 = GT)
#   jd_mcrxr  mtxer/mcrxr/mfcr/mfxer with carry ops: regression for the
#             jit/0117 mcrxr bugs (reserved XER bit 3 copied into the CR
#             field; the interpreter's mcrxr set XER to 0x0fffffff)
#   jd_oe     XO ops with OE=1 (one in four) plus divwo/divwuo, XER/CR dumps:
#             jit/0118 (OE=1 forms through the JIT core's interpreter)
#   jd_<s>    random mixes of every native integer op, seeds 1..nseeds; one
#             XO op in four has OE=1 (jit/0118)
#   jm_<s>    with loads/stores (--mem: D, X, update forms, some misaligned):
#             jit/0122 soft-TLB fast and slow paths, 10 seeds
#   jm_3<s>   with the remaining memory ops (--mem2: lhau, X-form update,
#             byte-reversed, lmw/stmw, dcbz, FP loads/stores, a checksum of the
#             data and f0..f31): jit/0124-0125, 10 seeds
#   jl_<s>    with divw/divwu (lock-step oracle only: the generic core
#             single-steps on divide by zero), 4 seeds
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:?out dir}"; BDIR="${2:?board dir}"; N="${3:-30}"
mkdir -p "$OUT"
mk() {
	local n="$1"; shift
	python3 "$HERE/gen_jit_diff_elf.py" "$OUT/$n.elf" "$@"
	cfg "$n" "gen_jit_diff_elf.py $*"
}
cfg() {
	local n="$1"
	cat > "$OUT/$n.cfg" <<EOF
## MacG3 J1-D differential test $n ($2)
prom_bootmethod = "force"
prom_loadfile = "$BDIR/$n.elf"
prom_driver_graphic = "video.x"
pci_ide0_master_installed = 0
pci_ide0_slave_installed = 0
pci_3c90x_installed = 0
pci_rtl8139_installed = 0
pci_usb_installed = 0
pci_serial_installed = 0
nvram_file = "test/nvram_test"
EOF
}
python3 "$HERE/gen_bcl_elf.py" "$OUT/jd_bcl.elf" >/dev/null; cfg jd_bcl gen_bcl_elf.py
python3 "$HERE/gen_div_elf.py" "$OUT/jd_div.elf" >/dev/null; cfg jd_div gen_div_elf.py
python3 "$HERE/gen_smc_elf.py" "$OUT/jd_smc.elf" >/dev/null; cfg jd_smc gen_smc_elf.py
mk jd_srawi --seed 11 --ops 300 --iters 300 --only srawi,li32,cmpi,mfcr
mk jd_mcrxr --seed 12 --ops 300 --iters 300 --only mcrxr,mtxer,li32,addc,srawi,mfcr,mfxer
mk jd_oe --seed 13 --ops 400 --iters 300 --only add,addc,adde,subf,subfc,subfe,mullw,neg,addme,addze,subfme,subfze,divwo,divwuo,li32,mtxer,mfxer,mfcr,mcrxr
for s in $(seq 1 "$N"); do mk "jd_$s" --seed "$s" --ops 400 --iters 300; done
for s in $(seq 201 210); do mk "jm_$s" --seed "$s" --ops 400 --iters 300 --mem; done
for s in $(seq 301 310); do mk "jm_$s" --seed "$s" --ops 400 --iters 300 --mem2; done
for s in 101 102 103 104; do mk "jl_$s" --seed "$s" --ops 400 --iters 100 --div; done
echo "$(ls "$OUT"/*.elf | wc -l) ELFs in $OUT (board dir $BDIR)"
