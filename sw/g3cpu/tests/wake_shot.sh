#!/bin/sh
# Wiggle the guest's ADB mouse through the seam (G3SEAM_ADB_MOUSE, LW 0xFF200070: [7:0] dx, [15:8] dy, signed,
# bit16 button; what `g3core adb mouse` writes) and take a Main_MiSTer screenshot.
# Run on the board: sh wake_shot.sh [WAIT_SECONDS]; prints the screenshot path.
# The PNG lands in /media/fat/screenshots/<CORENAME>/ (MacG3: 640x480 scaler output).
WAIT=${1:-5}
for v in 0x0014 0x1400 0x00EC 0xEC00 0x0A0A 0xF6F6; do   # +20,0  0,+20  -20,0  0,-20  +10,+10  -10,-10
  devmem 0xFF200070 32 $v || exit 1
  sleep 0.2
done
sleep "$WAIT"
echo screenshot > /dev/MiSTer_cmd
sleep 3
echo "/media/fat/screenshots/$(cat /tmp/CORENAME)/$(ls -t /media/fat/screenshots/$(cat /tmp/CORENAME)/ | head -1)"
