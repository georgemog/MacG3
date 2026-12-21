#!/bin/sh
# loose-ends C: OS X sleep vs Shut Down, MiSTer2. Private folder; kit disk via RESTORE=cow (image untouched).
# usage: nohup sh le_run.sh <tag> [VAR=val...] &  ; end: kill -TERM $(cat <tag>/rm.pid) -> run_main's guest_off
T=/media/fat/macg3/le_osx; cd $T || exit 1
[ "$1" = inner ] || exec flock -n /media/fat/macg3/board.lock sh $T/le_run.sh inner "$@"
shift; tag=$1; shift; mkdir -p $tag; rm -f progress.txt
MG=le_osx.mgl; for a in "$@"; do case $a in MGL=*) MG=${a#MGL=} ;; esac; done
echo "load_core $T/$MG" > /dev/MiSTer_cmd
i=0; while [ "$(cat /tmp/CORENAME)" != MacG3 ] && [ $i -lt 60 ]; do sleep 1; i=$((i+1)); done; sleep 8
env NOLOAD=1 KIT=$T OS=osx MGL=$MG RESTORE=cow SECS=7200 MAXBOOTS=1 "$@" sh run_main.sh > $tag/run.out 2>&1 &
echo $! > $tag/rm.pid; wait $!
cp progress.txt net.log disk.log $tag/ 2>/dev/null; cp tty.*.log run.*.log $tag/ 2>/dev/null
echo "load_core /media/fat/menu.rbf" > /dev/MiSTer_cmd; sleep 10; date > $tag/done
