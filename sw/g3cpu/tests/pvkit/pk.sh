#!/bin/sh
# PVR kit install + smoke on one board. usage: sh pk.sh OS...  (e.g. "922" on MiSTer1, "osx 86" on MiSTer2)
# Logs: pvkit/install.out, pvkit/smoke_<OS>.out + .progress. Waits until no JIT chain runs.
H=/media/fat/macg3/pvkit; L=/media/fat/macg3/board.lock; cd $H
busy() { ps -o args | grep -E "ab\.sh|wq\.sh|step\.sh|ls\.sh|chain\.log|tb1\.sh" | grep -qv grep; }
while busy; do sleep 15; done
flock $L sh $H/pvkit_install.sh > install.out 2>&1 || { echo "install failed" >> install.out; exit 1; }
for os in "$@"; do
  while busy; do sleep 15; done
  (cd /media/fat/macg3/main && OS=$os SECS=300 flock $L sh run_main.sh) > smoke_$os.out 2>&1
  cp /media/fat/macg3/main/progress.txt smoke_$os.progress 2>/dev/null
done
echo "$(date +%T) all done" >> install.out
