#!/usr/bin/env python3
"""g3ossniff.py <image> -- which Mac OS a MacG3 hard disk image starts (macg3_launch.sh, UT-3; docs/osd_menu.md).

Prints one word and exits 0:
  osx   an HFS+ volume whose blessed folder (volume header finderInfo[0]) is CoreServices: Mac OS X (BootX)
  89    an HFS / HFS+ volume with another blessed folder (a Mac OS 8/9 System Folder), none with Mac OS X
  none  HFS volumes, none blessed (no system)
  ?     not readable as an Apple partition map / HFS disk (the launcher then boots as before)
--ata <image>: prints yes / no: does the Apple partition map have an Apple_Driver_ATA partition (the ATA driver
  the Mac ROM loads to start a Mac OS 8/9 disk on IDE; a disk set up for SCSI only has Apple_Driver43 and shows the
  flashing "?" disk there).
-v: one line per volume on stderr. Reads a few KB (partition map, volume headers, a catalog B-tree path), read only.
Standard library only (the board has python3, no extras).
"""
import struct
import sys

VERBOSE = False


def note(msg):
    if VERBOSE:
        sys.stderr.write(msg + "\n")


class Vol:
    """An HFS+ volume at byte offset base of file f (the 'H+'/'HX' header at base + 1024)."""

    def __init__(self, f, base):
        self.f, self.base = f, base
        h = self.rd(base + 1024, 512)
        self.bs = struct.unpack(">I", h[0x28:0x2C])[0]
        self.finfo = struct.unpack(">8I", h[0x50:0x70])
        cat = h[0x110:0x160]   # catalogFile HFSPlusForkData: logicalSize, clumpSize, totalBlocks, 8 extents
        self.ext = [struct.unpack(">II", cat[16 + 8 * i:24 + 8 * i]) for i in range(8)]

    def rd(self, off, n):
        self.f.seek(off)
        d = self.f.read(n)
        if len(d) != n:
            raise ValueError("short read at %d" % off)
        return d

    def cat_read(self, off, n):   # bytes at offset off of the catalog file (first 8 extents only)
        for start, count in self.ext:
            size = count * self.bs
            if off < size:
                return self.rd(self.base + start * self.bs + off, n)
            off -= size
        raise ValueError("catalog offset beyond the first 8 extents")

    def folder_name(self, cnid):
        """Name of folder cnid from its thread record (key: parentID = cnid, empty name)."""
        hdr = self.cat_read(0, 512)
        root = struct.unpack(">I", hdr[14 + 2:14 + 6])[0]
        nsz = struct.unpack(">H", hdr[14 + 18:14 + 20])[0]
        node = root
        for _ in range(16):   # tree depth bound
            d = self.cat_read(node * nsz, nsz)
            kind = struct.unpack(">b", d[8:9])[0]
            nrec = struct.unpack(">H", d[10:12])[0]
            offs = [struct.unpack(">H", d[nsz - 2 * (i + 1):nsz - 2 * i])[0] for i in range(nrec)]
            if kind == -1:   # leaf
                for o in offs:
                    klen, pid, nlen = struct.unpack(">HIH", d[o:o + 8])
                    if pid == cnid and nlen == 0:
                        r = o + 2 + klen
                        rtype, _, _, ln = struct.unpack(">HHIH", d[r:r + 10])
                        if rtype in (3, 4):   # folder / file thread
                            return d[r + 10:r + 10 + 2 * ln].decode("utf-16-be", "replace")
                return None
            if kind != 0:
                return None
            child = None
            for o in offs:   # index: last key <= (cnid, "")
                klen, pid, nlen = struct.unpack(">HIH", d[o:o + 8])
                if pid < cnid or (pid == cnid and nlen == 0):
                    child = struct.unpack(">I", d[o + 2 + klen:o + 6 + klen])[0]
                else:
                    break
            if child is None:
                return None
            node = child
        return None


def volume(f, base):
    """'osx' / '89' / 'none' / None for the HFS or HFS+ volume starting at byte base."""
    f.seek(base + 1024)
    h = f.read(512)
    if len(h) < 512:
        return None
    sig = h[0:2]
    if sig == b"BD":   # HFS (Mac OS Standard); an HFS+ volume may be embedded in it (the HFS wrapper)
        if h[0x7C:0x7E] == b"H+":
            alblsiz = struct.unpack(">I", h[0x14:0x18])[0]
            alblst = struct.unpack(">H", h[0x1C:0x1E])[0]
            est = struct.unpack(">H", h[0x7E:0x80])[0]
            return volume(f, base + alblst * 512 + est * alblsiz)
        blessed = struct.unpack(">I", h[0x5C:0x60])[0]   # drFndrInfo[0]
        note("HFS at %d: blessed %d" % (base, blessed))
        return "89" if blessed else "none"
    if sig not in (b"H+", b"HX"):
        return None
    v = Vol(f, base)
    blessed = v.finfo[0]
    if not blessed:
        note("HFS+ at %d: not blessed" % base)
        return "none"
    try:
        name = v.folder_name(blessed)
    except (ValueError, struct.error) as e:
        note("HFS+ at %d: blessed %d, catalog: %s" % (base, blessed, e))
        name = None
    note("HFS+ at %d: blessed %d = %r" % (base, blessed, name))
    if name == "CoreServices":
        return "osx"
    return "89" if name is not None else "?"


def sniff(path):
    with open(path, "rb") as f:
        b0 = f.read(512)
        found = []
        if b0[0:2] == b"ER":   # Apple partition map, 512-byte blocks
            n = 1
            maxn = 64
            while n <= maxn:
                f.seek(n * 512)
                e = f.read(512)
                if e[0:2] != b"PM":
                    break
                maxn = min(64, struct.unpack(">I", e[4:8])[0])
                start = struct.unpack(">I", e[8:12])[0]
                ptype = e[48:80].split(b"\0")[0]
                if ptype == b"Apple_HFS":
                    r = volume(f, start * 512)
                    if r:
                        found.append(r)
                n += 1
        else:   # a bare volume
            r = volume(f, 0)
            if r:
                found.append(r)
    for r in ("osx", "89", "?", "none"):
        if r in found:
            return r
    return "?"


def has_ata_driver(path):
    with open(path, "rb") as f:
        if f.read(512)[0:2] != b"ER":
            return False
        n, maxn = 1, 64
        while n <= maxn:
            f.seek(n * 512)
            e = f.read(512)
            if e[0:2] != b"PM":
                break
            maxn = min(64, struct.unpack(">I", e[4:8])[0])
            if e[48:80].split(b"\0")[0] == b"Apple_Driver_ATA":
                return True
            n += 1
    return False


def main(argv):
    global VERBOSE
    args = [a for a in argv[1:] if a != "-v"]
    VERBOSE = len(args) != len(argv) - 1
    if len(args) == 2 and args[0] == "--ata":
        try:
            print("yes" if has_ata_driver(args[1]) else "no")
        except OSError as e:
            note("error: %s" % e)
            print("no")
        return 0
    if len(args) != 1:
        sys.stderr.write("usage: g3ossniff.py [-v] <image> | --ata <image>\n")
        return 2
    try:
        print(sniff(args[0]))
    except (OSError, ValueError, struct.error) as e:
        note("error: %s" % e)
        print("?")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
