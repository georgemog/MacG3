#!/bin/sh
# mmwrap.sh MS CMD... -- run CMD with Main_MiSTer restarted under the mmidle.so shim (MMIDLE_MS=MS), then restart
# the stock Main_MiSTer. Core #1 must be stopped at both ends (else Main_MiSTer is left as it is and that is logged).
# SHIM=<file in mm/> (default mmidle.so).
# Run under the board lock:  flock /media/fat/macg3/board.lock sh /media/fat/macg3/mm/mmwrap.sh 10 sh fd/chain_fd.sh ...
MM=/media/fat/macg3/mm; MS=$1; shift
stopped() { [ "$(cat /tmp/CORENAME)" != MacG3 ] || ! /media/fat/macg3/main/g3core status | head -1 | grep -q RUNNING; }
mmstart() {
  stopped || { echo "$(date +%T) mmwrap: core #1 RUNNING, Main_MiSTer not restarted"; return 1; }
  P=$(pidof MiSTer); A=$(tr '\0' ' ' < /proc/$P/cmdline | cut -d' ' -f2-)
  kill $P; i=0; while kill -0 $P 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
  kill -0 $P 2>/dev/null && kill -9 $P; sleep 0.5
  ( cd / && exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- && env $1 setsid /media/fat/MiSTer $A < /dev/null > /dev/console 2>&1 & ); sleep 3
  [ -n "$(pidof MiSTer)" ] || { ( cd / && exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- && setsid /media/fat/MiSTer $A < /dev/null > /dev/console 2>&1 & ); sleep 3; }
  echo "$(date +%T) mmwrap: Main_MiSTer restarted ($1) pid $(pidof MiSTer): $A"
}
mmstart "LD_PRELOAD=$MM/${SHIM:-mmidle.so} MMIDLE_MS=$MS" || exit 1
"$@"; rc=$?
P=$(pidof MiSTer); echo "$(date +%T) mmwrap: command exit $rc; Main_MiSTer pid $P, $(tr '\0' '\n' < /proc/$P/environ | grep -c LD_PRELOAD) LD_PRELOAD"
mmstart ""
exit $rc
