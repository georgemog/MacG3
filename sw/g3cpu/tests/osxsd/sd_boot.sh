#!/bin/sh
# OS X Shut Down panic hunt: one OS X 10.1 boot on a test copy of MacOSPuma2.img (MiSTer1, job dir
# /media/fat/macg3/sd). Verbose (-v) so the kernel console shows; SHUTDOWN=0 so the script never presses the
# power key itself: the Shut Down comes from the Apple menu (osx_menu.py on the Mac). Ends on Cuda POWER_DOWN,
# Restart (MAXBOOTS=1) or SECS.
# usage: sh sd_boot.sh TAG [extra env for run_main.sh ...]
TAG=${1:-r1}; shift
J=/media/fat/macg3/sd
cd /media/fat/macg3/main
env OS=osx MGL=macg3_sd_osx.mgl IMGOVR=/media/usb0/games/MacG3/sd/MacOSPuma2_sd.img SECS=${SECS:-2400} \
  MAXBOOTS=1 SHUTDOWN=0 BARGS=${BARGS--v} "$@" \
  flock /media/fat/macg3/board.lock sh run_main.sh > $J/$TAG.out 2>&1
cp progress.txt $J/$TAG.progress
ls run.*.log > /dev/null 2>&1 && cp run.1.log $J/$TAG.run.log
