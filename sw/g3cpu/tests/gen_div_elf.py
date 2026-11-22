#!/usr/bin/env python3
"""Self-checking divide corner-case test ELF (MacG3, phase2/0026, jit/0129).

divw and divwu by zero, and divw 0x80000000 / -1, leave rD undefined in the
architecture; a 750 does not trap. PearPC's generic core called its
debugger on a zero divisor (Mac OS 9.2.2 on the Rage Pro RTL stopped at
ppc_alu.cc:312), and the JIT core's interpreter left rD unchanged. The
values used by both cores now are Dolphin's for the Gekko, a 750CXe
derivative (Source/Core/Core/PowerPC/Interpreter/Interpreter_Integer.cpp,
Interpreter::divwx / divwux):

    divw[o][.]   b == 0 or (a == 0x80000000 and b == -1):
                 rD = 0xffffffff if a < 0 else 0, overflow
    divwu[o][.]  b == 0: rD = 0, overflow
    OE=1         XER[OV] = overflow, XER[SO] |= overflow
    OE=0         XER unchanged
    Rc=1         CR0 = LT/GT/EQ of rD (signed) | XER[SO] after the op;
                 CR1..CR7 unchanged

For every op (divw, divwu) x OE x Rc x operand pair (ordinary, signed and
unsigned corner cases, every zero-divisor sign) x starting XER (clear, and
SO|OV|CA set) this checks rD, the whole XER (mfxer) and the whole CR
(mfcr) against the model here, and counts the differences. Like
gen_bcl_elf.py it prints the J1-D REGS lines (so it can be a jd_* case for
run_jit_diff.sh) and exits with the number of failed checks (0 = pass).

Usage: gen_div_elf.py <out.elf>
"""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_jit_diff_elf import (TEXT, REGS, d_form, xo, mtspr, mfspr, li32,  # noqa: E402
                              hexdump_code, elf)
from gen_bcl_elf import FAIL, check_eq, mtcrf_all  # noqa: E402

RA, RB, RD, TMP = 5, 6, 7, 29
CR_INIT = 0x5a5a5a5a          # every CR field non-zero, CR0 = 0b0101
XER_SO, XER_OV, XER_CA = 0x80000000, 0x40000000, 0x20000000
OPS = {'divw': 491, 'divwu': 459}
PAIRS = [
    (100, 7), (0xffffff9c, 7), (100, 0xfffffff9), (0xffffff9c, 0xfffffff9),
    (0, 5), (7, 100), (0x7fffffff, 1), (0xffffffff, 0xffffffff),
    (0x80000000, 0xffffffff),            # divw overflow; divwu: 0
    (0x80000000, 1), (0x80000001, 0xffffffff),
    (0, 0), (1, 0), (0x7fffffff, 0), (0x80000000, 0), (0xffffffff, 0),
    (0xfffffff0, 0),
]
XER_INIT = [0, XER_SO | XER_OV | XER_CA]


def s32(v):
    return v - (1 << 32) if v & 0x80000000 else v


def mfxer(rd):
    return mfspr(rd, 1)


def mfcr(rd):
    return (31 << 26) | (rd << 21) | (19 << 1)


def model(op, a, b, oe, rc, xer):
    if op == 'divw':
        ov = b == 0 or (a == 0x80000000 and b == 0xffffffff)
        if ov:
            d = 0xffffffff if s32(a) < 0 else 0
        else:
            q = abs(s32(a)) // abs(s32(b))          # truncate towards zero
            d = (q if (s32(a) < 0) == (s32(b) < 0) else -q) & 0xffffffff
    else:
        ov = b == 0
        d = 0 if ov else a // b
    if oe:
        xer = (xer & ~XER_OV) | (XER_SO | XER_OV if ov else 0)
        xer &= 0xffffffff
    cr = CR_INIT
    if rc:
        f = 8 if s32(d) < 0 else 4 if s32(d) > 0 else 2
        f |= 1 if xer & XER_SO else 0
        cr = (cr & 0x0fffffff) | (f << 28)
    return d, xer, cr


def cases():
    for op in OPS:
        for oe in (0, 1):
            for rc in (0, 1):
                for a, b in PAIRS:
                    for x in XER_INIT:
                        yield op, a, b, oe, rc, x


def build():
    code = [d_form(14, FAIL, 0, 0)]          # li r30, 0
    n = 0
    for op, a, b, oe, rc, x in cases():
        d, xer, cr = model(op, a, b, oe, rc, x)
        code += li32(TMP, CR_INIT) + [mtcrf_all(TMP)]
        code += li32(TMP, x) + [mtspr(1, TMP)]
        code += li32(RA, a) + li32(RB, b) + li32(RD, 0x0badf00d)
        code.append(xo(RD, RA, RB, oe, OPS[op], rc))
        # read XER and CR before check_eq's cmpw changes CR0
        code += [mfcr(28)] + [mfxer(TMP)] + check_eq(TMP, xer)
        code += check_eq(28, cr)
        code += check_eq(RD, d)
        n += 1
    code += [d_form(24, FAIL, 31, 0), d_form(14, 2, FAIL, 0)]  # mr r31,r30 ; addi r2,r30,0
    code += hexdump_code(len(REGS) + 4)
    code += [d_form(24, 31, 3, 0), 0x00333304]                # mr r3,r31 ; exit
    text = b''.join(struct.pack('>I', w) for w in code)
    data = bytearray(0x400)
    data[0:16] = b'0123456789abcdef'
    data[0x100:0x100 + 17] = b'REGS nn ________\n'
    return text, bytes(data), n


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    text, data, n = build()
    with open(sys.argv[1], 'wb') as f:
        f.write(elf(text, data))
    print('%s: %d divide cases, %d bytes of code' % (sys.argv[1], n, len(text)))


if __name__ == '__main__':
    main()
