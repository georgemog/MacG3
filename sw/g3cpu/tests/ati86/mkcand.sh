#!/bin/sh
# mkcand.sh KIT.img NAME [FOLDER=]FILE.bin... : copy of KIT.img (plain HFS, hfsutils partition 1 "Mac OS 8.6") with
# the MacBinary files added (hcopy -m: type/creator/both forks); FOLDER = a System Folder subfolder (default
# Extensions). Then the sector patch against KIT.img in patch_NAME/ (list.txt + chunks, for ../speedo/apply_sectors.sh).
set -e
K=$1; N=$2; shift 2
cp "$K" cand_$N.img
hmount cand_$N.img 1 >/dev/null
for a in "$@"; do
  case $a in *=*) d=${a%%=*}; f=${a#*=};; *) d=Extensions; f=$a;; esac
  hcopy -m "$f" ":System Folder:$d:"
done
hls ":System Folder:Extensions:" | grep -i -E 'ati|imac' || true
humount
rm -rf patch_$N; python3 -I "$(dirname "$0")/secdiff.py" "$K" cand_$N.img patch_$N
cp "$(dirname "$0")/../speedo/apply_sectors.sh" patch_$N/
echo "$N $(md5 -q "$K") $(md5 -q cand_$N.img)" | tee patch_$N/md5.txt
