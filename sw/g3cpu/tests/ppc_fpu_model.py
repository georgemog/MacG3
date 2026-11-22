#!/usr/bin/env python3
"""Reference model of PowerPC 750 floating point (J3, docs/jit_j3.md), exact rational arithmetic.

Independent of the C implementation (cpu_jitc_armv7/ppc_fpu_ieee.h, host VFP + integer FMA):
every result is the exact value (fractions.Fraction) rounded once to the target format.
It implements the FPSCR model the JIT core uses (exact mode):

  FPRF = class of the result (single-precision class for single ops), FI = inexact, XX |= FI,
  OX/UX/ZX/VX* sticky, FX on a 0 -> 1 exception bit, VX/FEX summaries, FR always cleared,
  UX = tiny before rounding and inexact, NaN result = first NaN of A, B, C quieted
  (single: fraction cut to 23 bits), default NaN 0x7ff8000000000000, VE/ZE = 1 suppress the
  result write, fctiw/mffs high word 0xfff80000.

Used by gen_fpu_elf.py (self-checking guest ELF) and fpu_ieee_test (host unit test).
"""
from fractions import Fraction
import struct

FX, FEX, VX, OX, UX, ZX, XX = 1 << 31, 1 << 30, 1 << 29, 1 << 28, 1 << 27, 1 << 26, 1 << 25
VXSNAN, VXISI, VXIDI, VXZDZ, VXIMZ, VXVC = 1 << 24, 1 << 23, 1 << 22, 1 << 21, 1 << 20, 1 << 19
FR, FI = 1 << 18, 1 << 17
VXSOFT, VXSQRT, VXCVI = 1 << 10, 1 << 9, 1 << 8
VE, OE, UE, ZE, XE = 0x80, 0x40, 0x20, 0x10, 0x08
EXC_BITS = 0x1ff80700
VX_BITS = 0x01f80700
FPRF_MASK = 0x1f000
SIGN = 1 << 63
QBIT = 1 << 51
DEFNAN = 0x7ff8000000000000
CVT_HI = 0xfff80000 << 32


def isnan(x): return (x & ~SIGN) > 0x7ff0000000000000
def issnan(x): return isnan(x) and not (x & QBIT)
def isinf(x): return (x & ~SIGN) == 0x7ff0000000000000
def iszero(x): return (x & ~SIGN) == 0


def value(x):
    """exact Fraction of a finite double"""
    s = -1 if x >> 63 else 1
    e = (x >> 52) & 0x7ff
    m = x & ((1 << 52) - 1)
    if e == 0:
        return s * Fraction(m, 1 << 1074)
    v = Fraction((1 << 52) | m) * Fraction(2) ** (e - 1075)
    return s * v


def d2s_bits(x):
    """single-representable double -> its float32 bits (exact)"""
    return struct.unpack('>I', struct.pack('>f', struct.unpack('>d', struct.pack('>Q', x))[0]))[0]


def s2d_bits(u):
    return struct.unpack('>Q', struct.pack('>d', struct.unpack('>f', struct.pack('>I', u))[0]))[0]


def round_fmt(q, neg, mode, single):
    """round |q| (Fraction > 0, sign neg) to double (single=False) or single.
    mode 0 near, 1 zero, 2 +inf, 3 -inf. Returns (double bits, inexact, overflow, tiny)."""
    prec, emin, emax = (24, -126, 127) if single else (53, -1022, 1023)
    a = q
    # exponent e with 2^e <= a < 2^(e+1)
    e = a.numerator.bit_length() - a.denominator.bit_length()
    if Fraction(2) ** e > a:
        e -= 1
    tiny = e < emin
    qe = max(e, emin) - (prec - 1)
    m = a / Fraction(2) ** qe
    n = m.numerator // m.denominator
    rem = m - n
    inexact = rem != 0
    up = False
    if inexact:
        if mode == 0:
            up = rem > Fraction(1, 2) or (rem == Fraction(1, 2) and (n & 1))
        elif mode == 2:
            up = not neg
        elif mode == 3:
            up = neg
    n += up
    if n == 1 << prec:
        n >>= 1
        qe += 1
    sgn = SIGN if neg else 0
    if n >= 1 << (prec - 1) and qe + prec - 1 > emax:
        inf = mode == 0 or (mode == 2 and not neg) or (mode == 3 and neg)
        if single:
            r = s2d_bits((0x7f800000 if inf else 0x7f7fffff) | (0x80000000 if neg else 0))
        else:
            r = sgn | (0x7ff0000000000000 if inf else 0x7fefffffffffffff)
        return r, True, True, tiny
    v = Fraction(n) * Fraction(2) ** qe
    if single:
        f = struct.unpack('>f', struct.pack('>f', float(v)))[0]   # exact: v is single-representable
        r = struct.unpack('>Q', struct.pack('>d', f))[0] | sgn
    else:
        if n >= 1 << 52:
            r = sgn | ((qe + 52 + 1023) << 52) | (n & ((1 << 52) - 1))
        else:
            r = sgn | n
    return r, inexact, False, tiny


def fprf(x, single):
    neg = x >> 63
    e = (x >> 52) & 0x7ff
    if e == 0x7ff:
        if x & ((1 << 52) - 1):
            return 0x11000
        return 0x09000 if neg else 0x05000
    if iszero(x):
        return 0x12000 if neg else 0x02000
    den = (e < 1023 - 126) if single else (e == 0)
    if den:
        return 0x18000 if neg else 0x14000
    return 0x08000 if neg else 0x04000


def summary(f):
    f &= ~(VX | FEX)
    if f & VX_BITS:
        f |= VX
    if (f >> 22) & f & 0xf8:
        f |= FEX
    return f & 0xffffffff


def merge(f, exc):
    if exc & ~f & EXC_BITS:
        f |= FX
    return summary(f | exc)


def commit(fpscr, res, exc, kind):
    """kind: 'd', 's' (FPRF class) or None (FPRF unchanged). Returns (frD or None, fpscr)."""
    f = fpscr
    suppress = ((exc & VX_BITS) and (f & VE)) or ((exc & ZX) and (f & ZE))
    f &= ~(FR | FI)
    out = None
    if not suppress:
        out = res
        if kind:
            f = (f & ~FPRF_MASK) | fprf(res, kind == 's')
        f |= exc & FI
    return out, merge(f, exc & ~FI)


def nan_res(n, single):
    n |= QBIT
    return n & 0xffffffffe0000000 if single else n


def arith(op, single, fpscr, a, b, c):
    """op: add sub mul div madd msub nmadd nmsub. mul uses a, c; add/sub/div a, b."""
    rn = fpscr & 3
    kind = 's' if single else 'd'
    fused = op in ('madd', 'msub', 'nmadd', 'nmsub')
    usesB = op != 'mul'
    usesC = op == 'mul' or fused
    neg = op in ('nmadd', 'nmsub')
    subB = op in ('msub', 'nmsub')
    imz = usesC and ((isinf(a) and iszero(c)) or (iszero(a) and isinf(c)))
    ops = [a] + ([b] if usesB else []) + ([c] if usesC else [])
    exc = 0
    if any(isnan(x) for x in ops):
        if any(issnan(x) for x in ops):
            exc |= VXSNAN
        if fused and imz:
            exc |= VXIMZ
        n = next(x for x in ops if isnan(x))
        return commit(fpscr, nan_res(n, single), exc, kind)
    if op in ('add', 'sub'):
        if isinf(a) and isinf(b) and (bool((a ^ b) >> 63) != (op == 'sub')):
            exc |= VXISI
    elif op == 'mul':
        if imz:
            exc |= VXIMZ
    elif op == 'div':
        if isinf(a) and isinf(b):
            exc |= VXIDI
        elif iszero(a) and iszero(b):
            exc |= VXZDZ
        elif iszero(b) and not isinf(a):
            exc |= ZX
    else:
        if imz:
            exc |= VXIMZ
        elif (isinf(a) or isinf(c)) and isinf(b) and (bool((a ^ c) >> 63) != (bool(b >> 63) != subB)):
            exc |= VXISI
    if exc & VX_BITS:
        return commit(fpscr, DEFNAN, exc, kind)
    # special values with exact results
    sgn_ac = (a ^ c) & SIGN
    res = None
    if op in ('add', 'sub'):
        bb = b ^ SIGN if op == 'sub' else b
        if isinf(a):
            res = a
        elif isinf(bb):
            res = bb
        else:
            q = value(a) + value(bb)
            zs = (a & bb & SIGN) if (a ^ bb) & SIGN == 0 else (SIGN if rn == 3 else 0)
    elif op == 'mul':
        if isinf(a) or isinf(c):
            res = sgn_ac | 0x7ff0000000000000
        else:
            q = value(a) * value(c)
            zs = sgn_ac
    elif op == 'div':
        sgn = (a ^ b) & SIGN
        if isinf(a):
            res = sgn | 0x7ff0000000000000
        elif isinf(b):
            res = sgn
        elif iszero(b):
            res = sgn | 0x7ff0000000000000
        else:
            q = value(a) / value(b)
            zs = sgn
    else:
        bb = b ^ SIGN if subB else b
        if isinf(a) or isinf(c):
            res = sgn_ac | 0x7ff0000000000000
        elif isinf(bb):
            res = bb
        else:
            q = value(a) * value(c) + value(bb)
            if iszero(a) or iszero(c):
                prod_s = sgn_ac
            else:
                prod_s = sgn_ac
            if q == 0:
                if (iszero(a) or iszero(c)) and iszero(bb):
                    zs = prod_s if prod_s == (bb & SIGN) else (SIGN if rn == 3 else 0)
                elif iszero(a) or iszero(c):
                    zs = bb & SIGN  # unreachable (bb nonzero -> q != 0)
                else:
                    zs = SIGN if rn == 3 else 0
    flags = 0
    if res is None:
        if q == 0:
            res = zs
        else:
            res, inexact, ovf, tiny = round_fmt(abs(q), q < 0, rn, single)
            if ovf:
                exc |= OX | XX | FI
            elif inexact:
                exc |= XX | FI
                if tiny:
                    exc |= UX
    elif single and not isinf(res) and not iszero(res):
        raise AssertionError('unexpected')
    if neg:
        res ^= SIGN
    return commit(fpscr, res, exc, kind)


def frsp(fpscr, b):
    if isnan(b):
        return commit(fpscr, nan_res(b, True), VXSNAN if issnan(b) else 0, 's')
    if isinf(b) or iszero(b):
        return commit(fpscr, b, 0, 's')
    q = value(b)
    res, inexact, ovf, tiny = round_fmt(abs(q), q < 0, fpscr & 3, True)
    exc = 0
    if ovf:
        exc |= OX | XX | FI
    elif inexact:
        exc |= XX | FI | (UX if tiny else 0)
    return commit(fpscr, res, exc, 's')


def fctiw(fpscr, b, rz):
    rn = 1 if rz else fpscr & 3
    exc = 0
    if isnan(b):
        exc = VXCVI | (VXSNAN if issnan(b) else 0)
        r = 0x80000000
    elif isinf(b):
        exc = VXCVI
        r = 0x80000000 if b >> 63 else 0x7fffffff
    else:
        q = value(b)
        n = q.numerator // q.denominator   # floor
        rem = q - n
        if rem:
            if rn == 0:
                up = rem > Fraction(1, 2) or (rem == Fraction(1, 2) and (n & 1))
            elif rn == 1:
                up = q < 0
            elif rn == 2:
                up = True
            else:
                up = False
            n += up
        if n > 0x7fffffff or n < -0x80000000:
            exc = VXCVI
            r = 0x80000000 if b >> 63 else 0x7fffffff
        else:
            r = n & 0xffffffff
            if rem:
                exc = XX | FI
    return commit(fpscr, CVT_HI | r, exc, None)


def fcmp(fpscr, cr, crf, a, b, ordered):
    exc = 0
    if isnan(a) or isnan(b):
        cc = 1
        if issnan(a) or issnan(b):
            exc |= VXSNAN
            if ordered and not (fpscr & VE):
                exc |= VXVC
        elif ordered:
            exc |= VXVC
    else:
        x, y = value(a), value(b)
        cc = 8 if x < y else 4 if x > y else 2
    f = (fpscr & ~0xf000) | (cc << 12)
    sh = (7 - crf) * 4
    return merge(f, exc), (cr & ~(0xf << sh)) | (cc << sh)


def cr1(cr, fpscr):
    return (cr & 0xf0ffffff) | ((fpscr >> 4) & 0x0f000000)


# ---------------------------------------------------------------- operands

def dbits(x): return struct.unpack('>Q', struct.pack('>d', x))[0]


SPECIALS = [0, SIGN, 0x7ff0000000000000, 0xfff0000000000000,
            0x7ff8000000000000, 0xfff8000000000123, 0x7ff0000000000001, 0xfff4000000000abc,   # QNaN, SNaN
            0x0000000000000001, 0x800fffffffffffff, 0x0010000000000000, 0x7fefffffffffffff,
            dbits(1.0), dbits(-1.0), dbits(2.0), dbits(0.5), dbits(3.0), dbits(10.0), dbits(0.1),
            dbits(1e308), dbits(-1e308), dbits(1e-308), dbits(2.0 ** -1022 * 1.5),
            s2d_bits(0x00000001), s2d_bits(0x00800000), s2d_bits(0x7f7fffff), s2d_bits(0x80400000),
            dbits(2147483647.5), dbits(-2147483648.5), dbits(2147483648.0), dbits(-2147483649.0),
            dbits(0.5), dbits(1.5), dbits(2.5), dbits(-0.5), dbits(-1.5)]


class Rng:
    def __init__(self, seed):
        self.s = seed & 0xffffffffffffffff or 1

    def u64(self):
        s = self.s
        s ^= (s << 13) & 0xffffffffffffffff
        s ^= s >> 7
        s ^= (s << 17) & 0xffffffffffffffff
        self.s = s
        return s

    def below(self, n):
        return self.u64() % n


def operand(r, single=False):
    k = r.below(16)
    if k < 3:
        return SPECIALS[r.below(len(SPECIALS))]
    u = r.u64()
    if single or k < 6:          # single-representable
        e = 127 - 30 + r.below(60) if k != 5 else r.below(256)
        f = (u & 0x807fffff) | (e << 23)
        if (f & 0x7f800000) == 0x7f800000:
            f &= 0xff7fffff
        return s2d_bits(f)
    if k < 12:                   # moderate exponents: interesting rounding, no over/underflow
        return (u & 0x800fffffffffffff) | ((1023 - 60 + r.below(120)) << 52)
    if k < 14:                   # anywhere
        e = r.below(2047)
        return (u & 0x800fffffffffffff) | (e << 52)
    return dbits(float(int(r.below(2001)) - 1000) / (1 + r.below(16)))   # small rationals


if __name__ == '__main__':
    # self-check against host float arithmetic (round-to-nearest double only)
    import sys
    r = Rng(1)
    bad = 0
    for i in range(20000):
        a, b = operand(r), operand(r)
        if isnan(a) or isnan(b):
            continue
        for op, f in (('add', lambda x, y: x + y), ('sub', lambda x, y: x - y), ('mul', lambda x, y: x * y),
                      ('div', lambda x, y: x / y if y != 0 else None)):
            x = struct.unpack('>d', struct.pack('>Q', a))[0]
            y = struct.unpack('>d', struct.pack('>Q', b))[0]
            try:
                h = f(x, y)
            except (OverflowError, ZeroDivisionError):
                continue
            if h is None or h != h:
                continue
            out, _ = arith(op, False, 0, a, b, b)
            if out is not None and out != dbits(h):
                bad += 1
                if bad < 5:
                    print(op, hex(a), hex(b), hex(out), hex(dbits(h)))
    print('model vs host (RN double):', 'OK' if not bad else '%d mismatches' % bad)
    sys.exit(1 if bad else 0)
