#!/bin/sh
# chain_fd.sh -- run a list of fdtest.sh jobs back to back under one board.lock hold (from /media/fat/macg3/main):
#   nohup flock /media/fat/macg3/board.lock sh fd/chain_fd.sh "OS=86 MODE=osd" "OS=osx MODE=plain SECS=900" &
# Each argument is a set of env assignments for one fdtest.sh run. RBF / FDDIR as in fdtest.sh (default core: the kit's).
cd /media/fat/macg3/main || exit 1
# after a power cycle the board runs the Menu core and run_main refuses; load the MacG3 core first, but only while
# core #1 is down (cpu1 online = Linux owns it): a core load under a running core #1 kills the board
if [ "$(cat /tmp/CORENAME)" != MacG3 ]; then
  [ "$(cat /sys/devices/system/cpu/cpu1/online)" = 1 ] || { echo "$(date +%T) chain: core $(cat /tmp/CORENAME), core #1 not down: stop"; exit 1; }
  echo "$(date +%T) chain: core $(cat /tmp/CORENAME), loading macg3_main_86.mgl first"
  echo "load_core /media/fat/macg3/main/macg3_main_86.mgl" > /dev/MiSTer_cmd; sleep 20
  [ "$(cat /tmp/CORENAME)" = MacG3 ] || { echo "$(date +%T) chain: MacG3 core still not loaded: stop"; exit 1; }
fi
for j in "$@"; do
  echo "$(date +%T) chain: $j"
  [ "$(cat /tmp/CORENAME)" = MacG3 ] || { echo "$(date +%T) chain: core $(cat /tmp/CORENAME) before $j: stop"; exit 1; }
  env $j ${RBF:+RBF=$RBF} FDDIR=${FDDIR:-fd} sh fd/fdtest.sh   # RBF unset: fdtest.sh uses the kit MGL's core
  echo "$(date +%T) chain: $j exit $?"
done
