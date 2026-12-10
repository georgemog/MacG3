#!/bin/sh
# speedo job: run under flock /media/fat/macg3/board.lock.  OS=922|86 [FLOPPY=raw img] [SECS=n]
# kit run_main.sh boots the guest; the Mac drives it over ADB; a guest Shut Down (or SECS) ends the run.
# Main_MiSTer remembers a FLOPPY mount in config/MacG3.s3: saved before and put back after.
J=/media/fat/macg3/speedo; OS=${OS:-922}; SECS=${SECS:-3000}; T=$(date +%m%d_%H%M%S)
cp /media/fat/config/MacG3.s3 $J/MacG3.s3.save 2>/dev/null
# MON13=1: OSD Monitor = 13" RGB (640x480) for this run: MacG3.CFG byte 0 (O[4:3]) cleared, file put back after
[ "$MON13" = 1 ] && [ -e /media/fat/config/MacG3.CFG ] && { cp /media/fat/config/MacG3.CFG $J/MacG3.CFG.run; dd if=/dev/zero of=/media/fat/config/MacG3.CFG bs=1 count=1 conv=notrunc 2>/dev/null; }
cd /media/fat/macg3/main || exit 1
echo "$T job MON13=$MON13 OS=$OS FLOPPY=$FLOPPY SECS=$SECS core $(md5sum < $(sed -n 's#.*<rbf>macg3/main/\(.*\)</rbf>.*#\1#p' macg3_main_$OS.mgl).rbf | cut -c1-8) jit $(md5sum < jitrom.bin | cut -c1-8) run_main $(md5sum < run_main.sh | cut -c1-8)" | tee $J/job_${OS}_$T.log
NVSAVE=0 OS=$OS SECS=$SECS FLOPPY=$FLOPPY sh run_main.sh > $J/run_${OS}_$T.out 2>&1
cp progress.txt $J/progress_${OS}_$T.txt
[ -e $J/MacG3.s3.save ] && cp $J/MacG3.s3.save /media/fat/config/MacG3.s3
[ "$MON13" = 1 ] && [ -e $J/MacG3.CFG.run ] && cp $J/MacG3.CFG.run /media/fat/config/MacG3.CFG && rm $J/MacG3.CFG.run
echo "$(date +%T) job done" | tee -a $J/job_${OS}_$T.log
