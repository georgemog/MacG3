#!/bin/sh
# Hires video: kit core install (docs/hires.md). NOT run without the user's OK (given 2026-12-07 "Install hires as kit").
# Run on each board under board.lock:  flock /media/fat/macg3/board.lock sh /media/fat/macg3/hireskit/hires_install.sh
# Installs core b8db5f20 (main ff4d211 = RTL add5ee0: OSD monitor sense, pixel clock from the Rage Pro PLL, full-rate
# scanout FIFO, DBDMA pick timing fix) as standard, replacing a122f61c. Only the core changes: firmware (j5 343e0c41),
# g3disk, run_main.sh, mmidle.so, macg3_net, MacG3.txt not touched. Default OSD monitor = 13" RGB 640x480 (status 0).
# Staged rbf: hireskit/MacG3_hires.rbf (this folder).
# Restore: backup/MacG3_a122f61c.rbf -> _Computer/MacG3.rbf, MGLs from backup/mgl_c833ec0/.
set -e
M=/media/fat/macg3; cd $M
NEW=b8db5f201171b6e99d73b0c6b3198b04; OLD=a122f61c6c129888c146b0e425dfaace
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(md hireskit/MacG3_hires.rbf)" = $NEW ] || { echo "staged rbf bad"; exit 1; }
main/g3core stop > /dev/null 2>&1 || true
main/g3core status | head -1 | grep -q STOPPED || { echo "core #1 not STOPPED"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLD ] || { echo "_Computer rbf not a122f61c"; exit 1; }
grep -q 'macg3/main/MacG3_c833ec0' main/macg3_main_*.mgl || { echo "kit MGLs not on MacG3_c833ec0"; exit 1; }
[ -f backup/MacG3_a122f61c.rbf ] || cp /media/fat/_Computer/MacG3.rbf backup/MacG3_a122f61c.rbf
[ "$(md backup/MacG3_a122f61c.rbf)" = $OLD ] || { echo "rbf backup bad"; exit 1; }
mkdir -p backup/mgl_c833ec0; cp main/macg3_main_*.mgl backup/mgl_c833ec0/
cp hireskit/MacG3_hires.rbf main/MacG3_add5ee0.rbf.new; [ "$(md main/MacG3_add5ee0.rbf.new)" = $NEW ]; mv main/MacG3_add5ee0.rbf.new main/MacG3_add5ee0.rbf
cp hireskit/MacG3_hires.rbf /media/fat/_Computer/MacG3.rbf.new; [ "$(md /media/fat/_Computer/MacG3.rbf.new)" = $NEW ]; mv /media/fat/_Computer/MacG3.rbf.new /media/fat/_Computer/MacG3.rbf
for f in main/macg3_main_*.mgl; do sed -i 's#macg3/main/MacG3_c833ec0#macg3/main/MacG3_add5ee0#' $f; done
echo "$(date +%F): _Computer/MacG3.rbf a122f61c -> b8db5f20 (hires video, main ff4d211, RTL add5ee0), also main/MacG3_add5ee0.rbf; kit MGLs main/macg3_main_*.mgl -> MacG3_add5ee0 (old in backup/mgl_c833ec0/). Previous: MacG3_a122f61c.rbf here, main/MacG3_c833ec0.rbf kept." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_add5ee0.rbf backup/MacG3_a122f61c.rbf main/jitrom.bin
grep -h rbf main/macg3_main_*.mgl
echo "$(date +%T) install done"
