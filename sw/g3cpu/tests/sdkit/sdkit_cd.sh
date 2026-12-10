#!/bin/sh
# CD boot smoke for the sdkit core (as atkit cd86 / osxcd)
J=/media/fat/macg3/sdkit; L=/media/fat/macg3/board.lock; cd /media/fat/macg3/main
echo "$(date +%T) cd86" >> $J/smoke.log
OS=86 CD=/media/usb0/games/MacG3/Mac-OS-9.2.2.iso BOOT=cd SECS=240 flock $L sh run_main.sh > $J/smoke_cd86.out 2>&1
grep -E "FINDER|shutdown:|AXI|cd R|derr 0x0000000[1-9]" $J/smoke_cd86.out | sort -u >> $J/smoke.log
echo "$(date +%T) osxcd" >> $J/smoke.log
( sleep 150; echo screenshot > /dev/MiSTer_cmd ) &
OS=osx BOOT=cd CDBUS=ide1 CD=/media/usb0/games/MacG3/puma101.iso SECS=200 flock $L sh run_main.sh > $J/smoke_osxcd.out 2>&1
grep -E "shutdown|AXI|cd R|ide1|derr 0x0000000[1-9]" $J/smoke_osxcd.out | sort -u >> $J/smoke.log
ls -t /media/fat/screenshots/MacG3 | head -1 >> $J/smoke.log
echo "$(date +%T) cd smoke done" >> $J/smoke.log
