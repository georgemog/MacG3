#!/bin/bash
# Cross-build PearPC headless for the MiSTer HPS (Cortex-A9,
# arm-linux-gnueabihf), with the generic (interpreter) CPU core or the ARMv7
# JIT.
#
# Usage: sw/g3cpu/build_armhf.sh [build-dir] [flavour]
#   flavour  testelf (default): HLE PROM + test opcodes, runs test/ ELFs
#            rom:               real boot ROM path, no HLE firmware
#   CPU=generic (default) | jitc_armv7
#                    CPU core (--enable-cpu). jitc_armv7 is ARM-only: with
#                    HOST=native on x86 configure stops with an error instead
#                    of falling back to the interpreter.
#   LOCKSTEP=1       jitc_armv7 only: --enable-jitc-lockstep (every JIT block
#                    re-run by the interpreter and compared; MACG3_LOCKSTEP=0
#                    at run time turns it off). Default off.
#   CROSS=<prefix>   toolchain prefix (default: Linaro 6.5 on the build box)
#   HOST=native      build for the build machine instead (fast test runs)
#
# Copies the pinned submodule to <build-dir>/src, applies patches/phase0/*,
# patches/phase1/*, patches/phase1b/*, patches/phase2/*, patches/phase5/* then patches/jit/*
# (in order),
# configures with --enable-cpu=$CPU --enable-ui=none --enable-macg3=<flavour> and
# builds src/ppc. The binary logs "[MacG3] CPU core: ..." at startup.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/build-armhf}"
FLAVOUR="${2:-testelf}"
CROSS="${CROSS:-/opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-}"
CPU="${CPU:-generic}"
case "$CPU" in
generic|jitc_armv7) ;;
*) echo "build_armhf.sh: CPU must be generic or jitc_armv7, not '$CPU'" >&2; exit 2 ;;
esac
EXTRA_CONF=""
if [ "${LOCKSTEP:-0}" = 1 ]; then
	[ "$CPU" = jitc_armv7 ] || { echo "build_armhf.sh: LOCKSTEP=1 needs CPU=jitc_armv7" >&2; exit 2; }
	EXTRA_CONF="--enable-jitc-lockstep"
fi

rm -rf "$OUT/src"
mkdir -p "$OUT"
cp -a "$HERE/pearpc" "$OUT/src"
rm -rf "$OUT/src/.git"
cd "$OUT/src"
for p in "$HERE"/patches/phase0/*.patch "$HERE"/patches/phase1/*.patch \
	 "$HERE"/patches/phase1b/*.patch "$HERE"/patches/phase2/*.patch "$HERE"/patches/phase5/*.patch; do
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
	./configure --enable-cpu="$CPU" --enable-ui=none --enable-macg3="$FLAVOUR" \
		--enable-release --disable-debug $EXTRA_CONF
	make -j"$(nproc)"
	cp src/ppc "$OUT/ppc"
else
	CC="${CROSS}gcc" CXX="${CROSS}g++" AR="${CROSS}ar" RANLIB="${CROSS}ranlib" \
	CFLAGS="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard" \
	CXXFLAGS="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard" \
		./configure --host=arm-linux-gnueabihf --enable-cpu="$CPU" --enable-ui=none \
		--enable-macg3="$FLAVOUR" --enable-release --disable-debug $EXTRA_CONF
	make -j"$(nproc)"
	"${CROSS}strip" -o "$OUT/ppc" src/ppc
fi
file "$OUT/ppc"
grep -q "^CPU_DIR = cpu_$CPU\$" src/cpu/Makefile || { echo "build_armhf.sh: configure did not select cpu_$CPU" >&2; exit 1; }
if [ -n "$EXTRA_CONF" ]; then
	grep -q -- "-DMACG3_JIT_LOCKSTEP" src/cpu/Makefile || { echo "build_armhf.sh: lock-step not configured" >&2; exit 1; }
	echo "CPU core: $CPU (lock-step validator)"
else
	echo "CPU core: $CPU"
fi
