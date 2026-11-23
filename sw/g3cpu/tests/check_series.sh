#!/bin/bash
# Check the PearPC patch series on the build box (Phase 1b rule: the Linux
# build must stay at 11/11 test ELFs after every patch).
#
# Usage: sw/g3cpu/tests/check_series.sh <work-dir> [all|last]
#   last (default): apply the whole series (phase0, phase1, phase1b, phase2, phase5, jit),
#                   build native testelf + rom and armhf testelf (all
#                   --enable-cpu=generic), run the 11 test ELFs natively.
#   all:            the same after each phase1b patch in turn (slow); phase2/*,
#                   phase5/* and jit/* are applied only on top of the complete phase1b series.
#   With phase2/* applied, test_bcl (gen_bcl_elf.py: branch-with-link LR
#   when not taken, phase2/0024) and test_div (gen_div_elf.py: divw/divwu
#   by zero and 0x80000000 / -1, phase2/0026) run after the 11 test ELFs,
#   and test_smc (gen_smc_elf.py: self-modifying code next to data, the
#   architected result the JIT's jit/0120 + jit/0143 SMC tracking must give).
#   With jit/* applied, the J1-U encoder golden test runs too
#   (jit_encoder_test.sh, host g++), and with jit/0140 the J3 FP unit test
#   (fpu_ieee_test.sh: interpreter FP functions vs ppc_fpu_model.py).
#   JIT=1 (default) with jit/* applied: also cross-build the armhf testelf
#                   with --enable-cpu=jitc_armv7 (compile + link; the ELFs run
#                   on the board: j1 run_jit.sh) and list -Wall warnings in
#                   src/cpu/cpu_jitc_armv7/. JIT=0 skips it.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${1:?work dir}"
MODE="${2:-last}"
mkdir -p "$WORK"

build_and_test() {   # $1 = number of phase1b patches to apply
	local n="$1" d="$WORK/series-$1"
	rm -rf "$d"; mkdir -p "$d"
	cp -a "$HERE/pearpc" "$d/src"; rm -rf "$d/src/.git"
	( cd "$d/src"
	  for p in "$HERE"/patches/phase0/*.patch "$HERE"/patches/phase1/*.patch; do
		patch -p1 -s --no-backup-if-mismatch < "$p"; done
	  i=0
	  for p in "$HERE"/patches/phase1b/*.patch; do
		[ -e "$p" ] || continue
		[ "$i" -lt "$n" ] || break
		echo "  + $(basename "$p")"
		patch -p1 -s --no-backup-if-mismatch < "$p"; i=$((i+1)); done
	  if [ "$n" -eq "$N" ]; then
		for p in "$HERE"/patches/phase2/*.patch "$HERE"/patches/phase5/*.patch \
				 "$HERE"/patches/jit/*.patch; do
			[ -e "$p" ] || continue
			echo "  + $(basename "$p")"
			patch -p1 -s --no-backup-if-mismatch < "$p"; done
	  fi
	  ./autogen.sh >/dev/null 2>&1 || autoreconf -fi >/dev/null 2>&1 )
	for fl in testelf rom; do
		cp -a "$d/src" "$d/nat-$fl"
		( cd "$d/nat-$fl" && ./configure -q --enable-cpu=generic --enable-ui=none \
			--enable-macg3=$fl --enable-release --disable-debug >/dev/null &&
		  make -s -j"$(nproc)" >build.log 2>&1 ) || { tail -30 "$d/nat-$fl/build.log"; return 1; }
	done
	( cd "$d/nat-testelf" && test/run_tests.sh ./src/ppc 60 )
	# phase2/0024: bc/bclr/bcctr with LK=1 set LR when not taken (self-checking,
	# exit code = failed cases); only once phase2 is applied
	# phase2/0026: divw/divwu by zero and 0x80000000 / -1 (gen_div_elf.py,
	# same self-checking scheme: exit code = failed checks)
	# jit/0143: gen_smc_elf.py, self-modifying code (same scheme)
	if [ "$n" -eq "$N" ]; then
		for t in bcl div smc; do
		( cd "$d/nat-testelf" &&
		  python3 "$HERE/tests/gen_${t}_elf.py" test/test_$t.elf >/dev/null &&
		  sed "s/test_branch_loop/test_$t/" test/test_branch_loop.cfg > test/test_$t.cfg &&
		  if timeout 60 ./src/ppc --headless test/test_$t.cfg >test/test_$t.log 2>&1; then
			printf '%-25sPASS\n' "test_$t"
		  else
			echo "test_$t                 FAIL ($(grep -a '^REGS 00' test/test_$t.log) failed cases)"; exit 1
		  fi ) || return 1
		done
	fi
	# J1-U: A32 encoder words against the GNU as golden table (host g++)
	if [ -d "$d/src/src/cpu/cpu_jitc_armv7" ]; then
		"$HERE/tests/jit_encoder_test.sh" "$d/src" 2>/dev/null
		# J3: the JIT core's IEEE FP functions against the exact-rational model
		if [ -f "$d/src/src/cpu/cpu_jitc_armv7/ppc_fpu_ieee.h" ]; then
			"$HERE/tests/fpu_ieee_test.sh" "$d/src" 60000 1 | tail -1
		fi
	fi
	# armhf (board) build of the same tree, compile only (no qemu on the box)
	local X=/opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-
	if [ -x "${X}gcc" ]; then
		cp -a "$d/src" "$d/arm-testelf"
		( cd "$d/arm-testelf" &&
		  CC="${X}gcc" CXX="${X}g++" AR="${X}ar" RANLIB="${X}ranlib" \
		  CFLAGS="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard" \
		  CXXFLAGS="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard" \
		  ./configure -q --host=arm-linux-gnueabihf --enable-cpu=generic --enable-ui=none \
			--enable-macg3=testelf --enable-release --disable-debug >/dev/null &&
		  make -s -j"$(nproc)" >build.log 2>&1 && echo "armhf testelf: $(file -b src/ppc | cut -d, -f1-2)" ) \
			|| { tail -30 "$d/arm-testelf/build.log"; return 1; }
		if [ "${JIT:-1}" = 1 ] && [ -d "$d/src/src/cpu/cpu_jitc_armv7" ]; then
			cp -a "$d/src" "$d/arm-jit"
			( cd "$d/arm-jit" &&
			  CC="${X}gcc" CXX="${X}g++" AR="${X}ar" RANLIB="${X}ranlib" \
			  CFLAGS="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard" \
			  CXXFLAGS="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard" \
			  ./configure -q --host=arm-linux-gnueabihf --enable-cpu=jitc_armv7 --enable-ui=none \
				--enable-macg3=testelf --enable-release --disable-debug >/dev/null &&
			  grep -q "^CPU_DIR = cpu_jitc_armv7$" src/cpu/Makefile &&
			  make -s -j"$(nproc)" >build.log 2>&1 &&
			  echo "armhf jitc_armv7 testelf: $(file -b src/ppc | cut -d, -f1-2)" &&
			  make -s -C src/cpu/cpu_jitc_armv7 clean >/dev/null &&
			  make -s -C src/cpu/cpu_jitc_armv7 >jit-warnings.log 2>&1 &&
			  echo "  cpu_jitc_armv7 -Wall warnings: $(grep -c "warning:" jit-warnings.log) (arm-jit/jit-warnings.log)" ) \
				|| { tail -30 "$d/arm-jit/build.log"; return 1; }
		fi
	fi
}

N=$(find "$HERE/patches/phase1b" -name "*.patch" 2>/dev/null | wc -l | tr -d " ")
if [ "$MODE" = all ]; then
	for i in $(seq 0 "$N"); do echo "== phase1b patches: $i"; build_and_test "$i"; done
else
	echo "== phase1b patches: $N"; build_and_test "$N"
fi
