#!/bin/sh
# apply.sh IMG EXPECT_BEFORE_MD5 EXPECT_AFTER_MD5 : write chunks from list.txt (512-byte sectors) into IMG
cd "$(dirname "$0")" || exit 1
IMG=$1
for p in /proc/[0-9]*/fd/*; do [ "$(readlink $p 2>/dev/null)" = "$IMG" ] && { echo "image open by $p"; exit 1; }; done
grep -l "$(basename $IMG)" /media/fat/macg3/launch/*.mgl /media/fat/macg3/main/*.mgl 2>/dev/null | head -3
b=$(md5sum < $IMG | cut -c1-32); echo "before $b"; [ "$b" = "$2" ] || { echo "md5 mismatch, abort"; exit 1; }
while read f s n; do dd if=$f of=$IMG bs=512 seek=$s count=$n conv=notrunc 2>/dev/null || exit 1; done < list.txt
sync; a=$(md5sum < $IMG | cut -c1-32); echo "after $a"; [ "$a" = "$3" ] && echo OK || echo "AFTER MISMATCH"
