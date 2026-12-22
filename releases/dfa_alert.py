#!/usr/bin/env python3
"""dfa_alert.py -- is Mac OS 9.2.2's finished Disk First Aid alert on the MacG3 screen?

After an unclean stop (every run_main.sh run leaves the guest running and the next run stops it),
Mac OS 9.2.2 runs Disk First Aid at start-up behind the alert "Your computer did not shut down
properly ...". When the check is done the alert reads "Verification and repairs completed
successfully." above a default Done button and then waits ~100 s before it closes itself, with no
disk or other device activity (measured 2026-11-29 on MiSTer1, docs/boards.md). run_main.sh presses
Return when this script finds that alert.

  dfa_alert.py              exit 0: the finished alert is on screen, 1: not
  dfa_alert.py --hash [F]   print the two crop hashes (VRAM, or a VRAM dump file F) to learn new ones

Reads the Rage Pro frame buffer straight from VRAM (host PA 0x3C000000, /dev/mem, read only):
640x480 RGB555 little-endian, pitch 1280, the visible screen at +1792 (9.2.2's ATI driver, checked
pixel for pixel against a Main_MiSTer screenshot). Two crops must match exactly: the Done button and
the "completed" line. While the check is still running the button reads Stop and is not the default,
so a match means the check is over.
"""
import hashlib
import mmap
import os
import sys

VRAM_PA, BASE, PITCH = 0x3C000000, 1792, 1280
DONE_BUTTON = (466, 248, 534, 278)      # x0, y0, x1, y1 on the 640x480 screen
DONE_TEXT = (160, 228, 420, 242)
KNOWN = {
    ("de949cab9652", "8eac688dcb30"),   # Mac OS 9.2.2, MiSTer1, core 8b78b09d, 2026-11-29
}


def crop_md5(v, box):
    x0, y0, x1, y1 = box
    m = hashlib.md5()
    for y in range(y0, y1):
        a = BASE + y * PITCH
        m.update(v[a + 2 * x0:a + 2 * x1])
    return m.hexdigest()[:12]


def main():
    args = sys.argv[1:]
    learn = bool(args) and args[0] == "--hash"
    if learn and len(args) > 1:
        v = open(args[1], "rb").read()
    else:
        fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
        v = mmap.mmap(fd, 0x80000, mmap.MAP_SHARED, mmap.PROT_READ, offset=VRAM_PA)
    got = (crop_md5(v, DONE_BUTTON), crop_md5(v, DONE_TEXT))
    if learn:
        print(*got)
        return 0
    return 0 if got in KNOWN else 1


if __name__ == "__main__":
    sys.exit(main())
