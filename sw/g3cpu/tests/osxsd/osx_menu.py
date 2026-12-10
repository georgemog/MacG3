#!/usr/bin/env python3
"""
osx_menu.py -- drive the Mac OS X 10.1 Apple menu on a MiSTer MacG3 board from the Mac (Shut Down /
Restart tests). OS X keeps no classic low-memory pointer, so the pointer is pinned in the top-left
corner with large negative ADB moves and then moved in small steps (1-2 counts per packet: no
acceleration) to known screen positions. Screenshots go through Main_MiSTer (echo screenshot >
/dev/MiSTer_cmd) and are MOVED into the job dir (never deleted from the global folder wholesale).

  osx_menu.py [--host root@mister] [--job /media/fat/macg3/sd] CMD
    shot NAME              screenshot -> JOB/shots/NAME.png and ./NAME.png
    home                   pin the pointer to (0, 0)
    goto X Y               home, then step to about X Y (screen pixels; kit OS X disk runs at 640x480)
    --item-y Y apple NAME  Apple menu, press-drag to the item at screen y Y (640x480: Sleep 216, Restart 235,
                           Shut Down 254, Log Out 285), corrected on the highlight bar; released only when
                           that item is highlighted (exit 0), else released off the menu (exit 1)
    watch SECS NAME        screenshot every ~3 s for SECS or until there is no video, JOB/shots/NAME_NNN.png
"""
import argparse
import io
import os
import subprocess
import sys
import time

import numpy as np
from PIL import Image

KIT = "/media/fat/macg3/main"
SHOTS = "/media/fat/screenshots/MacG3"
# Apple menu (OS X 10.1, 640x480): title at x 26, menu bar y 11
APPLE_X, BAR_Y = 26, 11
PX2C = 1.52                                     # ADB counts per screen pixel (slow moves)


class Board:
    def __init__(self, host, job):
        self.host, self.job = host, job
        self.ctl = ["-o", "BatchMode=yes", "-o", "ControlMaster=auto",
                    "-o", "ControlPath=/tmp/osx_menu_%r@%h", "-o", "ControlPersist=120"]

    def sh(self, cmd, binary=False, timeout=60):
        r = subprocess.run(["ssh"] + self.ctl + [self.host, cmd], capture_output=True, timeout=timeout)
        if r.returncode:
            raise RuntimeError("ssh %s: %s" % (cmd[:80], r.stderr.decode(errors="replace")))
        return r.stdout if binary else r.stdout.decode()

    def mouse(self, moves, btn=0):
        cmds = ["cd %s" % KIT]
        for dx, dy in moves:
            cmds.append("./g3core adb mouse %d %d %d; sleep 0.05" % (dx, dy, btn))
        if not moves:
            cmds.append("./g3core adb mouse 0 0 %d" % btn)
        self.sh("; ".join(cmds))

    def shot(self, name):
        """PNG bytes or None (no video). The new file is moved to JOB/shots/NAME.png."""
        png = self.sh(
            "d=%s; o=%s/shots; mkdir -p $o; b=$(ls $d 2>/dev/null | wc -l); echo screenshot > /dev/MiSTer_cmd; "
            "i=0; while [ $i -lt 30 ]; do f=$(ls -t $d/*.png 2>/dev/null | head -1); "
            "if [ -n \"$f\" ] && [ \"$f\" -nt $o/.mark ]; then a=; k=0; while [ $k -lt 3 ]; do sleep 0.3; z=$(wc -c < \"$f\"); "
            "if [ \"$z\" = \"$a\" ] && [ \"$z\" -gt 0 ]; then k=$((k+1)); else k=0; fi; a=$z; done; mv \"$f\" $o/%s.png; cat $o/%s.png; exit 0; fi; "
            "sleep 0.1; i=$((i+1)); done; exit 1" % (SHOTS, self.job, name, name), binary=True)
        return png

    def mark(self):
        self.sh("mkdir -p %s/shots; touch %s/shots/.mark; sleep 1" % (self.job, self.job))


def home(b):
    b.mouse([(-127, -127)] * 12)


def step_to(b, x, y, btn=0):
    """from (0,0): small steps of 2 counts; OS X 10.1 moves the pointer ~0.66 px per slow count
    (measured on MiSTer1: 50 x (2,2) -> (66, 65))"""
    x, y = int(round(x * PX2C)), int(round(y * PX2C))
    moves = []
    while x > 0 or y > 0:
        dx, dy = min(2, x), min(2, y)
        moves.append((dx, dy))
        x -= dx
        y -= dy
    for i in range(0, len(moves), 40):
        b.mouse(moves[i:i + 40], btn=btn)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default="root@mister")
    ap.add_argument("--job", default="/media/fat/macg3/sd")
    ap.add_argument("--item-y", type=int, default=0, help="apple: item y (screen px) when known")
    ap.add_argument("cmd")
    ap.add_argument("args", nargs="*")
    o = ap.parse_args()
    b = Board(o.host, o.job)
    b.mark()
    if o.cmd == "shot":
        png = b.shot(o.args[0])
        open(o.args[0] + ".png", "wb").write(png)
        return 0
    if o.cmd == "home":
        home(b)
        return 0
    if o.cmd == "goto":
        home(b)
        step_to(b, int(o.args[0]), int(o.args[1]))
        return 0
    if o.cmd == "apple":
        # press on the Apple, drag down to the item with the button held, release
        home(b)
        step_to(b, APPLE_X, BAR_Y)
        b.mouse([], btn=1)
        time.sleep(1.0)
        y = o.item_y
        moves = [(0, 2)] * int((y - BAR_Y) * PX2C / 2) + [(2, 0)] * 10
        for i in range(0, len(moves), 40):
            b.mouse(moves[i:i + 40], btn=1)
        time.sleep(0.5)
        hit = False
        for k in range(5):
            png = b.shot("apple_%s_%d" % (o.args[0], k))
            open("apple_%s_%d.png" % (o.args[0], k), "wb").write(png)
            img = np.array(Image.open(io.BytesIO(png)).convert("RGB")).astype(int)
            col = img[24:295, 40:150]             # inside the open Apple menu only (desktop is blue too)
            blu = (col[:, :, 2] - col[:, :, 0] > 60).mean(axis=1) > 0.5   # highlight bar rows
            rows = np.where(blu)[0] + 24
            if len(rows) == 0:
                print("no highlighted item (menu closed?)")
                break
            band = (rows.min() + rows.max()) / 2.0
            print("try %d: highlight rows %d-%d, want %d" % (k, rows.min(), rows.max(), y))
            if rows.min() <= y <= rows.max():
                hit = True
                break
            n = int(round((y - band) * PX2C / 2))
            n = n if n else (1 if y > band else -1)
            b.mouse([(0, 2 if n > 0 else -2)] * abs(n), btn=1)
            time.sleep(0.5)
        if not hit:
            b.mouse([(2, 0)] * 150, btn=1)        # off the menu to the right: release picks nothing
        b.mouse([], btn=0)
        print("released on item" if hit else "released off the menu (nothing picked)")
        return 0 if hit else 1
    if o.cmd == "watch":
        secs, name = int(o.args[0]), o.args[1]
        t0, n, none = time.time(), 0, 0
        while time.time() - t0 < secs:
            try:
                png = b.shot("%s_%03d" % (name, n))
                img = np.array(Image.open(io.BytesIO(png)).convert("RGB"))
                print("%5.0f s %s_%03d mean %.1f" % (time.time() - t0, name, n, img.mean()), flush=True)
                none = 0
            except RuntimeError:
                none += 1
                print("%5.0f s no screenshot (no video)" % (time.time() - t0), flush=True)
                if none >= 1:   # no video = chipset held in reset after POWER_DOWN; stop at once: the lock
                    return 0    # is free now and another job's guest (and screenshots) may follow
            n += 1
            time.sleep(2)
        return 0
    sys.exit("unknown command %s" % o.cmd)


if __name__ == "__main__":
    sys.exit(main())
