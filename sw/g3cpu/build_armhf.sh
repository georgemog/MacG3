#!/bin/bash
# Cross-build PearPC's generic (interpreter) CPU core, headless, for the
# MiSTer HPS (Cortex-A9, arm-linux-gnueabihf).
#
# Usage: sw/g3cpu/build_armhf.sh [build-dir]
#   CROSS=<prefix>   toolchain prefix (default: Linaro 6.5 on the build box)
#
# Copies the pinned submodule to <build-dir>/src, applies patches/phase0/*,
# configures with --enable-cpu=generic --enable-ui=none and builds src/ppc.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/build-armhf}"
CROSS="${CROSS:-/opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-}"

rm -rf "$OUT/src"
mkdir -p "$OUT"
cp -a "$HERE/pearpc" "$OUT/src"
rm -rf "$OUT/src/.git"
cd "$OUT/src"
for p in "$HERE"/patches/phase0/*.patch; do
	echo "applying $(basename "$p")"
	patch -p1 -s < "$p"
done

./autogen.sh >/dev/null 2>&1 || autoreconf -fi
CC="${CROSS}gcc" CXX="${CROSS}g++" AR="${CROSS}ar" RANLIB="${CROSS}ranlib" \
CFLAGS="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard" \
CXXFLAGS="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard" \
	./configure --host=arm-linux-gnueabihf --enable-cpu=generic --enable-ui=none \
	--enable-release --disable-debug
make -j"$(nproc)"
"${CROSS}strip" -o "$OUT/ppc" src/ppc
file "$OUT/ppc"
