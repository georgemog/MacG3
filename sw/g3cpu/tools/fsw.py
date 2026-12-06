#!/usr/bin/env python3
"""fsw.py -- samples at translation cache fragment switches (jit/0231 prof builds, docs/jit_j5.md §28).

  fsw.py <tc.bin> <prefix> <seconds> [fragment size, default 512]

Finds fragment bases that start with the jit/0231 counter (push {r1, r2}), the far B words that land there,
and prints the share of all samples on the B words and on each of the first 12 words after a landing.
"""
import sys,struct,collections
tc=open(sys.argv[1],'rb').read(); smp=open(sys.argv[2]+'.smp','rb').read(); n=int(float(sys.argv[3])*2000)
N=len(tc)//4; w=struct.unpack('<%dI'%N,tc)
FS=int(sys.argv[4]) if len(sys.argv)>4 else 512
# landing = fragment base whose first word is push {r1,r2} (jit/0231 counter)
land=set(); bword=set()
for b in range(0,N,FS//4):
    if w[b]==0xe92d0006: land.add(b)
# far B words: b whose target is a landing
for i in range(N):
    x=w[i]
    if (x&0xff000000)==0xea000000:
        off=x&0xffffff; off= off-(1<<24) if off&0x800000 else off
        t=i+2+off
        if t in land: bword.add(i)
pos=collections.Counter(); tot=0; jt=0; bw=0
for k in range(min(n,len(smp)//16)):
    pc=struct.unpack_from('<I',smp,k*16)[0]; tot+=1
    if 0x38000000<=pc<0x3a000000:
        jt+=1; i=(pc-0x38000000)>>2
        b=i-(i%(FS//4))
        if b in land and i-b<12: pos[i-b]+=1
        if i in bword: bw+=1
print('landings %d far-B words %d; samples total %d JIT %.1f%%'%(len(land),len(bword),tot,100*jt/tot))
print('on far B words %.2f%%'%(100*bw/tot))
for p in range(12): print(' landing+%d %.2f%%'%(p,100*pos[p]/tot))
