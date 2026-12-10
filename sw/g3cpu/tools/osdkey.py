#!/usr/bin/env python3
"""osdkey.py -- press keys on the MiSTer OSD from a shell (tests; docs/osd_menu.md).

Creates a virtual USB keyboard with /dev/uinput (Main_MiSTer picks it up like a real one), waits for Main_MiSTer to
open it, presses the keys given, then removes it. Run on the board as root.

  python3 osdkey.py f12 down down enter        # open the core's OSD, second entry down, select
  python3 osdkey.py alt+f12 type:_comp enter    # core browser, jump to "_Computer" by typing, open it
  python3 osdkey.py sleep:2 esc                 # wait 2 s, close
Keys: f12 up down left right enter esc space backspace pgup pgdn home end, a-z 0-9 _ (type:<text>), mod+key with
mod = alt/ctrl/shift/win. Each press is 80 ms down, then GAP (default 0.35 s, env OSDKEY_GAP) before the next.
"""
import fcntl, os, struct, sys, time

EV_SYN, EV_KEY = 0, 1
UI_SET_EVBIT, UI_SET_KEYBIT, UI_DEV_CREATE, UI_DEV_DESTROY = 0x40045564, 0x40045565, 0x5501, 0x5502
KEYS = {'esc': 1, 'backspace': 14, 'tab': 15, 'enter': 28, 'ctrl': 29, 'shift': 42, 'alt': 56, 'space': 57,
        'f12': 88, 'home': 102, 'up': 103, 'pgup': 104, 'left': 105, 'right': 106, 'end': 107, 'down': 108,
        'pgdn': 109, 'win': 125, 'minus': 12, '_': 12}
for i, c in enumerate('1234567890'): KEYS[c] = 2 + i
for row, start in (('qwertyuiop', 16), ('asdfghjkl', 30), ('zxcvbnm', 44)):
    for i, c in enumerate(row): KEYS[c] = start + i
GAP = float(os.environ.get('OSDKEY_GAP', '0.35'))


def ev(fd, t, c, v):
    os.write(fd, struct.pack('llHHi', 0, 0, t, c, v))


def tap(fd, codes):
    for c in codes: ev(fd, EV_KEY, c, 1)
    ev(fd, EV_SYN, 0, 0); time.sleep(0.08)
    for c in reversed(codes): ev(fd, EV_KEY, c, 0)
    ev(fd, EV_SYN, 0, 0); time.sleep(GAP)


def main(args):
    fd = os.open('/dev/uinput', os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    for c in set(KEYS.values()): fcntl.ioctl(fd, UI_SET_KEYBIT, c)
    name = b'osdkey virtual keyboard'
    os.write(fd, struct.pack('80sHHHHi', name, 3, 0x1234, 0x5678, 1, 0) + b'\0' * (4 * 64 * 4))
    fcntl.ioctl(fd, UI_DEV_CREATE)
    time.sleep(float(os.environ.get('OSDKEY_SETTLE', '2.0')))   # Main_MiSTer opens new input devices via inotify
    try:
        for a in args:
            if a.startswith('sleep:'):
                time.sleep(float(a[6:]))
            elif a.startswith('type:'):
                for ch in a[5:].lower():
                    tap(fd, [KEYS['shift'], KEYS['_']] if ch == '_' else [KEYS[ch]])
            else:
                tap(fd, [KEYS[k] for k in a.lower().split('+')])
    finally:
        time.sleep(0.3)
        fcntl.ioctl(fd, UI_DEV_DESTROY)
        os.close(fd)


if __name__ == '__main__':
    if len(sys.argv) < 2: sys.exit(__doc__)
    main(sys.argv[1:])
