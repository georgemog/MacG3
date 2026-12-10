#!/usr/bin/env python3
"""pslog.py -- per-process CPU over the boot from the root ps logger (StartupItem-free: /Users/Shared/macg3_pslog.txt,
started by the test disk's rc hook, `T <epoch>` then `ps -axo pid,ppid,time,command` every few seconds).

  pslog.py <bootdir> [--top 12]

<bootdir>: an osxprof boot directory (pslog.txt, t0.txt, offset_pre.txt). Times are seconds after `0 bootr`
(guest clock = Mac clock; Mac = board + mac_minus_board). Prints, per interval, the CPU each process gained
(processes that started and exited inside one interval are invisible), the number of new pids, and the sum.
"""
import argparse, collections, os, re


def cpu(s):
    m, rest = s.split(":")
    return int(m) * 60 + float(rest)


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("d"); ap.add_argument("--top", type=int, default=8)
    a = ap.parse_args()
    t0 = {l.split()[0]: float(l.split()[1]) for l in open(os.path.join(a.d, "t0.txt")) if len(l.split()) >= 2}
    off = float(open(os.path.join(a.d, "offset_pre.txt")).read().split()[1])
    bootr = t0["bootr"] + off
    snaps = []
    for l in open(os.path.join(a.d, "pslog.txt")):
        if l.startswith("T "):
            snaps.append((int(l.split()[1]) - bootr, {})); continue
        m = re.match(r"\s*(\d+)\s+(\d+)\s+([\d:.]+)\s+(.*)", l)
        if m and snaps:
            name = m.group(4).strip().split()[0].split("/")[-1][:22]
            snaps[-1][1][int(m.group(1))] = (name, cpu(m.group(3)))
    tot = collections.Counter()
    prev_t, prev = snaps[0]
    print("first snapshot at %.0f s; live CPU then:" % prev_t,
          ", ".join("%s %.1f" % (n, c) for n, c in sorted(prev.values(), key=lambda x: -x[1])[:6]))
    for t, cur in snaps[1:]:
        g = collections.Counter()
        for pid, (n, c) in cur.items():
            c0 = prev[pid][1] if pid in prev else 0.0
            g["%s(%d)" % (n, pid)] += c - c0
        new = [p for p in cur if p not in prev]
        s = sum(g.values())
        print("%5.0f-%-5.0f gained %5.2f s  new pids %2d (max %d)  %s" % (prev_t, t, s, len(new), max(cur),
              "  ".join("%s %.2f" % (k, v) for k, v in g.most_common(a.top) if v >= 0.05)))
        for k, v in g.items(): tot[k] += v
        prev_t, prev = t, cur
    print("\ntotal gained by process over the log:")
    for k, v in tot.most_common(25): print("  %-28s %6.2f" % (k, v))


if __name__ == "__main__":
    main()
