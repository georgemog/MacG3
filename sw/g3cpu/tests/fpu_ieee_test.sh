#!/bin/bash
# J3 host unit test: the JIT core's IEEE FP interpreter functions against the
# exact-rational model (ppc_fpu_model.py). Host compiler, fenv path.
#
# Usage: sw/g3cpu/tests/fpu_ieee_test.sh <patched pearpc tree> [n-vectors] [seed] [fpu_vectors.py options]
#        VECTORS=<file> uses an existing vector file instead.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TREE="$(cd "${1:?patched tree}" && pwd)"
N="${2:-60000}"
SEED="${3:-1}"
shift $(( $# < 3 ? $# : 3 ))
D="$TREE/src/cpu/cpu_jitc_armv7"
T="$(mktemp -d "${TMPDIR:-/tmp}/fpu_ieee.XXXXXX")"
trap 'rm -rf "$T"' EXIT
cat > "$T/config.h" <<'EOF'
#define SYSTEM_OSAPI_SPECIFIC_TYPES_HDR "system/osapi/posix/types.h"
#define SYSTEM_ARCH_SPECIFIC_ENDIAN_DIR "system/arch/generic/sysendian.h"
EOF
# the interpreter half of ppc_fpu.cc (the codegen half needs the JIT)
sed '/=== Native JIT codegen/,$d' "$D/ppc_fpu.cc" | sed '$d' > "$T/fpu_interp.cc"
CXX="${CXX:-c++}"
"$CXX" -std=c++17 -O2 -ffp-contract=off -frounding-math -w -I"$T" -I"$TREE/src" -I"$D" -include "$T/config.h" \
	"$HERE/fpu_ieee_test.cc" "$T/fpu_interp.cc" -o "$T/fpu_ieee_test"
if [ -n "${VECTORS:-}" ]; then cp "$VECTORS" "$T/vec.txt"
else python3 "$HERE/fpu_vectors.py" -n "$N" --seed "$SEED" "$@" > "$T/vec.txt"; fi
"$T/fpu_ieee_test" "$T/vec.txt"
