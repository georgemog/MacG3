#!/bin/sh
# abtest.sh TAG -- cost of the Rage Pro 3D capture hooks (docs/ragepro_3d.md §8.2) for a guest that never uses 3D:
# base firmware (no hooks, fw_base.bin) against the capture firmware (fw_cap.bin), no r3dd running, on MiSTer2.
#   of  : Open Firmware micro-benchmark, 100,000 guest accesses per loop: RAM store (loop cost), a 2D register
#         store (DP_FRGD_CLR), a GUI_STAT load, a framebuffer store; three rounds per run (bench.fs).
#   86  : Mac OS 8.6 boot to the Finder (copy-on-write disk from macos86_scsi.img.pristine, never written), the
#         Finder seen by a 0.5 s lowmem poll, timed from `bye`.
# Runs from a private kit folder (/media/fat/macg3/abkit, next to p1/ for the ROM: copies of run_main.sh and its helpers, template NVRAM, NVSAVE=0, a private
# PRAM copy), so the kit's files, NVRAM, PRAM and logs are not touched. Holds board.lock throughout, keeps the MacG3
# core loaded between runs (NOLOAD=1), loads the Menu core at the end once no helper is left.
T=$1; J=/media/fat/macg3/gl3d; K=/media/fat/macg3/abkit; R=$J/res/$T; mkdir -p $R
exec 9>>/media/fat/macg3/board.lock; flock -n 9 || { echo "board.lock busy" > $R/out; exit 3; }
log() { echo "$(date +%T) $*" >> $R/out; }
printf "<mistergamedescription>\n\t<rbf>_Computer/MacG3</rbf>\n</mistergamedescription>\n" > $J/core.mgl
if [ "$(cat /tmp/CORENAME)" != MacG3 ]; then echo "load_core $J/core.mgl" > /dev/MiSTer_cmd; sleep 20; fi
log "core $(cat /tmp/CORENAME); base $(md5sum < $J/fw_base.bin | cut -c1-8) cap $(md5sum < $J/fw_cap.bin | cut -c1-8)"

helpers_gone() {
  i=0; while ps w | grep -v grep | grep -qE "g3disk|g3core|lowmem|run_main"; do sleep 1; i=$((i+1))
    [ $i -gt 60 ] && { log "helpers still running: stop"; ps w >> $R/out; exit 4; }; done; }
rm_env() {   # $1 run dir, $2 firmware, rest: extra env
  d=$1; fw=$2; shift 2; cp /media/fat/macg3/main/pram.bin $J/pram86.bin
  cd $K; env KIT=$K NOLOAD=1 MGL=- MMIDLE=0 OS=86 RESTORE=cow BOOT=hd NET=0 PRAM=$J/pram86.bin NVSAVE=0 \
      SHUTDOWN=0 MAXBOOTS=1 FW=$fw "$@" sh run_main.sh > $d/run_main.out 2>&1 &
  RM=$!; }
finish() {   # $1 run dir
  kill $RM 2>/dev/null; wait $RM; cd $K; ./g3core stop >> $1/run_main.out 2>&1; helpers_gone
  cp progress.txt tty.*.log run.*.log disk.log $1/ 2>/dev/null; }

of_run() {   # $1 name, $2 firmware
  d=$R/$1; mkdir -p $d; rm_env $d $2 SECS=900 OFCMD="0 drop"
  i=0; while ! grep -q "0 drop sent" $d/run_main.out && [ $i -lt 300 ]; do sleep 1; i=$((i+1)); done
  sleep 2
  if [ -z "$B0" ]; then B0=$(devmem 0x3A100024 32); log "$1: snooped BAR0 $B0"; fi
  RB=$(printf %x $(( B0 + 0x7FF800 ))); RP=$(printf %x $(( B0 + 0x7FF000 ))); FB=$(printf %x $(( B0 + 0x400000 )))
  sed -e "s/@R@/$RB/g" -e "s/@P@/$RP/g" -e "s/@F@/$FB/g" $J/bench.fs > $d/bench.fs
  while IFS= read -r L; do
    s=$L; while [ -n "$s" ]; do printf "%s" "${s%"${s#?}"}" > /dev/ttyS1; s=${s#?}; sleep 0.12; done
    printf "\r" > /dev/ttyS1; sleep 3
  done < $d/bench.fs
  i=0; while ! grep -aqi "eee1" $K/tty.1.log && [ $i -lt 180 ]; do sleep 1; i=$((i+1)); done
  log "$1: $(tr -d '\r\n' < $K/tty.1.log | sed -n 's/.*AAA1\(.*\)EEE1.*/\1/p')"
  finish $d; }

f86_run() {   # $1 name, $2 firmware
  d=$R/$1; mkdir -p $d; rm_env $d $2 SECS=300 FINDEREND=5
  tb=; tf=; seen=; i=0
  while [ $i -lt 600 ]; do sleep 0.5; i=$((i+1))
    [ -z "$tb" ] && grep -q "bye sent" $d/run_main.out && tb=$(date +%s.%N | cut -c1-12)
    [ -n "$tb" ] || continue
    L=$($K/lowmem 2>/dev/null); echo "$L" | grep -q 'mbar=20' || seen=1
    [ -n "$seen" ] && echo "$L" | grep -q 'app=Finder mbar=20' && { tf=$(date +%s.%N | cut -c1-12); break; }
  done
  [ -n "$tf" ] && log "$1: FINDER $(awk "BEGIN{printf \"%.1f\", $tf - $tb}") s after bye" || log "$1: no Finder (tb=$tb)"
  [ "$FW_IS_CAP" = 1 ] && log "$1: ring fw words: magic $(devmem 0x3A100000 32) epoch $(devmem 0x3A100004 32) wr $(devmem 0x3A10000C 32) drops $(devmem 0x3A100010 32) BAR0 $(devmem 0x3A100024 32) hps $(devmem 0x3A100040 32)"
  finish $d; }

B0=
FW_IS_CAP=1; of_run of_c1 $J/fw_cap.bin
FW_IS_CAP=0; of_run of_b1 $J/fw_base.bin
FW_IS_CAP=1; of_run of_c2 $J/fw_cap.bin
FW_IS_CAP=0; of_run of_b2 $J/fw_base.bin
for n in 1 2 3 4; do
  FW_IS_CAP=0; f86_run b86_$n $J/fw_base.bin
  FW_IS_CAP=1; f86_run c86_$n $J/fw_cap.bin
done
echo "load_core /media/fat/menu.rbf" > /dev/MiSTer_cmd
log done
