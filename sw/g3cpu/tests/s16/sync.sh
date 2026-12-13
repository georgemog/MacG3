#!/bin/sh
# jit-speed16: patches jit/0269.. from the Mac clone $PP (branch s16, from 0a2f7b4 = jit/0262) into the repo,
# then the repo's sw/g3cpu to the box tree ~/Development/MacG3-s16/sw/g3cpu (build_s16.sh builds from there)
set -e
cd "$(git rev-parse --show-toplevel)"
B=nshearman@192.168.1.65
: ${PP:?set PP to the s16 patch clone}
rm -f sw/g3cpu/patches/jit/02[6-9][9]-*.patch sw/g3cpu/patches/jit/027?-*.patch sw/g3cpu/patches/jit/028?-*.patch
git -C "$PP" format-patch -q --start-number 269 -o "$PWD/sw/g3cpu/patches/jit" 0a2f7b4
ls sw/g3cpu/patches/jit | tail -4
ssh $B 'mkdir -p ~/Development/MacG3-s16/sw'
rsync -a --delete --exclude pearpc sw/g3cpu/ $B:Development/MacG3-s16/sw/g3cpu/
