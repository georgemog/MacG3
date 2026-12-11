#!/bin/sh
# ati_job.sh NAME [SECS] : run as `nohup flock /media/fat/macg3/board.lock sh ati_job.sh NAME &` on MiSTer2.
# NAME=K: the kit disk itself (kit MGL; booted, not patched). Else: ati86_{a,b}.img = kit copy + patch_NAME (prep.sh),
# booted with ../ati86/ati86_{a,b}.mgl. Both through speedo/job.sh (MON13=1 default: 640x480 13" RGB; MON13=0 keeps the OSD monitor; NVSAVE=0). The guest's
# Shut Down (or SECS) ends the run. Log lines in ati.log.
D=/media/fat/macg3/ati86; N=$1; S=${2:-3000}
echo "$(date +%m%d_%H%M%S) start $N" >> $D/ati.log
if [ "$N" = K ]; then
  cd /media/fat/macg3/speedo && MON13=${MON13-1} OS=86 SECS=$S sh job.sh >> $D/ati.log 2>&1
else
  sh $D/prep.sh $N > $D/prep_$N.log 2>&1; tail -1 $D/prep_$N.log | grep -q '^OK$' || { echo "prep $N failed" >> $D/ati.log; exit 1; }
  L=$(cat $D/cur)
  cd /media/fat/macg3/speedo && MGL=../ati86/ati86_$L.mgl IMGOVR=/media/usb0/games/MacG3/ati86_$L.img MON13=${MON13-1} OS=86 SECS=$S sh job.sh >> $D/ati.log 2>&1
fi
echo "$(date +%m%d_%H%M%S) end $N" >> $D/ati.log
