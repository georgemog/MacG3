#!/bin/sh
# t.sh TAG OS(922|86|osx) [RBF] -- dbdma pick-split core test from this private folder (copy of main/'s top-level
# files). Scripted run_main boot (cow overlay, image untouched), screenshot 15 s after FINDER/Dock, clean Shut Down,
# Menu core. FLOPPY=1: speedo floppy copy fd.img in the SWIM3 drive. Saves + restores MiSTer.ini, config/MacG3.s0-s3,
# MacG3.CFG. Takes board.lock itself; run detached: nohup sh t.sh a1 922 > res/a1.nohup 2>&1 &
D=/media/fat/macg3/dbpick; cd $D || exit 1; T=$1; OS=$2; RBF=${3:-MacG3_dbp}; R=res/$T; mkdir -p $R
log() { echo "$(date '+%F %T') $*" >> res/t.log; }
exec 9>/media/fat/macg3/board.lock; flock 9
log "$T: lock, OS $OS rbf $RBF md5 $(md5sum < $RBF.rbf | cut -c1-8), core $(cat /tmp/CORENAME)"
B=$R/cfgbak; mkdir -p $B; for f in MiSTer.ini config/MacG3.s0 config/MacG3.s1 config/MacG3.s2 config/MacG3.s3 config/MacG3.CFG; do
  [ -e /media/fat/$f ] && cp -p /media/fat/$f $B/$(basename $f); done
(cd /media/fat && md5sum MiSTer.ini config/MacG3.s? config/MacG3.CFG 2>/dev/null) > $R/before.md5
case $OS in
  922) IMG=/media/usb0/games/MacG3/macos922.img; HB=scsi ;;
  86)  IMG=/media/usb0/games/MacG3/cdb/macos86_scsi.img; HB=scsi ;;
  osx) IMG=/media/usb0/games/MacG3/MacOSPuma2.img; HB=ide0 ;;
esac
SL=0; [ $HB = ide0 ] && SL=1
printf '<mistergamedescription>\n\t<rbf>macg3/dbpick/%s</rbf>\n\t<file delay="1" type="s" index="%s" path="%s"/>\n</mistergamedescription>\n' $RBF $SL $IMG > $R/boot.mgl
cp $R/boot.mgl $D/t_$T.mgl
FL=; [ "$FLOPPY" = 1 ] && { cp -p fd.img.orig fd.img 2>/dev/null || cp -p fd.img fd.img.orig; FL=$D/fd.img; }
rm -f progress.txt
if [ "$(cat /tmp/CORENAME)" = MENU ]; then echo load_core $D/t_$T.mgl > /dev/MiSTer_cmd; i=0; while [ "$(cat /tmp/CORENAME)" = MENU ] && [ $i -lt 60 ]; do sleep 1; i=$((i+1)); done; sleep 8; log "$T: preload core $(cat /tmp/CORENAME) after ${i}s"; fi
( i=0; [ $OS = osx ] && { sleep ${OSXSHOT:-280}; i=999; }; until grep -qE "FINDER|DOCK|Dock" progress.txt 2>/dev/null || [ $i -ge 600 ]; do sleep 2; i=$((i+2)); done
  sleep ${SHOT:-40}; ./g3core adb mouse 8 0 >/dev/null; sleep 0.2; ./g3core adb mouse -8 0 >/dev/null; sleep 3; echo screenshot > /dev/MiSTer_cmd; sleep 3; f=$(ls -t /media/fat/screenshots/MacG3/*.png 2>/dev/null | head -1); [ -n "$f" ] && cp $f $R/shot.png ) &
W=$!
KIT=$D OS=$OS IMGOVR=$IMG MGL=t_$T.mgl MMIDLE=0 BOOT=hd CDBUS=scsi RESTORE=cow G3DLOG=1 SECS=${SECS:-480} FINDEREND=${FE:-70} \
  FLOPPY=$FL sh run_main.sh > $R/run_main.out 2>&1
log "$T: run_main exit $?: $(grep -E 'FINDER|DOCK|Shut Down|g3disk done' progress.txt | cut -c1-160 | tr '\n' '|')"
kill $W 2>/dev/null; cp progress.txt disk.log $R/ 2>/dev/null; rm -f t_$T.mgl floppy_t_$T.mgl
echo "load_core /media/fat/menu.rbf" > /dev/MiSTer_cmd; sleep 15
for f in MiSTer.ini config/MacG3.s0 config/MacG3.s1 config/MacG3.s2 config/MacG3.s3 config/MacG3.CFG; do
  [ -e $B/$(basename $f) ] && cp -p $B/$(basename $f) /media/fat/$f; done; sync
(cd /media/fat && md5sum MiSTer.ini config/MacG3.s? config/MacG3.CFG 2>/dev/null) > $R/after.md5
cmp -s $R/before.md5 $R/after.md5 && log "$T: restored, md5 = before, core $(cat /tmp/CORENAME)" || log "$T: md5 DIFF after restore"
echo done > $R/DONE
