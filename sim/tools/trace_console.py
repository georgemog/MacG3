#!/usr/bin/env python3
"""Print the ESCC channel A output (writes to Heathrow +0x13030) recorded in a
MACG3_SIM_TRACE file, with terminal escape sequences removed.

usage: trace_console.py <trace>
"""
import re
import sys

out = bytearray()
for line in open(sys.argv[1]):
    m = re.match(r'W1 f3013030 (\w+) pc=\w+(?: x(\d+))?', line)
    if m:
        out += bytes([int(m.group(1), 16) & 0xFF]) * int(m.group(2) or 1)
text = out.decode('latin-1').replace('\r', '')
sys.stdout.write(re.sub(r'\x1b\[[0-9;]*[A-Za-z@]', '', text))
