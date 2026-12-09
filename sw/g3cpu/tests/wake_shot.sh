#!/bin/sh
# Wiggle the guest's ADB mouse through the seam (G3SEAM_ADB_MOUSE, LW 0xFF200070: [7:0] dx, [15:8] dy, signed,
# bit16 button; what `g3core adb mouse` writes) and take a Main_MiSTer screenshot.
# Run on the board: sh wake_shot.sh [WAIT_SECONDS]; prints the screenshot path.
# The PNG lands in /media/fat/screenshots/<CORENAME>/ (MacG3: 640x480 scaler output).
shot() {   # Main_MiSTer screenshot into dir $1; prints the new PNG's name once it is complete, or "none" after ~20 s.
  # Waits for a file newer than the one before the request and for its size to settle: a 1152x870 OS X desktop PNG
  # takes > 4 s to write, and `ls -t | head -1` after a fixed sleep picked the previous (stale) shot (2026-12-09).
  so=$(ls -t "$1" 2>/dev/null | head -1); echo screenshot > /dev/MiSTer_cmd; si=0
  while [ $si -lt 100 ]; do sf=$(ls -t "$1" 2>/dev/null | head -1)
    if [ -n "$sf" ] && [ "$sf" != "$so" ]; then sa=; sj=0
      while [ $sj -lt 20 ]; do sz=$(wc -c < "$1/$sf"); [ "$sz" = "$sa" ] && [ "$sz" -gt 0 ] && { echo "$sf"; return 0; }
        sa=$sz; sleep 1; sj=$((sj+1)); done; echo "$sf?"; return 1; fi   # done = same size 1 s apart
    sleep 0.2; si=$((si+1)); done; echo none; return 1; }
WAIT=${1:-5}
for v in 0x0014 0x1400 0x00EC 0xEC00 0x0A0A 0xF6F6; do   # +20,0  0,+20  -20,0  0,-20  +10,+10  -10,-10
  devmem 0xFF200070 32 $v || exit 1
  sleep 0.2
done
sleep "$WAIT"
SD=/media/fat/screenshots/$(cat /tmp/CORENAME); f=$(shot $SD); echo "$SD/$f"
