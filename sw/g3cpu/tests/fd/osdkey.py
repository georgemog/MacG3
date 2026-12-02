#!/usr/bin/env python3
"""osdkey.py -- press keys on the MiSTer through a temporary uinput keyboard (drives the OSD remotely).

    python3 fd/osdkey.py F12 DOWN DOWN DOWN ENTER f ENTER
    python3 fd/osdkey.py F12 wait:2 DOWN ...

Each argument is a key name (F12, UP, DOWN, LEFT, RIGHT, ENTER, ESC, BACKSPACE, SPACE, HOME, END, PGUP, PGDN,
a-z, 0-9), "wait:<s>" to pause, or "meta+<key>" for a chord. Main_MiSTer picks up the new input device by hotplug;
the device is removed at exit. Keys reach the OSD while it is open, else the core (PS/2 keyboard).
No board effect beyond key presses; 32-bit ARM struct layouts (input_event = 16 bytes).
"""
import ctypes, fcntl, os, struct, sys, time

UI_SET_EVBIT, UI_SET_KEYBIT, UI_DEV_CREATE, UI_DEV_DESTROY = 0x40045564, 0x40045565, 0x5501, 0x5502
UI_SET_MSCBIT, UI_SET_PHYS = 0x40045568, 0x4004556C
EV_MSC, EV_REP, MSC_SCAN = 4, 0x14, 4
EV_SYN, EV_KEY = 0, 1
KEYS = {"ESC": 1, "BACKSPACE": 14, "TAB": 15, "ENTER": 28, "SPACE": 57, "F12": 88, "HOME": 102, "UP": 103,
        "PGUP": 104, "SYSRQ": 99, "LEFT": 105, "RIGHT": 106, "END": 107, "DOWN": 108, "PGDN": 109, "META": 125}
for i, c in enumerate("1234567890"):
    KEYS[c] = 2 + i
for row, base in (("qwertyuiop", 16), ("asdfghjkl", 30), ("zxcvbnm", 44)):
    for i, c in enumerate(row):
        KEYS[c] = base + i
GAP = float(os.environ.get("OSDKEY_GAP", "0.35"))   # seconds between keys (Main_MiSTer polls inputs)


def ev(fd, t, code, val):
    now = time.time()
    os.write(fd, struct.pack("IIHHi", int(now), int((now % 1) * 1e6), t, code, val))


def tap(fd, codes):
    for c in codes:
        ev(fd, EV_KEY, c, 1); ev(fd, EV_SYN, 0, 0); time.sleep(0.04)
    time.sleep(0.08)
    for c in reversed(codes):
        ev(fd, EV_KEY, c, 0); ev(fd, EV_SYN, 0, 0); time.sleep(0.04)


def main(args):
    seq = []
    for a in args:
        if a.startswith("wait:"):
            seq.append(("wait", float(a[5:])))
            continue
        parts = a.split("+")
        codes = [KEYS[p.upper()] if p.upper() in KEYS else KEYS[p.lower()] for p in parts]
        seq.append(("key", codes))
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    try:
        fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
        fcntl.ioctl(fd, UI_SET_EVBIT, EV_SYN)
        fcntl.ioctl(fd, UI_SET_EVBIT, EV_MSC)
        fcntl.ioctl(fd, UI_SET_EVBIT, EV_REP)
        fcntl.ioctl(fd, UI_SET_MSCBIT, MSC_SCAN)
        phys = ctypes.create_string_buffer(b"usb-macg3-osdkey/input0")
        ctypes.CDLL(None).ioctl(fd, ctypes.c_ulong(UI_SET_PHYS), phys)
        for c in sorted(set(KEYS.values())):
            fcntl.ioctl(fd, UI_SET_KEYBIT, c)
        name = b"macg3 osdkey".ljust(80, b"\0")
        dev = name + struct.pack("HHHH", 3, 0x1209, 0x0001, 1) + struct.pack("I", 0) + b"\0" * (4 * 64 * 4)
        os.write(fd, dev)
        fcntl.ioctl(fd, UI_DEV_CREATE)
        time.sleep(float(os.environ.get("OSDKEY_SETTLE", "2.5")))   # let Main_MiSTer open the new device
        for kind, v in seq:
            if kind == "wait":
                time.sleep(v)
            else:
                tap(fd, v); time.sleep(GAP)
        time.sleep(0.5)
    finally:
        try:
            fcntl.ioctl(fd, UI_DEV_DESTROY)
        finally:
            os.close(fd)
    print("osdkey:", " ".join(args))


if __name__ == "__main__":
    main(sys.argv[1:])
