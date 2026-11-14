#!/usr/bin/env python3
"""Decode Cuda transactions from a MACG3_SIM_TRACE file.

One line per TIP-framed transaction: PC of the TIP assertion, bytes the host
shifted out (SR writes while ACR bit 4 is set; the first byte is written
before TIP and is not shown), and bytes it read back from Cuda (SR reads).

usage: trace_cuda.py <trace>
"""
import re
import sys

acr, tip, cur = 0, 1, None


def flush():
    global cur
    if cur and (cur[1] or cur[2]):
        print("%s %-40s <- %s" % (cur[0], ' '.join('%02x' % b for b in cur[1]),
                                 ' '.join('%02x' % b for b in cur[2])))
    cur = None


for line in open(sys.argv[1]):
    m = re.match(r'([RW])1 f301([67])(\w\w\w) (\w+) pc=(\w+)', line)
    if not m:
        continue
    rw, hi, lo, d, pc = m.groups()
    reg = (int(hi + lo, 16) - 0x6000) >> 9
    d = int(d, 16) & 0xFF
    if rw == 'W' and reg == 0xB:
        acr = d
    if rw == 'W' and reg == 0:
        nt = (d >> 5) & 1
        if nt == 0 and tip == 1:
            flush()
            cur = [pc, [], []]
        if nt == 1 and tip == 0:
            flush()
        tip = nt
    if cur is None:
        continue
    if rw == 'W' and reg == 0xA:
        cur[1].append(d)
    if rw == 'R' and reg == 0xA and not (acr & 0x10):
        cur[2].append(d)
flush()
