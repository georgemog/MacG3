#!/bin/sh
# session17.sh HOST OS FW TAG OUTDIR [PROF]: one Speedometer session (jit-speed17), as session15.sh, plus:
#   FW = path relative to /media/fat/macg3 (e.g. main/jitrom.bin, s17/fw/jitromprof_i7.bin)
#   PROF=1: g3core --cfg 0x9c=2000 (FW must be a jitromprof), profdrain from the Finder into
#   /media/fat/macg3/s17/r/sp_TAG/p (never board /tmp), doorbell-5 counter reports just before and just after
#   Run All Tests (fwlog_a.txt / fwlog_b.txt), board epoch of profdrain start / run start / run end in times.txt,
#   translation cache dump at the end of the run (tc.bin, 32 MB) for tcseq.py.
W=$(cd $(dirname $0) && pwd); H=$1; OS=$2; FW=$3; T=$4; D=$5; PROF=${6:-0}; M="python3 $W/mm.py --host $H --os $OS"
K=/media/fat/macg3; R=$K/s17/r/sp_$T
case $OS in 922) DISK=untitled; NOX=264; NOY=215; X=;; 86) DISK=mac_os_8; NOX=264; NOY=215; X="MON13=1";; esac
G=; [ "$PROF" = 1 ] && G="--cfg 0x9c=2000"
mkdir -p $D
ssh -n -o BatchMode=yes $H "mkdir -p $R; touch $R/mark; cd $K/speedo && ($X G3X='$G' FW=$K/$FW OS=$OS SECS=1500 nohup flock $K/board.lock sh job.sh > job_s17_$T.nohup 2>&1 < /dev/null &); sleep 5; cat job_s17_$T.nohup"
ssh -n -o BatchMode=yes $H "cd $K/main; sleep 20; until [ progress.txt -nt $R/mark ] && grep -q FINDER progress.txt; do sleep 5; done; grep FINDER progress.txt | head -1"
if [ "$PROF" = 1 ]; then
  ssh -n -o BatchMode=yes $H "cd $K/s17; echo pd \$(date +%s) > $R/times.txt; (nohup ./profdrain $R/p 1400 > $R/profdrain.log 2>&1 < /dev/null &)"
fi
sleep 60
ssh -n -o BatchMode=yes $H 'cd /media/fat/macg3/main; ./g3core adb down 0x37 >/dev/null; sleep 0.2; ./g3core adb down 0x3A >/dev/null; sleep 0.2; ./g3core adb tap 0x0D >/dev/null; sleep 0.2; ./g3core adb up 0x3A >/dev/null; ./g3core adb up 0x37 >/dev/null'
sleep 3
$M click 300 300; sleep 2
sh $W/gk.sh $H t:$DISK c:o s:4 t:applic c:o s:4 t:speed c:o s:4 t:speed c:o s:8
$M click 320 200; sleep 3
$M click 375 290; sleep 4
sh $W/shot.sh $H $D/${T}_launch.png >/dev/null
$M lowmem | tee $D/${T}_lowmem.txt
grep -qi speedometer $D/${T}_lowmem.txt || { echo "Speedometer not front: stop (screen in ${T}_launch.png)"; exit 1; }
[ "$PROF" = 1 ] && ssh -n -o BatchMode=yes $H "cd $K/main; ./g3core doorbell 5 >/dev/null 2>&1; sleep 3; ./g3core log -a > $R/fwlog_a.txt 2>&1; echo a \$(date +%s) >> $R/times.txt"
sh $W/run1.sh $H $D $T
[ "$PROF" = 1 ] && ssh -n -o BatchMode=yes $H "cd $K/main; echo b \$(date +%s) >> $R/times.txt; ./g3core doorbell 5 >/dev/null 2>&1; sleep 3; ./g3core log -a > $R/fwlog_b.txt 2>&1; [ -x $K/s17/memdump ] && $K/s17/memdump 38000000 2000000 $R/tc.bin; kill \$(ps w | grep 'profdrain $R/p' | grep -v grep | awk '{print \$1}') 2>/dev/null"
# (2026-12-14: profdrain is stopped here, before the guest Shut Down: it must never outlive the job that holds board.lock)
sh $W/gk.sh $H c:q s:3
sh $W/shot.sh $H $D/${T}_quit.png >/dev/null
$M click $NOX $NOY; sleep 4
$M special shutdown
ssh -n -o BatchMode=yes $H 'cd /media/fat/macg3/speedo; i=0; until grep -q "job done" $(ls -t job_*_*.log | head -1); do sleep 5; i=$((i+1)); [ $i -gt 60 ] && break; done; tail -1 $(ls -t job_*_*.log | head -1); grep -a "guest Shut Down\|AXI" $(ls -t run_*.out | head -1) | tail -2'
[ "$PROF" = 1 ] && ssh -n -o BatchMode=yes $H "pkill -f 'profdrain $R/p' 2>/dev/null || kill \$(ps w | grep 'profdrain $R/p' | grep -v grep | awk '{print \$1}') 2>/dev/null; cat $R/times.txt"
