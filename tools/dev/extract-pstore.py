#!/usr/bin/env python3
"""Print the kernel console kept in an expdb dump.

On an abnormal reset LK copies the ramoops region (0x4d010000, 0xe0000) into
expdb at file offset 0x2740. Each zone is a persistent_ram buffer: "DBGC",
u32 start, u32 size, then a ring of data. Usage: extract-pstore.py expdb.img
"""

import struct
import sys

PSTORE_OFFSET = 0x2740
PSTORE_SIZE = 0xE0000


def zones(region):
    offsets = []
    position = region.find(b"DBGC")
    while position >= 0:
        offsets.append(position)
        position = region.find(b"DBGC", position + 4)
    for offset, end in zip(offsets, offsets[1:] + [len(region)]):
        if offset + 12 > end:
            continue
        start, size = struct.unpack_from("<II", region, offset + 4)
        data = region[offset + 12 : end]
        size = min(size, len(data))
        start = min(start, size)
        if size:
            yield offset, data[start:size] + data[:start]


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: extract-pstore.py expdb.img")
    with open(sys.argv[1], "rb") as dump:
        region = dump.read()[PSTORE_OFFSET : PSTORE_OFFSET + PSTORE_SIZE]
    found = list(zones(region))
    if not found:
        sys.exit("no console log in this dump")
    for offset, text in found:
        print(f"=== zone +{offset:#x}")
        print(text.decode("utf-8", "replace"))


if __name__ == "__main__":
    main()
