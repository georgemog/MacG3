#!/bin/sh
# osx-rg6-prof (2026-11-30): one OS X 10.1 boot (-v, hps_io IDE0) with timeline logging. Takes board.lock itself.
#   sh jr/oxp.sh TAG FW [SECS]     env: PROF=1 (sampler 2 kHz + profdrain + doorbell-5 reports), RESTORE (default none),
#                                       DSAMP=1 (default), SHOTS=1 (wake_shot every ~15 s from 150 s after OF ok),
#                                       G3XX (extra g3core run args, e.g. "--cfg 0xa4=1")
# -> jr/ox/TAG/: run_main.out progress.txt tty.1.log run.1.log info.txt d.req d.sec p.smp p.cnt fwlog_*.txt shots/
cd /media/fat/macg3/main || exit 1
TAG=$1; FW=$2; S=${3:-620}; d=jr/ox/$TAG; mkdir -p $d/shots; touch $d/mark
PROF=${PROF:-0}; DSAMP=${DSAMP:-1}; SHOTS=${SHOTS:-1}
G="$G3XX"; [ "$PROF" = 1 ] && G="$G --cfg 0x9c=2000"
flock /media/fat/macg3/board.lock sh -c ": jr/ox/$TAG; cd /media/fat/macg3/main
  echo \"\$(date +%T) start $TAG fw $FW \$(md5sum $FW | cut -c1-8) PROF=$PROF RESTORE=$RESTORE\" >> jr/ox/chain.log
  OS=osx BARGS=-v SECS=$S FW=$FW RESTORE=$RESTORE G3X='$G' sh run_main.sh > $d/run_main.out 2>&1 & P=\$!
  i=0; until [ progress.txt -nt $d/mark ] && grep -q 'OF ok' progress.txt; do sleep 1; i=\$((i+1)); kill -0 \$P 2>/dev/null || break; done
  T0=\$(date +%s); echo \"OF ok seen at \$T0 (waited \${i}s): \$(grep 'OF ok' progress.txt)\" > $d/info.txt
  [ $DSAMP = 1 ] && { ./dd/dsamp $d/d $S 200 > $d/dsamp.log 2>&1 & }
  [ $PROF = 1 ] && { /media/fat/macg3/p922/bs/profdrain $d/p $S > $d/profdrain.log 2>&1 & }
  DB=' 60 150 300 450 560 '
  while kill -0 \$P 2>/dev/null; do t=\$(( \$(date +%s) - T0 ))
    if [ $PROF = 1 ]; then for x in \$DB; do if [ \$t -ge \$x ] && [ ! -e $d/fwlog_\$x.txt ]; then
      ./g3core doorbell 5 > /dev/null 2>&1; sleep 3; ./g3core log -a > $d/fwlog_\$x.txt 2>&1; fi; done; fi
    if [ $SHOTS = 1 ] && [ \$t -ge 150 ] && [ \$t -le $S ]; then f=\$(sh wake_shot.sh 1 2>/dev/null)
      [ -f \"\$f\" ] && cp \"\$f\" $d/shots/t\$(printf %04d \$(( \$(date +%s) - T0 - 3 ))).png; sleep 9
    else sleep 3; fi; done
  for f in progress.txt tty.1.log run.1.log disk.log; do [ \$f -nt $d/mark ] && cp \$f $d/; done; sync"
echo "$(date +%T) end $TAG: $(grep -E "shutdown|POWER_DOWN" $d/progress.txt | tr "\n" ";")" >> jr/ox/chain.log
