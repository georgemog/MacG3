#!/bin/sh
# bootdrive.sh NAME : from the Mac, while ati_job.sh NAME boots on MiSTer2: wait for the Finder, a screenshot, 20 s,
# Special > Shut Down (the job ends at the Cuda POWER_DOWN).
H=root@192.168.1.98; N=$1; S=$(dirname $0)/../speedo; O=${OUT:-$HOME/Development/ati86/shots}
until ssh -o BatchMode=yes $H 'grep -q "FINDER at" /media/fat/macg3/main/progress.txt && grep -q "boot 1: bye" /media/fat/macg3/main/progress.txt'; do sleep 5; done
sleep 15; $S/shot.sh $H $O/boot_${N}_$(date +%H%M%S).png; sleep 5
ssh -o BatchMode=yes $H 'echo "$(date +%s) shutdown sent" >> /media/fat/macg3/ati86/sd.log'
python3 $S/mm.py --host $H --os 86 special shutdown
