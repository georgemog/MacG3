#!/bin/sh
# Rage Pro cursor-line fix: kit core install (docs/phase5.md "Cursor at the top edge"). NOT run without the user's OK.
# Run on each board under board.lock:  flock /media/fat/macg3/board.lock sh /media/fat/macg3/rpline/rpcur_install.sh
# Installs core a122f61c (main 48501ecf RTL = bbb1504 + disk DDR block engine seam v3.9, plus ragepro_crtc.v c833ec0:
# cursor row index ignores CUR_VERT_OFF) as standard, replacing 48501ecf. Only the core changes: firmware,
# g3disk, run_main.sh, mmidle.so and macg3_net are not touched. Staged rbf: rpline/MacG3_rpcur.rbf (this folder).
# Restore: backup/MacG3_48501ecf.rbf -> _Computer/MacG3.rbf, MGLs from backup/mgl_bbb1504/.
set -e
M=/media/fat/macg3; cd $M
NEW=a122f61c6c129888c146b0e425dfaace; OLD=48501ecf537cf3bbe93253ff973c8e40
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(md rpline/MacG3_rpcur.rbf)" = $NEW ] || { echo "staged rbf bad"; exit 1; }
main/g3core stop > /dev/null 2>&1 || true
main/g3core status | head -1 | grep -q STOPPED || { echo "core #1 not STOPPED"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLD ] || { echo "_Computer rbf not 48501ecf"; exit 1; }
grep -q 'macg3/main/MacG3_bbb1504' main/macg3_main_*.mgl || { echo "kit MGLs not on MacG3_bbb1504"; exit 1; }
[ -f backup/MacG3_48501ecf.rbf ] || cp /media/fat/_Computer/MacG3.rbf backup/MacG3_48501ecf.rbf
[ "$(md backup/MacG3_48501ecf.rbf)" = $OLD ] || { echo "rbf backup bad"; exit 1; }
mkdir -p backup/mgl_bbb1504; cp main/macg3_main_*.mgl backup/mgl_bbb1504/
cp rpline/MacG3_rpcur.rbf main/MacG3_c833ec0.rbf.new; [ "$(md main/MacG3_c833ec0.rbf.new)" = $NEW ]; mv main/MacG3_c833ec0.rbf.new main/MacG3_c833ec0.rbf
cp rpline/MacG3_rpcur.rbf /media/fat/_Computer/MacG3.rbf.new; [ "$(md /media/fat/_Computer/MacG3.rbf.new)" = $NEW ]; mv /media/fat/_Computer/MacG3.rbf.new /media/fat/_Computer/MacG3.rbf
for f in main/macg3_main_*.mgl; do sed -i 's#macg3/main/MacG3_bbb1504#macg3/main/MacG3_c833ec0#' $f; done
echo "$(date +%F): _Computer/MacG3.rbf 48501ecf -> a122f61c (Rage Pro cursor top-edge fix, RTL commit c833ec0 on bbb1504), also main/MacG3_c833ec0.rbf; kit MGLs main/macg3_main_*.mgl -> MacG3_c833ec0 (old in backup/mgl_bbb1504/). Previous: MacG3_48501ecf.rbf here, main/MacG3_bbb1504.rbf kept." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_c833ec0.rbf backup/MacG3_48501ecf.rbf
grep -h rbf main/macg3_main_*.mgl
echo "$(date +%T) install done"
