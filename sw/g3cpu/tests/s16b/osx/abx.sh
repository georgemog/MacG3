#!/bin/bash
# abx.sh TAG "K x1 xi xr ...": OS X boots (MacOSPuma2_prof.img, kit core, product fw from /media/fat/macg3/s16b/fw), guest read + loops
S=/private/tmp/claude-501/-Volumes-Home-nigelshearman-Development-MacG3/425ec1bb-0ba4-42ef-b0ba-15f038ed49d8/scratchpad/ox
T=$1; i=0
for f in $2; do
  [ -e $S/stop ] && { echo "$(date +%T) $T stopped" >> $S/runs/abx_$T.log; exit 1; }
  case $f in K) A='FW=fw/jitrom_K.bin' ;; x1) A='FW=fw/jitrom_x1.bin' ;; xi) A='FW=fw/jitrom_x1.bin G3X="--cfg 0xc0=2"' ;; xr) A='FW=fw/jitrom_x1.bin G3X="--cfg 0xc0=1"' ;; esac
  echo "$(date +%T) $T $i $f start ($A)" >> $S/runs/abx_$T.log
  $S/e.sh x${T}_$i$f SECS=480 $A
  echo "$(date +%T) $T $i $f done: $(cat $S/runs/x${T}_$i$f/loops/guest.txt 2>/dev/null | tr '\n' ' ')" >> $S/runs/abx_$T.log
  i=$((i+1))
done
echo "$(date +%T) $T ALLDONE" >> $S/runs/abx_$T.log
