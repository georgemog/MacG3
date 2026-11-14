#!/bin/bash
# Check the PearPC patch series on the build box (Phase 1b rule: the Linux
# build must stay at 11/11 test ELFs after every patch).
#
# Usage: sw/g3cpu/tests/check_series.sh <work-dir> [all|last]
#   last (default): apply the whole series, build native testelf + rom and
#                   armhf testelf, run the 11 test ELFs natively.
#   all:            the same after each phase1b patch in turn (slow).
# With the full phase1b set, patches/phase2/* and then patches/jit/* are
# applied too (series order phase0 -> 1 -> 1b -> 2 -> jit); JIT=0 skips jit/.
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
	  if [ "$n" -ge "$N" ]; then
		for p in "$HERE"/patches/phase2/*.patch; do
			[ -e "$p" ] || continue
			echo "  + $(basename "$p")"
			patch -p1 -s --no-backup-if-mismatch < "$p"; done
		if [ "${JIT:-1}" != 0 ]; then
			for p in "$HERE"/patches/jit/*.patch; do
				[ -e "$p" ] || continue
				echo "  + $(basename "$p")"
				patch -p1 -s --no-backup-if-mismatch < "$p"; done
		fi
	  fi
	  ./autogen.sh >/dev/null 2>&1 || autoreconf -fi >/dev/null 2>&1 )
	for fl in testelf rom; do
		cp -a "$d/src" "$d/nat-$fl"
		( cd "$d/nat-$fl" && ./configure -q --enable-cpu=generic --enable-ui=none \
			--enable-macg3=$fl --enable-release --disable-debug >/dev/null &&
		  make -s -j"$(nproc)" >build.log 2>&1 ) || { tail -30 "$d/nat-$fl/build.log"; return 1; }
	done
	( cd "$d/nat-testelf" && test/run_tests.sh ./src/ppc 60 )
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
	fi
}

N=$(find "$HERE/patches/phase1b" -name "*.patch" 2>/dev/null | wc -l | tr -d " ")
if [ "$MODE" = all ]; then
	for i in $(seq 0 "$N"); do echo "== phase1b patches: $i"; build_and_test "$i"; done
else
	echo "== phase1b patches: $N"; build_and_test "$N"
fi
