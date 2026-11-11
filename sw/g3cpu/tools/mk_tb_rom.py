#!/usr/bin/env python3
"""mk_tb_rom.py OUT.rom - 1 MB boot ROM that checks the guest timebase against wall clock.

For the rom flavour on the null backend with bus_trace on (tests/tbtest.sh runs it and timestamps the markers):
  * spins on mftb for 16,666,667 ticks (1 s at 16.667 MHz) five times, storing TB to 0xf3ff0000 each time
  * then sets DEC = 16,666,667 with MSR[EE] on; the DEC handler (0xfff00900) counts to 3, storing the count to
    0xf3ff0004 and re-arming DEC, then stores 0x00fe502b to 0xf3ff00fc and stops.
With timebase = host each marker is ~1 s apart in wall time (8 s total).
"""
import struct, sys
def spr(n): return ((n & 31) << 5 | (n >> 5)) << 11
def mftb(d): return (31<<26)|(d<<21)|spr(268)|(371<<1)
def mtdec(s): return (31<<26)|(s<<21)|spr(22)|(467<<1)
def mtmsr(s): return (31<<26)|(s<<21)|(146<<1)
def lis(d,i): return (15<<26)|(d<<21)|(i&0xffff)
def li(d,i): return (14<<26)|(d<<21)|(i&0xffff)
def addi(d,a,i): return (14<<26)|(d<<21)|(a<<16)|(i&0xffff)
def ori(a,s,i): return (24<<26)|(s<<21)|(a<<16)|(i&0xffff)
def subf(d,a,b): return (31<<26)|(d<<21)|(a<<16)|(b<<11)|(40<<1)
def cmplw(a,b): return (31<<26)|(a<<16)|(b<<11)|(32<<1)
def cmpwi(a,i): return (11<<26)|(a<<16)|(i&0xffff)
def bc(bo,bi,rel): return (16<<26)|(bo<<21)|(bi<<16)|(rel&0xfffc)
def stw(s,d,a): return (36<<26)|(s<<21)|(a<<16)|(d&0xffff)
def addic_(d,a,i): return (13<<26)|(d<<21)|(a<<16)|(i&0xffff)
def b(rel): return (18<<26)|(rel&0x03fffffc)
RFI=0x4C000064
rom = bytearray(b'\xff'*0x100000)
def put(off, words):
    for i,w in enumerate(words): rom[off+4*i:off+4*i+4]=struct.pack('>I', w)
TICKS=16666667  # 1 s at 16.667 MHz
main=[lis(8,0xf3ff), li(9,0), li(5,5), lis(6,TICKS>>16), ori(6,6,TICKS&0xffff),
      mftb(3),                     # 0x114 loop
      mftb(4),                     # 0x118 wait
      subf(7,3,4), cmplw(7,6), bc(12,0,-12),
      stw(4,0,8), addic_(5,5,-1), bc(4,2,-0x1c),   # bne loop (0x130 -> 0x114)
      mtdec(6), li(10,0), ori(10,10,0x8040), mtmsr(10),
      b(0)]
put(0x100, main)
handler=[addi(9,9,1), stw(9,4,8), cmpwi(9,3), bc(12,2,12), mtdec(6), RFI, stw(6,0xfc,8), b(0)]
put(0x900, handler)
open(sys.argv[1],'wb').write(rom)
