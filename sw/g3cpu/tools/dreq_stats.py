#!/usr/bin/env python3
# dsamp d.req summary (docs/disk_ddr.md): requests, sectors, service time, per-size medians, svc = a + b*n fit.
import sys, collections, statistics as st
# usage: dan.py DIR [END_S]   (END_S: cut at this dsamp time, e.g. Finder/Dock)
d=sys.argv[1]; end=float(sys.argv[2]) if len(sys.argv)>2 else 1e9
R=[]
for l in open(d+'/d.req'):
    t,u,rw,lba,n,svc=l.split(); t=int(t)/1000
    if t<=end: R.append((t,int(u),rw,int(n),int(svc)/1000.0))
N=len(R); sec=sum(r[3] for r in R); svc=sum(r[4] for r in R)/1000
print(f"{d} to {end:g}s: {N} req ({sum(r[2]=='W' for r in R)} W), {sec} sect = {sec*512/1e6:.1f} MB, {sec/max(N,1):.2f} sect/req, svc {svc:.1f} s")
by=collections.defaultdict(list)
for r in R: by[r[3]].append(r[4])
for n in sorted(by, key=lambda k:-len(by[k]))[:6]:
    v=by[n]; print(f"  n={n:2d}: {len(v):6d} req, median {st.median(v):.2f} ms, mean {st.mean(v):.2f} ms, sum {sum(v)/1000:.1f} s")
# linear fit svc = a + b*n
xs=[r[3] for r in R]; ys=[r[4] for r in R]
mx,my=st.mean(xs),st.mean(ys); b=sum((x-mx)*(y-my) for x,y in zip(xs,ys))/sum((x-mx)**2 for x in xs); a=my-b*mx
print(f"  fit: {a:.3f} ms + {b:.3f} ms/sector; per-sector part {b*sec/1000:.1f} s, fixed part {a*N/1000:.1f} s")
for u in sorted(set(r[1] for r in R)):
    print(f"  unit {u}: {sum(r[1]==u for r in R)} req")
