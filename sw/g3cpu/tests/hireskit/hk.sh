#!/bin/sh
# Hires kit install + kit smoke on one board. usage: sh hk.sh OS...   (e.g. "922" on MiSTer1, "86 osx" on MiSTer2)
# Waits until no other session chain (ab.sh / wq.sh / step.sh / ls.sh, or a shell waiting on chain.log) runs, so a JIT A/B chain never sees the core change.
# Logs: hireskit/install.out, hireskit/smoke_<OS>.out (run_main.sh output) + smoke_<OS>.progress (progress.txt copy).
H=/media/fat/macg3/hireskit; L=/media/fat/macg3/board.lock; cd $H
busy() { ps -o args | grep -E "ab\.sh|wq\.sh|step\.sh|ls\.sh|chain\.log" | grep -qv grep; }
while busy; do sleep 15; done
flock $L sh $H/hires_install.sh > install.out 2>&1 || { echo "install failed" >> install.out; exit 1; }
for os in "$@"; do
  while busy; do sleep 15; done
  (cd /media/fat/macg3/main && OS=$os SECS=240 flock $L sh run_main.sh) > smoke_$os.out 2>&1
  cp /media/fat/macg3/main/progress.txt smoke_$os.progress 2>/dev/null
done
echo "$(date +%T) all done" >> install.out
