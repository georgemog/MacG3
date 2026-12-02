#!/bin/sh
# fdtrc.sh start | dump FILE: SWIM3 access trace (seam 0x8C FLOPPY_TRC / 0x90 FLOPPY_TRN, rtl/swim3.v "Trace").
# start: clear and start it (the first 8192 accesses are kept). dump: write every stored entry (hex) to FILE;
# decode on the Mac with sim/tools/trace_swim3.py --seam FILE.
[ "$(cat /tmp/CORENAME 2>/dev/null)" = MacG3 ] || { echo "fdtrc: MacG3 core not loaded, no seam access"; exit 1; }
case $1 in
  start) devmem 0xFF20008C 32 1 ;;
  dump)  n=$(( $(devmem 0xFF200090 32) )); [ $n -gt 8192 ] && n=8192; : > "$2"
         i=0; while [ $i -lt $n ]; do devmem 0xFF20008C 32 >> "$2"; i=$((i + 1)); done
         echo "$n entries -> $2" ;;
  *) echo "usage: fdtrc.sh start | dump FILE"; exit 1 ;;
esac
