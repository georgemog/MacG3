#!/usr/bin/env python3
"""Bare-metal journal test ELF (MacG3 jit/0270, docs/jit_j5.md section 37).

After Ptolemy's sys*.S tests: system-level cases whose every observable result
(exception records, loaded values, flags) is appended to a 4 KB journal; the
run prints the journal ("JRNL nnnn xxxxxxxx" lines, then "JRNL end n") and
exits 0. The interpreter (generic core), the JIT and the lock-step build must
all print the stored journal byte for byte (tests/journal_check.sh).

Environment (the PearPC HLE PROM's testelf loader, checked by a probe): the
ELF runs in supervisor state, MSR 0x2030 (FP, IR, DR), its text at EA
0x00100000 and data at 0x00200000 page-mapped (SDR1 0x00300003, SR n = VSID
n * 0x2aa), no BATs except DBAT0 (EA 0xD0000000, I/O). Physical page 0 is never
claimed by the loader: the test writes its exception handlers there through
DBAT2 (EA 0x60000000 -> PA 0, 128 KB). The journal lives at PA J (0x01800000),
seen by the test at EA 0x68000000 (DBAT3) and by the handlers (real mode) at J.

Journal: word 0 = number of entries n, words 1..n the entries (max 1000).
Handler records: [vector, SRR0, SRR1 (, DAR, DSISR for 0x300) (, r0 for 0xC00)];
the DEC handler records [0x900] only (where it lands depends on timing).

Cases (each starts with a marker entry 0xCA5E00nn):
  1 sc and a trap (program exception), resumed after the instruction
  2 DSI: a load from a segment whose VSID has no PTEs (SR7), DAR and DSISR
  3 ISI: a call into that segment; the handler returns to a saved EA
  4 one VSID in two SRs: SR7 = SR0's VSID, stores through one EA, loads
    through the other (both ways), then mtsrin back
  5 MMU off and on: rfi into a real-mode routine (PA page 0) that reads and
    writes the journal page by PA and rfi's back to translated code
  6 user state: rfi to PR = 1, mfmsr there (privileged: program exception),
    sc back to supervisor
  7 FP unavailable: MSR[FP] = 0, fmr -> 0x800, the handler turns FP on and
    re-runs it
  8 DEC: EE on, DEC = 400, spin until the handler sets a flag (or 2 M loops)
  9 icbi / isync: a routine "li r29,K; blr" rewritten (stw + dcbst / sync /
    icbi / isync) 12 times, some rewrites with the same K, a neighbour
    routine in the same page rewritten too, results journaled
 10 BATs: DBAT1 moved between two 128 KB blocks (data written and read back
    through each mapping), IBAT1 moved between two copies of a routine
    (li r29,K; blr) at the same EA, called after each move

Usage: gen_journal_elf.py <out.elf>
"""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_jit_diff_elf import TEXT, DATA, elf  # noqa: E402

J = 0x01800000          # journal PA
JE = 0x68000000         # journal EA (DBAT3)
LOWE = 0x60000000       # PA 0 at this EA (DBAT2): the handlers
BLKA, BLKB = 0x01840000, 0x01860000   # case 10 blocks (PA)
BATX = 0x64000000       # case 10 EA (DBAT1 / IBAT1)
SEG7 = 0x70000000
BOGUS_VSID = 0x00abcde
RM_RTN = 0xE00          # real-mode routine (PA)
SAVE_EA, SAVE_MSR, FLAG = 0xFF8, 0xFFC, 0xFF0   # journal-page words (offsets from J)
MAGIC_SC = 0x5C


# ---- encoders
def D(op, rt, ra, imm): return (op << 26) | (rt << 21) | (ra << 16) | (imm & 0xffff)
def X(rt, ra, rb, xo, rc=0): return (31 << 26) | (rt << 21) | (ra << 16) | (rb << 11) | (xo << 1) | rc
def addi(rt, ra, i): return D(14, rt, ra, i)
def addis(rt, ra, i): return D(15, rt, ra, i)
def li(rt, i): return addi(rt, 0, i)
def ori(ra, rs, i): return D(24, rs, ra, i)
def oris(ra, rs, i): return D(25, rs, ra, i)
def lwz(rt, d, ra): return D(32, rt, ra, d)
def stw(rs, d, ra): return D(36, rs, ra, d)
def cmpwi(ra, i): return D(11, 0, ra, i)
def cmplwi(ra, i): return D(10, 0, ra, i)
def rlwinm(ra, rs, sh, mb, me): return (21 << 26) | (rs << 21) | (ra << 16) | (sh << 11) | (mb << 6) | (me << 1)
def mr(ra, rs): return X(rs, ra, rs, 444)
def lwzx(rt, ra, rb): return X(rt, ra, rb, 23)
def stwx(rs, ra, rb): return X(rs, ra, rb, 151)
def lbzx(rt, ra, rb): return X(rt, ra, rb, 87)
def stb(rs, d, ra): return D(38, rs, ra, d)
def spr(n): return ((n & 31) << 5) | (n >> 5)
def mtspr(n, rs): return (31 << 26) | (rs << 21) | (spr(n) << 11) | (467 << 1)
def mfspr(rt, n): return (31 << 26) | (rt << 21) | (spr(n) << 11) | (339 << 1)
def mfmsr(rt): return X(rt, 0, 0, 83)
def mtmsr(rs): return X(rs, 0, 0, 146)
def mtsr(sr, rs): return (31 << 26) | (rs << 21) | (sr << 16) | (210 << 1)
def mfsr(rt, sr): return (31 << 26) | (rt << 21) | (sr << 16) | (595 << 1)
def mtsrin(rs, rb): return X(rs, 0, rb, 242)
def dcbst(ra, rb): return X(0, ra, rb, 54)
def icbi(ra, rb): return X(0, ra, rb, 982)
SYNC, ISYNC, RFI, SC, BLR, BCTRL, TRAP = 0x7c0004ac, 0x4c00012c, 0x4c000064, 0x44000002, 0x4e800020, 0x4e800421, 0x7fe00008
def fmr(ft, fb): return (63 << 26) | (ft << 21) | (fb << 11) | (72 << 1)
PRINT, EXIT = 0x00333303, 0x00333304
SRR0, SRR1, DAR, DSISR, DEC, CTR, LR = 26, 27, 19, 18, 22, 9, 8
SPRG = (272, 273, 274, 275)
IBAT1U, IBAT1L, DBAT1U, DBAT1L, DBAT2U, DBAT2L, DBAT3U, DBAT3L = 530, 531, 538, 539, 540, 541, 542, 543


def li32(rt, v):
    v &= 0xffffffff
    hi, lo = v >> 16, v & 0xffff
    if v < 0x8000:
        return [li(rt, v)]
    out = [addis(rt, 0, hi)]
    if lo:
        out.append(ori(rt, rt, lo))
    return out


def bat_u(ea): return (ea & 0xfffe0000) | 0x2        # 128 KB, Vs
def bat_l(pa): return (pa & 0xfffe0000) | 0x2        # PP = RW, WIMG 0


class Asm:
    def __init__(self, base):
        self.base, self.w, self.lab, self.fix = base, [], {}, []

    def here(self): return self.base + 4 * len(self.w)

    def add(self, *ws):
        for x in ws:
            if isinstance(x, list):
                self.w.extend(x)
            else:
                self.w.append(x)

    def label(self, n): self.lab[n] = self.here()

    def br(self, kind, n, bo=20, bi=0):
        self.fix.append((len(self.w), kind, n, bo, bi))
        self.w.append(0)

    def b(self, n): self.br('b', n)
    def bl(self, n): self.br('bl', n)
    def bc(self, bo, bi, n): self.br('bc', n, bo, bi)

    def resolve(self):
        for i, kind, n, bo, bi in self.fix:
            d = self.lab[n] - (self.base + 4 * i)
            if kind in ('b', 'bl'):
                self.w[i] = (18 << 26) | (d & 0x03fffffc) | (kind == 'bl')
            else:
                assert -0x8000 <= d < 0x8000
                self.w[i] = (16 << 26) | (bo << 21) | (bi << 16) | (d & 0xfffc)

    def bytes(self):
        self.resolve()
        return b''.join(struct.pack('>I', x) for x in self.w)


BEQ, BNE, BLT = (12, 2), (4, 2), (12, 0)


# ---- handlers (real mode, at PA vec): r3/r4 saved in SPRG0/1, r5 in SPRG2
def h_put(a, reg):
    """journal[++n] = reg (r3 = J, r4 scratch); reg must not be r3/r4"""
    a.add(lwz(4, 0, 3), addi(4, 4, 1), stw(4, 0, 3), rlwinm(4, 4, 2, 0, 29), stwx(reg, 3, 4))


def handler(vec):
    a = Asm(vec)
    a.add(mtspr(SPRG[0], 3), mtspr(SPRG[1], 4), mtspr(SPRG[2], 5), li32(3, J))
    a.add(li(5, vec))
    h_put(a, 5)
    if vec != 0x900:
        a.add(mfspr(5, SRR0)); h_put(a, 5)
        a.add(mfspr(5, SRR1)); h_put(a, 5)
    if vec == 0x300:
        a.add(mfspr(5, DAR)); h_put(a, 5)
        a.add(mfspr(5, DSISR)); h_put(a, 5)
    if vec == 0xC00:
        h_put(a, 0)
        a.add(cmpwi(0, MAGIC_SC))
        a.bc(*BNE, 'out')
        a.add(lwz(5, SAVE_EA, 3), mtspr(SRR0, 5), lwz(5, SAVE_MSR, 3), mtspr(SRR1, 5))
    if vec in (0x300, 0x700):   # resume after the faulting instruction
        a.add(mfspr(5, SRR0), addi(5, 5, 4), mtspr(SRR0, 5))
    if vec == 0x400:            # back to the saved EA and MSR
        a.add(lwz(5, SAVE_EA, 3), mtspr(SRR0, 5), lwz(5, SAVE_MSR, 3), mtspr(SRR1, 5))
    if vec == 0x800:            # FP on, re-run the instruction
        a.add(mfspr(5, SRR1), ori(5, 5, 0x2000), mtspr(SRR1, 5))
    if vec == 0x900:            # flag, DEC far away
        a.add(li(5, 1), stw(5, FLAG, 3), li32(5, 0x7fffffff), mtspr(DEC, 5))
    a.label('out')
    a.add(mfspr(3, SPRG[0]), mfspr(4, SPRG[1]), mfspr(5, SPRG[2]), RFI)
    b = a.bytes()
    assert len(b) <= 0x100, hex(vec)
    return b


def realmode_routine():
    """at PA RM_RTN, MSR IR = DR = 0: journal[++n] = 0x5EA1 + word J+0x800; J+0x804 = that + 1;
    back to SAVE_EA / SAVE_MSR"""
    a = Asm(RM_RTN)
    a.add(li32(3, J), lwz(6, 0x800, 3), addi(5, 6, 0x5EA1))
    h_put(a, 5)
    a.add(addi(6, 6, 1), stw(6, 0x804, 3))
    a.add(mfmsr(5)); h_put(a, 5)
    a.add(lwz(5, SAVE_EA, 3), mtspr(SRR0, 5), lwz(5, SAVE_MSR, 3), mtspr(SRR1, 5), RFI)
    return a.bytes()


# ---- main program (r31 = JE, r30 = DATA); jput: r3 -> journal (r4 scratch)
RTN = 0x8000      # text offset of the case 9 routines page
IMG10 = 0x9000    # case 10 routine images


def build():
    a = Asm(TEXT)
    a.add(li32(31, JE), li32(30, DATA))
    a.b('start')

    a.label('jput')     # r3 -> journal
    a.add(lwz(4, 0, 31), addi(4, 4, 1), stw(4, 0, 31), rlwinm(4, 4, 2, 0, 29), stwx(3, 31, 4), BLR)

    def put_reg(r):
        a.add(mr(3, r)) if r != 3 else None
        a.bl('jput')

    def put_imm(v):
        a.add(li32(3, v))
        a.bl('jput')

    def mark(n): put_imm(0xCA5E0000 + n)

    def save_ret(lbl, msr_reg=None):
        """SAVE_EA = address of label lbl, SAVE_MSR = current MSR (or msr_reg)"""
        a.add(li32(3, 0))   # placeholder words fixed below via label
        a.w.pop()
        a.fix.append((len(a.w), 'addr_hi', lbl, 0, 0)); a.w.append(0)
        a.fix.append((len(a.w), 'addr_lo', lbl, 0, 0)); a.w.append(0)
        a.add(stw(3, SAVE_EA, 31))
        if msr_reg is None:
            a.add(mfmsr(3))
        else:
            a.add(mr(3, msr_reg))
        a.add(stw(3, SAVE_MSR, 31))

    def isync(): a.add(ISYNC)

    a.label('start')
    # DBAT2: EA LOWE -> PA 0; DBAT3: EA JE -> PA J
    for u, l, v in ((DBAT2U, DBAT2L, (LOWE, 0)), (DBAT3U, DBAT3L, (JE, J))):
        a.add(li32(3, bat_u(v[0])), mtspr(u, 3), li32(3, bat_l(v[1])), mtspr(l, 3))
    isync()
    # clear the journal page
    a.add(li(3, 0), li(4, 1024), mtspr(CTR, 4), addi(5, 31, -4))
    a.label('clr')
    a.add(D(37, 3, 5, 4))   # stwu r3,4(r5)
    a.bc(16, 0, 'clr')
    # copy handlers + real-mode routine from the text image to PA 0 (via LOWE), flush
    a.add(li32(5, TEXT + 0xA000 - 4), li32(6, LOWE - 4), li(4, 1024), mtspr(CTR, 4))
    a.label('cpy')
    a.add(D(33, 3, 5, 4), D(37, 3, 6, 4))   # lwzu r3,4(r5) ; stwu r3,4(r6)
    a.bc(16, 0, 'cpy')
    a.add(li32(6, LOWE), li(4, 128), mtspr(CTR, 4))
    a.label('fl')
    a.add(dcbst(0, 6), SYNC, icbi(0, 6), addi(6, 6, 32))
    a.bc(16, 0, 'fl')
    a.add(SYNC, ISYNC)

    # 1. sc, trap
    mark(1)
    a.add(li(0, 7), SC, li(0, 0))
    a.add(TRAP)
    put_imm(0x11)

    # 2. DSI: SR7 = bogus VSID
    mark(2)
    a.add(mfsr(29, 7), li32(3, BOGUS_VSID), mtsr(7, 3), ISYNC)
    a.add(li32(5, SEG7 + 0x1230), li32(6, 0x77777777), lwz(6, 0, 5))
    put_reg(6)   # unchanged by the faulting load
    a.add(stw(6, 4, 5))   # store DSI too
    # 3. ISI: call into SEG7
    mark(3)
    save_ret('isi_back')
    a.add(li32(3, SEG7 + 0x2000), mtspr(CTR, 3), BCTRL)
    a.label('isi_back')
    put_imm(0x33)

    # 4. one VSID in two SRs: SR7 = SR0's VSID -> EA SEG7 + x aliases x
    mark(4)
    a.add(mfsr(3, 0), mtsr(7, 3), ISYNC)
    a.add(li32(5, DATA + 0x800), li32(6, SEG7 + DATA + 0x800))
    a.add(li32(3, 0x13572468), stw(3, 0, 6), lwz(3, 0, 5))
    put_reg(3)
    a.add(li32(3, 0x24681357), stw(3, 4, 5), lwz(3, 4, 6))
    put_reg(3)
    a.add(li32(5, TEXT), lwz(3, 0, 5), li32(5, SEG7 + TEXT), lwz(4, 0, 5), X(3, 3, 4, 316))   # xor: 0
    put_reg(3)
    # mtsrin back to the original SR7 (r29)
    a.add(li32(5, SEG7), mtsrin(29, 5), ISYNC, mfsr(3, 7))
    put_reg(3)

    # 5. real mode excursion
    mark(5)
    a.add(li32(3, 0x1000), stw(3, 0x800, 31))
    save_ret('rm_back')
    a.add(li(3, RM_RTN), mtspr(SRR0, 3), mfmsr(3), rlwinm(3, 3, 0, 28, 25), mtspr(SRR1, 3), RFI)  # clear IR|DR (bits 26,27)
    a.label('rm_back')
    a.add(lwz(3, 0x804, 31))
    put_reg(3)
    a.add(mfmsr(3))
    put_reg(3)

    # 6. user state: rfi to PR = 1 at 'user', mfmsr there (program exc), sc back
    mark(6)
    save_ret('user_back')
    a.fix.append((len(a.w), 'addr_hi', 'user', 0, 0)); a.w.append(0)
    a.fix.append((len(a.w), 'addr_lo', 'user', 0, 0)); a.w.append(0)
    a.add(mtspr(SRR0, 3), mfmsr(3), ori(3, 3, 0x4000), mtspr(SRR1, 3), RFI)
    a.label('user')
    a.add(mfmsr(7), li(0, MAGIC_SC), SC)
    a.label('user_back')
    a.add(li(0, 0), mfmsr(3))
    put_reg(3)

    # 7. FP unavailable
    mark(7)
    a.add(mfmsr(3), rlwinm(3, 3, 0, 19, 17), mtmsr(3), ISYNC)   # clear FP (bit 18, 0x2000)
    a.add(fmr(1, 2))
    a.add(mfmsr(3))
    put_reg(3)

    # 8. DEC
    mark(8)
    a.add(li(3, 0), stw(3, FLAG, 31), li(3, 400), mtspr(DEC, 3), mfmsr(3), ori(3, 3, 0x8000), mtmsr(3))
    a.add(li32(5, 2000000))
    a.label('spin')
    a.add(lwz(3, FLAG, 31), cmpwi(3, 0))
    a.bc(*BNE, 'spun')
    a.add(addi(5, 5, -1), cmpwi(5, 0))
    a.bc(*BNE, 'spin')
    a.label('spun')
    a.add(mfmsr(3), rlwinm(3, 3, 0, 17, 15), mtmsr(3))   # EE off (bit 16, 0x8000)
    a.add(lwz(3, FLAG, 31))
    put_reg(3)

    # 9. icbi / isync: routines at TEXT + RTN (li r29,K ; blr) and + RTN + 0x40
    mark(9)

    def rewrite(ofs, k):
        a.add(li32(5, TEXT + ofs), li32(3, li(29, k)), stw(3, 0, 5), dcbst(0, 5), SYNC, icbi(0, 5), ISYNC)

    def call(ofs):
        a.add(li(29, -1), li32(3, TEXT + ofs), mtspr(CTR, 3), BCTRL)
        put_reg(29)

    for i, (k, other) in enumerate(((1, None), (2, None), (2, None), (3, 9), (3, 10), (4, None),
                                    (4, 11), (5, None), (6, 12), (6, None), (7, 13), (8, None))):
        rewrite(RTN, k)
        if other is not None:
            rewrite(RTN + 0x40, other)
        call(RTN)
        if other is not None:
            call(RTN + 0x40)

    # 10. BATs: DBAT1 between blocks A and B, IBAT1 between routine copies
    mark(10)
    a.add(li32(3, bat_u(BATX)), mtspr(DBAT1U, 3), li32(3, bat_l(BLKA)), mtspr(DBAT1L, 3), ISYNC)
    a.add(li32(5, BATX), li32(3, 0xAAAA0001), stw(3, 0x100, 5))
    a.add(li32(3, bat_l(BLKB)), mtspr(DBAT1L, 3), ISYNC, li32(3, 0xBBBB0002), stw(3, 0x100, 5))
    for blk in (BLKA, BLKB, BLKA):
        a.add(li32(3, bat_l(blk)), mtspr(DBAT1L, 3), ISYNC, lwz(3, 0x100, 5))
        put_reg(3)
    # routine copies: li r29,0xA / 0xB ; blr at offset 0x200 of each block (written through DBAT1)
    for blk, k in ((BLKA, 0xA), (BLKB, 0xB)):
        a.add(li32(3, bat_l(blk)), mtspr(DBAT1L, 3), ISYNC)
        a.add(li32(3, li(29, k)), stw(3, 0x200, 5), li32(3, BLR), stw(3, 0x204, 5))
        a.add(addi(6, 5, 0x200), dcbst(0, 6), SYNC, icbi(0, 6), ISYNC)
    a.add(li32(3, bat_u(BATX)), mtspr(IBAT1U, 3))
    for blk in (BLKA, BLKB, BLKA, BLKA, BLKB):
        a.add(li32(3, bat_l(blk)), mtspr(IBAT1L, 3), ISYNC)
        a.add(li(29, -1), li32(3, BATX + 0x200), mtspr(CTR, 3), BCTRL)
        put_reg(29)
    a.add(li(3, 0), mtspr(IBAT1U, 3), mtspr(IBAT1L, 3), mtspr(DBAT1U, 3), mtspr(DBAT1L, 3), ISYNC)

    mark(0xFF)
    # print: "JRNL nnnn xxxxxxxx\n" for words 1..n, r20 = i, r21 = n
    a.add(lwz(21, 0, 31), li(20, 0))
    a.label('pl')
    a.add(addi(20, 20, 1), X(0, 20, 21, 0))   # cmpw r20, r21
    a.bc(12, 1, 'pd')                         # bgt done
    a.add(rlwinm(4, 20, 2, 0, 29), lwzx(22, 31, 4))
    for k in range(8):
        a.add(rlwinm(3, 22, (4 * (k + 1)) & 31, 28, 31), lbzx(3, 30, 3), stb(3, 0x100 + 10 + k, 30))
    for k, sh in enumerate((12, 8, 4, 0)):
        a.add(rlwinm(3, 20, (32 - sh) & 31, 28, 31), lbzx(3, 30, 3), stb(3, 0x100 + 5 + k, 30))
    a.add(addi(3, 30, 0x100), li(4, 19), PRINT)
    a.b('pl')
    a.label('pd')
    a.add(li(3, 0), EXIT)
    a.label('end')

    # fix addr_hi / addr_lo (addis r3,0,hi ; ori r3,r3,lo)
    fixes = [f for f in a.fix if f[1] in ('addr_hi', 'addr_lo')]
    a.fix = [f for f in a.fix if f[1] not in ('addr_hi', 'addr_lo')]
    for i, kind, n, _, _ in fixes:
        v = a.lab[n]
        a.w[i] = addis(3, 0, v >> 16) if kind == 'addr_hi' else ori(3, 3, v & 0xffff)
    main = a.bytes()
    assert len(main) <= RTN, hex(len(main))

    text = bytearray(0xB000)
    text[0:len(main)] = main
    text[RTN:RTN + 8] = struct.pack('>II', li(29, 0), BLR)
    text[RTN + 0x40:RTN + 0x48] = struct.pack('>II', li(29, 0), BLR)
    low = bytearray(0x1000)   # image of PA page 0 at TEXT + 0xA000
    for vec in (0x300, 0x400, 0x700, 0x800, 0x900, 0xC00):
        h = handler(vec)
        low[vec:vec + len(h)] = h
    r = realmode_routine()
    low[RM_RTN:RM_RTN + len(r)] = r
    text[0xA000:0xB000] = low
    data = bytearray(0x1000)
    data[0:16] = b'0123456789abcdef'
    data[0x100:0x100 + 19] = b'JRNL nnnn xxxxxxxx\n'
    return bytes(text), bytes(data)


if __name__ == '__main__':
    t, d = build()
    open(sys.argv[1], 'wb').write(elf(t, d))
