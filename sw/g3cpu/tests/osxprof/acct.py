#!/usr/bin/env python3
"""acct.py -- read a Darwin 1.4 (Mac OS X 10.1) BSD process accounting file (big-endian, 40-byte records).

  acct.py <acct file> [--t0 EPOCH] [--top N] [--from S] [--to S]

struct acct (xnu-201 sys/acct.h): comm[10], comp_t utime, stime, etime (1/64 s, 3-bit base-8 exponent),
time_t btime, uid, gid, short mem, comp_t io, dev_t tty, char flag.  One record per process exit (exec replaces
the name: the record has the last exec'd name).  --t0: epoch of "0 bootr" in guest clock, to print boot-relative s.
Prints per-name totals (count, user, sys, elapsed) and a per-second-bucket CPU timeline.
"""
import argparse, collections, struct


def comp(v):
    return (v & 0x1fff) << (3 * (v >> 13))


def read(path):
    d = open(path, "rb").read()
    out = []
    for i in range(0, len(d) - 39, 40):
        comm, ut, st, et, bt, uid, gid, mem, io, tty, flag = struct.unpack_from(">10sHHHiIIhHiB", d, i)
        out.append(dict(comm=comm.split(b"\0")[0].decode("latin1"), u=comp(ut) / 64, s=comp(st) / 64,
                        e=comp(et) / 64, b=bt, uid=uid, flag=flag))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("f"); ap.add_argument("--t0", type=float, default=0)
    ap.add_argument("--top", type=int, default=40)
    ap.add_argument("--from", dest="a", type=float, default=-1e9); ap.add_argument("--to", dest="z", type=float, default=1e9)
    ap.add_argument("--list", action="store_true"); ap.add_argument("--bucket", type=int, default=10)
    a = ap.parse_args()
    r = [x for x in read(a.f) if a.a <= x["b"] - a.t0 < a.z]
    by = collections.defaultdict(lambda: [0, 0.0, 0.0, 0.0])
    for x in r:
        v = by[x["comm"]]; v[0] += 1; v[1] += x["u"]; v[2] += x["s"]; v[3] += x["e"]
    tu = sum(x["u"] for x in r); ts = sum(x["s"] for x in r)
    print("records %d  user %.1f s  sys %.1f s  (cpu %.1f s)" % (len(r), tu, ts, tu + ts))
    print("%-12s %5s %8s %8s %8s %8s" % ("comm", "n", "user", "sys", "cpu/n ms", "elap"))
    for k, v in sorted(by.items(), key=lambda kv: -(kv[1][1] + kv[1][2]))[:a.top]:
        print("%-12s %5d %8.2f %8.2f %8.1f %8.1f" % (k, v[0], v[1], v[2], 1000 * (v[1] + v[2]) / v[0], v[3]))
    # CPU spread over [btime, btime+etime] evenly, bucketed
    bk = collections.Counter(); bn = collections.Counter()
    for x in r:
        t = x["b"] - a.t0; c = x["u"] + x["s"]; e = max(x["e"], 1 / 64)
        bn[int(t // a.bucket)] += 1
        s = t
        while s < t + e:
            nb = (int(s // a.bucket) + 1) * a.bucket; seg = min(nb, t + e) - s
            bk[int(s // a.bucket)] += c * seg / e; s = nb
    print("\nbucket(s)  exits  cpu-of-exited-procs(s)")
    for b in sorted(set(bk) | set(bn)):
        print("%5d-%-5d %5d %7.1f" % (b * a.bucket, (b + 1) * a.bucket, bn[b], bk[b]))
    if a.list:
        for x in sorted(r, key=lambda x: x["b"]):
            print("%7.0f %-12s u%6.2f s%6.2f e%7.2f uid%d" % (x["b"] - a.t0, x["comm"], x["u"], x["s"], x["e"], x["uid"]))


if __name__ == "__main__":
    main()
