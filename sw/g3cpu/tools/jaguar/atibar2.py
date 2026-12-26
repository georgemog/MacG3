#!/usr/bin/env python3
"""
atibar2.py -- add the ATI BAR2 patch (atibar2.of) to an OS X NVRAM template.

Mac OS X 10.2's ATIRagePro.kext (1.2.0) needs the Rage Pro's BAR2 (config 0x18,
4 KB register aperture) as IOKit device memory. IOPCIFamily 1.2 builds a PCI
nub's memory ranges from the device tree's "assigned-addresses" only, and the
Beige G3 ROM's ATI FCode publishes config space + BAR0 there (docs/jaguar.md).

atibar2.of redefines `bootr` (the word the OS X patch defines and the launcher
types: `0 bootr`) so that, right before booting, it
  - programs BAR2 = 0x83000000 through Grackle CF8/CFC (rl! is little-endian
    there), inside the guest PCI window 0x80000000-0x83FFFFFF;
  - replaces "assigned-addresses" of /pci/@12 (ATY,mach64_3DUPro) with
    BAR0 0x82000000 16 MB + BAR2 0x83000000 4 KB (encode-bytes: Apple OF's
    `property` keeps a pointer, a bare string literal gets overwritten).
It cannot run from nvramrc itself: nvramrc runs before the PCI FCode probe
(the ATI node does not exist yet, and the probe rewrites the BARs).

The patch is appended to nvramrc before its last `unselect-dev`. The OF block is
2 KB; with Apple's 1,729-character OS X patch there are 199 bytes left, and the
patch is exactly 199 (hence the terse Forth: `$D` find-device and `$p`
property are the OS X patch's own words, "pci/@12" uses the pci alias).

  atibar2.py nvram_osx.bin nvram_jag.bin
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import nvram_gen  # noqa: E402


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    img = bytearray(open(sys.argv[1], "rb").read())
    v = nvram_gen.parse(img)
    if v is None or v["(checksum)"] != "ok":
        sys.exit("%s: no valid OF block" % sys.argv[1])
    rc = v["nvramrc"]
    add = open(os.path.join(HERE, "atibar2.of")).read()
    if add.strip() in rc:
        sys.exit("%s: already patched" % sys.argv[1])
    i = rc.rstrip().rfind("unselect-dev")
    if i < 0:
        sys.exit("%s: nvramrc is not the OS X patch (no unselect-dev)" % sys.argv[1])
    vals = {k: v[k] for k in nvram_gen.DEFAULTS}
    vals["nvramrc"] = rc[:i] + add + rc[i:]
    nvram_gen.build(img, vals)
    open(sys.argv[2], "wb").write(img)
    print("wrote %s (nvramrc %d characters)" % (sys.argv[2], len(vals["nvramrc"])))


if __name__ == "__main__":
    main()
