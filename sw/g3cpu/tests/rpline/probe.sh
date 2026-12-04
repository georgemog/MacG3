#!/bin/sh
# rpline probe: with a guest at the Finder (run_main.sh running), park the pointer at a few
# places and log the Rage Pro cursor registers (devmem, register block 0 at BAR0 + 0x7FFC00,
# values byte-swapped), the guest Mouse global and a Main_MiSTer screenshot for each.
#   sh probe.sh OUTDIR
K=/media/fat/macg3/main; O=${1:-.}; mkdir -p $O; G=$K/g3core
SS=/media/fat/screenshots/macG3
reg() { devmem $(( RB + $1 )) 32; }
bar() { for b in C0 C1 C2 C3; do v=$(devmem $((0x${b}7FFCE0)) 32); [ "$v" != 0xFFFFFFFF ] && { echo $((0x${b}7FFC00)); return; }; done; echo 0; }
RB=$(bar); echo "regblock $(printf %08x $RB)" >> $O/probe.log
mv_to() {  # crude: slam to (0,0) then step out by DX,DY in small unaccelerated moves
  for i in 1 2 3 4 5 6; do $G adb mouse -60 -60 > /dev/null; sleep 0.15; done
  dx=$1; dy=$2
  while [ $dx -gt 0 ] || [ $dy -gt 0 ]; do
    sx=$(( dx > 2 ? 2 : dx )); sy=$(( dy > 2 ? 2 : dy ))
    $G adb mouse $sx $sy > /dev/null; sleep 0.05; dx=$((dx - sx)); dy=$((dy - sy))
  done; sleep 1.5
}
shot() { before=$(ls $SS | tail -1); echo screenshot > /dev/MiSTer_cmd; sleep 3; f=$(ls $SS | tail -1); [ "$f" != "$before" ] && cp $SS/$f $O/$1.png; }
dump() {
  echo "== $1" >> $O/probe.log; $K/crsrmem >> $O/probe.log
  for o in 60 64 68 6C 70 D0; do echo "  reg $o $(reg 0x$o)" >> $O/probe.log; done
  shot $1
}
for p in "0 0" "40 40" "0 40" "40 0" "1 1" "2 2" "3 3"; do set -- $p; mv_to $1 $2; dump p_$1_$2; done
