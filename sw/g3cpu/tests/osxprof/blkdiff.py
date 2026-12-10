#!/usr/bin/env python3
"""blkdiff.py -- patch a large disk image on the board without copying it whole (the board's exFAT USB disk is
mounted sync, ~7 MB/s).

  blkdiff.py <old.img> <new.img> <outdir>

Writes <outdir>/new.bin + new.idx (changed 4 KiB blocks of new.img) and old.bin + old.idx (the same blocks of
old.img, to undo), and apply.sh: `sh apply.sh <image> new|old` writes the blocks in place with dd conv=notrunc.
"""
import os, sys

B = 4096
old, new, out = sys.argv[1:4]
os.makedirs(out, exist_ok=True)
fo, fn = open(old, "rb"), open(new, "rb")
idx = []
with open(os.path.join(out, "new.bin"), "wb") as wn, open(os.path.join(out, "old.bin"), "wb") as wo:
    i = 0
    while True:
        a, b = fo.read(B * 256), fn.read(B * 256)
        if not a and not b:
            break
        for j in range(0, max(len(a), len(b)), B):
            if a[j:j + B] != b[j:j + B]:
                idx.append(i + j // B); wn.write(b[j:j + B]); wo.write(a[j:j + B])
        i += 256
for k in ("new", "old"):
    open(os.path.join(out, k + ".idx"), "w").write("".join("%d\n" % x for x in idx))
open(os.path.join(out, "apply.sh"), "w").write("""#!/bin/sh
# sh apply.sh <image> new|old
set -e; I=$1; K=$2; D=$(dirname $0); n=0
while read b; do dd if=$D/$K.bin of=$I bs=4096 skip=$n seek=$b count=1 conv=notrunc 2>/dev/null; n=$((n+1)); done < $D/$K.idx
sync; echo "$n blocks ($K) written to $I"
""")
print("%d changed blocks" % len(idx))
