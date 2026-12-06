#!/usr/bin/env python3
"""tcseq.py -- attribute the profiler's JIT-code samples to emitted sequences (docs/jit_j5.md §26).

  tcseq.py <tc.bin> <prefix> <seconds>

<tc.bin>: the 32 MB translation cache dumped at the Finder (step.sh PROF=1: tc_finder.bin);
<prefix>.smp: profdrain samples (host pc first), counted for the first <seconds> s.
Each TC word is labelled by pattern: prof_cnt (profiling builds' in-code counters: movw/movt
0x2xxxxxxx, ldr, add #1, str), hash_exit (ldr ip, [fp, #jit_ib_hash]; bic r0, r0, #3 ... bx ip),
xpage_exit (jit/0188 link cache: movw r1; subs r2, r8, r1; ble; ldr r3, [pc] ... ldr pc / bx ip),
jump_rel (jit/0121: movw r0; subs r8, r8, r0; ...), ld_st_inline (gen_ls: ubfx r1, rX, #12, #10;
add r1, r10, r1, lsl #4; 8 more words; before jit/0227 the old 10-word form), gpr_ld / gpr_st / cr
(single loads and stores off r11), rest. Matches the e3 code (jit/0226) and the 0227-0229 layouts
(teq-form ld/st, forward jumps); recheck the patterns against a disassembly after template changes.
"""
import sys,struct,collections
tc=open(sys.argv[1],'rb').read(); smp=open(sys.argv[2]+'.smp','rb').read(); n=int(float(sys.argv[3])*2000)
N=len(tc)//4; w=struct.unpack('<%dI'%N,tc)
lab=bytearray(N)  # 0 = rest
L=['rest','prof_cnt','hash_exit','xpage_exit','jump_rel','ld_st_inline','gpr_ld','gpr_st','cr','stub_call']
def isMovwR(x): return (x&0x0ff00000)==0x03000000 and (x>>28)==0xe
def isMovt(x): return (x&0x0ff00000)==0x03400000 and (x>>28)==0xe
i=0
while i<N-30:
    x=w[i]
    # prof counter: movw rA,#; movt rA,#0x24xx/25xx; ldr rB,[rA]; add rB,rB,#1; str rB,[rA]
    if isMovwR(x) and isMovt(w[i+1]) and (((w[i+1]>>4)&0xf000)|(w[i+1]&0xfff)) in range(0x2000,0x2800) and (w[i+2]&0xfff00fff)==0xe5900000 and (w[i+3]&0xfff00fff)==0xe2800001:
        for k in range(5): lab[i+k]=1
        i+=5; continue
    # hash exit: ldr ip,[fp,#X]; bic r0,r0,#3 ... until bx ip (incl)
    if (x&0xfffff000)==0xe59bc000 and w[i+1]==0xe3c00003:
        j=i
        while j<i+40 and w[j]!=0xe12fff1c: j+=1
        st=i-1 if (w[i-1]&0xfffff000)==0xe59b0000 else i   # blr/bctr: ldr r0, [fp, #lr|ctr] first
        for k in range(st,j+1):
            if lab[k]==0: lab[k]=2
        i+=2; continue
    # jump rel: movw r0,#; subs r8,r8,r0; movw r0,#; add r8,r8,r0; ble; b ; (ldr ip; blx; .word)
    if isMovwR(x) and ((x>>12)&0xf)==0 and w[i+1]==0xe0588000:
        for k in range(6): lab[i+k]=4
        i+=6; continue
    # xpage exit: ... movw r1,#; subs r2,r8,r1 ; ble ; ldr r3,[pc,#]  (literal link cache)
    if isMovwR(x) and ((x>>12)&0xf)==1 and w[i+1]==0xe0582001 and (w[i+3]&0xffff0000)==0xe59f0000:
        st=i-2 if isMovt(w[i-1]) else i-4
        j=i
        while j<i+30 and (w[j]&0x0fffffff)!=0x01a0f00c and w[j]!=0xe12fff1c: j+=1
        for k in range(st,j+1):
            if lab[k]==0: lab[k]=3
        i=j+1; continue
    # inline ld/st: ubfx r1,rX,#12,#10 ; add r1,sl,r1,lsl#4; ldr r2,[r1,#0|4]; ... bne ; ldr r2,[r1,#8]; ld/st [rX, r2]
    # (e3: 10 words for a word access; jit/0227: teq r2, rX, lsr #12 -> 7/8 words): label up to the access
    if (x&0xfffff07f)==0xe7e91050 and w[i+1]==0xe08a1201:
        j=i+2
        while j<i+12 and w[j]!=0xe5912008: j+=1
        e=j+2 if j<i+12 else i+10
        for k in range(i,e): lab[k]=5
        i=e; continue
    # jit/0228 forward jump: add r8,r8,#d | movw r1,#d; add r8,r8,r1 ; b ; movw r0,#; ldr ip,[fp,#]; blx ip; .word
    if ((x&0xfffff000)==0xe2888000 or w[i]==0xe0888001) and (w[i+1]&0xff000000)==0xea000000 and isMovwR(w[i+2]) and w[i+4]==0xe12fff3c:
        st=i-1 if w[i]==0xe0888001 and isMovwR(w[i-1]) else i
        for k in range(st,i+6): lab[k]=4
        i+=6; continue
    if (x&0xfff00000)==0xe5900000 and ((x>>16)&0xf)==11 and 4<= (x&0xfff) <132: lab[i]=6
    elif (x&0xfff00000)==0xe5800000 and ((x>>16)&0xf)==11 and 4<= (x&0xfff) <132: lab[i]=7
    elif (x&0xff000000)==0xe5000000 and ((x>>16)&0xf)==11 and (x&0xfff)==392: lab[i]=8
    i+=1
c=collections.Counter(); tot=0; jt=0
for k in range(min(n,len(smp)//16)):
    pc=struct.unpack_from('<I',smp,k*16)[0]; tot+=1
    if 0x38000000<=pc<0x3a000000:
        jt+=1; c[L[lab[(pc-0x38000000)>>2]]]+=1
print('JIT %.1f%% of all'%(100*jt/tot))
for k,v in c.most_common(): print('  %-14s %5.2f%% of all'%(k,100*v/tot))
