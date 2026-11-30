#!/usr/bin/env python3
"""osx_mbdock.py SHOTDIR [v]: first screenshot (tNNNN.png, t = s after OF ok) with the OS X menu bar and with the Dock.
Menu bar: mean grey of the top strip > 170; Dock: grey std-dev of the bottom strip > 35 (640x480 scaler shots).
Used by docs/jit_j5.md section 15; check by eye."""
import sys,os
from PIL import Image, ImageStat
d=sys.argv[1]; mb=dk=None
for f in sorted(os.listdir(d)):
    if not f.endswith('.png'): continue
    im=Image.open(os.path.join(d,f)).convert('L'); W,H=im.size
    top=ImageStat.Stat(im.crop((60,3,W//2,16))).mean[0]
    bot=ImageStat.Stat(im.crop((40,H-28,W-40,H-6))).stddev[0]
    if len(sys.argv)>2: print(f,W,H,round(top),round(bot))
    t=int(f[1:5])
    if mb is None and top>170: mb=t
    if dk is None and mb is not None and bot>35: dk=t
print(os.path.basename(os.path.dirname(d.rstrip('/'))) or d, "menubar",mb,"dock",dk)
