#!/usr/bin/env python3
"""
osxui.py -- drive a Mac OS X guest on a MiSTer MacG3 board from the Mac, by screenshots only
(macg3_mouse.py reads the Mac OS 8/9 low-memory Mouse global, which OS X does not have).

The pointer is pinned at the top-left corner with large negative moves, the arrow bitmap is
learnt there once (osxui_cursor.npy next to this script), and moves are closed-loop: small
steps (low acceleration), the hotspot found in each Main_MiSTer screenshot by bitmap match.

  osxui.py [--host H] CMD ...
    shot OUT.png        screenshot (the guest's own resolution, e.g. 1152x870)
    learn               pin the pointer at (0,0) and learn its bitmap (plain background there)
    where               hotspot x y, or none
    goto X Y            move the hotspot to X Y (+-2 px)
    click X Y [N]       goto, then N clicks (default 1)
    drag X0 Y0 X1 Y1    press at X0 Y0, move with the button held, release at X1 Y1
    key CODE...         ADB key taps (hex): Return 24, Tab 30, Space 31, Esc 35, arrows 3B-3E
    type TEXT           lower-case letters, digits, space and '.' as ADB taps
    cmdkey CODE         Command + key

Needs ssh key access to the board (the agent may hang: IdentityAgent=none), PIL + numpy.
"""
import io
import os
import subprocess
import sys
import time

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
CUR = os.path.join(HERE, "osxui_cursor.npy")
KIT = "/media/fat/macg3/main"
SHOTS = "/media/fat/screenshots/MacG3"
HOST = "root@192.168.1.98"
SSH = ["ssh", "-o", "IdentityAgent=none", "-o", "IdentitiesOnly=yes", "-i",
       os.path.expanduser("~/.ssh/id_ed25519"), "-o", "BatchMode=yes", "-o", "ControlMaster=auto",
       "-o", "ControlPath=/tmp/osxui_%r@%h", "-o", "ControlPersist=120"]
CW, CH = 12, 18            # learnt pointer box (hotspot at its top-left)
KEYS = {c: k for c, k in zip("asdfhgzxcv", [0, 1, 2, 3, 4, 5, 6, 7, 8, 9])}
KEYS.update({"b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11,
             "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "9": 0x19,
             "7": 0x1A, "8": 0x1C, "0": 0x1D, "o": 0x1F, "u": 0x20, "i": 0x22, "p": 0x23,
             "l": 0x25, "j": 0x26, "k": 0x28, "n": 0x2D, "m": 0x2E, ".": 0x2F, " ": 0x31})


def sh(cmd, binary=False):
    r = subprocess.run(SSH + [HOST, cmd], capture_output=True, timeout=90)
    if r.returncode:
        raise RuntimeError("ssh %s: %s" % (cmd, r.stderr.decode(errors="replace")))
    return r.stdout if binary else r.stdout.decode()


def shot():
    # never delete the user's screenshots: wait for a file newer than the newest one before
    png = sh("d=%s; mkdir -p $d; o=$(ls -t $d/*.png 2>/dev/null | head -1); echo screenshot > /dev/MiSTer_cmd; "
             "i=0; while [ $i -lt 100 ]; do f=$(ls -t $d/*.png 2>/dev/null | head -1); "
             "if [ -n \"$f\" ] && [ \"$f\" != \"$o\" ]; then a=; while :; do sleep 1; z=$(wc -c < \"$f\"); "
             "[ \"$z\" = \"$a\" ] && [ \"$z\" -gt 0 ] && break; a=$z; done; cat \"$f\"; exit 0; fi; "
             "sleep 0.1; i=$((i+1)); done; exit 1" % SHOTS, binary=True)
    return np.array(Image.open(io.BytesIO(png)).convert("RGB")).astype(np.int16)


def mouse(moves, btn=0):
    cmds = ["cd %s" % KIT] + ["./g3core adb mouse %d %d %d" % (dx, dy, btn) for dx, dy in moves]
    if not moves:
        cmds.append("./g3core adb mouse 0 0 %d" % btn)
    sh("; ".join(cmds))


def keys(codes, cmd=False):
    if cmd:
        sh("cd %s; ./g3core adb down 0x37; ./g3core adb tap %s; ./g3core adb up 0x37"
           % (KIT, " ".join("0x%x" % c for c in codes)))
    else:
        sh("cd %s; for k in %s; do ./g3core adb tap $k; sleep 0.15; done"
           % (KIT, " ".join("0x%x" % c for c in codes)))


def home():
    mouse([(-127, -127)] * 12)
    time.sleep(0.5)


def learn():
    home()
    a = shot()
    mouse([(40, 40)]); time.sleep(0.6)
    b = shot()
    box = a[:CH, :CW]
    mask = np.abs(a[:CH, :CW] - b[:CH, :CW]).sum(axis=2) > 30   # pointer pixels: changed when it left
    np.save(CUR, np.concatenate([box, mask[..., None].astype(np.int16)], axis=2))
    print("learnt %d pointer pixels" % mask.sum())


def where(img=None):
    t = np.load(CUR)
    box, mask = t[..., :3], t[..., 3].astype(bool)
    img = shot() if img is None else img
    h, w = img.shape[:2]
    # candidates: pixels equal to the pointer's first masked pixel colour (black outline)
    ys, xs = np.nonzero(mask)
    y0, x0 = ys[0], xs[0]
    col = box[y0, x0]
    cy, cx = np.nonzero((np.abs(img - col).sum(axis=2) < 24))
    best = None
    for y, x in zip(cy - y0, cx - x0):
        if y < 0 or x < 0 or y + CH > h or x + CW > w:
            continue
        d = np.abs(img[y:y + CH, x:x + CW] - box).sum(axis=2)[mask]
        s = (d < 40).mean()
        if s > 0.9 and (best is None or s > best[0]):
            best = (s, x, y)
            if s == 1.0:
                break
    return None if best is None else (int(best[1]), int(best[2]))


def goto(tx, ty, btn=0, tol=2):
    pos = where()
    if pos is None:
        home(); pos = where()
        if pos is None:
            raise SystemExit("pointer not found")
    gain = 1.0
    for _ in range(40):
        ex, ey = tx - pos[0], ty - pos[1]
        if abs(ex) <= tol and abs(ey) <= tol:
            return pos
        nx = int(round(ex / gain * 0.8)) or (1 if ex > 0 else -1 if ex < 0 else 0)
        ny = int(round(ey / gain * 0.8)) or (1 if ey > 0 else -1 if ey < 0 else 0)
        mv = []
        while nx or ny:
            sx, sy = max(-5, min(5, nx)), max(-5, min(5, ny))
            mv.append((sx, sy)); nx -= sx; ny -= sy
        mouse(mv, btn); time.sleep(0.3)
        new = where()
        if new is None:
            time.sleep(2); new = where()
            if new is None:
                raise SystemExit("pointer lost")
        cnt = sum(abs(m[0]) + abs(m[1]) for m in mv)
        moved = abs(new[0] - pos[0]) + abs(new[1] - pos[1])
        if cnt >= 4 and moved:
            gain = max(0.3, min(4.0, 0.5 * gain + 0.5 * moved / cnt))
        pos = new
    raise SystemExit("no convergence at %s" % (pos,))


def main():
    a = sys.argv[1:]
    global HOST
    if a[:1] == ["--host"]:
        HOST = a[1]; a = a[2:]
    c = a[0]
    if c == "shot":
        Image.fromarray(shot().astype(np.uint8)).save(a[1])
    elif c == "learn":
        learn()
    elif c == "where":
        p = where(); print("none" if p is None else "%d %d" % p)
    elif c == "goto":
        print(goto(int(a[1]), int(a[2])))
    elif c == "click":
        goto(int(a[1]), int(a[2]))
        for _ in range(int(a[3]) if len(a) > 3 else 1):
            mouse([], 1); mouse([], 0); time.sleep(0.15)
    elif c == "drag":
        goto(int(a[1]), int(a[2])); mouse([], 1)
        try:
            goto(int(a[3]), int(a[4]), btn=1)
        finally:
            mouse([], 0)
    elif c == "key":
        keys([int(x, 16) for x in a[1:]])
    elif c == "cmdkey":
        keys([int(a[1], 16)], cmd=True)
    elif c == "type":
        keys([KEYS[ch] for ch in " ".join(a[1:])])
    else:
        print(__doc__)


if __name__ == "__main__":
    main()
