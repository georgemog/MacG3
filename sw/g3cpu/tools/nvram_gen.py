#!/usr/bin/env python3
"""
nvram_gen.py -- build or edit the Open Firmware block of a Beige G3 NVRAM image.

The Beige G3 (Gossamer, Old World) has an 8 KB NVRAM on Heathrow, mapped one
byte per 16 bus bytes at Heathrow +0x60000 (rtl/nvram.v, index = addr[16:4]).
Its layout (Old World, OF 2.x):

  0x0000-0x12FF  Mac OS / name registry areas (zero = unused)
  0x1300-0x13FF  XPRAM copy (Mac OS)
  0x1800-0x1FFF  Open Firmware configuration block (this tool)

OF block (offsets relative to 0x1800, all big-endian):
  +0x00 u16  signature 0x1275
  +0x02 u8   version 5
  +0x03 u8   pages (8 x 256 bytes)
  +0x04 u16  checksum: the 16-bit one's-complement sum of all words of the
             block, including this field, is 0xFFFF
  +0x06 u16  here: NVRAM offset of the first free byte after the fixed part
  +0x08 u16  top:  NVRAM offset of the lowest string (heap grows down
             from 0x2000)
  +0x0C u32  flags, bit 31 down: little-endian? real-mode? auto-boot?
             diag-switch? fcode-debug? oem-banner? oem-logo? use-nvramrc?
  +0x10 u32 x 9  integers: real-base real-size virt-base virt-size load-base
             pci-probe-list screen-#columns screen-#rows selftest-#megs
  +0x34 (u16 offset, u16 length) x 10  strings: boot-device boot-file
             diag-device diag-file input-device output-device oem-banner
             oem-logo nvramrc boot-command (offset = absolute NVRAM offset)

Usage:
  # Fresh image, defaults + overrides (console on the ESCC):
  nvram_gen.py -o nvram_ab_false.bin --var 'auto-boot?=false' \
      --var input-device=ttya --var output-device=ttya
  # Edit an existing image (e.g. one the ROM wrote back), keep the rest:
  nvram_gen.py -i saved.bin -o out.bin --var 'auto-boot?=false'
  # Print the variables of an image:
  nvram_gen.py --list image.bin
"""

import argparse
import struct
import sys

NVRAM_SIZE = 8192
OF_BASE = 0x1800
OF_SIZE = 0x800

FLAGS = ["little-endian?", "real-mode?", "auto-boot?", "diag-switch?",
         "fcode-debug?", "oem-banner?", "oem-logo?", "use-nvramrc?"]
INTS = ["real-base", "real-size", "virt-base", "virt-size", "load-base",
        "pci-probe-list", "screen-#columns", "screen-#rows", "selftest-#megs"]
STRS = ["boot-device", "boot-file", "diag-device", "diag-file", "input-device",
        "output-device", "oem-banner", "oem-logo", "nvramrc", "boot-command"]
INT_OFF = 0x10
STR_OFF = INT_OFF + 4 * len(INTS)          # 0x34
FIXED_END = STR_OFF + 4 * len(STRS)        # 0x5C

# Defaults as printed by the Beige ROM's OF 2.0f1 (printenv DEFAULT column)
DEFAULTS = {
    "little-endian?": "false", "real-mode?": "false", "auto-boot?": "true",
    "diag-switch?": "false", "fcode-debug?": "false", "oem-banner?": "false",
    "oem-logo?": "false", "use-nvramrc?": "false",
    "real-base": "-1", "real-size": "0x100000", "virt-base": "-1", "virt-size": "0x100000",
    "load-base": "0x4000", "pci-probe-list": "-1", "screen-#columns": "100",
    "screen-#rows": "40", "selftest-#megs": "0",
    "boot-device": "/AAPL,ROM", "boot-file": "", "diag-device": "fd:diags",
    "diag-file": "", "input-device": "kbd", "output-device": "screen",
    "oem-banner": "", "oem-logo": "", "nvramrc": "", "boot-command": "boot",
}


def checksum(block):
    acc = 0
    for i in range(0, len(block), 2):
        acc += (block[i] << 8) | block[i + 1]
    while acc >> 16:
        acc = (acc & 0xFFFF) + (acc >> 16)
    return acc


def parse(image):
    """Return {name: value} from an image's OF block, or None if invalid."""
    b = image[OF_BASE:OF_BASE + OF_SIZE]
    sig, ver, pages = struct.unpack_from(">HBB", b, 0)
    if sig != 0x1275 or ver != 5 or pages != OF_SIZE // 256:
        return None
    ok = checksum(b) == 0xFFFF
    flags = struct.unpack_from(">I", b, 0x0C)[0]
    v = {}
    for i, n in enumerate(FLAGS):
        v[n] = "true" if flags & (0x80000000 >> i) else "false"
    for i, n in enumerate(INTS):
        x = struct.unpack_from(">I", b, INT_OFF + 4 * i)[0]
        v[n] = "-1" if x == 0xFFFFFFFF else hex(x)
    for i, n in enumerate(STRS):
        off, ln = struct.unpack_from(">HH", b, STR_OFF + 4 * i)
        s = image[off:off + ln] if ln and OF_BASE <= off < NVRAM_SIZE else b""
        v[n] = s.decode("latin-1").replace("\r", "\n")
    v["(checksum)"] = "ok" if ok else "BAD"
    return v


def build(image, values):
    """Rewrite the OF block of image (bytearray) from values (all names)."""
    blk = bytearray(OF_SIZE)
    flags = 0
    for i, n in enumerate(FLAGS):
        if values[n] == "true":
            flags |= 0x80000000 >> i
    struct.pack_into(">HBBHHHHI", blk, 0, 0x1275, 5, OF_SIZE // 256, 0, 0, 0, 0, flags)   # flags at +0x0C
    for i, n in enumerate(INTS):
        x = int(values[n], 0) & 0xFFFFFFFF
        struct.pack_into(">I", blk, INT_OFF + 4 * i, x)
    top = OF_BASE + OF_SIZE
    for i, n in enumerate(STRS):
        s = values[n].replace("\n", "\r").encode("latin-1")
        if s:
            top -= len(s)
            if top < OF_BASE + FIXED_END:
                sys.exit("strings do not fit in the OF block")
            blk[top - OF_BASE:top - OF_BASE + len(s)] = s
            struct.pack_into(">HH", blk, STR_OFF + 4 * i, top, len(s))
        else:
            struct.pack_into(">HH", blk, STR_OFF + 4 * i, top, 0)
    struct.pack_into(">HH", blk, 6, OF_BASE + FIXED_END, top)
    struct.pack_into(">H", blk, 4, (~checksum(blk)) & 0xFFFF)
    assert checksum(blk) == 0xFFFF
    image[OF_BASE:OF_BASE + OF_SIZE] = blk
    return image


def main():
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--var", metavar="NAME=VALUE", action="append", default=[])
    p.add_argument("-i", "--input", metavar="FILE", help="start from this image")
    p.add_argument("-o", "--output", metavar="FILE")
    p.add_argument("--list", metavar="FILE", help="print the OF variables of an image")
    a = p.parse_args()

    if a.list:
        v = parse(open(a.list, "rb").read())
        if v is None:
            print("no valid Old World OF block at 0x1800")
            return 1
        for n in FLAGS + INTS + STRS + ["(checksum)"]:
            print("%-16s %s" % (n, v[n]))
        return 0

    if not a.output:
        p.error("-o FILE required")
    image = bytearray(open(a.input, "rb").read()) if a.input else bytearray(NVRAM_SIZE)
    if len(image) != NVRAM_SIZE:
        sys.exit("image must be %d bytes" % NVRAM_SIZE)
    values = dict(DEFAULTS)
    if a.input:
        old = parse(image)
        if old:
            values.update({k: old[k] for k in DEFAULTS})
    for kv in a.var:
        k, _, val = kv.partition("=")
        if k not in DEFAULTS:
            sys.exit("unknown variable %s (have: %s)" % (k, ", ".join(DEFAULTS)))
        values[k] = val
    build(image, values)
    open(a.output, "wb").write(image)
    print("wrote %s" % a.output)
    return 0


if __name__ == "__main__":
    sys.exit(main())
