#!/bin/sh
# jit-speed17: patches jit/0280.. from the Mac clone $PP (branch s17, base = box q2 src = jit/0270) into the worktree,
# then sw/g3cpu to the box tree ~/Development/MacG3-s17/sw/g3cpu (build_s17.sh builds from there)
set -e
cd "$(git rev-parse --show-toplevel)"
B=nshearman@192.168.1.65
: ${PP:?set PP to the s17 patch clone}
rm -f sw/g3cpu/patches/jit/028?-*.patch
git -C "$PP" format-patch -q --start-number 280 -o "$PWD/sw/g3cpu/patches/jit" $(git -C "$PP" rev-list --max-parents=0 HEAD)
ls sw/g3cpu/patches/jit | tail -3
rsync -a --delete --exclude pearpc --exclude patched sw/g3cpu/ $B:Development/MacG3-s17/sw/g3cpu/
