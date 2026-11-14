#!/bin/sh
# Phase 1b T6.2 soak (run on the board in /media/fat/macg3/p1b; usage: ./soak.sh [runs]): alternate LE/BE8 test_bench, record each result
cd /media/fat/macg3/p1b
N=${1:-25}
echo "soak start $(date) N=$N" > soak.log
dmesg | wc -l > soak.dmesg0
i=0; ok=0
while [ $i -lt $N ]; do
  o=le; [ $((i % 2)) = 1 ] && o=be8
  r=$(./g3core run $o/g3cpu_fw_testelf.bin --flavour testelf --image img/test_bench.g3gi --wait --quiet --timeout 300 2>&1 | tr "\r" "\n" | grep -a "MacG3\] [0-9]")
  case "$r" in *"1036179152 guest instructions"*) ok=$((ok+1));; esac
  echo "$(date +%T) run $i $o: $r" >> soak.log
  i=$((i+1))
done
echo "soak end $(date): $ok/$N exact" >> soak.log
dmesg | tail -n +$(cat soak.dmesg0) | grep -v "g3core: core #1 started" >> soak.log
