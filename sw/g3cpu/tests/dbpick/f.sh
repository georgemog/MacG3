#!/bin/sh
# f.sh TAG [OS] -- SWIM3/floppy test with a private copy of the kit's fd/fdtest.sh (docs/swim3.md §4) on core
# MacG3_dbp: 9.2.2 cow boot, floppy (fresh copy of fdtest.img.pristine in fd/) inserted after the Finder, Finder
# open + duplicate random.bin + eject, clean Shut Down. Takes board.lock; restores MiSTer.ini, config/MacG3.s0-s3, CFG.
D=/media/fat/macg3/dbpick; cd $D || exit 1; T=$1; OS=${2:-922}; R=res/$T; mkdir -p $R
log() { echo "$(date '+%F %T') $*" >> res/t.log; }
exec 9>/media/fat/macg3/board.lock; flock 9
B=$R/cfgbak; mkdir -p $B; for f in MiSTer.ini config/MacG3.s0 config/MacG3.s1 config/MacG3.s2 config/MacG3.s3 config/MacG3.CFG; do
  [ -e /media/fat/$f ] && cp -p /media/fat/$f $B/$(basename $f); done
(cd /media/fat && md5sum MiSTer.ini config/MacG3.s? config/MacG3.CFG 2>/dev/null) > $R/before.md5
printf '<mistergamedescription>\n\t<rbf>macg3/dbpick/MacG3_dbp</rbf>\n\t<file delay="1" type="s" index="0" path="/media/usb0/games/MacG3/macos922.img"/>\n</mistergamedescription>\n' > macg3_main_922.mgl
if [ "$(cat /tmp/CORENAME)" = MENU ]; then echo load_core $D/macg3_main_922.mgl > /dev/MiSTer_cmd; i=0; while [ "$(cat /tmp/CORENAME)" = MENU ] && [ $i -lt 60 ]; do sleep 1; i=$((i+1)); done; sleep 8; fi
log "$T: fdtest start, core $(cat /tmp/CORENAME)"
export KIT=$D RESTORE=cow MMIDLE=0 BOOT=hd CDBUS=scsi IMGOVR=/media/usb0/games/MacG3/macos922.img
OS=$OS RBF=MacG3_dbp FIMG=$D/fd/fdtest.img FIMG_P=/media/usb0/games/MacG3/fd/fdtest.img.pristine SECS=${SECS:-400} \
  sh fdtest_p.sh > $R/fdtest.out 2>&1
log "$T: fdtest exit $?: $(grep -E 'FINDER|Shut Down|g3disk done' progress.txt | cut -c1-120 | tr '\n' '|')"
cp progress.txt $R/ 2>/dev/null; o=$(ls -td fd/out_* | head -1); cp -r $o $R/
echo "load_core /media/fat/menu.rbf" > /dev/MiSTer_cmd; sleep 15
for f in MiSTer.ini config/MacG3.s0 config/MacG3.s1 config/MacG3.s2 config/MacG3.s3 config/MacG3.CFG; do
  [ -e $B/$(basename $f) ] && cp -p $B/$(basename $f) /media/fat/$f; done; sync
(cd /media/fat && md5sum MiSTer.ini config/MacG3.s? config/MacG3.CFG 2>/dev/null) > $R/after.md5
cmp -s $R/before.md5 $R/after.md5 && log "$T: restored, md5 = before, core $(cat /tmp/CORENAME)" || log "$T: md5 DIFF after restore"
echo done > $R/DONE
