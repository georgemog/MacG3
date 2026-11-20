#!/usr/bin/env python3
"""nklog.py -- print the Mac OS NanoKernel log from a guest RAM dump.

The NanoKernel (the ROM's, or the replacement one Mac OS 8.6+ loads) keeps a
text log in RAM ("Hello from the ... multitasking NanoKernel", area
creation, "Blue task terminated ...", ...). On a crash it is the quickest way
to see why. RAM dumps come from MACG3_SIM_RAMDUMP=<file> (written on a clean
stop, e.g. SIGTERM).

    sim/tools/nklog.py ram.bin
"""
import re
import sys

m = open(sys.argv[1], 'rb').read()
starts = [h.start() for h in re.finditer(rb'Hello from the (replacement|builtin) multitasking NanoKernel\. Version: [0-9a-f]{4}', m)]
if not starts:
    sys.exit('no NanoKernel log found')
for s in starts:
    e = m.find(b'\0\0\0\0', s)
    text = m[s:e if e > 0 else s + 65536].decode('mac_roman', 'replace')
    print(f'--- NanoKernel log at 0x{s:08x} ---')
    print(text.replace('\r', '\n'))
