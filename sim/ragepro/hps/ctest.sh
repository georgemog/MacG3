#!/bin/sh
# ctest.sh TAG -- Rage Pro 3D capture path, end to end at the OF prompt: hold board.lock, load the kit core,
# start r3dd (zeroes the 256 KB target at VRAM+4 MB), run_main OS X profile with the test firmware and
# OFCMD (no boot: the scratch MacOSJaguar_ati.img is attached but never read), type of3d.fs at the OF prompt,
# dump the ring header and the target VRAM, stop everything, back to the Menu core.
T=$1; J=/media/fat/macg3/gl3d; R=$J/res/$T; mkdir -p $R
G=/media/usb0/games/MacG3
exec 9>>/media/fat/macg3/board.lock; flock -n 9 || { echo "board.lock busy" > $R/out; exit 3; }
log() { echo "$(date +%T) $*" >> $R/out; }
printf "<mistergamedescription>\n\t<rbf>_Computer/MacG3</rbf>\n</mistergamedescription>\n" > $J/core.mgl
if [ "$(cat /tmp/CORENAME)" != MacG3 ]; then echo "load_core $J/core.mgl" > /dev/MiSTer_cmd; sleep 20; fi
log "core $(cat /tmp/CORENAME)"
cp /media/fat/macg3/jagati/nvram_jag.master $J/nvram.bin
cd /media/fat/macg3/main || exit 1
env NOLOAD=1 MGL=- MMIDLE=0 OS=osx IMGOVR=$G/MacOSJaguar_ati.img BOOT=hd NET=0 PRAM=$J/pram.bin NVSAVE=0 \
    NVF=$J/nvram.bin SECS=900 MAXBOOTS=1 SHUTDOWN=0 OFCMD="0 drop" FW=$J/fw_r3d.bin \
    sh run_main.sh > $R/run_main.out 2>&1 &
RM=$!
i=0; while ! grep -q "0 drop sent" $R/run_main.out && [ $i -lt 400 ]; do sleep 1; i=$((i+1)); done
log "OF ready after ${i}s"
$J/r3dd -v -z 400000:40000 > $R/r3dd.log 2>&1 &
RD=$!
sleep 2
B0=$(devmem 0x3A100024 32); B2=$(devmem 0x3A100028 32)
RB=$(printf %x $(( B0 + 0x7FF800 )))
[ $((B0)) -ne 0 ] || { log "BAR0 not snooped: no typing"; B0=; }
log "snooped BAR0 $B0 BAR2 $B2 -> regbase $RB; epoch $(devmem 0x3A100004 32) hps ack $(devmem 0x3A100044 32)"
sed "s/REGBASE/$RB/g" $J/of3d.fs > $R/of3d.fs
[ -n "$B0" ] && while IFS= read -r L; do
  s=$L; while [ -n "$s" ]; do printf "%s" "${s%"${s#?}"}" > /dev/ttyS1; s=${s#?}; sleep 0.12; done
  printf "\r" > /dev/ttyS1; sleep 3
  log "typed: $(echo "$L" | cut -c1-60)"
done < $R/of3d.fs
sleep 10
for w in 0 1 2 3 4 5 6 7 8 9 10 16 17 18 19 20 21; do echo "w$w $(devmem $((0x3A100000 + 4 * w)) 32)"; done > $R/ring.txt
./memdump 0x3C400000 40000 $R/vram.bin >> $R/out 2>&1
kill $RD; sleep 1
kill $RM; wait $RM   # run_main's EXIT trap stops its readers and g3disk; nothing may touch the bridges at the core load
./g3core stop >> $R/out 2>&1; ./g3core status | head -1 >> $R/out
i=0; while ps w | grep -v grep | grep -qE "g3disk|g3core|r3dd|run_main"; do sleep 1; i=$((i+1)); [ $i -gt 60 ] && { log "helpers still running: no core load"; ps w >> $R/out; exit 4; }; done
cp tty.*.log run.*.log $R/ 2>/dev/null
echo "load_core /media/fat/menu.rbf" > /dev/MiSTer_cmd
log done
