#!/usr/bin/env python3
"""
nvram_gen.py -- Generate a Beige G3 NVRAM image with Open Firmware variables.

NVRAM partition format (Apple / PearPC):
  Byte  0: partition magic
             0x70 = OF "common" (environment variables)
             0x7F = free
  Byte  1: checksum (1's-complement sum of all 16 header bytes, with this
             field = 0 during computation)
  Bytes 2-3: length / 16  (big-endian, so total_bytes = value * 16)
  Bytes 4-15: partition name (12 bytes, NUL-padded)

Data after each header: partition contents.
  "common" data: NUL-terminated "name=value" pairs, end-of-list = empty string (\x00).
  "free"   data: all zeros (or don't-care).

The 8KB chip is mapped in NVRAM bus space as one byte per 16 bus bytes, so
the flat 8192-byte file maps directly to the RTL nvram.v model (index = addr[16:4]).

Usage:
  # Create auto-boot?=false image:
  python3 nvram_gen.py --var 'auto-boot?=false' -o nvram_ab_false.bin

  # Create multiple variables:
  python3 nvram_gen.py --var 'auto-boot?=false' --var 'diag-switch?=true' -o out.bin

  # List variables in an existing image:
  python3 nvram_gen.py --list existing.bin
"""

import argparse
import struct
import sys

NVRAM_SIZE      = 8192
HDR_SIZE        = 16
MAGIC_COMMON    = 0x70
MAGIC_FREE      = 0x7F
COMMON_BLOCKS   = 32          # 32 × 16 = 512 bytes for the common partition
COMMON_NAME     = b'common\x00\x00\x00\x00\x00\x00'   # 12 bytes


def checksum(buf):
    """1's-complement 8-bit sum of 16 header bytes (checksum field = 0 during computation)."""
    y = 0
    for b in buf[:HDR_SIZE]:
        x = (y + b) & 0xFF
        if x < y:
            x = (x + 1) & 0xFF
        y = x
    return y


def make_header(magic, name12, length_div_16):
    hdr = bytearray(HDR_SIZE)
    hdr[0] = magic
    hdr[1] = 0                          # checksum placeholder
    struct.pack_into('>H', hdr, 2, length_div_16)
    hdr[4:16] = name12
    hdr[1] = checksum(hdr)
    return bytes(hdr)


def make_common(variables):
    """
    Build the "common" partition (512 bytes = 32 blocks).
    variables: list of "name=value" strings (no NUL needed; we add them).
    """
    data = bytearray(COMMON_BLOCKS * HDR_SIZE - HDR_SIZE)  # 512 - 16 = 496 bytes of data
    offset = 0
    for var in variables:
        encoded = var.encode('ascii') + b'\x00'
        if offset + len(encoded) > len(data) - 1:
            raise ValueError(f'Variables too large for common partition ({offset + len(encoded)} > {len(data) - 1})')
        data[offset:offset + len(encoded)] = encoded
        offset += len(encoded)
    data[offset] = 0  # end-of-list NUL
    hdr = make_header(MAGIC_COMMON, COMMON_NAME, COMMON_BLOCKS)
    return hdr + bytes(data)


def make_free(size):
    """Build a "free" partition of exactly `size` bytes (must be a multiple of 16)."""
    assert size % HDR_SIZE == 0
    free_name = b'wwwwwwwwwwww'
    hdr = make_header(MAGIC_FREE, free_name, size // HDR_SIZE)
    return hdr + bytes(size - HDR_SIZE)


def generate(variables):
    """Return an 8192-byte NVRAM image with the given OF variables."""
    common_size = COMMON_BLOCKS * HDR_SIZE   # 512
    free_size   = NVRAM_SIZE - common_size   # 7680
    image = make_common(variables) + make_free(free_size)
    assert len(image) == NVRAM_SIZE
    return image


def list_vars(path):
    with open(path, 'rb') as f:
        data = f.read()
    offset = 0
    while offset < len(data):
        if offset + HDR_SIZE > len(data):
            break
        hdr = data[offset:offset + HDR_SIZE]
        magic = hdr[0]
        length_div_16 = struct.unpack_from('>H', hdr, 2)[0]
        name = hdr[4:16].rstrip(b'\x00').decode('ascii', errors='replace')
        length = length_div_16 * HDR_SIZE
        print(f'  Partition @{offset:#06x}: magic={magic:#04x} ({("common" if magic==MAGIC_COMMON else "free" if magic==MAGIC_FREE else "?")}) '
              f'size={length:#06x} name="{name}"')
        if magic == MAGIC_COMMON:
            pos = offset + HDR_SIZE
            end = offset + length
            while pos < end:
                nul = data.find(b'\x00', pos, end)
                if nul == pos:
                    break  # end-of-list
                if nul < 0:
                    break
                s = data[pos:nul].decode('ascii', errors='replace')
                print(f'    {s}')
                pos = nul + 1
        offset += max(length, HDR_SIZE)  # guard against zero-length


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--var', metavar='NAME=VALUE', action='append', default=[],
                   help='OF variable to store (can be repeated)')
    p.add_argument('-o', '--output', metavar='FILE', default='nvram.bin',
                   help='Output file (default: nvram.bin)')
    p.add_argument('--list', metavar='FILE', help='List variables in an existing NVRAM image')
    args = p.parse_args()

    if args.list:
        list_vars(args.list)
        return

    if not args.var:
        p.error('Supply at least one --var NAME=VALUE (or --list FILE)')

    image = generate(args.var)
    with open(args.output, 'wb') as f:
        f.write(image)
    print(f'Wrote {len(image)} bytes to {args.output}')
    print('Variables:')
    for v in args.var:
        print(f'  {v}')


if __name__ == '__main__':
    main()
