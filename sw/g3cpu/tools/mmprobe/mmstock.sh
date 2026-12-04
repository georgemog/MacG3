#!/bin/sh
# restart the stock Main_MiSTer (no LD_PRELOAD) when a test left a shimmed one running; core #1 must be stopped.
# run: flock /media/fat/macg3/board.lock sh /media/fat/macg3/mm/mmstock.sh
P=$(pidof MiSTer); [ -n "$P" ] || exit 1
tr '\0' '\n' < /proc/$P/environ | grep -q LD_PRELOAD || { echo "$(date +%T) stock already"; exit 0; }
[ "$(cat /tmp/CORENAME)" = MacG3 ] && /media/fat/macg3/main/g3core status | head -1 | grep -q RUNNING && { echo "core #1 RUNNING"; exit 1; }
A=$(tr '\0' ' ' < /proc/$P/cmdline | cut -d' ' -f2-)
kill $P; i=0; while kill -0 $P 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done; kill -0 $P 2>/dev/null && kill -9 $P; sleep 0.5
( cd / && exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- && setsid /media/fat/MiSTer $A < /dev/null > /dev/console 2>&1 & ); sleep 3
echo "$(date +%T) stock Main_MiSTer restarted pid $(pidof MiSTer): $A"
