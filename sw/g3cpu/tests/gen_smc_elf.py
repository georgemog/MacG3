#!/usr/bin/env python3
"""Self-checking self-modifying-code test ELF (MacG3, jit/0120, jit/0143).

The ARMv7 JIT drops the translations of a guest page when a store changes an
instruction word it translated (jit/0120: any store into the page; jit/0143:
only a store that covers a translated word, so Open Firmware's variables,
whose data cells sit right after their code, no longer throw the page away).
This ELF checks both halves against the architecture, with code in RAM pages
of its own (TEXT + 0x4000 .. TEXT + 0x6fff):

  1. data next to code: a routine "li r29,K; blr" followed by a data word;
     100 times: call it, store a new value into the data word, load it back
  2. a translated word rewritten (stw): the routine returns the new value
  3. words of a code page never translated, written then called
  4. halfword and byte stores into a translated "li" (its immediate)
  5. a misaligned stw across a page boundary whose second page starts with a
     translated routine (only the second page's bytes change the code)
  6. (jit/0168) a routine of three blocks that fall through into each other
     (bne past one addi each), its later blocks rewritten 24 times, called
     with every taken / not-taken pattern: a changed word cuts the run at
     its block, the kept blocks fall through into the new translation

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
PAGE_A = 0x4000     # V (data next to code), F (rewritten), F2 (written, never translated)
PAGE_B = 0x5000     # H (halfword / byte patched immediate)
PAGE_C = 0x6000     # G (first word rewritten by a page-crossing stw)
PAGE_D = 0x7000     # M (three fall-through blocks, later ones rewritten)
OFS_V, OFS_F, OFS_F2 = 0x000, 0x100, 0x200
BLR = 0x4e800020


def li(rd, imm):
    return d_form(14, rd, 0, imm)


def b_abs_call(target_ofs, here_ofs):
    """bl to TEXT + target_ofs from TEXT + here_ofs (relative)"""
    return (18 << 26) | ((target_ofs - here_ofs) & 0x03fffffc) | 1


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

    # hexdump_code uses r3, r4, r28-r30: count in r31 and in r2 ("REGS 00")
    c.add(d_form(24, FAIL, 31, 0), d_form(14, 2, FAIL, 0))   # mr r31,r30 ; addi r2,r30,0
    c.add(hexdump_code(len(REGS) + 4))
    c.add(d_form(24, 31, 3, 0), 0x00333304)                   # mr r3,r31 ; exit
    assert c.here() <= PAGE_A, "main code overlaps the routine pages"

    text = bytearray(PAGE_D + 0x1000)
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
