#!/usr/bin/env python3
"""Self-checking branch-with-link test ELF (MacG3, phase2/0024, jit/0123).

PowerPC Book I: for bc, bclr and bcctr with LK=1, LR is set to CIA + 4
whether or not the branch is taken (for bclr the target is the LR value from
before the instruction). PearPC's interpreters set LR only on a taken branch;
Mac OS 9.2.2's NanoKernel finds its own base with a not-taken "beql" followed
by "mflr" (docs/debug_922_crash.md), got 0 - 0x1c = 0xffffffe4 and failed to
protect itself.

The generic interpreter and the JIT had the same bug, so the J1-D register
diff (gen_jit_diff_elf.py, which already emits random bcl) could not see it.
This ELF checks against values computed here from the architecture: for
every case (bc / bclr / bcctr x LK 0/1 x BO forms x CR bit set/clear x CTR
1/2) it records whether the branch was taken, LR and CTR, and counts every
difference. It prints the REGS lines like the J1-D ELFs (so it can also be a
jd_* case for run_jit_diff.sh) and exits with the number of failures (0 =
pass).

Usage: gen_bcl_elf.py <out.elf>
"""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_jit_diff_elf import (TEXT, DATA, REGS, d_form, mtspr, mfspr, bc, li32,  # noqa: E402
                              hexdump_code, elf)

LR_SENTINEL = 0x5eed0000
FAIL = 30           # r30 = failure count
TAKEN = 27          # r27 = 1 if the branch went to its target


def b_rel(disp):
    return (18 << 26) | (disp & 0x03fffffc)


def mtcrf_all(rs):
    return (31 << 26) | (rs << 21) | (0xff << 12) | (144 << 1)


def cmpw(ra, rb):
    return (31 << 26) | (ra << 16) | (rb << 11)


def cmpwi(ra, imm):
    return d_form(11, 0, ra, imm)


def xl(bo, bi, xo, lk):
    return (19 << 26) | (bo << 21) | (bi << 16) | (xo << 1) | lk


def check_eq(reg, value):
    """r26 = value; if reg != r26: r30 += 1"""
    return li32(26, value) + [cmpw(reg, 26), bc(12, 2, 8), d_form(14, FAIL, FAIL, 1)]


def model(kind, bo, crbit, ctr):
    """Architected outcome: (taken, ctr after)."""
    if kind != 'bcctr' and not (bo & 4):
        ctr = (ctr - 1) & 0xffffffff
        ctr_ok = (ctr != 0) ^ bool(bo & 2)
    else:
        ctr_ok = True
    cond_ok = bool(bo & 16) or (crbit == bool(bo & 8))
    return ctr_ok and cond_ok, ctr


def cases():
    out = []
    bo_ctr = [0, 2, 8, 10, 16, 18]          # decrement CTR (bc, bclr only)
    bo_cr = [4, 12, 20]                     # no CTR decrement
    for kind in ('bc', 'bclr', 'bcctr'):
        bos = bo_cr + ([] if kind == 'bcctr' else bo_ctr)
        for bo in bos:
            for crbit in (False, True):
                for ctr in (1, 2):
                    for lk in (1, 0):
                        out.append((kind, bo, crbit, ctr, lk))
    return out


def build():
    code = [d_form(14, FAIL, 0, 0)]          # li r30, 0
    ncases = 0
    for kind, bo, crbit, ctr, lk in cases():
        bi = 2                               # cr0[EQ], as in the NanoKernel's beql
        cr = 0x20000000 if crbit else 0x80000000
        code += li32(29, cr) + [mtcrf_all(29)]
        code += li32(29, LR_SENTINEL) + [mtspr(8, 29)]
        code += li32(29, ctr) + [mtspr(9, 29)]
        # A: branch -> T (A + 8); A + 4: b NT
        a = TEXT + 4 * (len(code) + (6 if kind != 'bc' else 0))
        t = a + 8
        if kind == 'bclr':
            code += li32(29, t) + [mtspr(8, 29)] + li32(29, ctr) + [mtspr(9, 29)]
            lr_before = t
        elif kind == 'bcctr':
            code += li32(29, t) + [mtspr(9, 29)] + li32(29, LR_SENTINEL) + [mtspr(8, 29)]
            lr_before = LR_SENTINEL
        else:
            lr_before = LR_SENTINEL
        assert TEXT + 4 * len(code) == a
        if kind == 'bc':
            code.append(bc(bo, bi, 8, lk))
        elif kind == 'bclr':
            code.append(xl(bo, bi, 16, lk))
        else:
            code.append(xl(bo, bi, 528, lk))
        code.append(b_rel(12))                               # A+4: b NT
        code += [d_form(14, TAKEN, 0, 1), b_rel(8)]          # T: li r27,1 ; b CHK
        code += [d_form(14, TAKEN, 0, 0)]                    # NT: li r27,0
        # CHK
        taken, ctr_after = model(kind, bo, crbit, ctr if kind != 'bcctr' else t)
        if kind == 'bcctr':
            ctr_after = t
        lr_after = (a + 4) if lk else lr_before
        code += [mfspr(29, 8)] + check_eq(29, lr_after)
        code += [mfspr(29, 9)] + check_eq(29, ctr_after)
        code += [cmpwi(TAKEN, 1 if taken else 0), bc(12, 2, 8), d_form(14, FAIL, FAIL, 1)]
        ncases += 1
    # hexdump_code uses r3, r4, r28-r30: keep the count in r31 (and in r2,
    # which is in the REGS dump as "REGS 00")
    code += [d_form(24, FAIL, 31, 0), d_form(14, 2, FAIL, 0)]  # mr r31,r30 ; addi r2,r30,0
    code += hexdump_code(len(REGS) + 4)
    code += [d_form(24, 31, 3, 0), 0x00333304]                # mr r3,r31 ; exit
    text = b''.join(struct.pack('>I', w) for w in code)
    data = bytearray(0x400)
    data[0:16] = b'0123456789abcdef'
    data[0x100:0x100 + 17] = b'REGS nn ________\n'
    return text, bytes(data), ncases


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    text, data, n = build()
    with open(sys.argv[1], 'wb') as f:
        f.write(elf(text, data))
    print('%s: %d branch cases, %d bytes of code' % (sys.argv[1], n, len(text)))


if __name__ == '__main__':
    main()
