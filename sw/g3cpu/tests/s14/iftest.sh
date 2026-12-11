#!/bin/sh
# jit-speed14 jit/0256: random-state unit test of the inline interpret-first ops (MACG3_JIT_IFTEST) in a Linux
# testelf. On the build box: sh iftest.sh build V  (copies ~/w/s14/V/jit_testelf, adds -DMACG3_JIT_IFTEST to the
# jitc_armv7 CXXFLAGS, remakes -> ~/w/s14/V-iftest/src/src/ppc). On MiSTer2: sh iftest.sh run PPC  (any diff cfg:
# the test runs in ppc_cpu_init and logs [IFTEST] lines, then the ELF runs as usual).
case $1 in
build) V=$2; cd ~/w/s14 && rm -rf $V-iftest && cp -a $V/jit_testelf $V-iftest && cd $V-iftest/src &&
	sed -i "s/^CXXFLAGS = /CXXFLAGS = -DMACG3_JIT_IFTEST /" src/cpu/cpu_jitc_armv7/Makefile &&
	touch src/cpu/cpu_jitc_armv7/ppc_cpu.cc && make -j4 > ../mk.log 2>&1 && md5sum src/ppc ;;
run) cd /media/fat/macg3 && timeout 120 $2 --headless jitrc/diff/jd_1.cfg 2>&1 | grep -a IFTEST ;;
esac
