#!/bin/sh
# bare-metal lock-step JIT firmware (every block replayed by the interpreter) on the real core: ROM boot,
# timebase icount (host timebase gives a false mftb mismatch), SECS seconds; mismatch -> exit 97
cd /media/fat/macg3/p922/bs; P=/media/fat/macg3/p922; FW=$1; T=$2; SECS=${3:-600}
mkdir -p $T; $P/g3core stop >/dev/null 2>&1
echo "load_core $P/macg3_922fix.mgl" > /dev/MiSTer_cmd
sleep 3; i=0; while [ "$(cat /tmp/CORENAME)" != MacG3 ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done; sleep 5
stty -F /dev/ttyS1 115200 raw -echo -crtscts; cat /dev/ttyS1 > $T/tty.log & CAT=$!
T0=$(date +%s)
$P/g3core run $FW --flavour rom --rom ../../p1/beige.rom --bus mister --ram-size 0x8000000 \
    --nvram $P/nvram_ab_false.bin --timebase icount > $T/run.log 2>&1
B=""
while [ $(( $(date +%s) - T0 )) -lt $SECS ]; do sleep 10
  if [ -z "$B" ] && grep -q " ok" $T/tty.log; then B=1; echo "ok at $(( $(date +%s) - T0 ))s" > $T/ok.txt
    for c in b y e; do printf "%s" "$c" > /dev/ttyS1; sleep 0.3; done; printf "\r" > /dev/ttyS1; fi
  $P/g3core status | head -1 | grep -q "EXITED\|FAULT" && break
done
$P/g3core status > $T/status.txt; $P/g3core log > $T/fwlog.txt 2>&1
kill $CAT; $P/g3core stop >/dev/null 2>&1
grep -a "LOCKSTEP\|MISMATCH" $T/fwlog.txt | tail -5; head -3 $T/status.txt
