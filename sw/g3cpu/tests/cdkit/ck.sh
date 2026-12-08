#!/bin/sh
# CD boot kit install + kit smoke on one board. usage: sh ck.sh OS...   (e.g. "922" on MiSTer1, "86 osx cd86" on MiSTer2)
# "cd86" = OS=86 with CD=$CDISO BOOT=cd (9.2.2 CD boot through the kit). Waits until no JIT chain runs.
# Logs: cdkit/install.out, cdkit/smoke_<OS>.out + smoke_<OS>.progress.
H=/media/fat/macg3/cdkit; L=/media/fat/macg3/board.lock; cd $H
CDISO=${CDISO:-/media/usb0/games/MacG3/Mac-OS-9.2.2.iso}
busy() { ps -o args | grep -E "ab\.sh|wq\.sh|step\.sh|ls\.sh|chain\.log" | grep -qv grep; }
while busy; do sleep 15; done
flock $L sh $H/cdkit_install.sh > install.out 2>&1 || { echo "install failed" >> install.out; exit 1; }
for os in "$@"; do
  while busy; do sleep 15; done
  if [ "$os" = cd86 ]; then
    (cd /media/fat/macg3/main && OS=86 CD=$CDISO BOOT=cd SECS=240 flock $L sh run_main.sh) > smoke_$os.out 2>&1
  else
    (cd /media/fat/macg3/main && OS=$os SECS=240 flock $L sh run_main.sh) > smoke_$os.out 2>&1
  fi
  cp /media/fat/macg3/main/progress.txt smoke_$os.progress 2>/dev/null
done
echo "$(date +%T) all done" >> install.out
