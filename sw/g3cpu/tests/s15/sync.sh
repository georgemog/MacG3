#!/bin/sh
# jit-speed15: patches jit/0262.. from the box's ~/w/s15/pp (branch s15, from f29a7a5 = jit/0259) into the repo,
# then the repo's sw/g3cpu to the box tree ~/Development/MacG3-s15/sw/g3cpu (build_s15.sh builds from there)
set -e
cd "$(git rev-parse --show-toplevel)"
B=nshearman@192.168.1.65
ssh $B 'rm -rf /tmp/s15pp && cd ~/w/s15/pp && git format-patch -q --start-number 262 -o /tmp/s15pp f29a7a5'
rm -f sw/g3cpu/patches/jit/026[2-9]-*.patch sw/g3cpu/patches/jit/027?-*.patch
scp -q "$B:/tmp/s15pp/*.patch" sw/g3cpu/patches/jit/
ls sw/g3cpu/patches/jit | tail -4
ssh $B 'mkdir -p ~/Development/MacG3-s15/sw'
rsync -a --delete --exclude tests --exclude pearpc sw/g3cpu/ $B:Development/MacG3-s15/sw/g3cpu/
