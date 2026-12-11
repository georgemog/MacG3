#!/bin/sh
# jit-speed14: stop an idle launcher guest (main/run_main.sh; its EXIT trap shuts the guest down, then board.lock is free)
K=/media/fat/macg3
for p in $(ps w | grep -v grep | grep "sh $K/main/run_main.sh" | awk '{print $1}'); do
  echo "$(date +%T) stopping idle run_main $p"; kill $p
  i=0; while kill -0 $p 2>/dev/null && [ $i -lt 180 ]; do sleep 1; i=$((i+1)); done
  echo "$(date +%T) run_main $p gone after ${i}s: $(grep -a 'Shut Down' $K/main/progress.txt | tail -1)"
done
flock -n $K/board.lock true && echo "board.lock free" || echo "board.lock HELD"
