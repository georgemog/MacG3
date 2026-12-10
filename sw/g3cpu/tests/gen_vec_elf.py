#!/usr/bin/env python3
"""Differential test ELF for the AltiVec templates of the ARMv7 JIT (jit/0247).

Generates a PowerPC test ELF (no PPC toolchain needed): sets MSR[VEC], loads
v0..v31 from a random table, runs a random sequence of AltiVec ops in a loop
(the translated subset of jit/0247 plus some that stay interpreted, lvsl/lvsr
on changing GPRs, and now and then a reload from the table so the values do
not collapse), then stores v0..v31 and VSCR and prints them as "REGS nnn
xxxxxxxx" lines (132 words) and exits.

Oracle: the REGS lines of the interpreter (generic core, or the JIT firmware
before jit/0247, which interprets AltiVec) and of the JIT with jit/0247 must be
identical. jit/0247 translates only on big-endian hosts, so the JIT side must
run on the bare-metal firmware (BE8): `g3core run <fw_jit> --flavour testelf
--image <img>.g3gi` (image from tools/mk_guest_image.sh).

Usage: gen_vec_elf.py <out.elf> [--seed N] [--ops N] [--iters N] [--only OP,...]
"""
import argparse
import random
import struct
import sys

TEXT = 0x00100000
DATA = 0x00200000   # hex table +0, line buffer +0x100, output +0x200 (33 x 16 B), random table +0x800
DATA2 = 0x00600000  # --mem (jit/0249): a second table, 4 MB up: the same soft-TLB slot as DATA

VA = {'vmhaddshs': 32, 'vsel': 42, 'vperm': 43, 'vsldoi': 44}
VX = {'vaddubm': 0, 'vadduhm': 64, 'vadduwm': 128, 'vsububm': 1024, 'vsubuhm': 1088, 'vsubuwm': 1152,
      'vrlb': 4, 'vrlh': 68, 'vrlw': 132, 'vslb': 260, 'vslh': 324, 'vslw': 388,
      'vsrb': 516, 'vsrh': 580, 'vsrw': 644, 'vsrab': 772, 'vsrah': 836, 'vsraw': 900,
      'vand': 1028, 'vandc': 1092, 'vor': 1156, 'vnor': 1284, 'vxor': 1220,
      'vmaxub': 2, 'vminub': 514, 'vmrghb': 12, 'vmrghh': 76, 'vmrghw': 140,
      'vmrglb': 268, 'vmrglh': 332, 'vmrglw': 396, 'vpkuhum': 14, 'vpkuwum': 78, 'vpkshus': 270}
SPLT = {'vspltb': 524, 'vsplth': 588, 'vspltw': 652}
SPLTIS = {'vspltisb': 780, 'vspltish': 844, 'vspltisw': 908}
# not translated by jit/0247 (stay interpreted): mixed in so both paths share state
INTERP = {'vaddsbs': 768, 'vaddubs': 512, 'vavgub': 1026, 'vmaxsh': 322, 'vsum2sws': 1672}
LVS = {'lvsl': 6, 'lvsr': 38}
ALL = list(VA) + list(VX) + list(SPLT) + list(SPLTIS) + list(INTERP) + list(LVS)
# --mem (jit/0249): element and quadword loads/stores on the DATA table (r28) and the DATA2 table (r27);
# not in ALL, so every existing seed keeps its ELF
# --v2 (jit/0252): the second translated batch; vector compares also as Rc forms (then CR is printed
# after VSCR as REGS 132); vsubsws and vsumsws (interpreter quirks) and the float ops stay interpreted. Not in ALL either.
V2VX = {'vaddubs': 512, 'vadduhs': 576, 'vadduws': 640, 'vaddshs': 832, 'vaddsws': 896,
        'vsububs': 1536, 'vsubuhs': 1600, 'vsubuws': 1664, 'vsubsbs': 1792, 'vsubshs': 1856, 'vsubsws': 1920,
        'vmaxuh': 66, 'vmaxuw': 130, 'vminuh': 578, 'vminuw': 642, 'vmaxsb': 258, 'vmaxsw': 386,
        'vminsb': 770, 'vminsh': 834, 'vminsw': 898,
        'vavguh': 1090, 'vavguw': 1154, 'vavgsb': 1282, 'vavgsh': 1346, 'vavgsw': 1410,
        'vpkuhus': 142, 'vpkuwus': 206, 'vpkshss': 398, 'vpkswss': 462, 'vpkswus': 334,
        'vmuleub': 520, 'vmuleuh': 584, 'vmulesb': 776, 'vmulesh': 840,
        'vmuloub': 8, 'vmulouh': 72, 'vmulosb': 264, 'vmulosh': 328,
        'vsum4ubs': 1544, 'vsum4sbs': 1800, 'vsum4shs': 1608, 'vsumsws': 1928}
V2UPK = {'vupkhsb': 526, 'vupkhsh': 590, 'vupklsb': 654, 'vupklsh': 718}
V2CMP = {'vcmpequb': 6, 'vcmpequh': 70, 'vcmpequw': 134, 'vcmpgtub': 518, 'vcmpgtuh': 582, 'vcmpgtuw': 646,
         'vcmpgtsb': 774, 'vcmpgtsh': 838, 'vcmpgtsw': 902}
V2VA = {'vmladduhm': 34, 'vmsumubm': 36, 'vmsumuhm': 38, 'vmsumshm': 40}
V2VSCR = {'mfvscr': 1540, 'mtvscr': 1604}
V2 = list(V2VX) + list(V2UPK) + list(V2CMP) * 2 + list(V2VA) + list(V2VSCR)
VMEM = {'lvebx': 7, 'lvehx': 39, 'lvewx': 71, 'stvebx': 135, 'stvehx': 167, 'stvewx': 199, 'lvx': 103, 'stvx': 231}


def d_form(op, rd, ra, imm):
    return (op << 26) | (rd << 21) | (ra << 16) | (imm & 0xffff)


def x31(rt, ra, rb, xo):
    return (31 << 26) | (rt << 21) | (ra << 16) | (rb << 11) | (xo << 1)


def m_form(op, rs, ra, sh, mb, me, rc=0):
    return (op << 26) | (rs << 21) | (ra << 16) | (sh << 11) | (mb << 6) | (me << 1) | rc


def li32(rd, v):
    return [d_form(15, rd, 0, (v >> 16) & 0xffff), d_form(24, rd, rd, v & 0xffff)]


def vx(xo, d, a, b):
    return (4 << 26) | (d << 21) | (a << 16) | (b << 11) | xo


def va(xo, d, a, b, c):
    return (4 << 26) | (d << 21) | (a << 16) | (b << 11) | (c << 6) | xo


def lvx(v, ra, rb):
    return x31(v, ra, rb, 103)


def stvx(v, ra, rb):
    return x31(v, ra, rb, 231)


def gen_op(r, name):
    d, a, b, c = (r.randrange(32) for _ in range(4))
    if name in VA:
        if name == 'vsldoi':
            c = r.randrange(16)
        return [va(VA[name], d, a, b, c)]
    if name in VX:
        return [vx(VX[name], d, a, b)]
    if name in INTERP:
        return [vx(INTERP[name], d, a, b)]
    if name in SPLT:
        return [vx(SPLT[name], d, r.randrange(32), b)]      # UIMM beyond the lane count: masked
    if name in SPLTIS:
        return [vx(SPLTIS[name], d, r.randrange(32), 0)]
    if name in V2VX:
        return [vx(V2VX[name], d, a, b)]
    if name in V2UPK:
        return [vx(V2UPK[name], d, 0, b)]
    if name in V2CMP:
        return [vx(V2CMP[name] | (r.randrange(2) << 10), d, a, b)]
    if name in V2VA:
        return [va(V2VA[name], d, a, b, c)]
    if name == 'mfvscr':
        return [vx(1540, d, 0, 0)]
    if name == 'mtvscr':   # only SAT and NJ: other VSCR bits are reserved
        return [vx(1604, 0, 0, b)]
    if name in VMEM:
        base = r.choice([28, 27])
        return [d_form(14, 29, 0, 0x800 + r.randrange(0x200)), x31(d, base, 29, VMEM[name])]
    if name in LVS:
        ra = r.choice([0, 2, 3])
        return [x31(d, ra, r.choice([2, 3, 4]), LVS[name])]
    raise ValueError(name)


def hexdump_code(nwords):
    """Words at DATA+0x200.. as "REGS nnn xxxxxxxx\\n" lines (r28 = DATA)."""
    c = []
    for i in range(nwords):
        c.append(d_form(32, 29, 28, 0x200 + 4 * i))               # lwz r29, val
        for k in range(8):
            sh = (4 * (k + 1)) & 31
            c.append(m_form(21, 29, 30, sh, 28, 31))              # rlwinm r30,r29,sh,28,31
            c.append(x31(30, 30, 28, 87))                         # lbzx r30, r30, r28
            c.append(d_form(38, 30, 28, 0x100 + 9 + k))           # stb
        for p, digit in ((5, i // 100), (6, (i // 10) % 10), (7, i % 10)):
            c.append(d_form(14, 30, 0, ord('0') + digit))
            c.append(d_form(38, 30, 28, 0x100 + p))
        c.append(d_form(14, 3, 28, 0x100))                        # addi r3, r28, buf
        c.append(d_form(14, 4, 0, 18))                            # li r4, 18
        c.append(0x00333303)                                      # print
    return c


def build(seed, nops, iters, only, mem=False, v2=False):
    r = random.Random(seed)
    names = only or (ALL + list(VMEM) * 2 if mem else ALL)
    if v2 and not only:
        names = ALL + V2 * 2
    code = li32(28, DATA)
    if mem or any(n in VMEM for n in names):
        code += li32(27, DATA2)
    # MSR[VEC] = 1: mfmsr r29 ; oris r29, r29, 0x0200 ; mtmsr r29 ; isync
    code += [(31 << 26) | (29 << 21) | (83 << 1), d_form(25, 29, 29, 0x0200),
             (31 << 26) | (29 << 21) | (146 << 1), (19 << 26) | (150 << 1)]
    for v in range(32):
        code += [d_form(14, 29, 0, 0x800 + 16 * v), lvx(v, 28, 29)]
    for reg in (2, 3, 4):
        code += li32(reg, r.getrandbits(32))
    code += li32(31, iters)
    body = len(code)
    n = 0
    while n < nops:
        if r.randrange(24) == 0:      # reload one register from the table
            v = r.randrange(32)
            code += [d_form(14, 29, 0, 0x800 + 16 * r.randrange(32)), lvx(v, 28, 29)]
        elif r.randrange(16) == 0:    # move the lvsl/lvsr addresses
            code.append(d_form(14, r.choice([2, 3, 4]), r.choice([2, 3, 4]), r.randrange(1, 64)))
        ws = gen_op(r, r.choice(names))
        code += ws
        n += len(ws)
        if r.randrange(16) == 0:
            code.append((18 << 26) | 4)                           # b .+4: end a block
    code.append(d_form(13, 31, 31, 0xffff))                       # addic. r31, r31, -1
    code.append((16 << 26) | (4 << 21) | (2 << 16) | (((body - len(code)) * 4) & 0xfffc))   # bne body
    for v in range(32):
        code += [d_form(14, 29, 0, 0x200 + 16 * v), stvx(v, 28, 29)]
    code.append(vx(1540, 0, 0, 0))                                # mfvscr v0
    code += [d_form(14, 29, 0, 0x200 + 16 * 32), stvx(0, 28, 29)]
    cr = v2 or any(n in V2 and n not in ALL for n in names)
    if cr:   # mfcr r29 ; stw r29 after VSCR
        code += [(31 << 26) | (29 << 21) | (19 << 1), d_form(36, 29, 28, 0x200 + 16 * 33)]
    code += hexdump_code(33 * 4 + (1 if cr else 0))
    code += [d_form(14, 3, 0, 0), 0x00333304]                     # li r3, 0 ; exit
    text = b''.join(struct.pack('>I', w) for w in code)
    data = bytearray(0xa00)
    data[0:16] = b'0123456789abcdef'
    data[0x100:0x100 + 18] = b'REGS nnn ________\n'
    edge = [0x00, 0x01, 0x7f, 0x80, 0x81, 0xff, 0xfe, 0x10, 0x1f, 0x20]
    for i in range(0x800, 0xa00):
        data[i] = r.choice(edge) if r.randrange(4) == 0 else r.getrandbits(8)
    return text, bytes(data)


def elf(text, data, data2=None):
    ehsize, phsize = 52, 32
    off_text = 0x1000
    off_data = off_text + ((len(text) + 0xfff) & ~0xfff)
    off_data2 = off_data + ((len(data) + 0xfff) & ~0xfff)
    nph = 3 if data2 else 2
    hdr = b'\x7fELF' + bytes([1, 2, 1, 0]) + bytes(8)
    hdr += struct.pack('>HHIIIIIHHHHHH', 2, 20, 1, TEXT, ehsize, 0, 0, ehsize, phsize, nph, 40, 0, 0)
    ph = struct.pack('>IIIIIIII', 1, off_text, TEXT, TEXT, len(text), len(text), 5, 0x1000)
    ph += struct.pack('>IIIIIIII', 1, off_data, DATA, DATA, len(data), len(data), 6, 0x1000)
    if data2:
        ph += struct.pack('>IIIIIIII', 1, off_data2, DATA2, DATA2, len(data2), len(data2), 6, 0x1000)
    out = bytearray(hdr + ph)
    out += bytes(off_text - len(out)) + text
    out += bytes(off_data - len(out)) + data
    if data2:
        out += bytes(off_data2 - len(out)) + data2
    return bytes(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('out')
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--ops', type=int, default=300)
    ap.add_argument('--iters', type=int, default=500)
    ap.add_argument('--only', default='')
    ap.add_argument('--mem', action='store_true', help='add the jit/0249 vector loads/stores (DATA and DATA2)')
    ap.add_argument('--v2', action='store_true', help='add the jit/0252 ops (compares with Rc: CR printed)')
    a = ap.parse_args()
    only = [x for x in a.only.split(',') if x]
    for x in only:
        if x not in ALL and x not in VMEM and x not in V2:
            sys.exit('unknown op %s (known: %s)' % (x, ' '.join(ALL)))
    text, data = build(a.seed, a.ops, a.iters, only, a.mem, a.v2)
    mem = a.mem or any(n in VMEM for n in only)
    data2 = None
    if mem:   # DATA2 = DATA's table bytes reversed, so the two differ
        data2 = bytes(0x800) + bytes(reversed(data[0x800:0xa00]))
    with open(a.out, 'wb') as f:
        f.write(elf(text, data, data2))


if __name__ == '__main__':
    main()
