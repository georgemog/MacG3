#!/bin/bash
# Build g3mem.ko for the running MiSTer kernel (5.15.1) on the build box.
#
# Usage: sw/kernel/g3mem/build.sh <board-config.gz> [kernel-src] [work-dir]
#   board-config.gz  copy of the board's /proc/config.gz (CONFIG_IKCONFIG_PROC=y)
#   kernel-src       MiSTer-devel/Linux-Kernel_MiSTer checkout (5.15.1)
#   work-dir         where the prepared copy lives (default ~/Development/MacG3-p1/kernel)
#
# Prepares a copy of the tree with the board's exact config and no
# localversion suffix, so the module's vermagic ("5.15.1 SMP mod_unload
# ARMv7 p2v8") matches the board, then builds the module. Only
# modules_prepare is run; the kernel itself is not rebuilt. MODVERSIONS is
# off on the MiSTer kernel, so no symbol CRCs are needed.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
CFG="$1"
SRC="${2:-$HOME/Development/mister/Linux-Kernel_MiSTer}"
KDIR="${3:-$HOME/Development/MacG3-p1/kernel}"
CROSS="${CROSS_COMPILE:-/opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-}"

if [ ! -f "$KDIR/.prepared" ]; then
	rm -rf "$KDIR"
	mkdir -p "$KDIR"
	git -C "$SRC" archive HEAD | tar -x -C "$KDIR"
	zcat "$CFG" > "$KDIR/.config"
	# no git -> no "+" suffix; board kernel release is plain "5.15.1"
	sed -i 's/^CONFIG_LOCALVERSION=.*/CONFIG_LOCALVERSION=""/; s/^CONFIG_LOCALVERSION_AUTO=y/# CONFIG_LOCALVERSION_AUTO is not set/' "$KDIR/.config"
	make -C "$KDIR" ARCH=arm CROSS_COMPILE="$CROSS" olddefconfig
	make -C "$KDIR" ARCH=arm CROSS_COMPILE="$CROSS" modules_prepare
	touch "$KDIR/.prepared"
fi
echo "kernel release: $(cat "$KDIR/include/config/kernel.release")"
make -C "$HERE" KDIR="$KDIR" CROSS_COMPILE="$CROSS"
modinfo "$HERE/g3mem.ko" | grep -E "vermagic|parm"
