#!/usr/bin/env python3
"""trace_swim3.py -- decode the SWIM3 (Heathrow +0x15000) accesses of a sim trace (MACG3_SIM_TRACE).

Usage: trace_swim3.py <trace> [--raw] [--max N]
       trace_swim3.py --seam <dump>   (board: entries from sw/g3cpu/tests/fd/fdtrc.sh dump, one hex word per line)

Prints one line per access with the register name and, for drive select / strobe / sense reads,
the Apple 3.5" drive register meant ({SEL, CA2..CA0}, docs/swim3.md). Consecutive identical
polls are folded. DBDMA channel 1 (+0x8100) register accesses and ## DISK floppy lines are kept.
"""
import re
import sys

REGS = ["data", "timer", "error", "param", "phases", "setup", "mode-", "mode+",
        "intr", "step", "ctrack", "csect", "gap", "sect1", "xfer", "imask"]
RREGS = REGS[:6] + ["mode", "status", "intr", "step", "ctrack", "csect", "fmt", "sect1", "xfer", "imask"]
SENSE = ["dir", "step-done", "motor-off", "switched", "index", "superdrive", "2-sided", "no-drive",
         "no-disk", "not-wp", "not-trk0", "tach", "index1", "mfm", "not-ready", "hd-media"]
CMD = {0: "dir+", 4: "dir-", 1: "step", 2: "motor-on", 6: "motor-off", 7: "EJECT", 9: "mfm-mode",
       13: "gcr-mode", 12: "clear-switched", 3: "eject-end"}

line_re = re.compile(r"^([RWrw])(\d) (f30(?:15|081)[0-9a-f]{3}) ([0-9a-f]{8}) pc=([0-9a-f]{8})(?: x(\d+))?")


def seam_lines(path):
    """board trace entries -> sim trace lines (time in the pc field, 16 us units)"""
    for ln in open(path):
        ln = ln.strip()
        if not ln:
            continue
        e = int(ln, 16)
        t = e & 0x3FFFF
        if e >> 31:
            yield "## DISK floppy %s lba=%d n=1 pc=t%06d" % ("W" if e >> 30 & 1 else "R", e >> 18 & 0xFFF, t)
        else:
            reg = e >> 26 & 15
            yield "%s1 f30150%x0 000000%02x pc=%08x" % ("W" if e >> 30 & 1 else "R", reg, e >> 18 & 0xFF, t)


def main():
    args = sys.argv[1:]
    seam = "--seam" in args
    raw = "--raw" in args
    mx = 10 ** 9
    if "--max" in args:
        mx = int(args[args.index("--max") + 1])
    path = [a for a in args if not a.startswith("--") and not a.isdigit()][0]
    sel = 0
    phases = 0
    out = 0
    last = None
    rep = 0
    for ln in (seam_lines(path) if seam else open(path, errors="replace")):
        if ln.startswith("## DISK floppy"):
            print(ln.rstrip())
            continue
        m = line_re.match(ln)
        if not m:
            continue
        rw, sz, pa, val, pc, xn = m.groups()
        pa = int(pa, 16)
        v = int(val, 16) & 0xFF
        n = int(xn) if xn else 1
        if (pa & 0xFFF00) == 0x8100 or (pa >> 8) == 0xF30081:
            txt = "%s dbdma1+%02x %s" % (rw, pa & 0xFF, val)
        else:
            r = (pa >> 4) & 0xF
            if rw in "Ww":
                txt = "W %-7s %02x" % (REGS[r], v)
                if r == 6 and v & 0x20:
                    sel = 0
                if r == 7 and v & 0x20:
                    sel = 1
                if r == 4:
                    dreg = (sel << 3) | (v & 7)
                    if v & 8 and not phases & 8:
                        txt += "   STROBE %s" % CMD.get(dreg, "cmd%x" % dreg)
                    else:
                        txt += "   sel %s" % SENSE[dreg]
                    phases = v
                if r in (6, 7):
                    bits = [b for i, b in enumerate(["irqen", "drv1", "drv2", "GO", "WRITE", "SEL", "FORMAT", "SEEK"]) if v >> i & 1]
                    txt += "   " + ",".join(bits)
            else:
                txt = "R %-7s %02x" % (RREGS[r], v)
                if r == 7:
                    dreg = (sel << 3) | (phases & 7)
                    txt += "   sense %s=%d" % (SENSE[dreg], 1 if v & 8 else 0)
        key = txt
        if key == last and not raw:
            rep += n
            continue
        if rep:
            print("        (x%d)" % (rep + 1))
            rep = 0
        last = key
        print("%s  pc=%s%s" % (txt, pc, " x%d" % n if n > 1 else ""))
        out += 1
        if out >= mx:
            break
    if rep:
        print("        (x%d)" % (rep + 1))


if __name__ == "__main__":
    main()
