#!/bin/sh
# session.sh HOST OS FW TAG OUTDIR: one Speedometer session from the Mac (jit-speed14, docs/speedometer.md §8):
# stop the idle launcher guest, boot OS with firmware FW (main/<FW>) through job.sh under board.lock, wait for the
# Finder + 60 s (the 9.2.2 CD mounts late), close all Finder windows, click the desktop, type-select the disk, the
# Applications folder, the Speedometer folder and the app (Cmd-O each), click the splash and "Not Yet", check CurApName, one Run All Tests (run1.sh), Quit + "No",
# Special > Shut Down, wait for job.sh to end.
W=$(cd $(dirname $0) && pwd); H=$1; OS=$2; FW=$3; T=$4; D=$5; M="python3 $W/mm.py --host $H --os $OS"
case $OS in 922) DISK=untitled; NOX=264; NOY=215; X=;; 86) DISK=mac_os_8; NOX=264; NOY=215; X="MON13=1";; esac
ssh -n -o BatchMode=yes $H "sh /media/fat/macg3/s14/take.sh; cd /media/fat/macg3/speedo && ($X FW=/media/fat/macg3/main/$FW OS=$OS SECS=1500 nohup flock /media/fat/macg3/board.lock sh job.sh > job_s14_$T.nohup 2>&1 < /dev/null &); sleep 5; cat job_s14_$T.nohup"
ssh -n -o BatchMode=yes $H 'cd /media/fat/macg3/main; sleep 20; until grep -q FINDER progress.txt; do sleep 5; done; grep FINDER progress.txt | head -1'
sleep 60
ssh -n -o BatchMode=yes $H 'cd /media/fat/macg3/main; ./g3core adb down 0x37 >/dev/null; sleep 0.2; ./g3core adb down 0x3A >/dev/null; sleep 0.2; ./g3core adb tap 0x0D >/dev/null; sleep 0.2; ./g3core adb up 0x3A >/dev/null; ./g3core adb up 0x37 >/dev/null'
sleep 3
# the desktop, not a window the Finder reopened (9.2.2's CD window took the keys once and its installer started)
$M click 300 300; sleep 2
sh $W/gk.sh $H t:$DISK c:o s:4 t:applic c:o s:4 t:speed c:o s:4 t:speed c:o s:8
# splash: click; shareware alert: click "Not Yet" (Return is "Register")
$M click 320 200; sleep 3
$M click 375 290; sleep 4
sh $W/shot.sh $H $D/${T}_launch.png >/dev/null
$M lowmem | tee $D/${T}_lowmem.txt
grep -qi speedometer $D/${T}_lowmem.txt || { echo "Speedometer not front: stop (screen in ${T}_launch.png)"; exit 1; }
sh $W/run1.sh $H $D $T
sh $W/gk.sh $H c:q s:3
sh $W/shot.sh $H $D/${T}_quit.png >/dev/null
$M click $NOX $NOY; sleep 4
$M special shutdown
ssh -n -o BatchMode=yes $H 'cd /media/fat/macg3/speedo; i=0; until grep -q "job done" $(ls -t job_*_*.log | head -1); do sleep 5; i=$((i+1)); [ $i -gt 60 ] && break; done; tail -1 $(ls -t job_*_*.log | head -1); grep -a "guest Shut Down\|AXI" $(ls -t run_*.out | head -1) | tail -2'
