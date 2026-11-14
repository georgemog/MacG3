#!/usr/bin/env python3
"""Disassemble PowerPC code from the boot ROM image (needs python capstone).

usage: romdis.py <rom> <hex address> [count] [hex base]
  base: guest address of ROM offset 0 (default 0xFFC00000 for the 4 MB
  Beige ROM). Prints nothing from the ROM itself beyond the requested range.
"""
import sys
import capstone

rom = open(sys.argv[1], 'rb').read()
addr = int(sys.argv[2], 16)
n = int(sys.argv[3]) if len(sys.argv) > 3 else 32
base = int(sys.argv[4], 16) if len(sys.argv) > 4 else 0xFFC00000
md = capstone.Cs(capstone.CS_ARCH_PPC, capstone.CS_MODE_32 | capstone.CS_MODE_BIG_ENDIAN)
md.skipdata = True
off = (addr - base) % len(rom)
for i in md.disasm(rom[off:off + 4 * n], addr):
    print("%08x  %s %s" % (i.address, i.mnemonic, i.op_str))
