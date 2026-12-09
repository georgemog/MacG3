#!/usr/bin/env python3
"""J1-D-style differential test ELF for the ARMv7 JIT (MacG3).

Generates a PowerPC test ELF (no PPC toolchain needed) that runs a random
sequence of the integer ops the JIT compiles natively (jit/0104-0108:
add/sub/carry/extended, mul, logical, shifts, rotates, compares, CR logical,
mcrf, mcrxr, mfcr/mtcrf, mtspr/mfspr XER/LR/CTR, conditional branches) with
random and edge operands, in a loop, then prints every GPR, CR, XER, LR and
CTR in hex and exits.

Two oracles:
  * lock-step build (CPU=jitc_armv7 LOCKSTEP=1): every block is re-run by
    the interpreter; must end with "0 mismatches" and exit 0;
  * output diff: the "REGS" lines of the generic interpreter and the JIT
    must be identical (sw/g3cpu/tests/run_jit_diff.sh).

OE=1 forms (addo, subfeo., mullwo, ...; jit/0118 in the JIT core,
phase2/0021 in the generic core) are chosen for one XO op in four. The choice
comes from its own random stream, so with --no-oe a seed gives exactly the
pre-0118 ELF (OE = 0 everywhere). divw/divwu are left out unless --div is
given (name such ELFs jl_*): before phase2/0026 + jit/0129 the generic core
single-stepped on divide by zero and the JIT left rD unchanged. Both now give
the same defined result (gen_div_elf.py), so jl_* ELFs are valid for both
oracles; they stay out of the default mix so existing seeds keep their ELFs.
The OE forms divwo/divwuo are not in the default mix but can be named with
--only.

Usage: gen_jit_diff_elf.py <out.elf> [--seed N] [--ops N] [--iters N]
                           [--only OPNAME[,OPNAME...]] [--div] [--no-oe] [--mem] [--mem2]

--mem2 (jit/0124-0125) adds the remaining memory ops: lhau, the X-form update
loads/stores (lwzux ... sthux), byte-reversed (lwbrx, lhbrx, stwbrx, sthbrx),
lmw/stmw (some crossing a page), dcbz and the FP loads/stores (lfd, lfs,
stfd, stfs with update and X forms), sets MSR[FP] first and adds one more
REGS line: a checksum of DATA+0x300..0x4ff, where f0..f31 are stored at the
end.
"""
import argparse
import random
import struct
import sys

TEXT = 0x00100000
DATA = 0x00200000        # hex table at DATA, output buffer at DATA + 0x100
EDGE = [0, 1, 2, 0x7fffffff, 0x80000000, 0x80000001, 0xffffffff, 0xfffffffe,
        0x0000ffff, 0xffff0000, 0x00008000, 0x7fff, 0x1f, 0x20, 0x21, 0x3f]

# registers the random ops may write: r2..r27 (r28 = data base, r29 = tmp,
# r30 = tmp, r31 = loop counter; r0/r1 left alone: rA=0 reads as 0 in D-form)
REGS = list(range(2, 28))
SRC = [0] + REGS


def d_form(op, rd, ra, imm):
    return (op << 26) | (rd << 21) | (ra << 16) | (imm & 0xffff)


def xo(rd, ra, rb, oe, x, rc):
    return (31 << 26) | (rd << 21) | (ra << 16) | (rb << 11) | (oe << 10) | (x << 1) | rc


def xf(rs, ra, rb, x, rc=0):
    return (31 << 26) | (rs << 21) | (ra << 16) | (rb << 11) | (x << 1) | rc


def m_form(op, rs, ra, sh, mb, me, rc):
    return (op << 26) | (rs << 21) | (ra << 16) | (sh << 11) | (mb << 6) | (me << 1) | rc


def spr_field(spr):
    return ((spr & 0x1f) << 5) | (spr >> 5)


def mtspr(spr, rs):
    return (31 << 26) | (rs << 21) | (spr_field(spr) << 11) | (467 << 1)


def mfspr(rd, spr):
    return (31 << 26) | (rd << 21) | (spr_field(spr) << 11) | (339 << 1)


def bc(bo, bi, bd, lk=0):
    return (16 << 26) | (bo << 21) | (bi << 16) | (bd & 0xfffc) | lk


def li32(rd, v):
    """lis rd, hi; ori rd, rd, lo"""
    return [d_form(15, rd, 0, (v >> 16) & 0xffff), d_form(24, rd, rd, v & 0xffff)]


XO_OPS = {  # name: (xo, has_rb, oe_allowed)
    'add': (266, 1, 1), 'addc': (10, 1, 1), 'adde': (138, 1, 1),
    'subf': (40, 1, 1), 'subfc': (8, 1, 1), 'subfe': (136, 1, 1),
    'mullw': (235, 1, 1), 'mulhw': (75, 1, 0), 'mulhwu': (11, 1, 0),
    'divw': (491, 1, 1), 'divwu': (459, 1, 1),
    'neg': (104, 0, 1), 'addme': (234, 0, 1), 'addze': (202, 0, 1),
    'subfme': (232, 0, 1), 'subfze': (200, 0, 1),
}
X_LOGIC = {'and': 28, 'andc': 60, 'or': 444, 'orc': 412, 'xor': 316,
           'nand': 476, 'nor': 124, 'eqv': 284, 'slw': 24, 'srw': 536, 'sraw': 792}
X_UNARY = {'cntlzw': 26, 'extsb': 954, 'extsh': 922}
D_OPS = {'addi': 14, 'addis': 15, 'addic': 12, 'addic.': 13, 'subfic': 8, 'mulli': 7,
         'ori': 24, 'oris': 25, 'xori': 26, 'xoris': 27, 'andi.': 28, 'andis.': 29}
CR_OPS = {'crand': 257, 'crandc': 129, 'creqv': 289, 'crnand': 225, 'crnor': 33,
          'cror': 449, 'crorc': 417, 'crxor': 193}
OTHER = ['cmp', 'cmpl', 'cmpi', 'cmpli', 'rlwinm', 'rlwnm', 'rlwimi', 'srawi',
         'mcrf', 'mcrxr', 'mfcr', 'mtcrf', 'mtxer', 'mfxer', 'mtlr', 'mflr', 'mtctr',
         'mfctr', 'bc', 'li32']
ALL = list(XO_OPS) + list(X_LOGIC) + list(X_UNARY) + list(D_OPS) + list(CR_OPS) + OTHER
# jit/0122: loads/stores (D, X and update forms) on DATA+0x300..0x3ff, base
# r28 = DATA; aligned, sometimes misaligned (slow path). Only with --mem, so
# the default mix (and every existing seed) is unchanged.
MEM_D = {'lwz': (32, 4), 'lwzu': (33, 4), 'lbz': (34, 1), 'lbzu': (35, 1), 'lhz': (40, 2),
         'lhzu': (41, 2), 'lha': (42, 2), 'stw': (36, 4), 'stwu': (37, 4), 'stb': (38, 1),
         'stbu': (39, 1), 'sth': (44, 2), 'sthu': (45, 2)}
MEM_X = {'lwzx': (23, 4), 'lbzx': (87, 1), 'lhzx': (279, 2), 'lhax': (343, 2),
         'stwx': (151, 4), 'stbx': (215, 1), 'sthx': (407, 2)}
MEM = list(MEM_D) + list(MEM_X)
# jit/0124-0125: --mem2. name: (opcode or XO, size); X forms: rA = r30 for update
MEM2_D = {'lhau': (43, 2), 'lfs': (48, 4), 'lfsu': (49, 4), 'lfd': (50, 8), 'lfdu': (51, 8),
          'stfs': (52, 4), 'stfsu': (53, 4), 'stfd': (54, 8), 'stfdu': (55, 8)}
MEM2_X = {'lwzux': (55, 4), 'lbzux': (119, 1), 'lhzux': (311, 2), 'lhaux': (375, 2),
          'stwux': (183, 4), 'stbux': (247, 1), 'sthux': (439, 2),
          'lwbrx': (534, 4), 'lhbrx': (790, 2), 'stwbrx': (662, 4), 'sthbrx': (918, 2),
          'lfsx': (535, 4), 'lfsux': (567, 4), 'lfdx': (599, 8), 'lfdux': (631, 8),
          'stfsx': (663, 4), 'stfsux': (695, 4), 'stfdx': (727, 8), 'stfdux': (759, 8),
          'dcbz': (1014, 32)}
MEM2 = list(MEM2_D) + list(MEM2_X) + ['lmw', 'stmw']
FP_MEM = ('lfs', 'lfd', 'stfs', 'stfd')
# jit/0248: lswi/lswx/stswi/stswx on DATA+0x300..0x4ff (byte-aligned, NB 0..32, registers wrapping
# within r2..r27 for the loads), only by name (--only, with --mem2 for the checksum): not in ALL, so
# the default mix (and every existing seed) is unchanged
STR = ['lswi', 'lswx', 'stswi', 'stswx']
# always OE=1, divide by zero defined: only by name (--only), not in ALL, so
# the default mix (and every existing seed) is unchanged
OE_ONLY = {'divwo': 491, 'divwuo': 459}


def rnd_imm(r):
    return r.choice([0, 1, 0x7fff, 0x8000, 0xffff, 0xfffe, 0x1f, 0x20, r.getrandbits(16)])


DIV = False
MEMOPS = False
MEMOPS2 = False
OE = True
OE_RNG = random.Random(0)


def gen_op(r, name):
    """one op -> list of words (bc returns 2 words: branch + skipped insn)"""
    rd, ra, rb = r.choice(REGS), r.choice(SRC), r.choice(SRC)
    if name in XO_OPS:
        x, has_rb, oe_ok = XO_OPS[name]
        # OE from its own stream: the main stream is the same as with --no-oe
        oe = 1 if (OE and oe_ok and OE_RNG.randrange(4) == 0) else 0
        return [xo(rd, ra if ra else r.choice(REGS), rb if has_rb else 0, oe, x, r.randint(0, 1))]
    if name in MEM_D or name in MEM_X:
        size = (MEM_D.get(name) or MEM_X.get(name))[1]
        off = r.randrange(0, 0xf0) & ~(size - 1)
        if size > 1 and r.randrange(6) == 0:
            off |= 1                                          # misaligned: slow path
        st = name.startswith('st')
        reg = r.choice(SRC) if st else rd
        if name in MEM_X:
            return [d_form(14, 29, 0, 0x300 + off), xf(reg, 28, 29, MEM_X[name][0])]
        if name.endswith('u'):                                # r30 = base, updated
            return [d_form(14, 30, 28, 0x300), d_form(MEM_D[name][0], reg, 30, off)]
        return [d_form(MEM_D[name][0], reg, 28, 0x300 + off)]
    if name in STR:
        nb = r.choice([0, 1, 2, 3, 4, 5, 7, 8, 13, 16, 31, 32]) if name.endswith('x') else r.randrange(1, 33)
        if name.endswith('x') and r.randrange(8) == 0:
            nb = 0
        n = max(1, (nb + 3) // 4)
        reg = r.randrange(2, 28 - n + 1) if name.startswith('l') else r.randrange(32)
        off = r.randrange(0, 0x200 - 32)
        c = [d_form(14, 30, 28, 0x300 + off)]                     # r30 = EA base
        if name.endswith('x'):
            c += [d_form(14, 29, 0, nb), mtspr(1, 29), d_form(14, 29, 0, 0)]   # XER[n] = nb, rB = r29 = 0
            x = 533 if name == 'lswx' else 661
            return c + [xf(reg, 30, 29, x)]
        x = 597 if name == 'lswi' else 725
        return c + [xf(reg, 30, nb & 31, x)]
    if name in ('lmw', 'stmw'):
        rs = r.choice(REGS)
        n = 32 - rs
        if r.randrange(6) == 0:
            base = 0xff0 - 4 * r.randrange(4)                 # crosses DATA + 0x1000: slow path
        else:
            base = 0x300 + 4 * r.randrange((0x100 - 4 * n) // 4 + 1)
        if name == 'stmw':
            return [(47 << 26) | (rs << 21) | (28 << 16) | base]
        # lmw writes rD..r31: keep r28 (DATA) and r31 (loop counter)
        return [d_form(36, 31, 28, 0x2f0), (46 << 26) | (rs << 21) | (28 << 16) | base] + \
            li32(28, DATA) + [d_form(32, 31, 28, 0x2f0)]
    if name in MEM2_D or name in MEM2_X:
        size = (MEM2_D.get(name) or MEM2_X.get(name))[1]
        fp = name.startswith(FP_MEM)
        st = name.startswith('st')
        reg = r.randrange(32) if fp else (r.choice(SRC) if st else rd)
        if name == 'dcbz':
            return [d_form(14, 29, 0, 0x300 + r.randrange(0, 0x100)), xf(0, 28, 29, 1014)]
        off = r.randrange(0, 0xf0) & ~(min(size, 8) - 1)
        if size > 1 and r.randrange(6) == 0:
            off |= r.choice([1, 2, 4]) & (size - 1) or 1       # misaligned: slow path
        if name in MEM2_X:
            x = MEM2_X[name][0]
            if name.endswith('ux'):                           # r30 = base, updated
                return [d_form(14, 30, 28, 0x300), d_form(14, 29, 0, off), xf(reg, 30, 29, x)]
            return [d_form(14, 29, 0, 0x300 + off), xf(reg, 28, 29, x)]
        if name.endswith('u'):
            return [d_form(14, 30, 28, 0x300), d_form(MEM2_D[name][0], reg, 30, off)]
        return [d_form(MEM2_D[name][0], reg, 28, 0x300 + off)]
    if name in OE_ONLY:
        return [xo(rd, ra if ra else r.choice(REGS), rb, 1, OE_ONLY[name], r.randint(0, 1))]
    if name in X_LOGIC:
        return [xf(r.choice(SRC), rd, rb, X_LOGIC[name], r.randint(0, 1))]
    if name in X_UNARY:
        return [xf(r.choice(SRC), rd, 0, X_UNARY[name], r.randint(0, 1))]
    if name in D_OPS:
        op = D_OPS[name]
        if name in ('ori', 'oris', 'xori', 'xoris', 'andi.', 'andis.'):
            return [d_form(op, r.choice(SRC), rd, rnd_imm(r))]  # rS, rA order
        return [d_form(op, rd, ra, rnd_imm(r))]
    if name in CR_OPS:
        return [(19 << 26) | (r.randrange(32) << 21) | (r.randrange(32) << 16) |
                (r.randrange(32) << 11) | (CR_OPS[name] << 1)]
    if name == 'cmp':
        return [(31 << 26) | (r.randrange(8) << 23) | (r.choice(SRC) << 16) | (rb << 11)]
    if name == 'cmpl':
        return [(31 << 26) | (r.randrange(8) << 23) | (r.choice(SRC) << 16) | (rb << 11) | (32 << 1)]
    if name == 'cmpi':
        return [(11 << 26) | (r.randrange(8) << 23) | (r.choice(SRC) << 16) | rnd_imm(r)]
    if name == 'cmpli':
        return [(10 << 26) | (r.randrange(8) << 23) | (r.choice(SRC) << 16) | rnd_imm(r)]
    if name == 'rlwinm':
        return [m_form(21, r.choice(SRC), rd, r.randrange(32), r.randrange(32), r.randrange(32), r.randint(0, 1))]
    if name == 'rlwnm':
        return [m_form(23, r.choice(SRC), rd, rb, r.randrange(32), r.randrange(32), r.randint(0, 1))]
    if name == 'rlwimi':
        return [m_form(20, r.choice(SRC), rd, r.randrange(32), r.randrange(32), r.randrange(32), r.randint(0, 1))]
    if name == 'srawi':
        return [xf(r.choice(SRC), rd, r.randrange(32), 824, r.randint(0, 1))]
    if name == 'mcrf':
        return [(19 << 26) | (r.randrange(8) << 23) | (r.randrange(8) << 18)]
    if name == 'mcrxr':
        return [(31 << 26) | (r.randrange(8) << 23) | (512 << 1)]
    if name == 'mfcr':
        return [(31 << 26) | (rd << 21) | (19 << 1)]
    if name == 'mtcrf':
        return [(31 << 26) | (r.choice(SRC) << 21) | (r.randrange(256) << 12) | (144 << 1)]
    if name == 'mtxer':
        return [mtspr(1, r.choice(SRC))]
    if name == 'mfxer':
        return [mfspr(rd, 1)]
    if name == 'mtlr':
        return [mtspr(8, r.choice(SRC))]
    if name == 'mflr':
        return [mfspr(rd, 8)]
    if name == 'mtctr':
        return [mtspr(9, r.choice(SRC))]
    if name == 'mfctr':
        return [mfspr(rd, 9)]
    if name == 'bc':
        # forward over one instruction; every BO class incl. CTR-decrementing
        bo = r.choice([4, 12, 20, 0, 2, 8, 10, 16, 18, 5, 13])
        skipped = gen_op(r, r.choice([n for n in list(XO_OPS) + list(X_LOGIC)
                                      if DIV or n not in ('divw', 'divwu')]))[0]
        return [bc(bo, r.randrange(32), 8, r.randint(0, 3) == 0), skipped]
    if name == 'li32':
        return li32(rd, r.choice(EDGE + [r.getrandbits(32)]))
    raise ValueError(name)


def checksum_code():
    """--mem2: f0..f31 to DATA+0x400, then r30 = rotate-xor of the words at
    DATA+0x300..0x4ff (needs r28 = DATA)."""
    c = li32(28, DATA)
    c += [d_form(54, f, 28, 0x400 + 8 * f) for f in range(32)]   # stfd
    c.append(d_form(14, 30, 0, 0))
    for off in range(0x300, 0x500, 4):
        c.append(d_form(32, 29, 28, off))                     # lwz r29
        c.append(m_form(21, 30, 30, 1, 0, 31, 0))             # rotlwi r30, r30, 1
        c.append(xf(30, 30, 29, 316))                         # xor r30, r30, r29
    return c


def hexdump_code(nwords):
    """Store r2..r27, CR, XER, LR, CTR (and with --mem2 the checksum in r30)
    at DATA+0x200, hex them into DATA+0x100 and print one line per value.
    r28 = DATA."""
    c = []
    c += li32(28, DATA)
    slot = 0
    for reg in REGS:
        c.append(d_form(36, reg, 28, 0x200 + 4 * slot))  # stw
        slot += 1
    if MEMOPS2:
        c.append(d_form(36, 30, 28, 0x200 + 4 * slot))
        slot += 1
    for get in ((31 << 26) | (29 << 21) | (19 << 1), mfspr(29, 1), mfspr(29, 8), mfspr(29, 9)):
        c.append(get)
        c.append(d_form(36, 29, 28, 0x200 + 4 * slot))
        slot += 1
    assert slot == nwords
    # line buffer: "REGS nn xxxxxxxx\n" built per value
    for i in range(nwords):
        c.append(d_form(32, 29, 28, 0x200 + 4 * i))          # lwz r29, val
        for k in range(8):
            sh = (4 * (k + 1)) & 31                           # nibble k from the top
            c.append(m_form(21, 29, 30, sh, 28, 31, 0))       # rlwinm r30,r29,sh,28,31
            c.append(xf(30, 30, 28, 87))                      # lbzx r30, r28, r30 (table)
            c.append(d_form(38, 30, 28, 0x100 + 8 + k))       # stb r30, buf+8+k
        c.append(d_form(14, 30, 0, ord('0') + i // 10))       # index digits
        c.append(d_form(38, 30, 28, 0x100 + 5))
        c.append(d_form(14, 30, 0, ord('0') + i % 10))
        c.append(d_form(38, 30, 28, 0x100 + 6))
        c.append(d_form(14, 3, 28, 0x100))                    # addi r3, r28, buf
        c.append(d_form(14, 4, 0, 17))                        # li r4, 17
        c.append(0x00333303)                                  # print
    return c


def build(seed, nops, iters, only):
    global OE_RNG
    r = random.Random(seed)
    OE_RNG = random.Random(seed * 7919 + 0x0e)
    names = only or [n for n in ALL if DIV or n not in ('divw', 'divwu')] + (MEM * 2 if MEMOPS else []) \
        + (MEM2 * 2 if MEMOPS2 else [])
    code = li32(28, DATA) if (MEMOPS or MEMOPS2 or any(n in MEM + MEM2 for n in names)) else []
    if MEMOPS2 or any(n in MEM2 for n in names):
        # MSR[FP] = 1: mfmsr r29 ; ori r29, r29, 0x2000 ; mtmsr r29
        code += [(31 << 26) | (29 << 21) | (83 << 1), d_form(24, 29, 29, 0x2000),
                 (31 << 26) | (29 << 21) | (146 << 1)]
    # initial register values
    for reg in REGS:
        code += li32(reg, r.choice(EDGE + [r.getrandbits(32)] * 3))
    code += li32(31, iters)
    code.append(mtspr(1, r.choice(REGS)))
    body_start = len(code)
    n = 0
    while n < nops:
        ws = gen_op(r, r.choice(names))
        code += ws
        n += len(ws)
        if r.randrange(16) == 0:     # end a block now and then
            code.append((18 << 26) | 4)                       # b .+4
    # loop: addic. r31,r31,-1 ; bne body_start
    code.append(d_form(13, 31, 31, 0xffff))
    disp = (body_start - len(code)) * 4
    code.append(bc(4, 2, disp))
    if MEMOPS2:
        code += checksum_code()
    code += hexdump_code(len(REGS) + 4 + (1 if MEMOPS2 else 0))
    code += [d_form(14, 3, 0, 0), 0x00333304]                 # li r3,0 ; exit
    text = b''.join(struct.pack('>I', w) for w in code)
    # --mem2: lmw/stmw that cross DATA + 0x1000 must stay inside the ELF
    data = bytearray(0x1100 if (MEMOPS2 or any(n in MEM2 for n in names)) else 0x400)
    data[0:16] = b'0123456789abcdef'
    data[0x100:0x100 + 17] = b'REGS nn ________\n'
    return text, bytes(data)


def elf(text, data):
    ehsize, phsize = 52, 32
    phnum = 2
    off_text = 0x1000
    off_data = off_text + ((len(text) + 0xfff) & ~0xfff)
    hdr = b'\x7fELF' + bytes([1, 2, 1, 0]) + bytes(8)
    hdr += struct.pack('>HHIIIIIHHHHHH', 2, 20, 1, TEXT, ehsize, 0, 0, ehsize, phsize, phnum, 40, 0, 0)
    ph = struct.pack('>IIIIIIII', 1, off_text, TEXT, TEXT, len(text), len(text), 5, 0x1000)
    ph += struct.pack('>IIIIIIII', 1, off_data, DATA, DATA, len(data), len(data), 6, 0x1000)
    out = bytearray(hdr + ph)
    out += bytes(off_text - len(out)) + text
    out += bytes(off_data - len(out)) + data
    return bytes(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('out')
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--ops', type=int, default=400, help='random ops in the loop body')
    ap.add_argument('--iters', type=int, default=2000, help='loop iterations')
    ap.add_argument('--only', default='', help='comma-separated op names (default: all)')
    ap.add_argument('--div', action='store_true', help='add divw/divwu (jl_* ELFs)')
    ap.add_argument('--no-oe', action='store_true', help='OE = 0 everywhere (the pre-jit/0118 ELFs)')
    ap.add_argument('--mem', action='store_true', help='add loads/stores (jit/0122 soft-TLB)')
    ap.add_argument('--mem2', action='store_true', help='add the jit/0124-0125 memory ops (see above)')
    a = ap.parse_args()
    global DIV, OE, MEMOPS, MEMOPS2
    DIV = a.div
    MEMOPS = a.mem
    MEMOPS2 = a.mem2
    OE = not a.no_oe
    only = [x for x in a.only.split(',') if x]
    for x in only:
        if x not in ALL and x not in OE_ONLY and x not in MEM and x not in MEM2 and x not in STR:
            sys.exit('unknown op %s (known: %s)' % (x, ' '.join(ALL + list(OE_ONLY) + MEM + MEM2)))
    text, data = build(a.seed, a.ops, a.iters, only)
    with open(a.out, 'wb') as f:
        f.write(elf(text, data))


if __name__ == '__main__':
    main()
