#!/usr/bin/env python3
"""J3 FP test ELFs for the ARMv7 JIT (docs/jit_j3.md), no PPC toolchain needed.

Vector mode (default): a self-checking ELF. For every vector from fpu_vectors.py (expected values from
the exact-rational model ppc_fpu_model.py) it sets FPSCR (mtfsf 0xff) and CR, loads the operands,
runs the instruction and checks frD, FPSCR (mffs) and CR. At the end it prints REGS lines
(gen_jit_diff_elf.py's hexdump): REGS 00 = failed vectors, 01 = vectors run, 02..17 = the first
16 failures (vector index | mask << 24: 1 frD hi, 2 frD lo, 4 FPSCR, 8 CR), and exits with the
failure count. Run it under the JIT (inline VFP + fallback), under lock-step (JIT == oracle),
and under the generic core for comparison (PearPC's soft FPU fails many vectors).

Bench mode (--bench N): N iterations of a fixed FP kernel (fadd/fsub/fmul/fdiv/fmadd family,
single ops, frsp, fctiwz, fcmpu + branch, fmr/fneg/fabs, mffs/mtfsf) on values that stay
normal, for the J3 speed-up measurement. Prints REGS (r2..r27, incl. a checksum) and exits 0.

Single load/store mode (--ls N, jit-speed17, jit/0280): N doubles (normal single-range values with every
rounding pattern, exact singles, near the single overflow, +-0, denormals, out of range, inf, NaN, random
bits) each stored with stfs/stfsu/stfsx/stfsux and loaded back with lfs/lfsu/lfsx/lfsux, plus N random words
loaded with lfs, under each FPSCR[RN]; every result word is folded into a rotating checksum (r3..r6).
Not self-checking: compare the REGS lines of the generic core, the JIT and lock-step.

Usage: gen_fpu_elf.py <out.elf> [-n N] [--seed S] [--simple] [--only ops] | [--bench N] | [--ls N]
"""
import argparse
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_jit_diff_elf import TEXT, DATA, REGS, d_form, li32, hexdump_code, elf  # noqa: E402
import fpu_vectors as V  # noqa: E402

REC = DATA + 0x1000      # vector records, 64 bytes each
FAILS = DATA + 0x800     # failure list (16 words)
REC_SIZE = 64


def lfd(fr, ra, d): return d_form(50, fr, ra, d)
def stfd(fr, ra, d): return d_form(54, fr, ra, d)
def lwz(rd, ra, d): return d_form(32, rd, ra, d)
def stw(rs, ra, d): return d_form(36, rs, ra, d)
def addi(rd, ra, i): return d_form(14, rd, ra, i & 0xffff)
def cmpw(ra, rb): return (31 << 26) | (ra << 16) | (rb << 11)
def cmpwi(ra, i): return d_form(11, 0, ra, i & 0xffff)
def ori(ra, rs, i): return d_form(24, rs, ra, i)
def mtcrf_all(rs): return (31 << 26) | (rs << 21) | (0xff << 12) | (144 << 1)
def mfcr(rd): return (31 << 26) | (rd << 21) | (19 << 1)
def mtfsf_all(frb): return (63 << 26) | (0xff << 17) | (frb << 11) | (711 << 1)
def mffs(frd): return (63 << 26) | (frd << 21) | (583 << 1)
def beq(disp): return (16 << 26) | (12 << 21) | (2 << 16) | (disp & 0xfffc)
def bne(disp): return (16 << 26) | (4 << 21) | (2 << 16) | (disp & 0xfffc)
def bl_abs(here, target): return (18 << 26) | ((target - here) & 0x03fffffc) | 1
def b_rel(disp): return (18 << 26) | (disp & 0x03fffffc)
def blr(): return 0x4e800020
def slwi(ra, rs, n): return (21 << 26) | (rs << 21) | (ra << 16) | (n << 11) | (0 << 6) | ((31 - n) << 1)
def add(rd, ra, rb): return (31 << 26) | (rd << 21) | (ra << 16) | (rb << 11) | (266 << 1)


def record(v):
    b = bytearray(REC_SIZE)
    struct.pack_into('>QIII', b, 0, v['fpscr'], v['cr'], v['cr_out'], v['fpscr_out'])
    struct.pack_into('>Q', b, 24, v['out'])
    for i, x in enumerate(v['vals']):
        struct.pack_into('>Q', b, 32 + 8 * i, x)
    return bytes(b)


def build_vectors(vecs):
    code = []
    # r25 = FAILS - 4, r30 = failures, r28 = record pointer
    code += li32(25, FAILS - 4) + [addi(30, 0, 0)] + li32(28, REC)
    code.append(b_rel(4 * 8))                     # jump over the fail routine (7 words)
    fail = TEXT + 4 * len(code)
    code += [addi(30, 30, 1), cmpwi(30, 16), (16 << 26) | (12 << 21) | (1 << 16) | 16,   # bgt +16
             slwi(29, 30, 2), add(29, 29, 25), stw(27, 29, 0)]
    code.append(blr())
    assert TEXT + 4 * len(code) == fail + 28
    for idx, v in enumerate(vecs):
        fd, fa, fb, fc = v['regs']
        code += li32(27, idx) if idx >= 0x8000 else [addi(27, 0, idx)]
        code += [lfd(31, 28, 0), mtfsf_all(31), lwz(29, 28, 8), mtcrf_all(29)]
        seen = set()
        for i, reg in enumerate((fd, fa, fb, fc)):
            if reg not in seen:
                seen.add(reg)
                code.append(lfd(reg, 28, 32 + 8 * i))
        code.append(v['opc'])
        code += [mfcr(26), mffs(30), stfd(30, 28, 48), stfd(fd, 28, 56), addi(24, 0, 0)]
        for off, exp, bit in ((56, 24, 1), (60, 28, 2), (52, 16, 4)):
            code += [lwz(3, 28, off), lwz(4, 28, exp), cmpw(3, 4), beq(8), ori(24, 24, bit)]
        code += [lwz(4, 28, 12), cmpw(26, 4), beq(8), ori(24, 24, 8)]
        # r27 |= mask << 24 ; if mask: bl fail
        code += [(21 << 26) | (24 << 21) | (29 << 16) | (24 << 11) | (0 << 6) | (7 << 1),   # rlwinm r29,r24,24,0,7
                 (31 << 26) | (27 << 21) | (27 << 16) | (29 << 11) | (444 << 1),          # or r27,r27,r29
                 cmpwi(24, 0), beq(8)]
        code.append(bl_abs(TEXT + 4 * len(code), fail))
        code.append(addi(28, 28, REC_SIZE))
    # results: r2 = failures, r3 = count, r4..r19 = first failures
    code += [addi(2, 30, 0)] + li32(3, len(vecs)) + li32(25, FAILS)
    for i in range(16):
        code.append(lwz(4 + i, 25, 4 * i))
    code += [addi(31, 30, 0)]
    code += hexdump_code(len(REGS) + 4)
    code += [addi(3, 31, 0), 0x00333304]          # exit(failures)
    text = b''.join(struct.pack('>I', w) for w in code)
    data = bytearray(REC - DATA)
    data[0:16] = b'0123456789abcdef'
    data[0x100:0x100 + 17] = b'REGS nn ________\n'
    for i in range(16):
        struct.pack_into('>I', data, FAILS - DATA + 4 * i, 0xffffffff)
    data += b''.join(record(v) for v in vecs)
    assert TEXT + len(text) <= DATA, 'too many vectors for the text window'
    return text, bytes(data)


def a_op(name, d, a, b, c, rc=0):
    p, xo, _, _ = V.A_OPS[name]
    return V.encA(p, d, a, b, c, xo, rc)


def build_bench(iters):
    """kernel on f1..f8 loaded from DATA+0x400 each iteration, stored back to DATA+0x500"""
    consts = [1.25, -3.5, 0.3, 7.0, 2.0 ** 10 + 0.1, 0.125, -1e3 / 7, 3.0]
    code = li32(28, DATA) + li32(31, iters) + [addi(2, 0, 0)]
    loop = len(code)
    for i in range(8):
        code.append(lfd(1 + i, 28, 0x400 + 8 * i))
    k = [
        a_op('fadd', 9, 1, 2, 0), a_op('fmul', 10, 3, 0, 4), a_op('fsub', 11, 9, 10, 0),
        a_op('fdiv', 12, 11, 4, 0), a_op('fmadd', 13, 1, 3, 2), a_op('fmsub', 14, 12, 8, 6),
        a_op('fnmadd', 15, 13, 6, 14), a_op('fnmsub', 16, 9, 5, 15),
        a_op('fadds', 17, 6, 8, 0), a_op('fmuls', 18, 17, 0, 6), a_op('fdivs', 19, 8, 6, 0),
        a_op('fmadds', 20, 6, 8, 17), a_op('fsubs', 21, 19, 18, 0),
        V.encX(22, 0, 16, 12, 0),                       # frsp f22, f16
        V.encX(23, 0, 12, 15, 0),                       # fctiwz f23, f12
        V.encX(24, 0, 13, 72, 0), V.encX(25, 0, 14, 40, 0), V.encX(26, 0, 15, 264, 0),   # fmr fneg fabs
        V.encX(0, 9, 10, 0, 0),                         # fcmpu cr0, f9, f10
    ]
    code += k
    code += [bne(8), addi(2, 2, 1)]                     # count equal compares (never)
    code += [a_op('fadd', 27, 22, 21, 0), a_op('fmul', 28, 27, 0, 3), a_op('fadd', 29, 28, 20, 0),
             a_op('fmadd', 30, 29, 6, 16)]
    for i, f in enumerate([12, 16, 20, 22, 23, 26, 30]):
        code.append(stfd(f, 28, 0x500 + 8 * i))
    code += [d_form(13, 31, 31, 0xffff)]                # addic. r31,r31,-1
    code.append(bc_back(len(code), loop))
    # checksum of the stored results into r3..r16
    for i in range(14):
        code.append(lwz(3 + i, 28, 0x500 + 4 * i))
    code += hexdump_code(len(REGS) + 4)
    code += [addi(3, 0, 0), 0x00333304]
    text = b''.join(struct.pack('>I', w) for w in code)
    data = bytearray(0x600)
    data[0:16] = b'0123456789abcdef'
    data[0x100:0x100 + 17] = b'REGS nn ________\n'
    for i, x in enumerate(consts):
        struct.pack_into('>d', data, 0x400 + 8 * i, x)
    return text, bytes(data), len(k) + 6


def xform(op31, t, a, b): return (31 << 26) | (t << 21) | (a << 16) | (b << 11) | (op31 << 1)
def mtfsfi7(imm): return (63 << 26) | (7 << 23) | (imm << 12) | (134 << 1)
def rotl1(r): return (21 << 26) | (r << 21) | (r << 16) | (1 << 11) | (0 << 6) | (31 << 1)   # rlwinm r,r,1,0,31
def xor(ra, rs, rb): return (31 << 26) | (rs << 21) | (ra << 16) | (rb << 11) | (316 << 1)


def ls_values(n, seed):
    import random
    r = random.Random(seed)
    dv, wv = [], []
    for i in range(n):
        k = i % 12
        sgn = r.getrandbits(1) << 63
        if k <= 3:      # single range, random low bits
            x = sgn | (r.randint(897, 1150) << 52) | r.getrandbits(52)
        elif k == 4:    # guard bits exactly 100, lsb 0/1
            x = sgn | (r.randint(897, 1150) << 52) | (r.getrandbits(23) << 29) | (4 << 26)
        elif k == 5:    # exact single
            x = sgn | (r.randint(897, 1150) << 52) | (r.getrandbits(23) << 29)
        elif k == 6:    # largest single exponent, all ones -> carry into inf
            x = sgn | (1150 << 52) | (((1 << 23) - 1) << 29) | (r.getrandbits(29) | (r.getrandbits(1) << 28))
        elif k == 7:
            x = r.choice([0, 1 << 63, 1, (1 << 52) - 1, 0x7ff0000000000000, 0xfff0000000000000,
                          0x7ff8000000000000, 0x7ff4000000000001, 0xfff0000000000001])
        elif k == 8:    # below the single range (single denormal or zero)
            x = sgn | (r.randint(800, 896) << 52) | r.getrandbits(52)
        elif k == 9:    # above the single range
            x = sgn | (r.randint(1151, 2046) << 52) | r.getrandbits(52)
        elif k == 10:   # double denormal
            x = sgn | r.getrandbits(52)
        else:
            x = r.getrandbits(64)
        dv.append(x)
        k = i % 8
        if k == 0: w = r.getrandbits(1) << 31 | r.getrandbits(23)                    # denormal / zero
        elif k == 1: w = r.getrandbits(1) << 31 | 0xff << 23 | r.getrandbits(23)     # inf / NaN
        elif k == 2: w = r.choice([0, 0x80000000, 0x7f800000, 0xff800000, 0x7fc00000, 0x7f800001])
        else: w = r.getrandbits(32)
        wv.append(w)
    return dv, wv


def build_ls(n, seed):
    """r20 = doubles, r21 = words, r22 = out (32 bytes per vector), r23 = 8 (x-form index), r31 = count"""
    D0, W0, O0 = DATA + 0x1000, DATA + 0x1000 + 8 * n, DATA + 0x1000 + 12 * n
    dv, wv = ls_values(n, seed)
    code = li32(28, DATA)
    code += [(31 << 26) | (29 << 21) | (83 << 1), d_form(24, 29, 29, 0x2000), (31 << 26) | (29 << 21) | (146 << 1)]  # MSR[FP]
    for r in (3, 4, 5, 6):
        code.append(addi(r, 0, r))
    code.append(addi(23, 0, 8))
    for rn in range(4):
        code.append(mtfsfi7(rn))
        code += li32(20, D0) + li32(21, W0) + li32(22, O0) + li32(31, n)
        loop = len(code)
        code += [
            lfd(1, 20, 0),
            d_form(52, 1, 22, 0),            # stfs f1, 0(r22)
            d_form(48, 2, 22, 0),            # lfs f2, 0(r22)
            stfd(2, 22, 8),
            xform(663, 1, 22, 23),           # stfsx f1, r22, r23 (overwrites word 8..11)
            xform(535, 3, 22, 23),           # lfsx f3, r22, r23
            stfd(3, 22, 16),
            d_form(48, 4, 21, 0),            # lfs f4, 0(r21)
            stfd(4, 22, 24),
            d_form(52, 4, 22, 4),            # stfs f4 (lfs result back to single), 4(r22)
        ]
        for i, rr in enumerate((3, 4, 5, 6, 3, 4, 5, 6)):
            code += [lwz(29, 22, 4 * i), rotl1(rr), xor(rr, rr, 29)]
        # update forms: stfsu/lfsu, stfsux/lfsux move r24 through a scratch area
        code += li32(24, DATA + 0x800) + [d_form(53, 1, 24, 4), d_form(49, 5, 24, 0), stfd(5, 22, 0),
                                         xform(695, 4, 24, 23), xform(567, 6, 24, 23 - 8 + 8), stfd(6, 22, 8)]
        for i, rr in enumerate((3, 4, 5, 6)):
            code += [lwz(29, 22, 4 * i), rotl1(rr), xor(rr, rr, 29)]
        code += [addi(20, 20, 8), addi(21, 21, 4), addi(22, 22, 32), d_form(13, 31, 31, 0xffff)]
        code.append(bc_back(len(code), loop))
    code += [mffs(7), stfd(7, 28, 0x700), lwz(7, 28, 0x704), d_form(14, 31, 0, 0)]
    code += hexdump_code(len(REGS) + 4)
    code += [addi(3, 0, 0), 0x00333304]
    text = b''.join(struct.pack('>I', w) for w in code)
    data = bytearray(0x1000 + 12 * n + 32 * n)
    data[0:16] = b'0123456789abcdef'
    data[0x100:0x100 + 17] = b'REGS nn ________\n'
    for i, x in enumerate(dv):
        struct.pack_into('>Q', data, 0x1000 + 8 * i, x)
    for i, w in enumerate(wv):
        struct.pack_into('>I', data, 0x1000 + 8 * n + 4 * i, w)
    return text, bytes(data)


def bc_back(here, target):
    return (16 << 26) | (4 << 21) | (2 << 16) | (((target - here) * 4) & 0xfffc)    # bne target


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('out')
    ap.add_argument('-n', type=int, default=3000)
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--simple', action='store_true')
    ap.add_argument('--only', default=None)
    ap.add_argument('--bench', type=int, default=0)
    ap.add_argument('--ls', type=int, default=0)
    a = ap.parse_args()
    if a.ls:
        text, data = build_ls(a.ls, a.seed)
        print('%s: lfs/stfs, %d doubles + %d words x 4 RN modes' % (a.out, a.ls, a.ls))
    elif a.bench:
        text, data, nfp = build_bench(a.bench)
        print('%s: bench, %d iterations x %d FP ops' % (a.out, a.bench, nfp))
    else:
        vecs = V.vectors(a.n, a.seed, a.simple, a.only.split(',') if a.only else None)
        text, data = build_vectors(vecs)
        print('%s: %d vectors, %d bytes of code' % (a.out, len(vecs), len(text)))
    with open(a.out, 'wb') as f:
        f.write(elf(text, data))


if __name__ == '__main__':
    main()
