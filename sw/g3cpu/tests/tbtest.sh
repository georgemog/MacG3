#!/bin/sh
# usage: tbtest.sh <ppc-rom binary> [timebase]
cd "$(dirname "$0")"
$1 --headless --rom_file=tb.rom --bus_trace=100 --timebase=${2:-host} synth_rom.cfg > tbtest.log 2>&1 &
PID=$!
t0=$(cut -d" " -f1 /proc/uptime); seen=""
while kill -0 $PID 2>/dev/null; do
  for k in "pa=f3ff0000" "pa=f3ff0004" "pa=f3ff00fc"; do
    n=$(grep -c "$k" tbtest.log); case "$seen" in *"$k:$n"*) ;; *) [ "$n" -gt 0 ] && echo "$(cut -d" " -f1 /proc/uptime) $k #$n" && seen="$seen $k:$n";; esac
  done
  grep -q "pa=f3ff00fc" tbtest.log && break
  sleep 0.05
done
t1=$(cut -d" " -f1 /proc/uptime); kill $PID 2>/dev/null; wait 2>/dev/null
echo "start $t0 end $t1"; grep -E "timebase|BUS" tbtest.log
