#!/bin/bash
# MacG3 Phase 1b T4.1 check: the Linux testelf build runs each guest image
# (MACG3_SNAPSHOT_IN) and must pass, i.e. the images are complete.
# Usage: sw/g3cpu/tests/run_images_linux.sh <ppc-testelf> <pearpc-tree> <image-dir>
set -uo pipefail
PPC="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
TREE="$(cd "$2" && pwd)"
IMG="$(cd "$3" && pwd)"
cd "$TREE"
pass=0; fail=0
for img in "$IMG"/*.g3gi; do
	t=$(basename "$img" .g3gi)
	[ "$t" = test_bench ] && continue
	if out=$(MACG3_SNAPSHOT_IN="$img" timeout 60 "$PPC" --headless "test/$t.cfg" 2>&1); then
		printf "%-24s PASS\n" "$t"; pass=$((pass+1))
	else
		printf "%-24s FAIL\n" "$t"; echo "$out" | tail -3; fail=$((fail+1))
	fi
done
echo "=== images: $pass passed, $fail failed ==="
[ $fail -eq 0 ]
