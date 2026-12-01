#!/bin/sh
# chain_fd.sh -- run a list of fdtest.sh jobs back to back under one board.lock hold (from /media/fat/macg3/main):
#   nohup flock /media/fat/macg3/board.lock sh fd/chain_fd.sh "OS=86 MODE=osd" "OS=osx MODE=plain SECS=900" &
# Each argument is a set of env assignments for one fdtest.sh run. RBF / FDDIR as in fdtest.sh.
cd /media/fat/macg3/main || exit 1
for j in "$@"; do
  echo "$(date +%T) chain: $j"
  env $j RBF=${RBF:-fd/MacG3_swim3} FDDIR=${FDDIR:-fd} sh fd/fdtest.sh
  echo "$(date +%T) chain: $j exit $?"
done
