#!/usr/bin/env python3
"""Self-checking self-modifying-code test ELF (MacG3, jit/0120, jit/0143).

The ARMv7 JIT drops the translations of a guest page when a store changes an
instruction word it translated (jit/0120: any store into the page; jit/0143:
only a store that covers a translated word, so Open Firmware's variables,
whose data cells sit right after their code, no longer throw the page away).
This ELF checks both halves against the architecture, with code in RAM pages
of its own (TEXT + 0x10000 .. TEXT + 0x13fff):

  1. data next to code: a routine "li r29,K; blr" followed by a data word;
     100 times: call it, store a new value into the data word, load it back
  2. a translated word rewritten (stw): the routine returns the new value
  3. words of a code page never translated, written then called
  4. halfword and byte stores into a translated "li" (its immediate)
  5. a misaligned stw across a page boundary whose second page starts with a
     translated routine (only the second page's bytes change the code)
  6. (jit/0166, jit/0168) a routine of three blocks that fall through into
     each other (bne past one addi each: one translation run, plus the runs
     the taken branches start), its second and third blocks rewritten 24
     times, called with every taken / not-taken pattern

  7. (jit/0259) a routine over three pages joined by b, fetched through
     IBAT0 (one trace in the JIT: the second and third pages are foreign
     words of the first page's run), its second- and third-page immediates
     rewritten 24 times, called from its start and from its second page
  8. (jit/0259) a routine like it at another offset of the IBAT0 block, with
     a second copy (other immediates) in another 128 KB block, and IBAT0
     moved between the two blocks: a trace made under one mapping must not
     run under the other (a BAT change leaves the JIT's address-space context)
  9. (jit/0260) a trace whose second page holds a bdnz loop and a forward beq
     (direct branches inside the trace), the loop body and the skipped add
     rewritten

Every rewrite is followed by dcbst / sync / icbi / isync, as Book II asks.
It prints the REGS lines like the J1-D ELFs (a jd_* case for
run_jit_diff.sh) and exits with the number of failures (0 = pass).

Usage: gen_smc_elf.py <out.elf>
"""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_jit_diff_elf import (TEXT, REGS, d_form, mtspr, bc, li32,  # noqa: E402
                              hexdump_code, elf)

FAIL = 30           # r30 = failure count
PAGE_A = 0x10000    # V (data next to code), F (rewritten), F2 (written, never translated)
PAGE_B = 0x11000    # H (halfword / byte patched immediate)
PAGE_C = 0x12000    # G (first word rewritten by a page-crossing stw)
PAGE_D = 0x13000    # M (three fall-through blocks, later ones rewritten)
# cases 7, 8: offsets in the IBAT0 block (EA BAT_EA, PA BAT_PA), images at TEXT + IMG + offset
PAGE_E, PAGE_F, PAGE_G = 0x1000, 0x2000, 0x3000   # T: a trace over three pages (case 7)
PAGE_H = 0x8000     # U: case 8 (+ 0x0000, 0x1100, 0x2200)
BLOCK_B = 0x20000   # case 8: block B's images at TEXT + IMG + BLOCK_B, at PA BAT_PA + BLOCK_B (128 KB aligned)
BAT_EA, BAT_EB = 0x40000000, 0x50000000
BAT_PA = 0x01000000   # 16 MB: above the ELF (loaded at 8 MB), below the PROM at the top of RAM
IMG = 0x14000
PAGE_I, PAGE_J = 0x4000, 0x5000   # V: case 9 (a loop and a forward branch in a trace's second page)
IMAGES_A = ((PAGE_E, 2), (PAGE_F + 0x100, 3), (PAGE_G + 0x200, 2), (PAGE_H, 2), (PAGE_H + 0x1100, 2), (PAGE_H + 0x2200, 2),
            (PAGE_I, 4), (PAGE_J + 0x100, 6))
IMAGES_B = ((PAGE_H, 2), (PAGE_H + 0x1100, 2), (PAGE_H + 0x2200, 2))
OFS_V, OFS_F, OFS_F2 = 0x000, 0x100, 0x200
BLR = 0x4e800020


def li(rd, imm):
    return d_form(14, rd, 0, imm)


def b_abs_call(target_ofs, here_ofs):
    """bl to TEXT + target_ofs from TEXT + here_ofs (relative)"""
    return (18 << 26) | ((target_ofs - here_ofs) & 0x03fffffc) | 1


def b_rel(target_ofs, here_ofs):
    """b to TEXT + target_ofs from TEXT + here_ofs"""
    return (18 << 26) | ((target_ofs - here_ofs) & 0x03fffffc)


def mtmsr(rs):
    return (31 << 26) | (rs << 21) | (146 << 1)


def mfmsr(rd):
    return (31 << 26) | (rd << 21) | (83 << 1)


def cmpw(ra, rb):
    return (31 << 26) | (ra << 16) | (rb << 11)


def x_form(rs, ra, rb, xo):
    return (31 << 26) | (rs << 21) | (ra << 16) | (rb << 11) | (xo << 1)


def sync_code(ra):
    """dcbst 0,ra ; sync ; icbi 0,ra ; isync"""
    return [x_form(0, 0, ra, 54), x_form(0, 0, 0, 598), x_form(0, 0, ra, 982), 0x4c00012c]


class Code:
    def __init__(self):
        self.w = []

    def here(self):
        return 4 * len(self.w)

    def add(self, *words):
        for x in words:
            if isinstance(x, list):
                self.w += x
            else:
                self.w.append(x)

    def call(self, target_ofs):
        self.w.append(b_abs_call(target_ofs, self.here()))

    def check_eq(self, reg, value):
        """r26 = value; if reg != r26: r30 += 1"""
        self.add(li32(26, value), cmpw(reg, 26), bc(12, 2, 8), d_form(14, FAIL, FAIL, 1))

    def check_reg(self, ra, rb):
        self.add(cmpw(ra, rb), bc(12, 2, 8), d_form(14, FAIL, FAIL, 1))


def build():
    c = Code()
    c.add(li(FAIL, 0))

    # 1. data word right after a translated routine, 100 stores
    c.add(li32(22, TEXT + PAGE_A + OFS_V + 8))       # r22 = &data
    c.add(li32(23, 0x10000))                          # r23 = value
    c.add(li(21, 100), mtspr(9, 21))                  # ctr = 100
    loop = c.here()
    c.add(li(29, 0))
    c.call(PAGE_A + OFS_V)
    c.check_eq(29, 0x1234)
    c.add(d_form(14, 23, 23, 3))                      # addi r23,r23,3
    c.add(d_form(36, 23, 22, 0))                      # stw r23,0(r22)
    c.add(d_form(32, 24, 22, 0))                      # lwz r24,0(r22)
    c.check_reg(24, 23)
    c.add(bc(16, 0, loop - c.here()))                 # bdnz loop

    # 2. rewrite a translated word with stw
    c.call(PAGE_A + OFS_F)
    c.check_eq(29, 1)
    c.add(li32(22, TEXT + PAGE_A + OFS_F), li32(23, li(29, 2)))
    c.add(d_form(36, 23, 22, 0), sync_code(22))
    c.call(PAGE_A + OFS_F)
    c.check_eq(29, 2)

    # 3. never-translated words of a code page: write a routine, call it
    c.add(li32(22, TEXT + PAGE_A + OFS_F2), li32(23, li(29, 3)), li32(24, BLR))
    c.add(d_form(36, 23, 22, 0), d_form(36, 24, 22, 4), sync_code(22))
    c.call(PAGE_A + OFS_F2)
    c.check_eq(29, 3)

    # 4. sth / stb into the immediate of a translated li
    c.call(PAGE_B)
    c.check_eq(29, 0x40)
    c.add(li32(22, TEXT + PAGE_B), li(23, 0x41))
    c.add(d_form(44, 23, 22, 2), sync_code(22))       # sth r23,2(r22)
    c.call(PAGE_B)
    c.check_eq(29, 0x41)
    c.add(li(23, 0x42), d_form(38, 23, 22, 3), sync_code(22))   # stb r23,3(r22)
    c.call(PAGE_B)
    c.check_eq(29, 0x42)

    # 5. misaligned stw at PAGE_C - 2: bytes C-2, C-1 (page B data) = 00 00,
    #    C, C+1 = 3b 60, so G "li r29,5" (3ba00005) becomes "li r27,5" (3b600005)
    c.add(li(27, 0))
    c.call(PAGE_C)
    c.check_eq(29, 5)
    c.check_eq(27, 0)
    c.add(li32(22, TEXT + PAGE_C - 2), li32(23, 0x00003b60))
    c.add(d_form(36, 23, 22, 0))
    c.add(li32(22, TEXT + PAGE_C), sync_code(22))
    c.add(li(29, 0))
    c.call(PAGE_C)
    c.check_eq(27, 5)
    c.check_eq(29, 0)

    # 6. M: r29 = 0; r3 == 0: r29 += inc; r4 == 0: r29 += 0x10; r28 = K
    #    rewrite K (word 7, third block) every time, inc (word 3, second
    #    block) from 1 to 2 half way; r3 / r4 take all four patterns
    inc = 1
    for i in range(24):
        if i == 12:
            inc = 2
            c.add(li32(22, TEXT + PAGE_D + 12), li32(23, d_form(14, 29, 29, inc)))
            c.add(d_form(36, 23, 22, 0), sync_code(22))
        k = 0x100 + i
        c.add(li32(22, TEXT + PAGE_D + 28), li32(23, li(28, k)))
        c.add(d_form(36, 23, 22, 0), sync_code(22))
        for r3, r4 in ((i & 1, i & 2), (0, 0), (1, 1)):
            c.add(li(3, r3), li(4, r4), li(28, 0))
            c.call(PAGE_D)
            c.check_eq(28, k)
            c.check_eq(29, (inc if r3 == 0 else 0) + (0x10 if r4 == 0 else 0))

    # 7, 8: routines fetched through IBAT0 (EA BAT_EA -> PA BAT_PA, 128 KB;
    #    DBAT0 the same for the stores), copied there from images in the text;
    #    DBAT1 (EA BAT_EB) writes block B (PA BAT_PA + BLOCK_B). The test's own
    #    text and data stay page-mapped (the loader's MMU setup).
    def bat_set(spr, u, l):
        c.add(li32(21, u), mtspr(spr, 21), li32(21, l), mtspr(spr + 1, 21))

    def copy(src_ofs, dst_ea, nwords):
        """copy nwords from TEXT + src_ofs to dst_ea, then dcbst/icbi every line"""
        c.add(li32(21, TEXT + src_ofs - 4), li32(22, dst_ea - 4), li(24, nwords), mtspr(9, 24))
        lp = c.here()
        c.add(d_form(33, 23, 21, 4), d_form(37, 23, 22, 4))       # lwzu r23,4(r21) ; stwu r23,4(r22)
        c.add(bc(16, 0, lp - c.here()))                           # bdnz
        c.add(li32(22, dst_ea), li(24, (nwords + 7) // 8), mtspr(9, 24))
        lp = c.here()
        c.add(x_form(0, 0, 22, 54), x_form(0, 0, 0, 598), x_form(0, 0, 22, 982))   # dcbst ; sync ; icbi
        c.add(d_form(14, 22, 22, 32), bc(16, 0, lp - c.here()))
        c.add(0x4c00012c)                                         # isync

    def call_ea(ea):
        c.add(li32(21, ea), mtspr(9, 21), 0x4e800421)            # bctrl

    bat_set(528, BAT_EA | 0x2, BAT_PA | 0x2)                      # IBAT0
    bat_set(536, BAT_EA | 0x2, BAT_PA | 0x2)                      # DBAT0
    bat_set(538, BAT_EB | 0x2, (BAT_PA + BLOCK_B) | 0x2)          # DBAT1
    c.add(0x4c00012c)
    for ofs, n in IMAGES_A:
        copy(IMG + ofs, BAT_EA + ofs, n)
    for ofs, n in IMAGES_B:
        copy(IMG + BLOCK_B + ofs, BAT_EB + ofs, n)

    # 7. T: E: li r29,0 ; b F+0x100 / F+0x100: nop ; addi r29,r29,K1 ; b G+0x200 /
    #    G+0x200: addi r29,r29,K2 ; blr (one trace over three pages). Rewrite
    #    K1 (second page) and / or K2 (third page), call from E (the trace) or
    #    from F+0x104 (r29 = 0 first)
    k1, k2 = 1, 0x100
    for i in range(24):
        if i % 3 != 1:
            k1 = 1 + i
            c.add(li32(22, BAT_EA + PAGE_F + 0x104), li32(23, d_form(14, 29, 29, k1)))
            c.add(d_form(36, 23, 22, 0), sync_code(22))
        if i % 3 != 0:
            k2 = 0x100 + i
            c.add(li32(22, BAT_EA + PAGE_G + 0x200), li32(23, d_form(14, 29, 29, k2)))
            c.add(d_form(36, 23, 22, 0), sync_code(22))
        for start in (PAGE_E, PAGE_F + 0x104, PAGE_E):
            c.add(li(29, 0))
            call_ea(BAT_EA + start)
            c.check_eq(29, k1 + k2)

    # 9. V: I: li r29,0 ; li r21,5 ; mtctr r21 ; b J+0x100 / J+0x100: addi r29,r29,K3 ;
    #    bdnz J+0x100 ; cmpwi r3,0 ; beq +8 ; addi r29,r29,K4 ; blr. The loop and the
    #    beq stay in the trace's second page (jit/0260); K3 / K4 rewritten
    k3, k4 = 1, 0x40
    for i in range(16):
        if i % 4 == 1:
            k3 = 2 + i
            c.add(li32(22, BAT_EA + PAGE_J + 0x100), li32(23, d_form(14, 29, 29, k3)))
            c.add(d_form(36, 23, 22, 0), sync_code(22))
        if i % 4 == 2:
            k4 = 0x40 + i
            c.add(li32(22, BAT_EA + PAGE_J + 0x110), li32(23, d_form(14, 29, 29, k4)))
            c.add(d_form(36, 23, 22, 0), sync_code(22))
        for r3 in (0, 1, i & 1):
            c.add(li(3, r3))
            call_ea(BAT_EA + PAGE_I)
            c.check_eq(29, 5 * k3 + (k4 if r3 else 0))

    # 8. U at BAT_EA + PAGE_H (three pages, one trace): block A has 1 + 2,
    #    block B 0x10 + 0x20; IBAT0 moved between them (a context change)
    for i in range(6):
        blk = i & 1
        if i:
            bat_set(528, BAT_EA | 0x2, (BAT_PA + (BLOCK_B if blk else 0)) | 0x2)
            c.add(0x4c00012c)
        for _ in range(2):
            c.add(li(29, 0))
            call_ea(BAT_EA + PAGE_H)
            c.check_eq(29, 0x30 if blk else 0x3)
    for spr in (528, 536, 538):
        bat_set(spr, 0, 0)
    c.add(0x4c00012c)

    # hexdump_code uses r3, r4, r28-r30: count in r31 and in r2 ("REGS 00")
    c.add(d_form(24, FAIL, 31, 0), d_form(14, 2, FAIL, 0))   # mr r31,r30 ; addi r2,r30,0
    c.add(hexdump_code(len(REGS) + 4))
    c.add(d_form(24, 31, 3, 0), 0x00333304)                   # mr r3,r31 ; exit
    assert c.here() <= PAGE_A, "main code overlaps the routine pages"
    assert PAGE_D + 0x1000 <= IMG

    text = bytearray(IMG + BLOCK_B + PAGE_H + 0x3000)
    text[0:c.here()] = b''.join(struct.pack('>I', w) for w in c.w)

    def put(ofs, words):
        text[ofs:ofs + 4 * len(words)] = b''.join(struct.pack('>I', w) for w in words)

    put(PAGE_A + OFS_V, [li(29, 0x1234), BLR, 0])
    put(PAGE_A + OFS_F, [li(29, 1), BLR])
    put(PAGE_B, [li(29, 0x40), BLR])
    put(PAGE_C, [li(29, 5), BLR])
    put(PAGE_D, [li(29, 0), d_form(11, 0, 3, 0), bc(4, 2, 8),     # cmpwi r3,0 ; bne +8
                 d_form(14, 29, 29, 1),                           # addi r29,r29,1
                 d_form(11, 0, 4, 0), bc(4, 2, 8),                # cmpwi r4,0 ; bne +8
                 d_form(14, 29, 29, 0x10),                        # addi r29,r29,0x10
                 li(28, 0xff), BLR])
    put(IMG + PAGE_E, [li(29, 0), b_rel(PAGE_F + 0x100, PAGE_E + 4)])
    put(IMG + PAGE_F + 0x100, [0x60000000, d_form(14, 29, 29, 1), b_rel(PAGE_G + 0x200, PAGE_F + 0x108)])
    put(IMG + PAGE_G + 0x200, [d_form(14, 29, 29, 0x100), BLR])
    for base, ka, kb in ((IMG + PAGE_H, 1, 2), (IMG + BLOCK_B + PAGE_H, 0x10, 0x20)):   # U (relative b only)
        put(base, [li(29, 0), b_rel(0x1100, 4)])
        put(base + 0x1100, [d_form(14, 29, 29, ka), b_rel(0x2200, 0x1104)])
        put(base + 0x2200, [d_form(14, 29, 29, kb), BLR])
    put(IMG + PAGE_I, [li(29, 0), li(21, 5), mtspr(9, 21), b_rel(PAGE_J + 0x100, PAGE_I + 12)])
    put(IMG + PAGE_J + 0x100, [d_form(14, 29, 29, 1), bc(16, 0, -4), d_form(11, 0, 3, 0), bc(12, 2, 8),
                               d_form(14, 29, 29, 0x40), BLR])
    data = bytearray(0x400)
    data[0:16] = b'0123456789abcdef'
    data[0x100:0x100 + 17] = b'REGS nn ________\n'
    return bytes(text), bytes(data)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    text, data = build()
    with open(sys.argv[1], 'wb') as f:
        f.write(elf(text, data))
    print('%s: SMC cases, %d bytes of text' % (sys.argv[1], len(text)))


if __name__ == '__main__':
    main()
