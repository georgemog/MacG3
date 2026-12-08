#!/bin/sh
# CD-ROM boot / saved OSD settings / RAM size: kit install (docs/cdrom_boot.md). User OK 2026-12-08 "Merge + install".
# Run on each board under board.lock:  flock /media/fat/macg3/board.lock sh /media/fat/macg3/cdkit/cdkit_install.sh
# Installs core 3245a5f7 (main 64f2de5, RTL f121336: seam v3.10 OSD register, OSD Boot from/RAM, CD eject/media
# change, DIMM SPD = RAM size) replacing b8db5f20; run_main.sh (CD=/BOOT=, OSD RAM/boot device, xPRAM startup device),
# g3core (seam OSD decode), new main/xpram_beige.bin. Firmware, g3disk, mmidle.so, macg3_net, MacG3.txt untouched.
# Staged in cdkit/: MacG3_cd.rbf, run_main.sh, g3core, xpram_beige.bin.
# Restore: backup/cdkit_20261208/* back (rbf -> _Computer/MacG3.rbf, mgl/ -> main/, run_main.sh, g3core), rm main/xpram_beige.bin.
set -e
M=/media/fat/macg3; cd $M; S=cdkit; B=backup/cdkit_20261208
NEW=3245a5f727f47a831407db64f2883d11; OLD=b8db5f201171b6e99d73b0c6b3198b04
NRUN=61917ba599fe40e94df50393f0feba69; NG3=e69243f5618acefb66bf1cadc7e1d039; NXP=a985cde7807727dfaafd880b61339959
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(md $S/MacG3_cd.rbf)" = $NEW ] || { echo "staged rbf bad"; exit 1; }
[ "$(md $S/run_main.sh)" = $NRUN ] || { echo "staged run_main bad"; exit 1; }
[ "$(md $S/g3core)" = $NG3 ] || { echo "staged g3core bad"; exit 1; }
[ "$(md $S/xpram_beige.bin)" = $NXP ] || { echo "staged xpram bad"; exit 1; }
main/g3core stop > /dev/null 2>&1 || true
main/g3core status | head -1 | grep -q STOPPED || { echo "core #1 not STOPPED"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLD ] || { echo "_Computer rbf not b8db5f20"; exit 1; }
grep -q 'macg3/main/MacG3_add5ee0' main/macg3_main_*.mgl || { echo "kit MGLs not on MacG3_add5ee0"; exit 1; }
mkdir -p $B/mgl
[ -f $B/MacG3_b8db5f20.rbf ] || cp /media/fat/_Computer/MacG3.rbf $B/MacG3_b8db5f20.rbf
[ "$(md $B/MacG3_b8db5f20.rbf)" = $OLD ] || { echo "rbf backup bad"; exit 1; }
[ -f $B/run_main.sh ] || cp main/run_main.sh $B/run_main.sh
[ -f $B/g3core ] || cp main/g3core $B/g3core
cmp -s $B/run_main.sh main/run_main.sh && cmp -s $B/g3core main/g3core || { echo "backup of run_main/g3core differs"; exit 1; }
cp main/macg3_main_*.mgl $B/mgl/
inst() { cp "$1" "$2.new"; [ "$(md "$2.new")" = "$3" ] || { echo "copy bad $2"; exit 1; }; mv "$2.new" "$2"; }
inst $S/MacG3_cd.rbf main/MacG3_f121336.rbf $NEW
inst $S/MacG3_cd.rbf /media/fat/_Computer/MacG3.rbf $NEW
inst $S/run_main.sh main/run_main.sh $NRUN
inst $S/g3core main/g3core $NG3; chmod +x main/g3core main/run_main.sh
inst $S/xpram_beige.bin main/xpram_beige.bin $NXP
for f in main/macg3_main_*.mgl; do sed -i 's#macg3/main/MacG3_add5ee0#macg3/main/MacG3_f121336#' $f; done
echo "$(date +%F): CD boot kit (main 64f2de5): _Computer/MacG3.rbf b8db5f20 -> 3245a5f7 (RTL f121336, also main/MacG3_f121336.rbf), kit MGLs -> MacG3_f121336, run_main.sh e9582234 -> $(echo $NRUN | cut -c1-8), g3core 14ae8b1b -> e69243f5, new main/xpram_beige.bin. Old ones in $B/." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_f121336.rbf main/run_main.sh main/g3core main/xpram_beige.bin main/jitrom.bin
grep -h rbf main/macg3_main_*.mgl | sort -u
echo "$(date +%T) install done"
