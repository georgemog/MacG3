#!/usr/bin/env python3
"""jit/0253: operand traffic of the translated code (docs/jit_j5.md section 34).

    opcnt.py FWLOG REC ENT [--top N] [--json OUT]

FWLOG = the fwlog of the doorbell-5 report of an OPCNT profiling build
(the [OPCNT] lines), REC / ENT = opdump.sh's dumps of the record arrays and
the entries (tests/s13/opdump.sh). Every record (a translated block or a
cold stub) has an execution count; its entries are the guest-state accesses
off r11 its code was emitted with, and one kind-0 entry per guest
instruction of a block. Dynamic traffic = count x entries, summed by
PPC_CPU_State field, by template (primary << 10 | XO), by record kind.

Prints: the field table (ld, st, share of all r11 traffic), the top guest
registers, templates by traffic, exits to C, and the check
sum(count x instructions) + interpreted-first instructions vs the
firmware's instruction count (ops).
"""
import argparse
import json
import re
import struct
import sys
from collections import Counter, defaultdict

KIND_NAMES = {1: 'ldr', 2: 'str', 3: 'ldrd', 4: 'strd', 5: 'vldr', 6: 'vstr', 7: 'other'}
REC_KINDS = {0: 'block', 1: 'ls_slow', 2: 'br_exit'}

# well-known primary/XO names for the template table (Mac OS 8/9 hot ops)
OPN = {
    (14, 0): 'addi', (15, 0): 'addis', (24, 0): 'ori', (25, 0): 'oris', (28, 0): 'andi.', (29, 0): 'andis.',
    (26, 0): 'xori', (27, 0): 'xoris', (21, 0): 'rlwinm', (20, 0): 'rlwimi', (23, 0): 'rlwnm', (11, 0): 'cmpi',
    (10, 0): 'cmpli', (7, 0): 'mulli', (8, 0): 'subfic', (12, 0): 'addic', (13, 0): 'addic.',
    (16, 0): 'bc', (18, 0): 'b', (17, 0): 'sc', (32, 0): 'lwz', (33, 0): 'lwzu', (34, 0): 'lbz', (35, 0): 'lbzu',
    (36, 0): 'stw', (37, 0): 'stwu', (38, 0): 'stb', (39, 0): 'stbu', (40, 0): 'lhz', (41, 0): 'lhzu',
    (42, 0): 'lha', (43, 0): 'lhau', (44, 0): 'sth', (45, 0): 'sthu', (46, 0): 'lmw', (47, 0): 'stmw',
    (48, 0): 'lfs', (50, 0): 'lfd', (52, 0): 'stfs', (54, 0): 'stfd',
    (19, 16): 'bclr', (19, 528): 'bcctr', (19, 150): 'isync', (19, 50): 'rfi', (19, 0): 'mcrf',
    (19, 193): 'crxor', (19, 449): 'cror', (19, 257): 'crand', (19, 289): 'creqv', (19, 225): 'crnand',
    (19, 33): 'crnor', (19, 129): 'crandc', (19, 417): 'crorc',
    (31, 0): 'cmp', (31, 32): 'cmpl', (31, 266): 'add', (31, 10): 'addc', (31, 138): 'adde', (31, 202): 'addze',
    (31, 234): 'addme', (31, 40): 'subf', (31, 8): 'subfc', (31, 136): 'subfe', (31, 200): 'subfze',
    (31, 104): 'neg', (31, 28): 'and', (31, 60): 'andc', (31, 444): 'or', (31, 412): 'orc', (31, 316): 'xor',
    (31, 124): 'nor', (31, 284): 'eqv', (31, 476): 'nand', (31, 24): 'slw', (31, 536): 'srw', (31, 792): 'sraw',
    (31, 824): 'srawi', (31, 26): 'cntlzw', (31, 922): 'extsh', (31, 954): 'extsb', (31, 235): 'mullw',
    (31, 75): 'mulhw', (31, 11): 'mulhwu', (31, 491): 'divw', (31, 459): 'divwu', (31, 339): 'mfspr',
    (31, 467): 'mtspr', (31, 19): 'mfcr', (31, 144): 'mtcrf', (31, 83): 'mfmsr', (31, 146): 'mtmsr',
    (31, 23): 'lwzx', (31, 55): 'lwzux', (31, 87): 'lbzx', (31, 151): 'stwx', (31, 183): 'stwux',
    (31, 215): 'stbx', (31, 279): 'lhzx', (31, 343): 'lhax', (31, 407): 'sthx', (31, 534): 'lwbrx',
    (31, 662): 'stwbrx', (31, 20): 'lwarx', (31, 150): 'stwcx.', (31, 86): 'dcbf', (31, 54): 'dcbst',
    (31, 982): 'icbi', (31, 1014): 'dcbz', (31, 598): 'sync', (31, 371): 'mftb', (31, 595): 'mfsr',
    (31, 659): 'mfsrin', (31, 210): 'mtsr', (31, 242): 'mtsrin', (31, 306): 'tlbie', (31, 512): 'mcrxr',
    (31, 4): 'tw', (31, 597): 'lswi', (31, 725): 'stswi', (31, 533): 'lswx', (31, 661): 'stswx',
    (31, 278): 'dcbt', (31, 246): 'dcbtst', (31, 854): 'eieio', (31, 470): 'dcbi',
}


def opname(key):
    p, xo = key >> 10, key & 0x3ff
    if (p, xo) in OPN:
        return OPN[(p, xo)]
    if p in (31, 19) and (p, xo & 0x1ff) in OPN:   # OE forms: XO bit 9
        return OPN[(p, xo & 0x1ff)] + 'o'
    if p in (59, 63):
        return 'fp%d/%d' % (p, xo)
    return '%d/%d' % (p, xo)


def parse_fwlog(path):
    hdr, exits, ofs, other = None, {}, {}, {}
    for line in open(path, errors='replace'):
        line = line.strip()
        m = re.match(r'\[OPCNT\] hdr pa ([0-9a-f]+) records (\d+) entries (\d+) maxrec (\d+) maxent (\d+) lost (\d+) '
                     r'rec_ofs (\d+) ent_ofs (\d+)', line)
        if m:
            hdr = dict(pa=int(m.group(1), 16), nrec=int(m.group(2)), nent=int(m.group(3)), maxrec=int(m.group(4)),
                       maxent=int(m.group(5)), lost=int(m.group(6)), rec_ofs=int(m.group(7)), ent_ofs=int(m.group(8)))
            continue
        m = re.match(r'\[OPCNT\] exits (.*)', line)
        if m:
            t = m.group(1).split()
            exits = {t[i]: int(t[i + 1]) for i in range(0, len(t), 2)}
            continue
        m = re.match(r'\[OPCNT\] ofs (\w+) (\d+)', line)
        if m:
            ofs[m.group(1)] = int(m.group(2))
            continue
        m = re.match(r'\[OPCNT\] sizeof (\d+)', line)
        if m:
            other['sizeof'] = int(m.group(1))
            continue
        m = re.match(r'\[PROF\] ops (\d+)', line)
        if m:
            other['ops'] = int(m.group(1))
        m = re.match(r'\[PROF\] interp_first blocks (\d+) insns (\d+)', line)
        if m:
            other['ifirst_blocks'], other['ifirst_insns'] = int(m.group(1)), int(m.group(2))
        m = re.match(r'\[PROF\] cbl(\d) sites \d+ \(handed out \d+\) exec/taken by tenth: (.*)', line)
        if m:
            other['cbl%s_exec' % m.group(1)] = sum(int(x.split('/')[0]) for x in m.group(2).split())
        m = re.match(r'\[PROF\] cbl top key ([0-9a-f]+) exec (\d+) taken (\d+)', line)
        if m:
            other.setdefault('cbl', []).append((int(m.group(1), 16), int(m.group(2))))
        m = re.match(r'\[PROF\] (dispatch|interp|ld_slow|st_slow)\s+(\d+)$', line)
        if m:
            other[m.group(1)] = int(m.group(2))
    if not hdr:
        sys.exit('no [OPCNT] hdr line in %s' % path)
    return hdr, exits, ofs, other


def field_namer(ofs, size):
    """byte offset in PPC_CPU_State -> field name (gpr: r0..r31, fpr: f0..f31, arrays: name[i])"""
    elem = {'gpr': 4, 'fpr': 8, 'sr': 4, 'sprg': 4, 'srr': 4, 'hid': 4, 'vr': 16, 'stubs': 4}
    starts = sorted((o, n) for n, o in ofs.items())

    def name(o):
        best = None
        for s, n in starts:
            if s <= o:
                best = (s, n)
        if not best:
            return 'ofs%d' % o
        s, n = best
        d = o - s
        if n == 'gpr':
            return 'r%d' % (d // 4) if d < 128 else 'gpr+%d' % d
        if n == 'fpr':
            return 'f%d%s' % (d // 8, '' if d % 8 == 0 else 'b') if d < 256 else 'fpr+%d' % d
        if n in elem:
            return '%s[%d]' % (n, d // elem[n])
        return n if d == 0 else '%s+%d' % (n, d)
    return name


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('fwlog')
    ap.add_argument('rec')
    ap.add_argument('ent')
    ap.add_argument('--top', type=int, default=40)
    ap.add_argument('--json')
    a = ap.parse_args()
    hdr, exits, ofs, other = parse_fwlog(a.fwlog)
    nrec, nent, mr = hdr['nrec'], hdr['nent'], hdr['maxrec']
    rb = open(a.rec, 'rb').read()
    eb = open(a.ent, 'rb').read()
    # firmware is BE8: data words big-endian
    def arr(k):
        o = hdr['rec_ofs'] + 4 * k * mr
        return struct.unpack('>%dI' % nrec, rb[o:o + 4 * nrec])
    count, start, pa, rkind = arr(0), arr(1), arr(2), arr(3)
    ne_dump = len(eb) // 4
    ent = struct.unpack('>%dI' % ne_dump, eb[:4 * ne_dump])
    if ne_dump < nent:
        print('warning: entries dump %d < header %d' % (ne_dump, nent))
        nent = ne_dump
    name = field_namer(ofs, other.get('sizeof', 0))

    fld = defaultdict(lambda: [0, 0])            # field -> [ld, st] words
    by_tmpl = Counter()                          # template -> r11 words
    by_tmpl_fld = Counter()                      # (template, field, ld/st) -> words
    tmpl_exec = Counter()                        # template -> instructions executed
    by_rkind = Counter()
    other_uses = Counter()
    mapped = defaultdict(lambda: [0, 0])         # field -> [reads, writes] of mapped registers
    xseq = Counter()                             # exit-sequence accesses x record count (upper bound)
    insns = 0
    crw = [0, 0]                                 # CR field writes, of them dead before any read (jit/0257)
    crw_f = Counter()
    cond_ret = [0, 0]                            # conditional bclr, bcctr executions
    site_exec = Counter()                        # (bclr 0 | bcctr 1, low 20 bits of the PA) -> executions
    rec_exec = Counter()
    for i in range(nrec):
        c = count[i]
        if not c:
            continue
        k = rkind[i] & 0xffff
        rec_exec[REC_KINDS.get(k, k)] += c
        e1 = start[i + 1] if i + 1 < nrec else nent
        ni = 0
        for j in range(start[i], min(e1, nent)):
            e = ent[j]
            key, wo, kind, xs = e & 0xffff, (e >> 16) & 0x3ff, (e >> 26) & 7, (e >> 29) & 1
            if (e >> 30) & 1:   # a mapped register's use (no r11 access)
                if not xs:
                    mapped[name(4 * wo)][1 if kind == 2 else 0] += c
                continue
            if xs and kind:   # exit sequence: only some of its paths run (weight by the JP_EXIT counters)
                if kind != 7:
                    xseq[(opname(key), name(4 * wo), 'st' if kind in (2, 4, 6) else 'ld')] += c
                continue
            if kind == 0 and key >= 0xFFFE:   # jit/0257: CR field writes, and the dead ones (lazy-CR bound)
                if k == 0:
                    crw[key - 0xFFFE] += c
                    crw_f[(key - 0xFFFE, wo)] += c
                continue
            if kind == 0:
                if k == 0:
                    if key in (19 << 10 | 16, 19 << 10 | 528):
                        site_exec[(0 if key == (19 << 10 | 16) else 1, (pa[i] + 4 * ni) & 0xfffff)] += c
                        bo = wo >> 5
                        if (bo & 4) and not (bo & 0x10):   # CR-only conditional: jit/0230's cbl sites
                            cond_ret[0 if key == (19 << 10 | 16) else 1] += c
                    ni += 1
                    insns += c
                    tmpl_exec[key] += c
                continue
            if kind == 7:
                other_uses[opname(key)] += c
                by_rkind[REC_KINDS.get(k, k)] += c
                continue
            words = 2 if kind in (3, 4) or (kind in (5, 6) and False) else 1
            st = kind in (2, 4, 6)
            for w in range(words):
                f = name(4 * (wo + w))
                fld[f][1 if st else 0] += c
                by_tmpl[opname(key)] += c
                by_tmpl_fld[(opname(key), f, 'st' if st else 'ld')] += c
                by_rkind[REC_KINDS.get(k, k)] += c
    total = sum(l + s for l, s in fld.values())
    print('records %d (lost %d), entries %d; r11 word accesses %.3f G (+ %.3f G other uses of r11)'
          % (nrec, hdr['lost'], nent, total / 1e9, sum(other_uses.values()) / 1e9))
    print('record executions: ' + ', '.join('%s %.1f M' % (k, v / 1e6) for k, v in rec_exec.items()))
    print('r11 traffic (exit sequences left out) by record kind: ' + ', '.join('%s %.1f %%' % (k, 100.0 * v / total) for k, v in by_rkind.items()))
    ops = other.get('ops', 0)
    ifi = other.get('ifirst_insns', 0)
    if ops:
        print('check: translated instructions %d + interpreted first %d = %d vs ops %d (%+.2f %%)'
              % (insns, ifi, insns + ifi, ops, 100.0 * (insns + ifi - ops) / ops))
    for kd in (0, 1):
        if 'cbl%d_exec' % kd in other:
            ex = other['cbl%d_exec' % kd]
            print('check: conditional %s executions: jit/0230 site counters %d, blocks %d (%+.2f %%)' % (
                ('bclr', 'bcctr')[kd], ex, cond_ret[kd], 100.0 * (cond_ret[kd] - ex) / ex if ex else 0))
    if other.get('cbl'):
        # independent check: jit/0230's in-line exec counters of conditional bclr/bcctr sites (key = kind << 31 |
        # EA) against the counts of the blocks holding those instructions (EA and PA agree in the low 20 bits
        # for the ROM's 68k emulator); copies of one site are summed on both sides
        cb = Counter()
        for key, ex in other['cbl']:
            cb[(key >> 31, key & 0xfffff)] += ex
        for (kd, lo), ex in cb.items():
            mine = site_exec.get((kd, lo), 0)
            print('check: cbl site %s ..%05x exec %d, blocks %d (%+.2f %%)' % ('bclr' if kd == 0 else 'bcctr', lo, ex,
                  mine, 100.0 * (mine - ex) / ex if ex else 0))
    if crw[0]:
        print('CR field writes %.1f M, overwritten before any read %.1f M (%.1f %%) = %.2f %% of the translated instructions'
              % (crw[0] / 1e6, crw[1] / 1e6, 100.0 * crw[1] / crw[0], 100.0 * crw[1] / insns))
        print('  by field (all/dead M): ' + ', '.join('cr%d %.1f/%.1f' % (f, crw_f[(0, f)] / 1e6, crw_f[(1, f)] / 1e6)
                                                for f in range(8) if crw_f[(0, f)]))
    print('exits to C: ' + ', '.join('%s %d' % kv for kv in exits.items()) + '; total %d' % sum(exits.values()))
    print()
    print('%-18s %12s %12s %12s %7s %7s' % ('field', 'ld', 'st', 'ld+st', 'share', 'cum'))
    cum = 0
    rows = sorted(fld.items(), key=lambda kv: -(kv[1][0] + kv[1][1]))
    for f, (l, s) in rows[:a.top]:
        cum += l + s
        print('%-18s %12d %12d %12d %6.2f%% %6.2f%%' % (f, l, s, l + s, 100.0 * (l + s) / total, 100.0 * cum / total))
    print()
    gprs = [(f, l + s) for f, (l, s) in rows if re.match(r'r\d+$', f)]
    gt = sum(v for _, v in gprs)
    print('unmapped guest GPRs: %.1f %% of r11 traffic; top 16:' % (100.0 * gt / total))
    cum = 0
    for i, (f, v) in enumerate(gprs[:16]):
        cum += v
        print('  %2d %-4s %6.2f%%  cum %6.2f%% of r11, %6.2f%% of GPR' % (i + 1, f, 100.0 * v / total, 100.0 * cum / total,
                                                                        100.0 * cum / gt))
    print()
    print('templates by r11 traffic (top %d):' % a.top)
    for t, v in by_tmpl.most_common(a.top):
        print('  %-10s %6.2f%%  exec %.1f M' % (t, 100.0 * v / total,
              sum(c for k, c in tmpl_exec.items() if opname(k) == t) / 1e6))
    print()
    print('template x field (top %d):' % a.top)
    for (t, f, d), v in by_tmpl_fld.most_common(a.top):
        print('  %-10s %-16s %s %6.2f%%' % (t, f, d, 100.0 * v / total))
    print()
    print('templates by execution (top %d), of %.1f M translated instructions:' % (a.top, insns / 1e6))
    for k, v in tmpl_exec.most_common(a.top):
        print('  %-10s %6.2f%%' % (opname(k), 100.0 * v / insns))
    if mapped:
        print()
        print('mapped registers (uses that would be r11 traffic without the map), %% of the r11 traffic above:')
        for f, (l, s_) in sorted(mapped.items(), key=lambda kv: -sum(kv[1])):
            print('  %-6s rd %12d wr %12d  %6.2f%%' % (f, l, s_, 100.0 * (l + s_) / total))
    print()
    xt = sum(xseq.values())
    print('exit sequences (not in the table above): static x count = %.3f G (upper bound; real = JP_EXIT paths)' % (xt / 1e9))
    for (t, f, d), v in xseq.most_common(16):
        print('  %-10s %-18s %s %.1f M' % (t, f, d, v / 1e6))
    if other_uses:
        print()
        print('other r11 uses by template: ' + ', '.join('%s %.1f M' % (t, v / 1e6) for t, v in other_uses.most_common(12)))
    if a.json:
        json.dump(dict(hdr=hdr, exits=exits, other=other, insns=insns, total=total,
                       fields={f: v for f, v in fld.items()},
                       templates=dict(by_tmpl), tmpl_exec={opname(k): v for k, v in tmpl_exec.items()}),
                  open(a.json, 'w'), indent=1)


if __name__ == '__main__':
    main()
