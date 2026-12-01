#!/bin/sh
# bare-metal lock-step JIT firmware (every block replayed by the interpreter) on the real core: ROM boot,
# timebase icount (host timebase gives a false mftb mismatch), SECS seconds; mismatch -> exit 97;
# core #1 still running after g3core stop (before the core load or at the end) -> exit 98, $TAG/stop_failed.txt
# usage: boot_lockstep.sh FW TAG [SECS]   (FW and TAG relative to the current directory)
# env (defaults = MiSTer1's p922 kit): KIT (/media/fat/macg3/p922: g3core, MGL, NVRAM), MGL (macg3_922fix.mgl),
#     NVRAM (nvram_ab_false.bin), G3CORE ($KIT/g3core), CMD (typed at OF ok, default bye); e.g. MiSTer2 8.6 disk:
#     KIT=/media/fat/macg3/main MGL=macg3_osx1_86.mgl sh boot_lockstep.sh FW TAG 900
P=${KIT:-/media/fat/macg3/p922}; FW=$1; T=$2; SECS=${3:-600}
MGL=${MGL:-macg3_922fix.mgl}; NV=${NVRAM:-nvram_ab_false.bin}; G=${G3CORE:-$P/g3core}; CMD=${CMD:-bye}
[ -n "$KIT" ] || cd /media/fat/macg3/p922/bs
# core #1 really stopped (state not RUNNING, the check run_main.sh makes before it loads a core); 20 s to settle,
# heartbeat kept in the message. A lock-step run once stayed RUNNING after its final stop and every run_main
# boot after it refused (2026-12-01).
stopped() { i=0
  while [ $i -lt 10 ]; do $G stop >/dev/null 2>&1; sleep 2; h=$($G status 2>/dev/null | head -1)
    echo "$h" | grep -q "state RUNNING" || return 0; i=$((i+1)); done
  echo "$(date +%T) core #1 still RUNNING after g3core stop ($1): $h" | tee -a $T/stop_failed.txt; return 1; }
mkdir -p $T
stopped start || exit 98   # never load_core while core #1 runs (hung MiSTer2 once, 2026-12-01)
echo "load_core $P/$MGL" > /dev/MiSTer_cmd
sleep 3; i=0; while [ "$(cat /tmp/CORENAME)" != MacG3 ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done; sleep 5
stty -F /dev/ttyS1 115200 raw -echo -crtscts; cat /dev/ttyS1 > $T/tty.log & CAT=$!
T0=$(date +%s)
$G run $FW --flavour rom --rom /media/fat/macg3/p1/beige.rom --bus mister --ram-size 0x8000000 \
    --nvram $P/$NV --timebase icount > $T/run.log 2>&1
B=""
while [ $(( $(date +%s) - T0 )) -lt $SECS ]; do sleep 10
  if [ -z "$B" ] && grep -q " ok" $T/tty.log; then B=1; echo "ok at $(( $(date +%s) - T0 ))s" > $T/ok.txt
    s=$CMD; while [ -n "$s" ]; do printf "%s" "${s%"${s#?}"}" > /dev/ttyS1; s=${s#?}; sleep 0.3; done
    printf "\r" > /dev/ttyS1; fi
  $G status | head -1 | grep -q "EXITED\|FAULT" && break
done
$G status > $T/status.txt; $G log > $T/fwlog.txt 2>&1
kill $CAT
grep -a "LOCKSTEP\|MISMATCH" $T/fwlog.txt | tail -5; head -3 $T/status.txt
stopped end || exit 98
