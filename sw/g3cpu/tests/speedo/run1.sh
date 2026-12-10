#!/bin/sh
# run1.sh HOST DIR TAG [DRIVE_KEYS]: one Speedometer "Run All Tests" (Cmd-A): Return = default drive, Return on the
# "no monochrome" alert (~75 s), "tests are done" (~330 s later) shot, Return, final shot.
W=$(dirname $0); H=$1; D=$2; T=$3
$W/gk.sh $H c:a s:4 k:0x24; sleep 75; $W/shot.sh $H $D/${T}_graf.png; $W/gk.sh $H k:0x24; sleep 330
$W/shot.sh $H $D/${T}_done.png; $W/gk.sh $H k:0x24 s:2; $W/shot.sh $H $D/${T}.png
