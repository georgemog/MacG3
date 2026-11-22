#!/usr/bin/env python3
"""J3 FP test vectors from ppc_fpu_model.py (docs/jit_j3.md).

  fpu_vectors.py [-n N] [--seed S] [--simple] > vectors.txt

One vector per line (all numbers hex):
  name opcode fpscr_in cr_in fD fA fB fC  vD vA vB vC  ->  vD_out fpscr_out cr_out
fD..fC are register numbers, vD..vC their initial values (aliased registers carry the same value).
--simple keeps to the inline JIT fast path (normal operands, RN, no enables) for speed runs.
"""
import argparse
import ppc_fpu_model as M

A_OPS = {  # name: (primary, xo, model op, single)
    'fadd': (63, 21, 'add', False), 'fsub': (63, 20, 'sub', False), 'fmul': (63, 25, 'mul', False),
    'fdiv': (63, 18, 'div', False), 'fmadd': (63, 29, 'madd', False), 'fmsub': (63, 28, 'msub', False),
    'fnmadd': (63, 31, 'nmadd', False), 'fnmsub': (63, 30, 'nmsub', False),
    'fadds': (59, 21, 'add', True), 'fsubs': (59, 20, 'sub', True), 'fmuls': (59, 25, 'mul', True),
    'fdivs': (59, 18, 'div', True), 'fmadds': (59, 29, 'madd', True), 'fmsubs': (59, 28, 'msub', True),
    'fnmadds': (59, 31, 'nmadd', True), 'fnmsubs': (59, 30, 'nmsub', True),
}
X_OPS = {'frsp': 12, 'fctiw': 14, 'fctiwz': 15, 'fcmpu': 0, 'fcmpo': 32,
         'fmr': 72, 'fneg': 40, 'fabs': 264, 'fnabs': 136, 'fsel': None,
         'mffs': 583, 'mtfsf': 711, 'mtfsfi': 134, 'mtfsb0': 70, 'mtfsb1': 38, 'mcrfs': 64}
ALL = list(A_OPS) + list(X_OPS)


def encA(p, d, a, b, c, xo, rc):
    return (p << 26) | (d << 21) | (a << 16) | (b << 11) | (c << 6) | (xo << 1) | rc


def encX(d, a, b, xo, rc):
    return (63 << 26) | (d << 21) | (a << 16) | (b << 11) | (xo << 1) | rc


def initial_fpscr(r, simple):
    f = r.below(4)
    if simple:
        return f
    if r.below(4) == 0:
        f |= (r.u64() & M.EXC_BITS) | (M.FX if r.below(2) else 0)
    if r.below(3) == 0:
        f |= r.u64() & (M.FR | M.FI | M.FPRF_MASK)
    k = r.below(12)
    if k == 0:
        f |= M.VE
    elif k == 1:
        f |= M.ZE
    elif k == 2:
        f |= M.XE | M.UE | M.OE
    return M.summary(f)


def regs(r, n):
    """n distinct-ish registers out of f1..f9; one in 6 vectors aliases two of them"""
    rs = [1 + i for i in range(n)]
    if n > 1 and r.below(6) == 0:
        i, j = r.below(n), r.below(n)
        rs[i] = rs[j]
    return rs


def simple_operand(r, single):
    while True:
        x = M.operand(r, single)
        e = (x >> 52) & 0x7ff
        if 1023 - 100 < e < 1023 + 100 and not M.iszero(x):
            return x


def vector(r, name, simple=False):
    rc = 0 if simple else r.below(4) == 0
    fpscr = initial_fpscr(r, simple)
    cr = r.u64() & 0xffffffff
    if name in A_OPS:
        p, xo, op, single = A_OPS[name]
        fd, fa, fb, fc = regs(r, 4)
        if op == 'mul':
            fb = 0
        elif op in ('add', 'sub', 'div'):
            fc = 0
        val = {}
        for reg in (fd, fa, fb, fc):
            if reg not in val:
                val[reg] = simple_operand(r, single) if simple else M.operand(r, single and r.below(4) != 0)
        a, b, c = val[fa], val[fb], val[fc]
        out, f2 = M.arith(op, single, fpscr, a, b, c)
        opc = encA(p, fd, fa, fb, fc, xo, rc)
    else:
        fd, fa, fb, fc = regs(r, 4)
        val = {}
        for reg in (fd, fa, fb, fc):
            if reg not in val:
                val[reg] = simple_operand(r, False) if simple else M.operand(r)
        b = val[fb]
        out, f2, cr2 = None, fpscr, cr
        if name == 'frsp':
            out, f2 = M.frsp(fpscr, b)
            opc = encX(fd, 0, fb, 12, rc)
            fa = fc = 0
        elif name in ('fctiw', 'fctiwz'):
            out, f2 = M.fctiw(fpscr, b, name == 'fctiwz')
            opc = encX(fd, 0, fb, X_OPS[name], rc)
            fa = fc = 0
        elif name in ('fcmpu', 'fcmpo'):
            crf = r.below(8)
            f2, cr2 = M.fcmp(fpscr, cr, crf, val[fa], b, name == 'fcmpo')
            opc = encX(crf << 2, fa, fb, X_OPS[name], 0)
            fd, fc = 0, 0
            rc = 0
        elif name in ('fmr', 'fneg', 'fabs', 'fnabs'):
            out = {'fmr': b, 'fneg': b ^ M.SIGN, 'fabs': b & ~M.SIGN, 'fnabs': b | M.SIGN}[name]
            opc = encX(fd, 0, fb, X_OPS[name], rc)
            fa = fc = 0
        elif name == 'fsel':
            a = val[fa]
            ge = not M.isnan(a) and (M.iszero(a) or not (a >> 63))
            out = val[fc] if ge else b
            opc = encA(63, fd, fa, fb, fc, 23, rc)
        elif name == 'mffs':
            out = M.CVT_HI | fpscr
            opc = encX(fd, 0, 0, 583, rc)
            fa = fb = fc = 0
        elif name in ('mtfsf', 'mtfsfi', 'mtfsb0', 'mtfsb1', 'mcrfs'):
            fd = fa = fc = 0
            if name == 'mtfsf':
                fm = r.below(256) if r.below(2) else 0xff
                src = (r.u64() & 0xffffffff) | (r.u64() & 0xffffffff00000000)
                val = {fb: src}
                b = src
                mask = 0
                for i in range(8):
                    if fm & (0x80 >> i):
                        mask |= 0xf0000000 >> (i * 4)
                mask &= ~(M.FEX | M.VX)
                f2 = M.summary((fpscr & ~mask) | (b & 0xffffffff & mask))
                opc = (63 << 26) | (fm << 17) | (fb << 11) | (711 << 1) | rc
            elif name == 'mtfsfi':
                fb = 0
                val = {}
                crf, imm = r.below(8), r.below(16)
                sh = (7 - crf) * 4
                mask = (0xf << sh) & ~(M.FEX | M.VX)
                f2 = M.summary((fpscr & ~mask) | ((imm << sh) & mask))
                opc = (63 << 26) | (crf << 23) | (imm << 12) | (134 << 1) | rc
            elif name in ('mtfsb0', 'mtfsb1'):
                fb = 0
                val = {}
                bt = r.below(32)
                bit = 1 << (31 - bt)
                if name == 'mtfsb0':
                    f = fpscr & ~(bit & ~(M.FEX | M.VX))
                else:
                    fx = M.FX if (bit & M.EXC_BITS & ~fpscr) else 0
                    f = fpscr | ((bit | fx) & ~(M.FEX | M.VX))
                f2 = M.summary(f)
                opc = (63 << 26) | (bt << 21) | (X_OPS[name] << 1) | rc
            else:
                fb = 0
                val = {}
                crfd, crfs = r.below(8), r.below(8)
                shs, shd = (7 - crfs) * 4, (7 - crfd) * 4
                fld = (fpscr >> shs) & 0xf
                cr2 = (cr & ~(0xf << shd)) | (fld << shd)
                f2 = M.summary(fpscr & ~((0xf << shs) & (M.FX | M.EXC_BITS)))
                opc = (63 << 26) | (crfd << 23) | (crfs << 18) | (64 << 1)
                rc = 0
        if name not in ('fcmpu', 'fcmpo', 'mcrfs'):
            cr2 = cr
    if name in A_OPS:
        cr2 = cr
    if rc:
        cr2 = M.cr1(cr2, f2)
    for reg in (fd, fa, fb, fc):
        val.setdefault(reg, 0)
    vd = val[fd]
    vout = vd if out is None else out
    return dict(name=name, opc=opc, fpscr=fpscr, cr=cr, regs=(fd, fa, fb, fc),
                vals=(val[fd], val[fa], val[fb], val[fc]), out=vout, fpscr_out=f2, cr_out=cr2)


def vectors(n, seed, simple=False, names=None):
    r = M.Rng(seed)
    names = names or ([x for x in ALL if x in A_OPS or x in ('frsp', 'fctiw', 'fctiwz', 'fcmpu', 'fcmpo')]
                      if simple else ALL)
    return [vector(r, names[i % len(names)], simple) for i in range(n)]


def fmt(v):
    return '%s %08x %08x %08x %d %d %d %d %016x %016x %016x %016x -> %016x %08x %08x' % (
        (v['name'], v['opc'], v['fpscr'], v['cr']) + v['regs'] + v['vals'] + (v['out'], v['fpscr_out'], v['cr_out']))


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('-n', type=int, default=20000)
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--simple', action='store_true')
    ap.add_argument('--only', default=None)
    o = ap.parse_args()
    for v in vectors(o.n, o.seed, o.simple, o.only.split(',') if o.only else None):
        print(fmt(v))
