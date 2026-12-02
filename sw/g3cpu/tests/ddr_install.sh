#!/bin/sh
# disk-ddr kit install (docs/disk_ddr.md phase 2). NOT run without the user's OK.
# Run on each board under board.lock:  flock /media/fat/macg3/board.lock sh /media/fat/macg3/ddr/ddrinstall.sh
# Installs core 48501ecf (main eae4966 RTL + disk DDR block engine, seam v3.9) as standard, replacing 5da5003c,
# plus g3disk (--ddr, 100 ms spin default) and run_main.sh with DISK=ddr default (DISK=hps = old hps_io path; an
# older core falls back to hps_io by itself). macg3_net is not touched. Staged files in ../ddr/ (this folder).
# Restore: backup/MacG3_5da5003c.rbf -> _Computer/MacG3.rbf, MGLs from backup/mgl_eae4966/, run_main/g3disk from backup/.
set -e
M=/media/fat/macg3; cd $M
NEW=48501ecf537cf3bbe93253ff973c8e40; OLD=5da5003cd6f77a8d76c46c78bdf23ef3
GD=e7f62edb422af8004953c018d89dabaf; RM=d34c658e21c6bafaf092e6ef9a7e9aeb; RMOLD=036f128521f9b6a22360712463412849
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(md ddr/MacG3_ddr.rbf)" = $NEW ] || { echo "staged rbf bad"; exit 1; }
[ "$(md ddr/g3disk.inst)" = $GD ] || { echo "staged g3disk bad"; exit 1; }
[ "$(md ddr/run_main.inst)" = $RM ] || { echo "staged run_main bad"; exit 1; }
main/g3core stop > /dev/null 2>&1 || true
main/g3core status | head -1 | grep -q STOPPED || { echo "core #1 not STOPPED"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLD ] || { echo "_Computer rbf not 5da5003c"; exit 1; }
[ "$(md main/run_main.sh)" = $RMOLD ] || { echo "kit run_main not 036f1285"; exit 1; }
[ -f backup/MacG3_5da5003c.rbf ] || cp /media/fat/_Computer/MacG3.rbf backup/MacG3_5da5003c.rbf
[ "$(md backup/MacG3_5da5003c.rbf)" = $OLD ] || { echo "rbf backup bad"; exit 1; }
mkdir -p backup/mgl_eae4966; cp main/macg3_main_*.mgl backup/mgl_eae4966/
cp main/run_main.sh backup/run_main_036f1285.sh
[ -e main/g3disk ] && cp main/g3disk backup/g3disk.pre_ddr
cp ddr/MacG3_ddr.rbf main/MacG3_bbb1504.rbf.new; [ "$(md main/MacG3_bbb1504.rbf.new)" = $NEW ]; mv main/MacG3_bbb1504.rbf.new main/MacG3_bbb1504.rbf
cp ddr/MacG3_ddr.rbf /media/fat/_Computer/MacG3.rbf.new; [ "$(md /media/fat/_Computer/MacG3.rbf.new)" = $NEW ]; mv /media/fat/_Computer/MacG3.rbf.new /media/fat/_Computer/MacG3.rbf
for f in main/macg3_main_*.mgl; do sed -i 's#macg3/main/MacG3_eae4966#macg3/main/MacG3_bbb1504#' $f; done
cp ddr/g3disk.inst main/g3disk.new; [ "$(md main/g3disk.new)" = $GD ]; chmod +x main/g3disk.new; mv main/g3disk.new main/g3disk
cp ddr/run_main.inst main/run_main.sh.new; [ "$(md main/run_main.sh.new)" = $RM ]; mv main/run_main.sh.new main/run_main.sh
echo "$(date +%F): _Computer/MacG3.rbf 5da5003c -> 48501ecf (disk DDR block engine, seam v3.9; RTL commit bbb1504), also main/MacG3_bbb1504.rbf; kit MGLs main/macg3_main_*.mgl -> MacG3_bbb1504 (old in backup/mgl_eae4966/); main/g3disk e7f62edb (--ddr, spin 100 ms); main/run_main.sh 036f1285 -> d34c658e (DISK=ddr default, DISK=hps opt-out). Previous: MacG3_5da5003c.rbf, run_main_036f1285.sh, g3disk.pre_ddr here." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_bbb1504.rbf main/g3disk main/run_main.sh backup/MacG3_5da5003c.rbf
grep -h rbf main/macg3_main_*.mgl
echo "$(date +%T) install done"
