#!/bin/sh
# Core #1 board check (docs/boards.md): fw_hello, run-tests 11/11 (interpreter + JIT), test_bench JIT MIPS,
# ROM -> OF `ok` on ttyS1, each in LE and BE8. Files in /media/fat/macg3/core1 (g3mem.ko for THIS kernel, g3core,
# le/ be8/ firmware, img/), ROM + NVRAM from ../p3b. Needs the MacG3 core loaded (never the Menu core).
#   cd /media/fat/macg3/core1 && flock /media/fat/macg3/board.lock ./core1_check.sh > check.log 2>&1
# cpu1: taken offline by hotplug if online (and given back at the end); under maxcpus=1 it is never online.
# env: ONLY="hello tests bench rom" subset, ROMSECS (default 45)
cd /media/fat/macg3/core1 || exit 1
G=./g3core; ONLY=${ONLY:-"hello tests bench rom"}
[ "$(cat /tmp/CORENAME)" = MacG3 ] || { echo "MacG3 core not loaded: $(cat /tmp/CORENAME)"; exit 1; }
echo "== $(uname -r) $(date) cmdline: $(cat /proc/cmdline)"
HOT=0
if [ "$(cat /sys/devices/system/cpu/cpu1/online)" = 1 ]; then echo 0 > /sys/devices/system/cpu/cpu1/online; HOT=1; fi
echo "== cpus online $(cat /sys/devices/system/cpu/online) (hotplug=$HOT)"
lsmod | grep -q '^g3mem' || insmod ./g3mem.ko || exit 1
for o in le be8; do
  case " $ONLY " in *" hello "*)
    echo "== hello $o"; $G run $o/fw_hello.bin --wait --timeout 5 2>&1 | tail -3; $G stop >/dev/null 2>&1 ;; esac
  case " $ONLY " in *" tests "*)
    echo "== run-tests $o interpreter"; $G run-tests $o/g3cpu_fw_testelf.bin img 2>&1 | tail -2
    echo "== run-tests $o JIT"; $G run-tests $o/g3cpu_fw_jit.bin img 2>&1 | tail -2 ;; esac
  case " $ONLY " in *" bench "*)
    for fw in g3cpu_fw_jit g3cpu_fw_testelf; do printf "== test_bench %s %s: " $o $fw
      $G run $o/$fw.bin --flavour testelf --image img/test_bench.g3gi --wait --timeout 400 2>&1 | grep -a "MIPS\|FAIL\|PASSED" | tr "\n" " "; echo
    done ;; esac
  case " $ONLY " in *" rom "*)
    for fw in g3cpu_fw_jitrom g3cpu_fw_rom; do
      echo "== rom $o $fw"; L=rom_${o}_$fw
      stty -F /dev/ttyS1 115200 raw -echo -crtscts
      cat /dev/ttyS1 > $L.tty & CAT=$!
      ( i=0; while [ $i -lt 40 ] && ! grep -q " ok" $L.tty; do sleep 1; i=$((i+1)); done
        echo "ok after ${i}s" > $L.ok; sleep 1
        echo printenv | fold -w1 | while IFS= read -r c; do printf "%s" "$c" > /dev/ttyS1; sleep 0.1; done; printf '\r' > /dev/ttyS1 ) &
      $G run $o/$fw.bin --flavour rom --rom ../p3b/beige.rom --bus mister --ram-size 0x8000000 \
          --nvram ../p3b/nvram_ab_false.bin --timebase host --wait --timeout ${ROMSECS:-45} > $L.log 2>&1
      echo "run rc=$?"; $G seam 2>&1 | head -6
      kill $CAT; devmem 0xFF200008 32 1
      cat $L.ok; printf "OF ok: "; grep -c " ok" $L.tty; printf "printenv: "; grep -c "auto-boot?" $L.tty
    done ;; esac
done
rmmod g3mem
[ $HOT = 1 ] && echo 1 > /sys/devices/system/cpu/cpu1/online
echo "== done, cpus online $(cat /sys/devices/system/cpu/online)"
