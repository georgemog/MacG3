#!/usr/bin/env python3
"""Compare two MMIO traces (P2-3): our sim trace vs a reference (DingusPPC).

usage: trace_diff.py <ours> <ref> [--limit N] [--context N] [--ignore PA_PREFIX ...]
                     [--poll-fold] [--summary]

Both traces use the sim trace line format
    R4 fee00000 57100200 pc=fff030a4      (our sim: MACG3_SIM_TRACE; lower-case r/w = no ack,
                                           optional trailing "xN" for folded repeats)
and the reference is produced by a locally patched DingusPPC (DPPC_MMIO_TRACE=<file>,
same format, no folding). '## ' lines are skipped.

Accesses are compared as (R/W, size, pa, data); pc is shown but not compared.
Consecutive identical accesses are folded on both sides (repeat counts differ with
timing). --poll-fold also folds a repeated short cycle (period <= 4) of accesses,
e.g. a status-register poll loop. --ignore drops accesses whose pa starts with the
given hex prefix (e.g. f3013 for ESCC console polls). The diff runs on the first
--limit folded accesses of each side (default 20000).
"""
import argparse
import difflib
import sys


def parse(path, ignore):
    out = []
    with open(path, errors='replace') as f:
        for line in f:
            if not line or line[0] not in 'RWrw':
                continue
            p = line.split()
            if len(p) < 4:
                continue
            rw, pa, data, pc = p[0], p[1].lower(), p[2].lower(), p[3]
            if any(pa.startswith(i) for i in ignore):
                continue
            key = (rw.upper(), pa, data.lstrip('0') or '0')
            out.append((key, pc[3:], rw.islower()))
    return out


def fold(seq, poll):
    res = []
    for item in seq:
        if res and res[-1][0] == item[0]:
            continue
        res.append(item)
    if not poll:
        return res
    # fold repeated cycles of period 2..4
    for period in (2, 3, 4):
        out = []
        i = 0
        while i < len(res):
            out.append(res[i])
            if len(out) >= 2 * period and \
               [x[0] for x in out[-period:]] == [x[0] for x in out[-2 * period:-period]]:
                del out[-period:]
            i += 1
        res = out
    return res


def fmt(item):
    (rw, pa, data), pc, abort = item
    return '%s %s %8s pc=%s%s' % (rw, pa, data, pc, ' (no ack)' if abort else '')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('ours')
    ap.add_argument('ref')
    ap.add_argument('--limit', type=int, default=20000)
    ap.add_argument('--context', type=int, default=3)
    ap.add_argument('--ignore', nargs='*', default=[])
    ap.add_argument('--poll-fold', action='store_true')
    ap.add_argument('--summary', action='store_true', help='only list differing blocks, one line each')
    a = ap.parse_args()

    ours = fold(parse(a.ours, a.ignore), a.poll_fold)[:a.limit]
    ref = fold(parse(a.ref, a.ignore), a.poll_fold)[:a.limit]
    print('folded accesses: ours %d, ref %d (limit %d)' % (len(ours), len(ref), a.limit))
    sm = difflib.SequenceMatcher(None, [x[0] for x in ours], [x[0] for x in ref], autojunk=False)
    same = sum(b.size for b in sm.get_matching_blocks())
    print('matching accesses: %d' % same)
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag == 'equal':
            continue
        if a.summary:
            print('%-7s ours[%d:%d] ref[%d:%d]  ours: %s | ref: %s' % (
                tag, i1, i2, j1, j2,
                fmt(ours[i1]) if i1 < i2 else '-', fmt(ref[j1]) if j1 < j2 else '-'))
            continue
        print('\n@@ %s ours[%d:%d] ref[%d:%d]' % (tag, i1, i2, j1, j2))
        for k in range(max(0, i1 - a.context), i1):
            print('   ' + fmt(ours[k]))
        for k in range(i1, min(i2, i1 + 40)):
            print(' - ' + fmt(ours[k]))
        if i2 - i1 > 40:
            print(' - ... %d more' % (i2 - i1 - 40))
        for k in range(j1, min(j2, j1 + 40)):
            print(' + ' + fmt(ref[k]))
        if j2 - j1 > 40:
            print(' + ... %d more' % (j2 - j1 - 40))
    return 0


if __name__ == '__main__':
    sys.exit(main())
