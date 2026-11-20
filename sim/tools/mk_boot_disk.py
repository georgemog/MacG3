#!/usr/bin/env python3
"""mk_boot_disk.py -- make a bootable Apple-partitioned SCSI disk image from a bare HFS volume.

A bare HFS volume (e.g. the HFS partition of a Mac OS CD, extracted as an .iso)
has a blessed System Folder but no partition map and no driver, so the Mac ROM
cannot boot it as a disk. This tool takes the driver descriptor map, the
partition-map layout and the driver partition(s) from an existing bootable
Apple-partitioned disk image (the "driver donor", e.g. a disk formatted with
Drive Setup) and writes a new image:

    block 0          driver descriptor map (donor's, block count updated)
    blocks 1..       partition map: Apple_partition_map, the donor's driver
                     partitions, Apple_HFS = the volume, Apple_Free (pad)
    driver blocks    copied from the donor at the same block numbers
    HFS volume       verbatim, after the donor's last driver block

Nothing Apple-made is stored in this repository: the driver comes from the
donor image at run time. Never commit the images.

    sim/tools/mk_boot_disk.py --donor boot.vhd --volume Mac-OS-8.6.iso --out macos86.img

Then: MACG3_SIM_SCSI=macos86.img (docs/phase2.md section 9).

--strip-xboo: an install-CD System (e.g. the Mac OS 8.6 CD) carries an 'xboo'
resource and its boot code then refuses (SysError 118) any boot volume that is
not hardware-locked, i.e. anything but a CD. This renames the resource type in
the System file's resource map of the output image (to 'xbo_') so the volume
boots from a writable disk. HFS (standard) volumes only.
"""
import argparse
import struct
import sys

BS = 512


def pm_entries(img):
    out = []
    i = 1
    while True:
        img.seek(i * BS)
        b = img.read(BS)
        if b[:2] != b'PM':
            break
        out.append(bytearray(b))
        i += 1
        if i > 64:
            break
    return out


def hfs_files(img, part):
    """(parent, name, file record) for every file of the HFS volume at block part,
    plus the directory map and a function from allocation block to image block."""
    def rd(lba, n=1):
        img.seek(lba * BS)
        return img.read(BS * n)
    mdb = rd(part + 2)
    if mdb[:2] != b'BD':
        sys.exit('strip-xboo: not an HFS (standard) volume')
    absz = struct.unpack('>I', mdb[0x14:0x18])[0]
    alst = struct.unpack('>H', mdb[0x1c:0x1e])[0]
    spb = absz // BS
    ab2lba = lambda ab: part + alst + ab * spb
    cat = b''.join(rd(ab2lba(st), c * spb)
                   for st, c in (struct.unpack('>HH', mdb[0x96 + 4 * i:0x9a + 4 * i]) for i in range(3)) if c)
    dirs, files = {}, []
    for n in range(len(cat) // BS):
        nd = cat[n * BS:(n + 1) * BS]
        if nd[8] != 0xff:                      # leaf nodes only
            continue
        for i in range(struct.unpack('>H', nd[10:12])[0]):
            o = struct.unpack('>H', nd[510 - 2 * i:512 - 2 * i])[0]
            kl, par = nd[o], struct.unpack('>I', nd[o + 2:o + 6])[0]
            name = nd[o + 7:o + 7 + nd[o + 6]].decode('mac_roman')
            r = o + 1 + kl
            r += r & 1
            if nd[r] == 1:
                dirs[struct.unpack('>I', nd[r + 6:r + 10])[0]] = (par, name)
            elif nd[r] == 2:
                files.append((par, name, nd[r:r + 102]))
    return dirs, files, ab2lba, spb


def strip_xboo(path, part):
    with open(path, 'r+b') as img:
        dirs, files, ab2lba, spb = hfs_files(img, part)
        hits = 0
        for par, name, r in files:
            if name != 'System' or r[4:8] != b'zsys':
                continue
            rex = [struct.unpack('>HH', r[0x56 + 4 * i:0x5a + 4 * i]) for i in range(3)]
            lbas = [l for st, c in rex if c for l in range(ab2lba(st), ab2lba(st + c))]
            rlen = struct.unpack('>I', r[0x24:0x28])[0]
            def fork_rd(off, n):
                out = b''
                while n > 0:
                    img.seek(lbas[off // BS] * BS + off % BS)
                    k = min(n, BS - off % BS)
                    out += img.read(k); off += k; n -= k
                return out
            dofs, mofs, dlen, mlen = struct.unpack('>IIII', fork_rd(0, 16))
            if mofs + mlen > rlen:
                continue
            mp = fork_rd(mofs, mlen)
            tofs = struct.unpack('>H', mp[24:26])[0]
            for t in range(struct.unpack('>H', mp[tofs:tofs + 2])[0] + 1):
                to = mofs + tofs + 2 + 8 * t
                if mp[tofs + 2 + 8 * t:tofs + 6 + 8 * t] == b'xboo':
                    img.seek(lbas[to // BS] * BS + to % BS)
                    img.write(b'xbo_')
                    hits += 1
        print(f"strip-xboo: {hits} 'xboo' type entr{'y' if hits == 1 else 'ies'} renamed")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--donor', required=True, help='bootable Apple-partitioned disk image (driver source)')
    ap.add_argument('--volume', required=True, help='bare HFS/HFS+ volume image')
    ap.add_argument('--out', required=True)
    ap.add_argument('--name', default='MacOS', help='partition name of the HFS partition')
    ap.add_argument('--pad', type=int, default=32, help='free blocks at the end')
    ap.add_argument('--strip-xboo', action='store_true', help="rename the System's 'xboo' resource type")
    a = ap.parse_args()

    don = open(a.donor, 'rb')
    ddm = bytearray(don.read(BS))
    if ddm[:2] != b'ER' or struct.unpack('>H', ddm[2:4])[0] != BS:
        sys.exit('donor: no 512-byte driver descriptor map')
    ents = pm_entries(don)
    drivers = [e for e in ents if e[48:80].split(b'\0')[0].startswith(b'Apple_Driver')]
    pmap = [e for e in ents if e[48:80].split(b'\0')[0] == b'Apple_partition_map']
    hfs = [e for e in ents if e[48:80].split(b'\0')[0] == b'Apple_HFS']
    if not drivers or not pmap or not hfs:
        sys.exit('donor: needs Apple_partition_map, Apple_Driver*, Apple_HFS entries')
    free = bytearray(BS)

    vol = open(a.volume, 'rb')
    vol.seek(0, 2)
    vsize = vol.tell()
    vol.seek(2 * BS)
    mdb = vol.read(BS)
    if mdb[:2] not in (b'BD', b'H+'):
        sys.exit('volume: no HFS master directory block at offset 1024')
    vblocks = (vsize + BS - 1) // BS

    start = max(struct.unpack('>I', d[8:12])[0] + struct.unpack('>I', d[12:16])[0] for d in drivers)
    start = max(start, 64)
    total = start + vblocks + a.pad
    nmap = 2 + len(drivers) + (1 if a.pad else 0)

    def put32(b, o, v):
        b[o:o + 4] = struct.pack('>I', v)

    entries = []
    e = bytearray(pmap[0]); put32(e, 4, nmap); entries.append(e)
    for d in drivers:
        e = bytearray(d); put32(e, 4, nmap); entries.append(e)
    e = bytearray(hfs[0])
    put32(e, 4, nmap); put32(e, 8, start); put32(e, 12, vblocks)
    put32(e, 0x50, 0); put32(e, 0x54, vblocks)          # pmLgDataStart, pmDataCnt
    nm = a.name.encode('mac_roman')[:31]
    e[16:48] = nm + bytes(32 - len(nm))
    entries.append(e)
    if a.pad:
        f = bytearray(BS)
        f[0:2] = b'PM'
        put32(f, 4, nmap); put32(f, 8, start + vblocks); put32(f, 12, a.pad)
        f[16:16 + 5] = b'Extra'
        f[48:48 + 10] = b'Apple_Free'
        entries.append(f)

    put32(ddm, 4, total)                                   # sbBlkCount
    with open(a.out, 'wb') as o:
        o.write(ddm)
        for e in entries:
            o.write(e)
        # driver partitions at their donor block numbers
        for d in drivers:
            s, n = struct.unpack('>II', d[8:16])
            don.seek(s * BS)
            o.seek(s * BS)
            o.write(don.read(n * BS))
        o.seek(start * BS)
        vol.seek(0)
        while True:
            chunk = vol.read(1 << 20)
            if not chunk:
                break
            o.write(chunk)
        o.truncate(total * BS)
    if a.strip_xboo:
        strip_xboo(a.out, start)
    print(f'{a.out}: {total} blocks ({total * BS >> 20} MB); drivers from {a.donor}: '
          + ', '.join(f"{d[48:80].split(b'\0')[0].decode()}@{struct.unpack('>I', d[8:12])[0]}" for d in drivers)
          + f'; HFS "{a.name}" at {start}, {vblocks} blocks')


if __name__ == '__main__':
    main()
