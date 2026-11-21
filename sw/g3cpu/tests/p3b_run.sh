#!/bin/sh
# MacG3 Phase 3: Linux-process mister backend run. flock /tmp/macg3-board.lock ./p3b_run.sh
# env: RBF (core to load, default ../p3/MacG3.rbf), SECS (run time), IN (console input text after `ok`),
#      LAT=1 (run p3lat first), TRACE (bus_trace N), KEEP=1 (leave the MacG3 core loaded),
#      FORCE=1 (load RBF even if a MacG3 core is already loaded), EXTRA (more ppc options, e.g. --mister-irq=seam)
cd /media/fat/macg3/p3b
RBF=${RBF:-/media/fat/macg3/p3/MacG3.rbf}
OLD=$(cat /tmp/CORENAME)
OLDRBF=$(ls /media/fat/_Computer/${OLD}*.rbf 2>/dev/null | tail -1)
echo "== previous core: $OLD ($OLDRBF)"
if [ "$(cat /tmp/CORENAME)" != "MacG3" ] || [ "$FORCE" = 1 ]; then
  [ "$FORCE" = 1 ] && echo -n > /tmp/CORENAME
  echo "load_core $RBF" > /dev/MiSTer_cmd
  i=0; while [ "$(cat /tmp/CORENAME)" != "MacG3" ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
  sleep 3
fi
echo "== core: $(cat /tmp/CORENAME) from $RBF ($(md5sum $RBF | cut -c1-8))"
[ "$(cat /tmp/CORENAME)" = "MacG3" ] || exit 1
devmem 0xFF200000 32; devmem 0xFF200004 32
lsmod | grep -q g3mem && rmmod g3mem
insmod ./g3mem.ko phys=0x27000000 size=0x9000000 || exit 1
dmesg | grep g3mem | tail -1
[ "$LAT" = 1 ] && taskset -c 0 ./p3lat ${LATN:-200000} | tee lat.log
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > ttyS1.log &
CAT=$!
# console input: wait for the first "ok" on stdout, then type IN
( i=0; while [ $i -lt ${SECS:-60} ] && ! grep -q "ok" con.log 2>/dev/null; do sleep 1; i=$((i+1)); done
  sleep 1; [ -n "$IN" ] && printf "$IN"; sleep ${SECS:-60} ) | \
  timeout -s TERM ${SECS:-60} taskset -c 0 ./ppc --headless --bus-backend=mister --rom-file=../p1/beige.rom \
    --mister-nvram-file=nvram_ab_false.bin --bus-trace=${TRACE:-0} $EXTRA > con.log 2> run.log
echo "run rc=$?"
kill $CAT
rmmod g3mem
echo "== seam CTRL $(devmem 0xFF200008 32)"
echo "== console (seam FIFO):"; tr -d '\033' < con.log | head -60
echo "== ttyS1:"; tr -d '\033' < ttyS1.log | head -60
echo "== run.log:"; grep -v '^\[BUS\]' run.log | tail -25
if [ -n "$OLDRBF" ] && [ "$KEEP" != 1 ]; then
  echo "load_core $OLDRBF" > /dev/MiSTer_cmd; sleep 8; echo "== restored: $(cat /tmp/CORENAME)"
fi
sync
