#!/bin/sh
# Smoke after sdkit_install.sh: kit runs (fresh MGL load, SHUTDOWN=1 scripted Shut Down) for each OS given.
# usage: sh sdkit_smoke.sh 922 | 86 osx      (each run takes board.lock itself)
J=/media/fat/macg3/sdkit; cd /media/fat/macg3/main
for os in "$@"; do
  echo "$(date +%T) $os" >> $J/smoke.log
  OS=$os SECS=330 MAXBOOTS=1 flock /media/fat/macg3/board.lock sh run_main.sh > $J/smoke_$os.out 2>&1
  grep -E "FINDER|shutdown:|guest pc|AXI|derr 0x0000000[1-9]" $J/smoke_$os.out | sort -u >> $J/smoke.log
done
echo "$(date +%T) smoke done" >> $J/smoke.log
