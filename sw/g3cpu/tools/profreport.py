#!/usr/bin/env python3
"""profreport.py -- summarise a profdrain capture (docs/jit_j5.md).

  profreport.py <prefix> <fw.nm> [--hz 2000] [--from S] [--to S] [--bucket 60]

<prefix>.smp: 16-byte LE samples (host pc, guest page|seg-ofs or |1, r24, msr)
<prefix>.cnt: one line per second: ms head lost ops mmio dma c0..c63
<fw.nm>: `nm -n -C` of the profiling firmware ELF (host pc -> function).
"""
import argparse, bisect, collections, struct, sys

JP = ["dispatch", "disp_link", "disp_ext", "disp_dec", "xlate_entry", "xlate_insns",
      "page_create", "page_destroy", "smc_drop", "smc_data", "inv_pa", "icbi_drop",
      "tlb_flush", "tlbf_exc", "tlbf_msr", "ib_flush", "ld_slow", "st_slow", "interp",
      "evict", "bus_rd", "bus_wr", "bus_ticks", "mmu_code", "tlbie", "mtsr", "mtsr_same",
      "bat_sdr1", "ib_hit", "ib_conflict", "ib_empty", "tlb_fill", "tlb_conflict", "tlbie_page",
      "emit_words", "emit_gpr_ld", "emit_gpr_st", "emit_rc_mov",
      "as_hit", "sr_change",   # jit/0159; tlb_flush = new address-space contexts since then
      "icbi_same", "smc_same", "xlate_re", "drop_words",   # jit/0165
      "part_drop", "part_words",   # jit/0166
      "ls_fast_io", "ls_fast_code"]   # jit/0167: jitcLsFast
EXC = 48   # JP_EXC_BASE (jit/0153; 32 before)
JIT_BASE, JIT_END = 0x38000000, 0x3A000000   # jit/0176 (fw before it: --old-tc)


def load_nm(path):
    syms = []
    for line in open(path):
        p = line.split(None, 2)
        if len(p) == 3 and p[1] in "tTwW":
            syms.append((int(p[0], 16), p[2].strip()))
    syms.sort()
    return [a for a, _ in syms], [n for _, n in syms]


def region(page):
    if page >= 0xFFC00000:
        return "ROM %06x" % ((page - 0xFFC00000) >> 16 << 16)
    return "RAM %08x" % (page >> 20 << 20)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("prefix"); ap.add_argument("nm")
    ap.add_argument("--hz", type=int, default=2000)
    ap.add_argument("--from", dest="t0", type=float, default=0)
    ap.add_argument("--to", dest="t1", type=float, default=1e9)
    ap.add_argument("--bucket", type=int, default=60)
    ap.add_argument("--top", type=int, default=30)
    ap.add_argument("--old-tc", action="store_true", help="capture from fw before jit/0176 (TC at 0x26000000, 16 MB)")
    a = ap.parse_args()
    global JIT_BASE, JIT_END
    if a.old_tc:
        JIT_BASE, JIT_END = 0x26000000, 0x27000000
    addrs, names = load_nm(a.nm)

    def fn(pc):
        i = bisect.bisect_right(addrs, pc) - 1
        return names[i] if i >= 0 else "?%08x" % pc

    data = open(a.prefix + ".smp", "rb").read()
    n = len(data) // 16
    cat = collections.Counter(); funcs = collections.Counter(); pages = collections.Counter()
    regions = collections.Counter(); segs = collections.Counter(); r24s = collections.Counter()
    buckets = collections.defaultdict(collections.Counter)
    cfun_page = collections.Counter()
    tot = 0
    for i in range(n):
        t = i / a.hz
        if t < a.t0 or t >= a.t1:
            continue
        pc, w1, r24, msr = struct.unpack_from("<IIII", data, 16 * i)
        tot += 1
        page = w1 & 0xFFFFF000
        b = int(t // a.bucket)
        if JIT_BASE <= pc < JIT_END and not (w1 & 1):
            k = "jit"
            segs[page | (w1 & 0xFFC)] += 1
        else:
            f = fn(pc)
            funcs[f] += 1
            k = "c:" + f
            cfun_page[(f, region(page))] += 1
        cat["JIT code" if k == "jit" else "C"] += 1
        pages[page] += 1
        regions[region(page)] += 1
        if page >= 0xFFC00000 and region(page).startswith("ROM"):
            r24s[r24 & 0xFFFFFF00] += 1
        buckets[b]["jit" if k == "jit" else "C"] += 1
        buckets[b][region(page)[:3]] += 1
    print("samples %d (%.1f s at %d Hz)" % (tot, tot / a.hz, a.hz))
    for k, v in cat.most_common():
        print("  %-10s %6.2f %%" % (k, 100.0 * v / tot))
    print("\nC functions (share of all samples):")
    for f, v in funcs.most_common(a.top):
        print("  %6.2f %%  %s" % (100.0 * v / tot, f))
    print("\nguest regions (64 KB ROM / 1 MB RAM):")
    for r, v in regions.most_common(a.top):
        print("  %6.2f %%  %s" % (100.0 * v / tot, r))
    print("\nguest pages:")
    for p, v in pages.most_common(a.top):
        print("  %6.2f %%  %08x" % (100.0 * v / tot, p))
    print("\nJIT segments (page|entry offset):")
    for s, v in segs.most_common(a.top):
        print("  %6.2f %%  %08x" % (100.0 * v / tot, s))
    print("\nC function x guest region:")
    for (f, r), v in cfun_page.most_common(a.top):
        print("  %6.2f %%  %-40s %s" % (100.0 * v / tot, f[:40], r))
    print("\nr24 (68k PC, 256-byte buckets) while in ROM:")
    for r, v in r24s.most_common(15):
        print("  %6.2f %%  %08x" % (100.0 * v / tot, r))
    print("\nper %d s: jit%% C%% ROM%% RAM%%" % a.bucket)
    for b in sorted(buckets):
        c = buckets[b]; s = c["jit"] + c["C"]
        print("  %5d s  %5.1f %5.1f %5.1f %5.1f" % (b * a.bucket, 100.0 * c["jit"] / s, 100.0 * c["C"] / s,
                                                100.0 * c["ROM"] / s, 100.0 * c["RAM"] / s))
    # counters
    try:
        rows = [list(map(int, l.split())) for l in open(a.prefix + ".cnt") if l.strip()]
        rows = [r for r in rows if 0 < r[3] < 1 << 40]   # before the firmware published
        for k in range(len(rows) - 1, 0, -1):            # stale rows from an earlier run
            if rows[k][3] < rows[k - 1][3]:
                rows = rows[k:]
                break
    except OSError:
        rows = []
    if rows:
        print("\ncounters, rate per s over the run, and per 30 s:")
        r0, r1 = rows[0], rows[-1]
        dt = (r1[0] - r0[0]) / 1000.0
        def d(r, s, k):
            return (s[6 + k] - r[6 + k]) & 0xFFFFFFFF
        ops = r1[3] - r0[3]
        print("  run %.0f s, %d instructions, %.2f MIPS, lost samples %d" % (dt, ops, ops / dt / 1e6, r1[2]))
        for k, nme in enumerate(JP):
            v = d(r0, r1, k)
            print("  %-12s %12d  %10.0f/s  %8.1f per M instr" % (nme, v, v / dt, v / (ops / 1e6) if ops else 0))
        for v in range(32):
            x = d(r0, r1, EXC + v)
            if x:
                print("  exc %04x    %12d  %10.0f/s" % (v << 8, x, x / dt))
        print("\n  t(s)   MIPS  disp/s  xlate/s smcdrop/s tlbf/s  interp/s ldslow/s exc/s busrd/s")
        step = 30
        for j in range(0, len(rows) - step, step):
            p, q = rows[j], rows[j + step]
            ddt = (q[0] - p[0]) / 1000.0
            exc = sum(d(p, q, EXC + v) for v in range(32))
            print("  %5d %6.2f %7.0f %8.0f %8.0f %7.0f %8.0f %8.0f %6.0f %7.0f" % (
                p[0] / 1000, (q[3] - p[3]) / ddt / 1e6, d(p, q, 0) / ddt, d(p, q, 4) / ddt, d(p, q, 8) / ddt,
                d(p, q, 12) / ddt, d(p, q, 18) / ddt, d(p, q, 16) / ddt, exc / ddt, d(p, q, 20) / ddt))


if __name__ == "__main__":
    main()
