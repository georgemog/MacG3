#!/usr/bin/env python3
"""
macg3_mouse.py -- drive the Mac OS desktop of a MiSTer MacG3 board from the Mac:
relative ADB mouse moves through the seam (g3core adb mouse), closed loop on the pointer
position the guest itself keeps (low-memory global Mouse, 0x830, read with the kit's
memdump through /dev/mem), so neither the Mac OS mouse acceleration nor the pointer's
shape matters. Main_MiSTer HDMI screenshots are kept for checks and as the fallback
locator (learnt pointer bitmap).

Pointer "lost" (2026-11-25, powertest Shut Down on 9.2.2): the old locator only knew the
arrow bitmap; right after the Finder appears (start-up items) the pointer is the busy
(watch / spinning) cursor, so goto gave up with sys.exit while the button was held for
the menu drag, which left the Special menu open. Now: position from low memory, menu
state from TheMenu (0xA26), the item highlight checked before the release, the button
always released (and an open menu closed with Escape) on any exit.

  macg3_mouse.py [--host root@mister] [--g3core ./g3core] [--kit DIR] [--os 922|86] CMD ...
    shot OUT.png            screenshot (640x480 PNG of the scaler output)
    calibrate               learn the pointer bitmap (pointer over plain desktop needed)
                            -> macg3_cursor.json next to this script
    where                   print the pointer hotspot (x y) or "none" (low memory)
    where-shot              the same from a screenshot (pointer bitmap match)
    goto X Y                move the pointer hotspot to X Y (+-2 px)
    click X Y               goto, button down, up
    menu TITLE_X ITEM_Y     press on a menu title (menu bar y 9), drag to (TITLE_X + 20,
                            ITEM_Y) with the button held, release
    special restart|shutdown|sleep
                            Finder Special menu item (640x480; coordinates per OS below;
                            --os default: the OS in the board's /tmp/macg3_guest, else 922)
    lowmem                  print the pointer, TheMenu, MBState and CurApName from low memory
    blank                   exit 0 if the screen is (nearly) all black
    finder [SEC]            wait (default 1200 s) until the Finder menu bar is up and the
                            pointer can be found
    powertest               needs run_main.sh (or run922_power.sh) running: Special > Restart,
                            wait for the reboot (progress.txt "boot N") and the Finder,
                            Special > Shut Down, check progress.txt "Shut Down" and a blank
                            screen. On 8.6 it leaves nvram_86.bin in the kit (saved at
                            Restart / Shut Down): move it away, later 8.6 boots get slow.
                            Screenshots in ./powertest_*.png
Needs: ssh key access to the board (hostname, never an IP), PIL + numpy on the Mac,
the MacG3 core loaded with the guest running (seam >= 3.3 for ADB input).
"""
import argparse
import io
import json
import os
import subprocess
import sys
import time

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
CURSOR_FILE = os.path.join(HERE, "macg3_cursor.json")
KIT = "/media/fat/macg3/main"
SHOTS = "/media/fat/screenshots/MacG3"

# Finder at 640x480: "Special" title x, item y of the open menu (docs/boards.md 5a).
# 9.2.2 has a Window menu before Special (and Burn CD... in it); 8.6 has neither.
SPECIAL = {
    "922": (245, {"sleep": 103, "restart": 119, "shutdown": 135}),
    "86": (182, {"sleep": 87, "restart": 103, "shutdown": 119}),
}
GUEST_RAM = 0x28000000                          # guest PA 0 on the board (g3mem)
ESC = 0x35


class Board:
    def __init__(self, host, g3core):
        self.host = host
        self.g3core = g3core
        self.ctl = ["-o", "BatchMode=yes", "-o", "ControlMaster=auto",
                    "-o", "ControlPath=/tmp/macg3_mouse_%r@%h", "-o", "ControlPersist=120"]

    def sh(self, cmd, binary=False):
        r = subprocess.run(["ssh"] + self.ctl + [self.host, cmd], capture_output=True, timeout=60)
        if r.returncode:
            raise RuntimeError("ssh %s: %s" % (cmd, r.stderr.decode(errors="replace")))
        return r.stdout if binary else r.stdout.decode()

    def mouse(self, moves, btn=0):
        """moves: list of (dx, dy) counts, each within -127..127"""
        cmds = ["cd %s" % KIT]
        for dx, dy in moves:
            cmds.append("%s adb mouse %d %d %d" % (self.g3core, dx, dy, btn))
        if not moves:
            cmds.append("%s adb mouse 0 0 %d" % (self.g3core, btn))
        self.sh("; ".join(cmds))

    def lowmem(self):
        """guest low memory (first 4 KB, big-endian) -> dict, or None if unreadable"""
        try:
            m = self.sh("cd %s; ./memdump %x 1000 /dev/stdout" % (KIT, GUEST_RAM), binary=True)
        except RuntimeError:
            return None
        if len(m) != 4096:
            return None

        def s16(a):
            return int.from_bytes(m[a:a + 2], "big", signed=True)
        n = m[0x910] if m[0x910] < 32 else 0
        return {"x": s16(0x832), "y": s16(0x830), "menu": s16(0xA26), "mbstate": m[0x172],
                "mbar": s16(0xBAA), "app": m[0x911:0x911 + n].decode("latin-1")}

    def key(self, code):
        self.sh("cd %s; %s adb tap 0x%x" % (KIT, self.g3core, code))

    def release(self):
        """button up; an open (sticky) menu closed with Escape"""
        try:
            self.mouse([], btn=0)
            time.sleep(0.3)
            lm = self.lowmem()
            if lm and lm["menu"]:
                self.key(ESC)
                time.sleep(0.5)
        except Exception as e:                  # cleanup only: report, never mask the real error
            print("  release: %s" % e)

    def shot(self, allow_none=False):
        """None (allow_none) when Main_MiSTer writes no screenshot: no video input, e.g.
        the chipset (Rage Pro) held in reset after a guest Shut Down"""
        try:
            return self._shot()
        except RuntimeError:
            if allow_none:
                return None
            raise

    def _shot(self):
        # one round trip: clear, ask Main_MiSTer, wait for the file, send it
        png = self.sh("d=%s; mkdir -p $d; rm -f $d/*.png; echo screenshot > /dev/MiSTer_cmd; "
                      "i=0; while [ $i -lt 50 ]; do f=$(ls $d/*.png 2>/dev/null | head -1); "
                      "if [ -n \"$f\" ]; then a=; while :; do sleep 0.2; z=$(wc -c < \"$f\"); [ \"$z\" = \"$a\" ] && [ \"$z\" -gt 0 ] && break; a=$z; done; "
                      "cat \"$f\"; exit 0; fi; sleep 0.1; i=$((i+1)); done; exit 1"
                      % SHOTS, binary=True)
        return np.array(Image.open(io.BytesIO(png)).convert("RGB"))


def classify(img):
    """0 = other, 1 = black, 2 = white"""
    k = np.zeros(img.shape[:2], np.uint8)
    s = img.astype(np.int32).sum(axis=2)
    k[s == 0] = 1
    k[s == 765] = 2
    return k


def load_cursor():
    with open(CURSOR_FILE) as f:
        c = json.load(f)
    return [tuple(p) for p in c["pixels"]]      # (dy, dx, cls) relative to the hotspot


def find(img, tmpl, min_score=0.92):
    """hotspot (x, y) of the best template match, or None"""
    k = classify(img)
    h, w = k.shape
    dys = [p[0] for p in tmpl]
    dxs = [p[1] for p in tmpl]
    y0, y1 = -min(dys), h - max(dys)
    x0, x1 = -min(dxs), w - max(dxs)
    # partial matches at the screen edges are not searched (goto keeps targets inside)
    acc = np.zeros((y1 - y0, x1 - x0), np.int32)
    for dy, dx, c in tmpl:
        acc += (k[y0 + dy:y1 + dy, x0 + dx:x1 + dx] == c)
    i = int(acc.argmax())
    score = acc.flat[i] / len(tmpl)
    if score < min_score:
        return None
    y, x = divmod(i, acc.shape[1])
    return x + x0, y + y0


def calibrate(b):
    """pointer over plain desktop: shot, move down 40 counts, shot; the pixels that changed in
    the top blob are the pointer in the first shot"""
    a = b.shot()
    b.mouse([(0, 20), (0, 20)])
    time.sleep(0.5)
    c = b.shot()
    diff = np.any(a != c, axis=2)
    ys, xs = np.nonzero(diff)
    if len(ys) == 0:
        sys.exit("calibrate: nothing changed (pointer not moving?)")
    top = ys.min()
    sel = ys < top + 24
    ys, xs = ys[sel], xs[sel]
    ka = classify(a)
    pix = [(int(y), int(x), int(ka[y, x])) for y, x in zip(ys, xs) if ka[y, x]]
    blacks = sorted((y, x) for y, x, cl in pix if cl == 1)
    hy, hx = blacks[0]                          # tip = topmost, then leftmost black pixel
    tmpl = [(y - hy, x - hx, cl) for y, x, cl in pix]
    with open(CURSOR_FILE, "w") as f:
        json.dump({"pixels": tmpl}, f)
    print("calibrate: %d pixels, hotspot at %d %d in the first shot" % (len(tmpl), hx, hy))
    for dy in range(min(p[0] for p in tmpl), max(p[0] for p in tmpl) + 1):
        row = {p[1]: p[2] for p in tmpl if p[0] == dy}
        print("".join(" #."[row.get(dx, 0)] for dx in range(min(p[1] for p in tmpl), max(p[1] for p in tmpl) + 1)))


class Lost(Exception):
    pass


def where(b, tmpl, shot=False):
    """pointer hotspot (x, y): the guest's own Mouse global; the screenshot bitmap match only
    if low memory is unreadable or (shot=True) asked for"""
    if not shot:
        lm = b.lowmem()
        if lm and 0 <= lm["x"] < 640 and 0 <= lm["y"] < 480:
            return lm["x"], lm["y"]
    return find(b.shot(), tmpl)


def goto(b, tmpl, tx, ty, tol=2, max_iter=40, btn=0):
    gain = 1.0                                  # pixels per count, learnt as we go
    pos = None
    for _ in range(10):                         # bitmap fallback: busy cursor, wait for the arrow
        pos = where(b, tmpl)
        if pos is not None:
            break
        time.sleep(3)
    if pos is None:
        raise Lost("goto: pointer not found")
    stuck = 0
    for _ in range(max_iter):
        ex, ey = tx - pos[0], ty - pos[1]
        if abs(ex) <= tol and abs(ey) <= tol:
            return pos
        # small steps keep the acceleration low and the result predictable
        nx = int(round(ex / gain * 0.8)) or (1 if ex > tol else -1 if ex < -tol else 0)
        ny = int(round(ey / gain * 0.8)) or (1 if ey > tol else -1 if ey < -tol else 0)
        moves = []
        while nx or ny:
            sx = max(-6, min(6, nx))
            sy = max(-6, min(6, ny))
            moves.append((sx, sy))
            nx -= sx
            ny -= sy
        b.mouse(moves, btn)
        time.sleep(0.2)
        new = None
        for _ in range(10):
            new = where(b, tmpl)
            if new is not None:
                break
            time.sleep(3)
        if new is None:
            raise Lost("goto: pointer lost")
        cx = sum(m[0] for m in moves)
        cy = sum(m[1] for m in moves)
        moved = abs(new[0] - pos[0]) + abs(new[1] - pos[1])
        # pinned at an edge or the guest busy (Mouse not updated yet): wait, do not pile up counts
        stuck = stuck + 1 if not moved else 0
        if stuck >= 3:
            time.sleep(2)
        cnt = abs(cx) + abs(cy)
        if cnt >= 4 and moved:
            gain = max(0.3, min(4.0, 0.5 * gain + 0.5 * moved / cnt))
        pos = new
    raise Lost("goto: no convergence (at %s, want %d %d)" % (pos, tx, ty))


def blue(img, y0, y1, x0, x1):
    t = img[y0:y1, x0:x1].astype(np.int32).mean(axis=(0, 1))
    return t[2] - t[0] > 40


def menu_open(b, title_x, img=None):
    """a menu is being tracked: TheMenu != 0 in low memory (screenshot: title drawn blue)"""
    lm = b.lowmem()
    if lm is not None:
        return lm["menu"] != 0
    return blue(img if img is not None else b.shot(), 3, 16, title_x - 20, title_x + 20)


def menu_pick(b, tmpl, title_x, item_y, save=None, tries=18):
    """press on the title, drag to the item with the button held, check the item is drawn
    highlighted, release, check the menu closed. Finder busy right after start-up: the
    press is ignored or handled late (a late one opens the menu sticky after the release);
    either way the menu is closed (Escape) and the pick retried, up to tries x ~10 s."""
    try:
        for k in range(tries):
            if menu_open(b, title_x):
                b.release()
            goto(b, tmpl, title_x, 9)
            b.mouse([], btn=1)
            time.sleep(0.6)
            if not menu_open(b, title_x):
                b.release()
                print("  menu did not open (Finder busy?), retry")
                time.sleep(10)
                continue
            goto(b, tmpl, title_x + 20, item_y, btn=1)
            time.sleep(0.4)
            img = b.shot()
            if save:
                save(img)
            if not blue(img, item_y - 3, item_y + 4, title_x, title_x + 60) or not menu_open(b, title_x, img):
                b.release()
                print("  item not highlighted (menu closed or pointer off the item), retry")
                time.sleep(5)
                continue
            b.mouse([], btn=0)
            time.sleep(1.0)
            if menu_open(b, title_x):           # release not taken: close it, try again
                b.release()
                print("  menu still open after the release, retry")
                time.sleep(5)
                continue
            return True
        return False
    except BaseException:
        b.release()                             # never leave the button down or a menu open
        raise


def menubar_up(img):
    """Finder-like screen: light grey menu bar rows with black text, not a blank screen"""
    bar = img[2:18].astype(np.int32).sum(axis=2)
    return (bar > 600).mean() > 0.6 and (bar == 0).mean() > 0.01 and img[40:].mean() > 30


def wait_finder(b, tmpl, secs):
    t0 = time.time()
    # CurApName is swapped on every context switch (the current process, not the front one): with
    # background start-up apps busy a single read often names one of them, so the Finder is asked
    # for once (a few reads), and the settle check after 20 s only wants the menu bar
    def up(finder):
        img = b.shot(allow_none=True)        # no picture while the core reloads / chipset in reset
        if img is None or not menubar_up(img):
            return None
        for _ in range(4 if finder else 1):
            lm = b.lowmem()
            if lm is None:
                return img if find(img, tmpl) is not None else None
            if lm["mbar"] == 20 and (lm["app"] == "Finder" or not finder):
                return img
            time.sleep(0.5)
        return None
    while time.time() - t0 < secs:
        if up(True) is not None:
            # the menu bar appears before the desktop settles: give it a little longer
            time.sleep(20)
            img = up(False)
            if img is not None:
                return img
        time.sleep(15)
    return None


def progress(b):
    return b.sh("cat %s/progress.txt" % KIT)


def pram_dump(b):
    """260-byte Cuda PRAM + RTC image (seam >= 3.6), or None"""
    try:
        # file in the kit dir, not board /tmp (a 246 MB RAM tmpfs)
        return b.sh("cd %s; %s pram save pram_dump.tmp >/dev/null && cat pram_dump.tmp && rm -f pram_dump.tmp"
                    % (KIT, b.g3core), binary=True)
    except RuntimeError:
        return None


def rtc_of(img):
    return int.from_bytes(img[256:260], "big") if img and len(img) == 260 else None


def powertest(b, tmpl, os_):
    title_x, items = SPECIAL[os_]
    def save(name, img):
        Image.fromarray(img).save("powertest_%s.png" % name)
        print("  screenshot powertest_%s.png" % name)
    p0 = progress(b)
    boots = p0.count(": bye sent")
    if "powerwatch exit" in p0 or "Shut Down" in p0:
        sys.exit("powertest: run_main.sh is not watching any more")
    img = b.shot()
    if not menubar_up(img):
        sys.exit("powertest: not at the Finder")
    save("0_finder", img)
    pram_ok = True
    pa = pram_dump(b)
    tpa = time.time()
    if pa:
        print("PRAM before Restart: %d non-zero bytes, RTC %08x" % (sum(1 for x in pa[:256] if x), rtc_of(pa)))
    print("Special > Restart")
    if not menu_pick(b, tmpl, title_x, items["restart"], lambda i: save("1_restart_item", i)):
        sys.exit("powertest: Special menu would not open")
    t0 = time.time()
    while "boot %d: bye sent" % (boots + 1) not in progress(b):
        if time.time() - t0 > 180:
            sys.exit("powertest: no reboot within 180 s (progress.txt:\n%s)" % progress(b)[-400:])
        time.sleep(5)
    print("rebooted after %.0f s (Cuda RESTART_SYSTEM seen by powerwatch)" % (time.time() - t0))
    pb = pram_dump(b)
    if pa and pb:
        diff = sum(1 for x, y in zip(pa[:256], pb[:256]) if x != y)
        dt = rtc_of(pb) - rtc_of(pa)
        # (Mac OS on the Beige G3 keeps its xPRAM in the Heathrow NVRAM, not in Cuda PRAM)
        print("Cuda PRAM after the reboot: %d bytes differ; RTC +%d s (wall ~%.0f s since the dump)"
              % (diff, dt, time.time() - tpa))
        pram_ok = diff == 0 and 0 <= dt < time.time() - tpa + 30
        print("Cuda PRAM + RTC kept over Restart: %s" % ("yes" if pram_ok else "NO"))
    pr = progress(b)
    nv_ok = "NVRAM saved" in pr and "boot %d: OF ok" % (boots + 1) in pr and \
        pr.split("boot %d: OF ok" % (boots + 1))[1].split("\n")[0].find("(NVRAM nvram.bin") >= 0 or \
        pr.split("boot %d: OF ok" % (boots + 1))[1].split("\n")[0].find("(NVRAM nvram_%s.bin" % os_) >= 0
    print("guest NVRAM (xPRAM) saved and rebooted from it: %s" % ("yes" if nv_ok else "NO"))
    pram_ok = pram_ok and nv_ok
    save("2_rebooting", b.shot())
    img = wait_finder(b, tmpl, 1500)
    if img is None:
        sys.exit("powertest: Finder not back within 1500 s")
    print("Finder back %.0f s after Restart" % (time.time() - t0))
    save("3_finder_again", img)
    time.sleep(30)                              # let start-up items finish
    print("Special > Shut Down")
    if not menu_pick(b, tmpl, title_x, items["shutdown"], lambda i: save("4_shutdown_item", i)):
        sys.exit("powertest: Special menu would not open")
    t1 = time.time()
    while "guest Shut Down" not in progress(b):
        if time.time() - t1 > 180:
            save("5_no_shutdown", b.shot())
            sys.exit("powertest: no power-down within 180 s")
        time.sleep(5)
    print("power-down after %.0f s (Cuda POWER_DOWN seen by powerwatch)" % (time.time() - t1))
    # core #1 state now: run_main.sh ends on POWER_DOWN and frees board.lock, and a queued job
    # may load a core and boot its own guest within seconds
    st = b.sh("cd %s; %s status | head -1" % (KIT, b.g3core)).strip()
    print("core #1:", st)
    time.sleep(3)
    img = b.shot(allow_none=True)
    if img is None:
        print("screen: no screenshot possible (no video input: chipset held in reset) = blank")
        blank = True
    else:
        save("5_after_shutdown", img)
        blank = img.mean() < 8
        print("screen mean %.1f (%s)" % (img.mean(), "blank" if blank else "NOT blank"))
    if "guest Shut Down" not in progress(b):
        print("(board.lock handed to the next job meanwhile: its progress.txt, not ours)")
    return 0 if blank and "RUNNING" not in st and pram_ok else 1


def click(b):
    b.mouse([], btn=1)
    time.sleep(0.15)
    b.mouse([], btn=0)


def main():
    global KIT
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default="root@mister")
    ap.add_argument("--g3core", default="./g3core")
    ap.add_argument("--os", choices=sorted(SPECIAL), help="guest OS (Finder menu layout); default from the board")
    ap.add_argument("--kit", default=KIT, help="board kit dir (g3core and progress.txt), default %s" % KIT)
    ap.add_argument("cmd")
    ap.add_argument("args", nargs="*")
    o = ap.parse_args()
    KIT = o.kit
    b = Board(o.host, o.g3core)
    if o.cmd == "shot":
        Image.fromarray(b.shot()).save(o.args[0])
        return 0
    if o.cmd == "calibrate":
        calibrate(b)
        return 0
    if o.cmd == "blank":
        img = b.shot(allow_none=True)
        return 0 if img is None or img.mean() < 8 else 1
    if o.cmd == "lowmem":
        print(b.lowmem())
        return 0
    os_ = o.os
    if os_ is None:
        try:
            os_ = b.sh("cat /tmp/macg3_guest 2>/dev/null").split()[0]
        except (RuntimeError, IndexError):
            os_ = "922"
        if os_ not in SPECIAL:
            os_ = "922"
    tmpl = load_cursor()
    if o.cmd == "finder":
        return 0 if wait_finder(b, tmpl, int(o.args[0]) if o.args else 1200) is not None else 1
    if o.cmd == "powertest":
        return powertest(b, tmpl, os_)
    if o.cmd == "where":
        p = where(b, tmpl)
        print("%d %d" % p if p else "none")
        return 0 if p else 1
    if o.cmd == "goto":
        print("%d %d" % goto(b, tmpl, int(o.args[0]), int(o.args[1])))
        return 0
    if o.cmd == "click":
        goto(b, tmpl, int(o.args[0]), int(o.args[1]))
        click(b)
        return 0
    if o.cmd == "where-shot":
        p = where(b, tmpl, shot=True)
        print("%d %d" % p if p else "none")
        return 0 if p else 1
    if o.cmd in ("menu", "special"):
        if o.cmd == "menu":
            tx, iy = int(o.args[0]), int(o.args[1])
        else:
            tx, iy = SPECIAL[os_][0], SPECIAL[os_][1][o.args[0]]
        # classic menu tracking: press on the title, drag to the item with the button
        # held, release (a sticky click-open menu closed again during the slow goto)
        return 0 if menu_pick(b, tmpl, tx, iy) else 1
    sys.exit("unknown command %s" % o.cmd)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Lost as e:
        sys.exit(str(e))
