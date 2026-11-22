#!/bin/sh
# Board side (root@mister, NeXT core loaded, never the Menu core; files under
# /media/fat/macg3, never /tmp): J1-D-style differential run of the ELFs made
# by gen_jit_diff_elf.py.
#
# For each <dir>/jd_*.cfg and jm_*.cfg (loads/stores): run the generic interpreter, the JIT and the JIT
# lock-step build; PASS when all three exit 0, the lock-step run reports
# "0 mismatches", the REGS lines (every GPR, CR, XER, LR, CTR at the end) of
# the JIT equal the interpreter's and the instruction counts are equal.
# <dir>/jl_*.cfg (made with --div: divw/divwu) run the same three-way check
# since phase2/0026 + jit/0129 (both cores define divide by zero the same
# way). JL_LOCKSTEP_ONLY=1 runs them on the JIT and the lock-step build only,
# for binaries from before those patches (the generic core single-stepped).
#
# Usage: sh run_jit_diff.sh <ppc-generic> <ppc-jit> <ppc-jit-lockstep> <dir> [timeout]
#   e.g. cd /media/fat/macg3 && sh ls/run_jit_diff.sh ls/ppc-gen ls/ppc-jit ls/ppc-ls ls/diff 600
cd /media/fat/macg3
GEN="$1"; JIT="$2"; LS="$3"; DIR="$4"; T="${5:-600}"
p=0; f=0
for cfg in "$DIR"/jd_*.cfg "$DIR"/jm_*.cfg "$DIR"/jl_*.cfg; do
	[ -e "$cfg" ] || continue
	n=$(basename "$cfg" .cfg)
	if [ "${n#jl_}" != "$n" ] && [ "${JL_LOCKSTEP_ONLY:-0}" = 1 ]; then
		timeout "$T" taskset -c 0 "$JIT" --headless "$cfg" > "$DIR/$n.jit.log" 2>&1; rj=$?
		timeout "$T" taskset -c 0 "$LS" --headless "$cfg" > "$DIR/$n.ls.log" 2>&1; rl=$?
		why=""
		[ $rj -eq 0 ] || why="$why jit-rc=$rj"
		[ $rl -eq 0 ] || why="$why lockstep-rc=$rl"
		grep -aq ' 0 mismatches' "$DIR/$n.ls.log" || why="$why lockstep-mismatch"
		ij=$(grep -a 'guest instructions' "$DIR/$n.jit.log" | awk '{print $2}')
		if [ -z "$why" ]; then p=$((p+1)); echo "$n PASS (lock-step only, $ij instructions)"; else f=$((f+1)); echo "$n FAIL:$why"; fi
		continue
	fi
	timeout "$T" taskset -c 0 "$GEN" --headless "$cfg" > "$DIR/$n.gen.log" 2>&1; rg=$?
	timeout "$T" taskset -c 0 "$JIT" --headless "$cfg" > "$DIR/$n.jit.log" 2>&1; rj=$?
	timeout "$T" taskset -c 0 "$LS" --headless "$cfg" > "$DIR/$n.ls.log" 2>&1; rl=$?
	grep -a '^REGS ' "$DIR/$n.gen.log" > "$DIR/$n.gen.regs"
	grep -a '^REGS ' "$DIR/$n.jit.log" > "$DIR/$n.jit.regs"
	why=""
	[ $rg -eq 0 ] || why="$why gen-rc=$rg"
	[ $rj -eq 0 ] || why="$why jit-rc=$rj"
	[ $rl -eq 0 ] || why="$why lockstep-rc=$rl"
	[ "$(wc -l < "$DIR/$n.gen.regs")" -ge 30 ] || why="$why no-REGS"   # 31 with --mem2 (checksum)
	cmp -s "$DIR/$n.gen.regs" "$DIR/$n.jit.regs" || why="$why REGS-differ"
	grep -aq ' 0 mismatches' "$DIR/$n.ls.log" || why="$why lockstep-mismatch"
	ig=$(grep -a 'guest instructions' "$DIR/$n.gen.log" | awk '{print $2}')
	ij=$(grep -a 'guest instructions' "$DIR/$n.jit.log" | awk '{print $2}')
	[ "$ig" = "$ij" ] || why="$why count gen=$ig jit=$ij"
	if [ -z "$why" ]; then p=$((p+1)); echo "$n PASS ($ig instructions)"; else f=$((f+1)); echo "$n FAIL:$why"; fi
done
echo "== $p passed, $f failed"
