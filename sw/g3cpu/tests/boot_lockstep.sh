#!/bin/sh
# bare-metal lock-step JIT firmware (every block replayed by the interpreter) on the real core: ROM boot,
# timebase icount (host timebase gives a false mftb mismatch), SECS seconds; mismatch -> exit 97;
# core #1 still running after g3core stop (before the core load or at the end) -> exit 98, $TAG/stop_failed.txt
# usage: boot_lockstep.sh [FW] TAG [SECS]   (FW and TAG relative to the current directory; FW "-" or "" =
#     /media/fat/macg3/main/jitromls_x1.bin, the kit's lock-step firmware, x1 be1d710b, jit/0199 + 0210-0259; previous jitromls_i7.bin 6686803d)
# env (defaults = the main kit): KIT (/media/fat/macg3/main: g3core, MGL, NVRAM), MGL (macg3_main_922.mgl),
#     NVRAM (nvram_ab_false.bin), G3CORE ($KIT/g3core), G3X (extra g3core run args), CMD (typed at OF ok, default bye), STOPAT=n (end once the
#     firmware logs n x 100 M instructions clean, instead of running out SECS); e.g. kit firmware, 9.2.2:
#     cd /media/fat/macg3/main && sh jr/boot_lockstep.sh - jr/ls922 900
#     old p922 kit (before 2026-12-02 the default): KIT=/media/fat/macg3/p922 MGL=macg3_922fix.mgl
P=${KIT:-/media/fat/macg3/main}; FW=${1:--}; T=$2; SECS=${3:-600}
[ "$FW" = - ] && FW=/media/fat/macg3/main/jitromls_x1.bin
MGL=${MGL:-macg3_main_922.mgl}; NV=${NVRAM:-nvram_ab_false.bin}; G=${G3CORE:-$P/g3core}; CMD=${CMD:-bye}
[ -n "$T" ] || { echo "usage: boot_lockstep.sh [FW] TAG [SECS]"; exit 2; }
# core #1 really stopped before a core load and at the end (run_main.sh makes the same check before it loads a
# core); a lock-step run once stayed RUNNING after its final stop and every run_main boot after it refused
# (2026-12-01). Mailbox state RUNNING after g3core stop: heartbeat over 2 s + MPUMODRST (g3core info), as
# run_main.sh 309d59d7: heartbeat moving = still running, retry (20 s); frozen + held in reset = stopped (a firmware
# that did not park in time, reset by g3core stop; g3core/g3mem.ko before 2026-12-02 left the stale RUNNING in the
# mailbox, newer ones write STOPPED); frozen and not in reset = jammed.
hb() { $G status 2>/dev/null | head -1 | sed -n 's/.*heartbeat \([0-9]*\).*/\1/p'; }
stopped() { i=0
  while [ $i -lt 10 ]; do $G stop >/dev/null 2>&1; sleep 1; h=$($G status 2>/dev/null | head -1)
    echo "$h" | grep -q "state RUNNING" || return 0
    h1=$(hb); sleep 2; h2=$(hb)
    if [ -n "$h1" ] && [ "$h1" = "$h2" ]; then
      if $G info 2>/dev/null | grep -q "cpu1 held in reset"; then
        echo "$(date +%T) core #1 stale RUNNING after g3core stop ($1), heartbeat frozen at $h2, held in reset: stopped"
        return 0; fi
      echo "$(date +%T) core #1 jammed after g3core stop ($1): heartbeat frozen at $h2, not in reset; power-cycle" \
        | tee -a $T/stop_failed.txt; return 1; fi
    i=$((i+1)); done
  echo "$(date +%T) core #1 still RUNNING after g3core stop ($1): $h" | tee -a $T/stop_failed.txt; return 1; }
mkdir -p $T; : > $T/fwlog.txt
stopped start || exit 98   # never load_core while core #1 runs (hung MiSTer2 once, 2026-12-01)
echo "load_core $P/$MGL" > /dev/MiSTer_cmd
sleep 3; i=0; while [ "$(cat /tmp/CORENAME)" != MacG3 ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done; sleep 5
stty -F /dev/ttyS1 115200 raw -echo -crtscts; cat /dev/ttyS1 > $T/tty.log & CAT=$!
T0=$(date +%s)
$G run $FW --flavour rom --rom /media/fat/macg3/p1/beige.rom --bus mister --ram-size 0x8000000 \
    --nvram $P/$NV --timebase icount ${G3X} > $T/run.log 2>&1   # G3X: more run args (jit/0270: --cfg 0xb0=lo --cfg 0xb4=hi ...)
B=""
while [ $(( $(date +%s) - T0 )) -lt $SECS ]; do sleep 10
  if [ -z "$B" ] && grep -q " ok" $T/tty.log; then B=1; echo "ok at $(( $(date +%s) - T0 ))s" > $T/ok.txt
    s=$CMD; while [ -n "$s" ]; do printf "%s" "${s%"${s#?}"}" > /dev/ttyS1; s=${s#?}; sleep 0.3; done
    printf "\r" > /dev/ttyS1; fi
  $G status | head -1 | grep -q "EXITED\|FAULT" && break
  # g3core log drains the firmware's log buffer: append every read to fwlog.txt, grep the file
  [ -n "$STOPAT" ] && { $G log >> $T/fwlog.txt 2>/dev/null
    grep -aq "^\[LOCKSTEP\] ${STOPAT}000000.. instructions, .* clean" $T/fwlog.txt && break; }
done
$G status > $T/status.txt; $G log >> $T/fwlog.txt 2>&1
kill $CAT
grep -a "LOCKSTEP\|MISMATCH" $T/fwlog.txt | tail -5; head -3 $T/status.txt
stopped end || exit 98
