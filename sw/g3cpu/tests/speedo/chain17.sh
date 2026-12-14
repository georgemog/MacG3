#!/bin/sh
# chain17.sh HOST OS OUTDIR PROF "tag:fw tag:fw ..."  sequential Speedometer sessions (session17.sh), log OUTDIR/chain.log
W=$(cd $(dirname $0) && pwd); H=$1; OS=$2; D=$3; P=$4; mkdir -p $D
for x in $5; do t=${x%%:*}; f=${x#*:}
  [ -e $D/stop ] && { echo "$(date +%T) stopped" >> $D/chain.log; exit 1; }
  echo "$(date +%T) start $t $f" >> $D/chain.log
  sh $W/session17.sh $H $OS $f $t $D $P > $D/$t.log 2>&1
  echo "$(date +%T) end $t rc $?: $(tail -3 $D/$t.log | tr '\n' ' ')" >> $D/chain.log
done
echo "$(date +%T) chain done" >> $D/chain.log
