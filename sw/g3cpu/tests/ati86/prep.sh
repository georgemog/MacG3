#!/bin/sh
# prep.sh NAME : (run under flock /media/fat/macg3/board.lock) test image = kit 8.6 disk copy + patch_NAME, written to
# whichever of ati86_a.img / ati86_b.img is not open (Main_MiSTer keeps the last MGL's image open after a run).
# Prints the chosen letter on the last-but-one line. The kit disk is only read. md5 of the copy must equal
# patch_NAME/md5.txt field 2 (kit at patch time) before the patch and field 3 after it (apply_sectors.sh checks both).
D=/media/fat/macg3/ati86; G=/media/usb0/games/MacG3; N=$1
[ -f $D/patch_$N/list.txt ] || { echo "no patch_$N"; exit 1; }
isopen() { for p in /proc/[0-9]*/fd/*; do [ "$(readlink $p 2>/dev/null)" = "$1" ] && return 0; done; return 1; }
for L in a b; do T=$G/ati86_$L.img; isopen $T || break; T=; done
[ -n "$T" ] || { echo "both test images open"; exit 1; }
set -- $(cat $D/patch_$N/md5.txt)
cp $G/macos86_scsi.img $T && sync && echo 3 > /proc/sys/vm/drop_caches || exit 1
echo $L > $D/cur
sh $D/patch_$N/apply_sectors.sh $T $2 $3
