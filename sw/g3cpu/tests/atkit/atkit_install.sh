#!/bin/sh
# ATAPI CD-ROM kit install (docs/cdrom_boot.md). User OK 2026-12-09 "Merge the branch and install cores".
# Run on each board under board.lock:  flock /media/fat/macg3/board.lock sh /media/fat/macg3/atkit/atkit_install.sh
# Installs core 0704cd22 (main b250616, RTL e2a6101, fitter seed 6: ATAPI CD-ROM on IDE1, seam v3.11 CFG, OSD CD-ROM
# bus) replacing 3245a5f7; run_main.sh (CDBUS=scsi|ide1, OS=osx BOOT=cd from the ATAPI CD); g3core (seam CFG decode).
# Firmware, g3disk, xpram_beige.bin, mmidle.so, macg3_net, MacG3.txt untouched.
# Staged in atkit/: MacG3_cd.rbf, run_main.sh, g3core.
# Restore: backup/atkit_20261209/* back (rbf -> _Computer/MacG3.rbf, mgl/ -> main/, run_main.sh, g3core).
set -e
M=/media/fat/macg3; cd $M; S=atkit; B=backup/atkit_20261209
NEW=0704cd225119abbc1c3cca9e7f4d8ef0; OLD=3245a5f727f47a831407db64f2883d11
NRUN=6b16019b0a6ff512e5385a8c7e6f4a99; NG3=281046e889af6c93bb0553e617083e3a
ORUN=61917ba599fe40e94df50393f0feba69; OG3=e69243f5618acefb66bf1cadc7e1d039
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(md $S/MacG3_cd.rbf)" = $NEW ] || { echo "staged rbf bad"; exit 1; }
[ "$(md $S/run_main.sh)" = $NRUN ] || { echo "staged run_main bad"; exit 1; }
[ "$(md $S/g3core)" = $NG3 ] || { echo "staged g3core bad"; exit 1; }
main/g3core stop > /dev/null 2>&1 || true
main/g3core status | head -1 | grep -q STOPPED || { echo "core #1 not STOPPED"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLD ] || { echo "_Computer rbf not 3245a5f7"; exit 1; }
[ "$(md main/run_main.sh)" = $ORUN ] || { echo "main/run_main.sh not 61917ba5"; exit 1; }
[ "$(md main/g3core)" = $OG3 ] || { echo "main/g3core not e69243f5"; exit 1; }
grep -q 'macg3/main/MacG3_f121336' main/macg3_main_*.mgl || { echo "kit MGLs not on MacG3_f121336"; exit 1; }
mkdir -p $B/mgl
[ -f $B/MacG3_3245a5f7.rbf ] || cp /media/fat/_Computer/MacG3.rbf $B/MacG3_3245a5f7.rbf
[ "$(md $B/MacG3_3245a5f7.rbf)" = $OLD ] || { echo "rbf backup bad"; exit 1; }
[ -f $B/run_main.sh ] || cp main/run_main.sh $B/run_main.sh
[ -f $B/g3core ] || cp main/g3core $B/g3core
[ "$(md $B/run_main.sh)" = $ORUN ] && [ "$(md $B/g3core)" = $OG3 ] || { echo "backup of run_main/g3core bad"; exit 1; }
cp main/macg3_main_*.mgl $B/mgl/
inst() { cp "$1" "$2.new"; [ "$(md "$2.new")" = "$3" ] || { echo "copy bad $2"; exit 1; }; mv "$2.new" "$2"; }
inst $S/MacG3_cd.rbf main/MacG3_e2a6101.rbf $NEW
inst $S/MacG3_cd.rbf /media/fat/_Computer/MacG3.rbf $NEW
inst $S/run_main.sh main/run_main.sh $NRUN
inst $S/g3core main/g3core $NG3; chmod +x main/g3core main/run_main.sh
for f in main/macg3_main_*.mgl; do sed -i 's#macg3/main/MacG3_f121336#macg3/main/MacG3_e2a6101#' $f; done
echo "$(date +%F): ATAPI kit (main b250616): _Computer/MacG3.rbf 3245a5f7 -> 0704cd22 (RTL e2a6101, seed 6, also main/MacG3_e2a6101.rbf), kit MGLs -> MacG3_e2a6101, run_main.sh 61917ba5 -> 6b16019b, g3core e69243f5 -> 281046e8. Old ones in $B/." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_e2a6101.rbf main/run_main.sh main/g3core main/xpram_beige.bin main/jitrom.bin
grep -h rbf main/macg3_main_*.mgl | sort -u
echo "$(date +%T) install done"
