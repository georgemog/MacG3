#!/bin/sh
# ATAPI kit install + kit smoke on one board. usage: sh ak.sh OS...   (e.g. "922" on MiSTer1, "86 cd86 osx osxcd" on MiSTer2)
# cd86 = OS=86 CD=$CDISO BOOT=cd (9.2.2 CD on SCSI ID 3); osxcd = OS=osx BOOT=cd CDBUS=ide1 CD=$PUMA (OS X installer from
# the ATAPI CD; HDMI screenshot at 140 s; the installer ignores the power key, run_main stops the core at SECS).
# Waits until no JIT chain runs. Logs: atkit/install.out, atkit/smoke_<OS>.out + smoke_<OS>.progress.
H=/media/fat/macg3/atkit; L=/media/fat/macg3/board.lock; cd $H
CDISO=${CDISO:-/media/usb0/games/MacG3/Mac-OS-9.2.2.iso}; PUMA=${PUMA:-/media/usb0/games/MacG3/puma101.iso}
busy() { ps -o args | grep -E "ab\.sh|wq\.sh|step\.sh|ls\.sh|chain\.log" | grep -qv grep; }
while busy; do sleep 15; done
flock $L sh $H/atkit_install.sh > install.out 2>&1 || { echo "install failed" >> install.out; exit 1; }
for os in "$@"; do
  while busy; do sleep 15; done
  case $os in
    cd86)  (cd /media/fat/macg3/main && OS=86 CD=$CDISO BOOT=cd SECS=240 flock $L sh run_main.sh) > smoke_$os.out 2>&1 ;;
    osxcd) ( sleep 150; echo screenshot > /dev/MiSTer_cmd ) &
           (cd /media/fat/macg3/main && OS=osx BOOT=cd CDBUS=ide1 CD=$PUMA SECS=200 flock $L sh run_main.sh) > smoke_$os.out 2>&1 ;;
    *)     (cd /media/fat/macg3/main && OS=$os SECS=240 flock $L sh run_main.sh) > smoke_$os.out 2>&1 ;;
  esac
  cp /media/fat/macg3/main/progress.txt smoke_$os.progress 2>/dev/null
done
echo "$(date +%T) all done" >> install.out
