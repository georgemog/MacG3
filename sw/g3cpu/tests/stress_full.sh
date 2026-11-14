#!/bin/sh
# T6.2: 200x start -> run test_bench ~0.5 s -> STOP, full PearPC firmware, LE/BE8 alternating
cd /media/fat/macg3/p1b
N=${1:-200}; ok=0; i=0
dmesg | wc -l > stress_full.dmesg0
echo "start $(date)" > stress_full.log
while [ $i -lt $N ]; do
  o=le; [ $((i % 2)) = 1 ] && o=be8
  ./g3core run $o/g3cpu_fw_testelf.bin --flavour testelf --image img/test_bench.g3gi --quiet >/dev/null 2>&1
  usleep 500000
  st=$(./g3core status | sed -n 1p)
  s=$(./g3core stop 2>&1)
  case "$st$s" in *"state RUNNING"*"stopped: state STOPPED,"*) ok=$((ok+1));; *) echo "cycle $i $o: $st / $s" >> stress_full.log;; esac
  case "$s" in *forced*) echo "cycle $i forced" >> stress_full.log;; esac
  i=$((i+1))
done
echo "end $(date): $ok/$N clean" >> stress_full.log
dmesg | tail -n +$(cat stress_full.dmesg0) | grep -v "g3core: core #1 started" >> stress_full.log
