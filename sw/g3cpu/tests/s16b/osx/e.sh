#!/bin/bash
# e.sh NAME TBENV... : one boot with loops after the guest read
S=/private/tmp/claude-501/-Volumes-Home-nigelshearman-Development-MacG3/425ec1bb-0ba4-42ef-b0ba-15f038ed49d8/scratchpad/ox
N=$1; shift; ssh -n root@192.168.1.98 mkdir -p /media/fat/macg3/s16b/ox/$N
$S/go.sh $N 1 1 "$@" > $S/runs/$N.out 2>&1 &
OP=$!
until grep -q "boot 1: guest" $S/runs/$N/osxprof.log 2>/dev/null || ! kill -0 $OP 2>/dev/null; do sleep 5; done
IP=$(awk '/boot 1: guest/{print $NF}' $S/runs/$N/osxprof.log)
sleep 20; [ -n "$IP" ] && $S/loops.sh $IP $S/runs/$N/loops
wait $OP
