#!/bin/bash
# Cross-build PearPC's generic (interpreter) CPU core, headless, for the
# MiSTer HPS (Cortex-A9, arm-linux-gnueabihf).
#
# Usage: sw/g3cpu/build_armhf.sh [build-dir] [flavour]
#   flavour  testelf (default): HLE PROM + test opcodes, runs test/ ELFs
#            rom:               real boot ROM path, no HLE firmware
#   CROSS=<prefix>   toolchain prefix (default: Linaro 6.5 on the build box)
#   HOST=native      build for the build machine instead (fast test runs)
#
# Copies the pinned submodule to <build-dir>/src, applies patches/phase0/*,
# patches/phase1/*, patches/phase1b/*, patches/phase2/* then patches/jit/* (in order),
# configures with --enable-cpu=generic
# --enable-ui=none --enable-macg3=<flavour> and builds src/ppc.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/build-armhf}"
FLAVOUR="${2:-testelf}"
CROSS="${CROSS:-/opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-}"

rm -rf "$OUT/src"
mkdir -p "$OUT"
cp -a "$HERE/pearpc" "$OUT/src"
rm -rf "$OUT/src/.git"
cd "$OUT/src"
for p in "$HERE"/patches/phase0/*.patch "$HERE"/patches/phase1/*.patch \
	 "$HERE"/patches/phase1b/*.patch "$HERE"/patches/phase2/*.patch; do
	[ -e "$p" ] || continue
	echo "applying $(basename "$p")"
	patch -p1 -s --no-backup-if-mismatch < "$p"
done
for p in "$HERE"/patches/jit/*.patch; do
	[ -e "$p" ] || continue
	echo "applying $(basename "$p")"
	patch -p1 -s --no-backup-if-mismatch < "$p"
done

./autogen.sh >/dev/null 2>&1 || autoreconf -fi
if [ "${HOST:-}" = native ]; then
	./configure --enable-cpu=generic --enable-ui=none --enable-macg3="$FLAVOUR" \
		--enable-release --disable-debug
	make -j"$(nproc)"
	cp src/ppc "$OUT/ppc"
else
	CC="${CROSS}gcc" CXX="${CROSS}g++" AR="${CROSS}ar" RANLIB="${CROSS}ranlib" \
	CFLAGS="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard" \
	CXXFLAGS="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard" \
		./configure --host=arm-linux-gnueabihf --enable-cpu=generic --enable-ui=none \
		--enable-macg3="$FLAVOUR" --enable-release --disable-debug
	make -j"$(nproc)"
	"${CROSS}strip" -o "$OUT/ppc" src/ppc
fi
file "$OUT/ppc"
