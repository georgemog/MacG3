#!/bin/bash
# MacG3 J1-U: golden test of the ARMv7 JIT's A32 encoder (armv7asm.h).
#
# Usage: sw/g3cpu/tests/jit_encoder_test.sh <patched-tree> [--regen]
#   <patched-tree>  PearPC tree with the jit/ series applied (the directory
#                   holding src/cpu/cpu_jitc_armv7), e.g. <build>/src from
#                   build_armhf.sh or a check_series.sh series-N/src.
#   (default)       compile jit_encoder_test.cc with the host g++ (no ARM
#                   toolchain needed), run it, diff with jit_encoder_golden.txt.
#                   Exit 0 = every encoded word equals the golden word.
#   --regen         rebuild jit_encoder_golden.txt from GNU as: assemble every
#                   case's asm text with ${CROSS}as (-march=armv7ve: the A9 has
#                   no SDIV/UDIV, the encoder still has them) and take the
#                   words from ${CROSS}objdump. Then run the default check.
#                   CROSS defaults to the build box's Linaro 6.5.
#   CXX=...         host compiler (default g++, falls back to c++).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TREE="${1:?patched PearPC tree}"
GOLD="$HERE/jit_encoder_golden.txt"
CROSS="${CROSS:-/opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-}"
CXX="${CXX:-$(command -v g++ || command -v c++)}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# armv7asm.h needs only PearPC's integer types; system/types.h itself wants
# the configured tree's config.h, so give it a two-line stand-in
mkdir -p "$T/shim/system"
printf '#include <stdint.h>\ntypedef uint8_t byte; typedef uint16_t uint16; typedef uint32_t uint32; typedef int32_t sint32; typedef uint64_t uint64;\n' > "$T/shim/system/types.h"
"$CXX" -std=gnu++11 -O1 -Wall -I"$T/shim" -I"$TREE/src" -o "$T/enc" "$HERE/jit_encoder_test.cc"
"$T/enc" > "$T/out.txt"

if [ "${2:-}" = --regen ]; then
	{ echo ".syntax unified"; echo ".arm"; echo ".text"
	  cut -f2- "$T/out.txt"; } > "$T/cases.s"
	"${CROSS}as" -march=armv7ve -mfpu=neon -o "$T/cases.o" "$T/cases.s"
	"${CROSS}objdump" -d "$T/cases.o" | awk -F'\t' '/^ *[0-9a-f]+:\t[0-9a-f]{8} /{split($2,a," "); print a[1]}' > "$T/words.txt"
	[ "$(wc -l < "$T/words.txt")" -eq "$(wc -l < "$T/out.txt")" ] ||
		{ echo "objdump gave $(wc -l < "$T/words.txt") words for $(wc -l < "$T/out.txt") cases" >&2; exit 1; }
	{ echo "# J1-U golden words for jit_encoder_test.cc, from GNU as ($("${CROSS}as" --version | head -1))"
	  echo "# regenerate: sw/g3cpu/tests/jit_encoder_test.sh <patched-tree> --regen"
	  paste "$T/words.txt" <(cut -f2- "$T/out.txt"); } > "$GOLD"
	echo "wrote $GOLD"
fi

if diff -u <(grep -v '^#' "$GOLD") "$T/out.txt" > "$T/diff.txt"; then
	echo "J1-U encoder: $(wc -l < "$T/out.txt") cases match GNU as"
else
	echo "J1-U encoder: MISMATCH (- golden from GNU as, + encoder):" >&2
	grep '^[-+][0-9a-f]' "$T/diff.txt" >&2
	exit 1
fi
