#!/bin/sh
# burst a line into ttyS1 while the Linux-process backend traces ESCC ch A data/control accesses
cd /media/fat/macg3/p3b
[ "$(cat /tmp/CORENAME)" = "MacG3" ] || exit 1
lsmod | grep -q g3mem && rmmod g3mem
insmod ./g3mem.ko phys=0x27000000 size=0x9000000 || exit 1
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > et_tty.log &
CAT=$!
T="1 2 + . 3 4 * . 5 6 * . 7 8 * . 9 9 * . 10 10 * . 11 11 * . 12 12 * ."
( i=0; while [ $i -lt 40 ] && ! grep -q " ok" et_tty.log; do sleep 1; i=$((i+1)); done; sleep 1; printf "$T\r" > /dev/ttyS1 ) &
timeout -s TERM 40 taskset -c 0 ./ppc --headless --bus-backend=mister --rom-file=../p1/beige.rom \
  --mister-nvram-file=nvram_ab_false.bin --mister-console=0 --bus-trace=400000000 < /dev/null 2>&1 >/dev/null | \
  awk '/pa=f3013030|pa=f3013020/ { if ($2 ~ /^R1/ && $3 == "pa=f3013020") { k=$4; if (k==last) {n++; next} if (n) print "  x" n; n=0; last=k } else { last=""; if (n) print "  x" n; n=0 } print; fflush() } /seam:|stopped/ {print}' > et_trace.log
kill $CAT; rmmod g3mem
devmem 0xFF200060 32; devmem 0xFF200068 32
