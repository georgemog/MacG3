#!/usr/bin/env python3
"""tcprof.py -- classify the profiler's JIT-code samples by ARM instruction (docs/jit_j5.md §21).

  tcprof.py <prefix> <tc.bin> [--hz 2000] [--from S] [--to S] [--top N] [--dis N]

<prefix>.smp: profdrain samples (host pc, guest page|seg-ofs or |1, r24, msr), as profreport.py.
<tc.bin>: dump of the 32 MB translation cache at PA 0x38000000 (s3/step.sh: memdump at the Finder).
Only samples whose host pc is in the TC count. Each sampled ARM word is decoded and put in a class:
guest GPR / CR / XER / LR / CTR / other CPU-state loads and stores (base r11), soft-TLB reads (base r10),
literal loads (base pc), other memory accesses, branches, compares / flag-setting, and the rest (ALU).
The A9 sample usually lands on the instruction after a stall, so a class is "where the time is seen",
not an exact cycle count. --dis N prints the N hottest 16-word windows (raw words + classes).
A TC word read stale from DDR (written by core #1 and still in its cache) shows as a random class;
the hot code was written long before the dump, so that is rare.
"""
import argparse, collections, struct

TC_BASE, TC_SIZE = 0x38000000, 0x2000000
# PPC_CPU_State (ppc_cpu.h): all 0, gpr 4..131, fpr 136..391, cr 392, fpscr 396, xer 400, xer_ca 404,
# lr 408, ctr 412, msr 416
OFS = {392: "cr", 396: "fpscr", 400: "xer", 404: "xer_ca", 408: "lr", 412: "ctr", 416: "msr"}


def cpu_field(off):
    if 4 <= off < 132:
        return "gpr"
    if 136 <= off < 392:
        return "fpr"
    return OFS.get(off, "cpu_other")


def classify(w):
    cond = w >> 28
    if cond == 0xF:
        return "other"
    op = (w >> 25) & 7
    if op == 5:
        return "branch_l" if w & (1 << 24) else "branch"
    if (w & 0x0FFFFFF0) == 0x012FFF10 or (w & 0x0FFFFFF0) == 0x012FFF30:
        return "branch_bx"
    if op in (2, 3) and not (op == 3 and w & 0x10):   # LDR/STR/LDRB/STRB imm or reg
        load = (w >> 20) & 1
        rn = (w >> 16) & 15
        if rn == 11 and op == 2:
            off = w & 0xFFF
            if not (w >> 23) & 1:
                off = -off
            f = cpu_field(off)
            return ("ld_" if load else "st_") + f
        if rn == 10:
            return "ld_tlb" if load else "st_tlb"
        if rn == 15:
            return "ld_lit"
        return "ld_mem" if load else "st_mem"
    if op == 0 and (w & 0x90) == 0x90 and (w & 0x60):   # LDRH/STRH/LDRSB/LDRD...
        load = (w >> 20) & 1
        rn = (w >> 16) & 15
        if rn == 11:
            return ("ld_" if load else "st_") + "cpu_other"
        return "ld_mem" if load else "st_mem"
    if op == 4:
        return "ldm_stm"
    if op in (0, 1):
        opc = (w >> 21) & 15
        s = (w >> 20) & 1
        if (w & 0x0FC000F0) == 0x00000090 or (w & 0x0F8000F0) == 0x00800090:
            return "mul"
        if opc in (8, 9, 10, 11) and s:
            return "cmp_tst"
        if (w & 0x0FE00070) == 0x07C00010 and op == 3:
            return "bfi"
        if opc in (13, 15):
            return "mov_cond" if cond != 0xE else "mov"
        return "alu_cond" if cond != 0xE else ("alu_s" if s else "alu")
    if op == 3:
        return "media"   # bfi/ubfx/sxt/rev...
    return "other"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("prefix"); ap.add_argument("tc")
    ap.add_argument("--hz", type=int, default=2000)
    ap.add_argument("--from", dest="t0", type=float, default=0)
    ap.add_argument("--to", dest="t1", type=float, default=1e9)
    ap.add_argument("--top", type=int, default=40)
    ap.add_argument("--dis", type=int, default=0)
    a = ap.parse_args()
    tc = open(a.tc, "rb").read()
    data = open(a.prefix + ".smp", "rb").read()
    pcs = collections.Counter(); tot = 0; jit = 0
    for i in range(len(data) // 16):
        t = i / a.hz
        if t < a.t0 or t >= a.t1:
            continue
        pc, w1, r24, msr = struct.unpack_from("<IIII", data, 16 * i)
        tot += 1
        if TC_BASE <= pc < TC_BASE + TC_SIZE and not (w1 & 1):
            jit += 1; pcs[pc] += 1
    cls = collections.Counter()
    for pc, v in pcs.items():
        w = struct.unpack_from("<I", tc, pc - TC_BASE)[0]
        cls[classify(w)] += v
    print("samples %d, JIT code %d (%.1f %%)" % (tot, jit, 100.0 * jit / max(tot, 1)))
    print("class of the sampled ARM instruction (share of JIT samples / of all samples):")
    for k, v in cls.most_common(a.top):
        print("  %-14s %6.2f %%  %6.2f %%" % (k, 100.0 * v / jit, 100.0 * v / tot))
    groups = {"guest GPR ld/st": ("ld_gpr", "st_gpr"), "CR ld/st": ("ld_cr", "st_cr"),
              "XER ld/st": ("ld_xer", "st_xer", "ld_xer_ca", "st_xer_ca"),
              "LR/CTR ld/st": ("ld_lr", "st_lr", "ld_ctr", "st_ctr"),
              "other cpu ld/st": ("ld_cpu_other", "st_cpu_other", "ld_msr", "st_msr", "ld_fpr", "st_fpr"),
              "soft-TLB": ("ld_tlb", "st_tlb"), "guest memory": ("ld_mem", "st_mem", "ldm_stm"),
              "literal": ("ld_lit",), "branches": ("branch", "branch_l", "branch_bx")}
    print("groups (share of JIT samples):")
    seen = set()
    for g, ks in groups.items():
        v = sum(cls[k] for k in ks); seen.update(ks)
        print("  %-18s %6.2f %%" % (g, 100.0 * v / jit))
    v = sum(c for k, c in cls.items() if k not in seen)
    print("  %-18s %6.2f %%" % ("ALU/cmp/cond/rest", 100.0 * v / jit))
    if a.dis:
        win = collections.Counter()
        for pc, v in pcs.items():
            win[pc & ~63] += v
        for base, v in win.most_common(a.dis):
            print("\n%08x  %.2f %% of JIT samples" % (base, 100.0 * v / jit))
            for o in range(0, 64, 4):
                w = struct.unpack_from("<I", tc, base + o - TC_BASE)[0]
                print("  %08x %08x %5d  %s" % (base + o, w, pcs.get(base + o, 0), classify(w)))


if __name__ == "__main__":
    main()
