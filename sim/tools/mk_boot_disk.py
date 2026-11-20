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


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--donor', required=True, help='bootable Apple-partitioned disk image (driver source)')
    ap.add_argument('--volume', required=True, help='bare HFS/HFS+ volume image')
    ap.add_argument('--out', required=True)
    ap.add_argument('--name', default='MacOS', help='partition name of the HFS partition')
    ap.add_argument('--pad', type=int, default=32, help='free blocks at the end')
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
    print(f'{a.out}: {total} blocks ({total * BS >> 20} MB); drivers from {a.donor}: '
          + ', '.join(f"{d[48:80].split(b'\0')[0].decode()}@{struct.unpack('>I', d[8:12])[0]}" for d in drivers)
          + f'; HFS "{a.name}" at {start}, {vblocks} blocks')


if __name__ == '__main__':
    main()
