#!/bin/sh
# Board side (root@mister): run the 11 test ELFs with a given ppc binary from
# /media/fat/macg3 (cfgs/ELFs in test/, binary e.g. j1/ppc-jit), one log per
# ELF in <logdir>. Never /tmp. Load the NeXT core, not the Menu core.
# Usage: sh run_jit_board.sh <ppc-binary> <logdir> [timeout]
#   e.g. sh /media/fat/macg3/j1/run_jit.sh j1/ppc-jit j1/run3 30
cd /media/fat/macg3
PPC="$1"; LOG="$2"; T="${3:-60}"
mkdir -p "$LOG"
p=0; f=0
for n in loop alu mem dsi branch_loop fpu_exc fpu_arith altivec crlogical defflags mid_block; do
	timeout "$T" taskset -c 0 "$PPC" --headless test/test_$n.cfg > "$LOG/$n.log" 2>&1
	rc=$?
	if [ $rc -eq 0 ]; then r=PASS; p=$((p+1)); elif [ $rc -eq 124 ]; then r="TIMEOUT"; f=$((f+1)); else r="FAIL rc=$rc"; f=$((f+1)); fi
	printf "%-14s %s\n" "$n" "$r"
done
echo "== $p passed, $f failed"
