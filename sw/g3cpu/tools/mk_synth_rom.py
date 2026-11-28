#!/usr/bin/env python3
"""Build a tiny synthetic 1 MB "boot ROM" for the MacG3 rom-flavour g3cpu.

Stand-in for the real (user-supplied, never committed) Beige G3 boot ROM. It
exercises what the first few hundred instructions of a real ROM do:

  * reset at 0xfff00100 with MSR[IP]=1 (vectors at 0xfff00000)
  * reads PVR, HID1 (PLL config), MSR
  * HID0 flash-invalidate bits (ICFI/DCFI must self-clear)
  * L2CR global invalidate, polling L2IP until clear
  * L2CR hardware flush (7400 L2HWF, 0x800), polling until it self-clears
    (Mac OS 9 Energy Saver sleep path; hung forever before phase2/0029, jit/0158)
  * THRM1/THRM3 thermal assist probe
  * Grackle PCI config cycles (CONFIG_ADDR 0xfec00000 / CONFIG_DATA 0xfee00000,
    little-endian via stwbrx/lwbrx): host bridge ID and PICR1
  * a MacIO (Heathrow) register read (0xf3000034)
  * ESCC channel A byte writes (0xf3013020/30)
  * `sc` and an illegal opcode (0x00333304, the test-ELF exit opcode, must be
    illegal in the rom flavour) -> exceptions through the 0xfff00xxx vectors
  * a RAM write/read at PA 0x1000 (real mode)

Results are written as 32-bit stores to a debug window at 0xf3ff0000 that no
device decodes, so `bus_trace` shows them; the last store is 0x600dc0de at
0xf3ff00fc. `check_trace()` (``--check LOG``) compares a trace against the
expected values.

Usage:
  mk_synth_rom.py OUT.rom
  mk_synth_rom.py --check TRACE.log
"""
import struct
import sys

ROM_BASE = 0xFFF00000
ROM_SIZE = 1 << 20
DBG = 0xF3FF0000

SPR = dict(XER=1, LR=8, CTR=9, SRR0=26, SRR1=27, PVR=287, HID0=1008, HID1=1009,
           L2CR=1017, THRM1=1020, THRM2=1021, THRM3=1022)


def _spr(n):
    return ((n & 0x1F) << 16) | ((n >> 5) << 11)


class Asm:
    def __init__(self, base):
        self.base = base
        self.words = []
        self.labels = {}
        self.fix = []

    @property
    def pc(self):
        return self.base + 4 * len(self.words)

    def w(self, v):
        self.words.append(v & 0xFFFFFFFF)

    def label(self, name):
        self.labels[name] = self.pc

    # D-form
    def d(self, op, rt, ra, imm):
        self.w((op << 26) | (rt << 21) | (ra << 16) | (imm & 0xFFFF))

    def li(self, rt, v): self.d(14, rt, 0, v)
    def lis(self, rt, v): self.d(15, rt, 0, v)
    def addi(self, rt, ra, v): self.d(14, rt, ra, v)
    def ori(self, ra, rs, v): self.d(24, rs, ra, v)
    def andi_(self, ra, rs, v): self.d(28, rs, ra, v)
    def lwz(self, rt, off, ra): self.d(32, rt, ra, off)
    def stw(self, rs, off, ra): self.d(36, rs, ra, off)
    def stb(self, rs, off, ra): self.d(38, rs, ra, off)

    def li32(self, rt, v):
        self.lis(rt, (v >> 16) & 0xFFFF)
        self.ori(rt, rt, v & 0xFFFF)

    # X-form
    def x(self, rt, ra, rb, xo):
        self.w((31 << 26) | (rt << 21) | (ra << 16) | (rb << 11) | (xo << 1))

    def lwbrx(self, rt, ra, rb): self.x(rt, ra, rb, 534)
    def stwbrx(self, rs, ra, rb): self.x(rs, ra, rb, 662)
    def mfmsr(self, rt): self.x(rt, 0, 0, 83)
    def mfspr(self, rt, spr): self.w((31 << 26) | (rt << 21) | _spr(SPR[spr]) | (339 << 1))
    def mtspr(self, spr, rs): self.w((31 << 26) | (rs << 21) | _spr(SPR[spr]) | (467 << 1))
    def sync(self): self.w(0x7C0004AC)
    def isync(self): self.w(0x4C00012C)
    def sc(self): self.w(0x44000002)
    def rfi(self): self.w(0x4C000064)

    # branches (resolved later)
    def b(self, target): self.fix.append((len(self.words), 'b', target)); self.w(18 << 26)
    def bne(self, target): self.fix.append((len(self.words), 'bne', target)); self.w(16 << 26)

    def resolve(self, extra_labels):
        labels = dict(extra_labels)
        labels.update(self.labels)
        for idx, kind, target in self.fix:
            disp = labels[target] - (self.base + 4 * idx)
            if kind == 'b':
                self.words[idx] = (18 << 26) | (disp & 0x03FFFFFC)
            else:  # bne cr0: BO=4 BI=2
                self.words[idx] = (16 << 26) | (4 << 21) | (2 << 16) | (disp & 0xFFFC)
        return self.words


# expected debug-window stores: offset -> (description, value or None = log only)
EXPECT = {
    0x00: ("MSR at reset (IP)", 0x00000040),
    0x04: ("PVR (750 dd2.2)", 0x00080202),
    0x08: ("HID1 (PLL_CFG 3x)", 0x80000000),
    0x0C: ("HID0 after ICFI|DCFI write (self-clear)", 0x00000000),
    0x10: ("L2CR after L2I, L2IP polled clear", 0x00200000),
    0x14: ("THRM1: thr 30C, V; TIN|TIV at 45C", 0xCF000001),
    0x18: ("Grackle cfg 00:00.0 vendor/device", None),
    0x1C: ("Grackle cfg reg 0xA8 (PICR1)", None),
    0x20: ("MacIO 0xf3000034", None),
    0x24: ("sc taken via 0xfff00c00 (count)", 0x00000001),
    0x28: ("0x00333304 -> program exc, SRR1 & 0x00080000", 0x00080000),
    0x2C: ("RAM PA 0x1000 readback", 0x12345678),
    0x30: ("L2CR after L2HWF, L2HWF polled clear", 0x00200000),
    0xFC: ("done marker", 0x600DC0DE),
}


def build():
    vec = {}
    # vectors
    def handler_dead(off):
        a = Asm(ROM_BASE + off)
        a.lis(29, DBG >> 16)
        a.li(30, off)
        a.stw(30, 0xF8, 29)          # unexpected exception: vector offset at DBG+0xf8
        a.label('dead%x' % off)
        a.b('dead%x' % off)
        return a

    parts = []
    reset = Asm(ROM_BASE + 0x100)
    reset.b('main')
    parts.append(reset)

    prog = Asm(ROM_BASE + 0x700)     # program exception: record SRR1 ILL bit, skip insn
    prog.mfspr(21, 'SRR1')
    prog.lis(23, 0x0008)
    prog.w((31 << 26) | (21 << 21) | (21 << 16) | (23 << 11) | (28 << 1))  # and r21,r21,r23
    prog.mfspr(22, 'SRR0')
    prog.addi(22, 22, 4)
    prog.mtspr('SRR0', 22)
    prog.rfi()
    parts.append(prog)

    scv = Asm(ROM_BASE + 0xC00)      # system call: count, return to SRR0 (= next insn)
    scv.addi(20, 20, 1)
    scv.rfi()
    parts.append(scv)

    for off in (0x200, 0x300, 0x400, 0x500, 0x600, 0x800, 0x900, 0xD00, 0xF00, 0x1300, 0x1400):
        parts.append(handler_dead(off))

    m = Asm(ROM_BASE + 0x4000)
    m.label('main')
    m.lis(10, DBG >> 16)
    m.mfmsr(3); m.stw(3, 0x00, 10)
    m.mfspr(4, 'PVR'); m.stw(4, 0x04, 10)
    m.mfspr(5, 'HID1'); m.stw(5, 0x08, 10)
    # HID0 flash invalidate
    m.li(6, 0x0C00); m.mtspr('HID0', 6); m.isync()
    m.mfspr(7, 'HID0'); m.stw(7, 0x0C, 10)
    # L2CR global invalidate + poll L2IP
    m.lis(6, 0x0020); m.mtspr('L2CR', 6)
    m.label('l2poll')
    m.mfspr(7, 'L2CR'); m.andi_(7, 7, 1); m.bne('l2poll')
    m.mfspr(7, 'L2CR'); m.stw(7, 0x10, 10)
    # L2CR hardware flush (7400 L2HWF, bit 20 = 0x800; reserved on the 750) + poll until clear,
    # as Energy Saver's sleep path does on a 7400 (no L2 is modelled: must complete at once)
    m.mfspr(6, 'L2CR'); m.ori(6, 6, 0x0800); m.mtspr('L2CR', 6)
    m.label('l2hwfpoll')
    m.mfspr(7, 'L2CR'); m.andi_(7, 7, 0x0800); m.bne('l2hwfpoll')
    m.mfspr(7, 'L2CR'); m.stw(7, 0x30, 10)
    # thermal assist
    m.li(6, 1); m.mtspr('THRM3', 6)
    m.li32(6, (30 << 23) | 1); m.mtspr('THRM1', 6)
    m.mfspr(7, 'THRM1'); m.stw(7, 0x14, 10)
    # Grackle config cycles (little-endian registers)
    m.lis(11, 0xFEC0); m.lis(12, 0xFEE0); m.li(0, 0)
    m.lis(6, 0x8000); m.stwbrx(6, 0, 11); m.sync()
    m.lwbrx(7, 0, 12); m.stw(7, 0x18, 10)
    m.ori(6, 6, 0xA8); m.stwbrx(6, 0, 11); m.sync()
    m.lwbrx(7, 0, 12); m.stw(7, 0x1C, 10)
    # MacIO register read
    m.lis(13, 0xF300); m.lwz(7, 0x34, 13); m.stw(7, 0x20, 10)
    # ESCC channel A: register pointer 0 then data 'G' '3'
    m.li32(14, 0xF3013020); m.li(6, 0); m.stb(6, 0, 14)
    m.li(6, ord('G')); m.stb(6, 0x10, 14); m.li(6, ord('3')); m.stb(6, 0x10, 14)
    # system call through 0xfff00c00
    m.li(20, 0); m.sc(); m.stw(20, 0x24, 10)
    # test-ELF exit opcode must be illegal here
    m.li(21, 0); m.w(0x00333304); m.stw(21, 0x28, 10)
    # RAM (real mode, PA 0x1000)
    m.li(14, 0x1000); m.li32(6, 0x12345678); m.stw(6, 0, 14); m.lwz(7, 0, 14); m.stw(7, 0x2C, 10)
    # done
    m.li32(6, 0x600DC0DE); m.stw(6, 0xFC, 10)
    m.label('halt')
    m.b('halt')
    parts.append(m)

    labels = {}
    for p in parts:
        labels.update(p.labels)
    rom = bytearray(b'\xff' * ROM_SIZE)
    for p in parts:
        words = p.resolve(labels)
        off = p.base - ROM_BASE
        rom[off:off + 4 * len(words)] = struct.pack('>%dI' % len(words), *words)
    rom[0:16] = b'MacG3 synthROM\x00\x00'
    return bytes(rom)


def check_trace(path):
    import re
    seen = {}
    pat = re.compile(r'\[BUS\] W4 pa=([0-9a-f]{8}) data=([0-9a-f]{8})')
    for line in open(path, errors='replace'):
        mm = pat.search(line)
        if mm:
            pa, data = int(mm.group(1), 16), int(mm.group(2), 16)
            if DBG <= pa < DBG + 0x100:
                seen[pa - DBG] = data
    ok = True
    for off in sorted(EXPECT):
        desc, want = EXPECT[off]
        got = seen.get(off)
        if got is None:
            res, ok = 'MISSING', False
        elif want is None:
            res = 'logged'
        elif got == want:
            res = 'OK'
        else:
            res, ok = 'FAIL (want %08x)' % want, False
        print('  +%02x %-44s %s  %s' % (off, desc, '%08x' % got if got is not None else '--------', res))
    if 0xF8 in seen:
        print('  unexpected exception at vector %04x' % seen[0xF8])
        ok = False
    print('synthetic ROM: %s' % ('PASS' if ok else 'FAIL'))
    return ok


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--check':
        sys.exit(0 if check_trace(sys.argv[2]) else 1)
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(2)
    open(sys.argv[1], 'wb').write(build())
    print('wrote %s (%d bytes)' % (sys.argv[1], ROM_SIZE))
