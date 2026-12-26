#!/bin/sh
# jaguar-followups kit install (merge 6624f89). User OK 2026-12-26 "Implement 1 and 3".
#   _Computer/MacG3.rbf 04089f83 -> 4ed06e33 (macg3_blk CFG bit2 media change; also main/MacG3_4ed06e33.rbf)
#   main/g3disk         e7f62edb -> e57b48df (--cd-slot: follows the OSD CD slot, CFG bit2 on a change)
#   main/run_main.sh    8e9d7fd4 -> 171487b6 (names with spaces; passes --cd-slot)
#   main/jitrom.bin     895b2ae2 -> 0796417e (jit/0291: AltiVec opcodes illegal without AltiVec);
#   main/jitromls_nv1.bin 73305af2 (its lock-step build; jr/boot_lockstep.sh default untouched)
# MiSTer_MacG3, launcher, nvram files untouched.
# Run on each board under board.lock, with any core but MacG3 loaded:
#   flock -n /media/fat/macg3/board.lock sh /media/fat/macg3/fukit/fukit_install.sh
# Staged in fukit/: MacG3_4ed06e33.rbf, g3disk, run_main.sh, jitrom_nv1.bin, jitromls_nv1.bin.
# Restore (another core loaded): backup/fukit_20261226/{MacG3_04089f83.rbf -> _Computer/MacG3.rbf,
#   g3disk run_main.sh jitrom.bin -> main/, mgl/* -> main/}.
set -e
M=/media/fat/macg3; cd $M; F=fukit; B=backup/fukit_20261226
md() { md5sum < "$1" | cut -c1-32; }
NEWC=4ed06e33def557e824e03f63c0bd4e73; OLDC=04089f83c5a8b06e1d85f9796a29df6d
NEWD=e57b48dfe24c3d37332d367b65657a68; OLDD=e7f62edb
NEWR=171487b65292163db9638de60a136c1e; OLDR=8e9d7fd4
NEWJ=0796417e60adce6807659d4e8510630e; OLDJ=895b2ae2
NEWL=73305af25f49ad943a3ad54b7d98f51f
echo "$(date +%T) got lock on $(hostname)"
[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || { echo "MacG3 core loaded: load another core first"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md $F/MacG3_4ed06e33.rbf)" = $NEWC ] || { echo "staged rbf bad"; exit 1; }
[ "$(md $F/g3disk)" = $NEWD ] || { echo "staged g3disk bad"; exit 1; }
[ "$(md $F/run_main.sh)" = $NEWR ] || { echo "staged run_main.sh bad"; exit 1; }
[ "$(md $F/jitrom_nv1.bin)" = $NEWJ ] || { echo "staged jitrom bad"; exit 1; }
[ "$(md $F/jitromls_nv1.bin)" = $NEWL ] || { echo "staged jitromls bad"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLDC ] || { echo "_Computer rbf not 04089f83"; exit 1; }
case "$(md main/g3disk)" in $OLDD*) ;; *) echo "main/g3disk not $OLDD"; exit 1;; esac
case "$(md main/run_main.sh)" in $OLDR*) ;; *) echo "main/run_main.sh not $OLDR"; exit 1;; esac
case "$(md main/jitrom.bin)" in $OLDJ*) ;; *) echo "main/jitrom.bin not $OLDJ"; exit 1;; esac
MGLS=$(grep -l 'macg3/main/MacG3_04089f83' main/*.mgl) || { echo "no kit MGL on MacG3_04089f83"; exit 1; }
mkdir -p $B/mgl
[ -f $B/MacG3_04089f83.rbf ] || cp /media/fat/_Computer/MacG3.rbf $B/MacG3_04089f83.rbf
[ "$(md $B/MacG3_04089f83.rbf)" = $OLDC ] || { echo "rbf backup bad"; exit 1; }
for f in g3disk run_main.sh jitrom.bin; do
  [ -f $B/$f ] || cp -p main/$f $B/$f
  cmp -s main/$f $B/$f || { echo "backup $f bad"; exit 1; }; done
cp $MGLS $B/mgl/
inst() { cp "$1" "$2.new"; [ "$(md "$2.new")" = "$3" ] || { echo "copy bad $2"; exit 1; }; mv "$2.new" "$2"; }
inst $F/MacG3_4ed06e33.rbf main/MacG3_4ed06e33.rbf $NEWC
inst $F/MacG3_4ed06e33.rbf /media/fat/_Computer/MacG3.rbf $NEWC
inst $F/g3disk main/g3disk $NEWD
inst $F/run_main.sh main/run_main.sh $NEWR
inst $F/jitrom_nv1.bin main/jitrom.bin $NEWJ
inst $F/jitromls_nv1.bin main/jitromls_nv1.bin $NEWL
for f in $MGLS; do sed -i 's#macg3/main/MacG3_04089f83#macg3/main/MacG3_4ed06e33#' $f; done
echo "$(date +%F): jaguar-followups kit: _Computer/MacG3.rbf 04089f83 -> 4ed06e33 (CD media change, also main/MacG3_4ed06e33.rbf), main/g3disk e7f62edb -> e57b48df, main/run_main.sh 8e9d7fd4 -> 171487b6, main/jitrom.bin 895b2ae2 -> 0796417e (jit/0291), main/jitromls_nv1.bin 73305af2, kit MGLs $(echo $MGLS | tr '\n' ' ')-> MacG3_4ed06e33. Old ones in $B/." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_4ed06e33.rbf main/g3disk main/run_main.sh main/jitrom.bin main/jitromls_nv1.bin main/MiSTer_MacG3
grep -H rbf $MGLS
echo "$(date +%T) install done"
