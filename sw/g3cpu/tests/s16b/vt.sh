#!/bin/sh
# jit-speed12 jit/0247, jit/0248: differential test. sh vt.sh FW TAG [PAT] (takes board.lock per image)
# runs img/${PAT:-jv}_*.g3gi (jv: gen_vec_elf.py AltiVec, js: gen_jit_diff_elf.py --mem2 string ops) with testelf-flavour firmware FW, compares the REGS lines with ref/jv_*.log (generic interpreter)
cd /media/fat/macg3/s16b/vt || exit 1
FW=$1; T=$2; PAT=${3:-jv}; mkdir -p out_$T; p=0; f=0
for i in img/${PAT}_*.g3gi; do n=$(basename $i .g3gi)
  flock /media/fat/macg3/board.lock ../g3core run $FW --flavour testelf --image $i --wait --timeout 120 > out_$T/$n.log 2>&1
  grep -a '^REGS' out_$T/$n.log | tr -d '\r' > out_$T/$n.regs; grep -a '^REGS' ref/$n.log > out_$T/$n.ref
  if cmp -s out_$T/$n.regs out_$T/$n.ref && [ -s out_$T/$n.ref ]; then p=$((p+1)); else f=$((f+1)); echo "$n FAIL ($(wc -l < out_$T/$n.regs) lines)"; fi
done
echo "$(date +%T) vt $T $PAT $FW: $p passed, $f failed" | tee -a ../chain.log
