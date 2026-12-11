#!/usr/bin/env python3
"""secdiff.py BASE NEW OUTDIR: write the 512-byte sector runs where NEW differs from BASE as OUTDIR/cNN.bin
plus OUTDIR/list.txt ("file seek count" per line, the format of ../speedo/apply_sectors.sh)."""
import os, sys
base, new, out = sys.argv[1:4]
os.makedirs(out, exist_ok=True)
S = 512; CH = S * 2048
runs = []; off = 0
with open(base, 'rb') as a, open(new, 'rb') as b:
    while True:
        x = a.read(CH); y = b.read(CH)
        if not x and not y: break
        assert len(x) == len(y), 'size differs'
        if x != y:
            for i in range(0, len(x), S):
                if x[i:i+S] != y[i:i+S]:
                    s = (off + i) // S
                    if runs and runs[-1][0] + runs[-1][1] == s: runs[-1][1] += 1
                    else: runs.append([s, 1])
        off += len(x)
with open(new, 'rb') as b, open(os.path.join(out, 'list.txt'), 'w') as L:
    for n, (s, c) in enumerate(runs):
        b.seek(s * S); fn = 'c%02d.bin' % n
        open(os.path.join(out, fn), 'wb').write(b.read(c * S))
        L.write('%s %d %d\n' % (fn, s, c))
print(len(runs), 'runs', sum(c for _, c in runs), 'sectors')
