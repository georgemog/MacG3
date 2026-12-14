#!/bin/sh
# jit-speed16b: the worktree's sw/g3cpu (patches jit/0271.. exported from the scratchpad clone) to the box tree
# ~/Development/MacG3-s16b/sw/g3cpu (build_s16b.sh builds from there)
set -e
cd "$(git rev-parse --show-toplevel)"
B=nshearman@192.168.1.65
ssh $B 'mkdir -p ~/Development/MacG3-s16b/sw ~/w/s16b'
rsync -a --delete --exclude pearpc --exclude build_armhf_j2.sh sw/g3cpu/ $B:Development/MacG3-s16b/sw/g3cpu/
