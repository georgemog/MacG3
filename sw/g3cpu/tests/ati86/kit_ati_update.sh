#!/bin/sh
# kit_ati_update.sh [PRISTINE=1] [GO=1] : add "ATI Graphics Accelerator" (Mac OS 8.6 CD/full install, 3.8.9) to the
# Mac OS 8.6 kit disk on MiSTer2 (/media/usb0/games/MacG3/macos86_scsi.img, plain HFS) and, with PRISTINE=1, to its
# .pristine (the RESTORE=1 / RESTORE=cow source). docs/ati_86.md. PREPARED, NOT RUN: needs the user's OK.
#
# Runs on the Mac (hfsutils, python3, macbinary encode). Per target image:
#   1. under board.lock: drop_caches, md5, gzip the image to the Mac; md5 checked on the Mac.
#   2. on the Mac: hcopy -m the MacBinary file into :System Folder:Extensions: of a copy (mkcand.sh), sector patch.
#   3. patch to the board (/media/fat/macg3/ati86/kit_<img>/).
#   4. under board.lock, refused while run_main.sh / g3core runs (no guest): md5 must still be the step-1 md5;
#      backup <img>.pre_ati (cp, drop_caches, md5 = before); dd the sector runs; sync, drop_caches; md5 = expected.
# Without GO=1 it stops after step 3 (dry run: patch built and staged, nothing on the board changed).
# Undo: guest stopped, under the lock: cp <img>.pre_ati <img> (md5 in kit_<img>/md5.txt field 2).
set -e
H=root@192.168.1.98; G=/media/usb0/games/MacG3; B=/media/fat/macg3/ati86; L=/media/fat/macg3/board.lock
W=$(cd "$(dirname "$0")"; pwd); WD=${WD:-$HOME/Development/ati86/kit}; mkdir -p "$WD"; cd "$WD"
SRC=${SRC:-$HOME/Development/ati86/mb/ATI Graphics Accelerator.bin}   # macbinary encode of the full 8.6 disk's file
[ -s "$SRC" ] || { echo "no $SRC (macbinary encode from macos86_full.img:System Folder:Extensions)"; exit 1; }
T="macos86_scsi.img"; [ "$PRISTINE" = 1 ] && T="$T macos86_scsi.img.pristine"
for I in $T; do
  echo "== $I"
  ssh -o BatchMode=yes $H "cd $G && flock $L sh -c 'echo 3 > /proc/sys/vm/drop_caches; md5sum $I >&2; gzip -1 -c $I'" \
    2> "$I.md5" | gunzip > "$I"
  b=$(cut -c1-32 "$I.md5"); [ "$(md5 -q "$I")" = "$b" ] || { echo "pull md5 mismatch"; exit 1; }
  sh "$W/mkcand.sh" "$I" k "$SRC" > mk.log; tail -1 mk.log
  set -- $(cat patch_k/md5.txt); [ "$2" = "$b" ] || exit 1; a=$3
  rm -rf "kit_$I"; mv patch_k "kit_$I"; rm -f cand_k.img
  ssh -o BatchMode=yes $H "rm -rf $B/kit_$I; mkdir -p $B/kit_$I"
  COPYFILE_DISABLE=1 tar cf - -C "kit_$I" . | ssh -o BatchMode=yes $H "cd $B/kit_$I && tar xf - 2>/dev/null; ls | wc -l"
  echo "$I: before $b after $a (staged in $B/kit_$I)"
  [ "$GO" = 1 ] || continue
  ssh -o BatchMode=yes $H "flock $L sh -c '
    ps w | grep -v grep | grep -q -E \"run_main.sh|g3core run\" && { echo \"guest running: refused\"; exit 1; }
    cd $G; m=\$(md5sum < $I | cut -c1-32); [ \$m = $b ] || { echo \"$I changed since the pull (\$m): refused\"; exit 1; }
    cp $I $I.pre_ati && sync && echo 3 > /proc/sys/vm/drop_caches
    [ \$(md5sum < $I.pre_ati | cut -c1-32) = $b ] || { echo \"backup md5 mismatch: refused\"; exit 1; }
    while read f s n; do dd if=$B/kit_$I/\$f of=$I bs=512 seek=\$s count=\$n conv=notrunc 2>/dev/null || exit 1; done < $B/kit_$I/list.txt
    sync; echo 3 > /proc/sys/vm/drop_caches; m=\$(md5sum < $I | cut -c1-32)
    [ \$m = $a ] && echo \"$I updated: \$m (backup $I.pre_ati $b)\" || { echo \"AFTER MISMATCH \$m: restore from $I.pre_ati\"; exit 1; }'"
done
