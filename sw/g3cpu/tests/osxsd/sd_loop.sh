#!/bin/sh
# Mac side: N OS X boots on MiSTer1 (sd_boot.sh), each ended by Apple menu > Shut Down (osx_menu.py), screen
# watched every ~3 s until the video stops. Results: ./TAG_N/ (watch.txt, frames) and board /media/fat/macg3/sd/TAG_N.*
# usage: [EXTRA="MGL=macg3_sdfix_osx.mgl"] sd_loop.sh TAG N [WAIT_S (uptime before Shut Down, default 330)] [PRE (none|sleep)]
TAG=$1; N=$2; WAIT=${3:-330}; PRE=${4:-none}
H=root@mister; T=$(dirname $0)/osx_menu.py; J=/media/fat/macg3/sd
i=1
while [ $i -le $N ]; do
  R=${TAG}_$i; mkdir -p $R; cd $R
  ssh $H "cd $J; nohup sh sd_boot.sh $R $EXTRA > /dev/null 2>&1 &"
  sleep 20
  until ssh $H "grep -q 'boot 1: 0 bootr' $J/$R.out 2>/dev/null"; do sleep 5; done
  t0=$(date +%s)
  until [ $(( $(date +%s) - t0 )) -ge $WAIT ]; do sleep 10; done
  if [ "$PRE" = sleep ]; then
    python3 $T --item-y 216 apple sleep > pre.txt 2>&1; sleep 30
    ssh $H "cd /media/fat/macg3/main; ./g3core adb mouse 4 4 0; sleep 0.1; ./g3core adb tap 0x38"; sleep 30
  fi
  k=0; ok=1
  while [ $k -lt 4 ]; do
    python3 $T --item-y 254 apple shutdown > pick.txt 2>&1 && { ok=0; break; }
    k=$((k+1)); sleep 20
  done
  echo "$(date +%T) $R pick ok=$ok after $k retries"
  python3 $T watch 400 $R > watch.txt 2>&1
  for s in 1 2 3 4 5 6 7 8 9 10 11 12; do
    ssh $H "grep -q 'guest Shut Down\|guest Restart\|shutdown failed\|MAXBOOTS' $J/$R.out" && break; sleep 10
  done
  # still running after the watch: stop it (unclean) so the next boot can start
  ssh $H "tail -3 $J/$R.out; grep 'guest pc' $J/$R.out | tail -1" > tail.txt
  echo "$(date +%T) $R: $(grep -o 'guest Shut Down.*\|guest Restart.*' tail.txt | head -1) | $(grep -o 'guest pc [0-9a-f]* msr [0-9a-f]* lr [0-9a-f]*' tail.txt) | $(tail -1 watch.txt)"
  if ! grep -q 'guest Shut Down' tail.txt; then
    echo "$(date +%T) $R: NO POWER_DOWN, guest left running for inspection"; cd ..; exit 1
  fi
  cd ..
  i=$((i+1))
done
