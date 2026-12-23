#!/usr/bin/env python3
# confgrep.py -- find the IDE 0 header text in the running MiSTer_MacG3's memory (docs/osd_menu.md §7.11).
# Main_MiSTer keeps the CONF_STR it read from the core in a buffer; the "P1-,IDE 0" form is only there (the
# binary's own strings, IDE0_LABEL and the old text it rewrites, start with a space, no "P1-,").
import os, re
pid = None
for p in os.listdir('/proc'):
    if not p.isdigit(): continue
    try:
        if os.readlink('/proc/%s/exe' % p).endswith('/MiSTer_MacG3'): pid = p
    except OSError: pass
if not pid: raise SystemExit('no MiSTer_MacG3')
mem = open('/proc/%s/mem' % pid, 'rb')
for line in open('/proc/%s/maps' % pid):
    a, perm = line.split()[:2]
    if 'r' not in perm: continue
    lo, hi = (int(x, 16) for x in a.split('-'))
    if hi - lo > 64 << 20: continue
    try:
        mem.seek(lo); d = mem.read(hi - lo)
    except (OSError, ValueError, OverflowError): continue
    for m in re.finditer(rb'P1-,IDE 0[^;\x00]*', d):
        print('pid %s 0x%08x %-20s %r' % (pid, lo + m.start(), line.split()[-1] if len(line.split()) > 5 else '[anon]', m.group().decode('latin1')))
    for m in re.finditer(rb' IDE 0   \([^\x00]*?\)', d):
        print('pid %s 0x%08x %-20s %r' % (pid, lo + m.start(), line.split()[-1] if len(line.split()) > 5 else '[anon]', m.group().decode('latin1')))
