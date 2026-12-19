#!/usr/bin/env python3
"""Tests for extract-pstore.py on synthetic expdb dumps."""
import pathlib
import struct
import subprocess
import sys
import tempfile

TOOL = pathlib.Path(__file__).with_name('extract-pstore.py')
PSTORE_OFFSET, PSTORE_SIZE, CONSOLE = 0x2740, 0xE0000, 0x20000


def run(start, ring, zone=True):
    region = bytearray(PSTORE_SIZE)
    if zone:
        blob = b'DBGC' + struct.pack('<II', start, len(ring)) + ring
        region[CONSOLE:CONSOLE + len(blob)] = blob
    with tempfile.TemporaryDirectory() as d:
        dump = pathlib.Path(d, 'expdb.img')
        dump.write_bytes(bytes(PSTORE_OFFSET) + bytes(region) + bytes(4096))
        return subprocess.run([sys.executable, str(TOOL), str(dump)],
                              capture_output=True, text=True)


r = run(len(b'one two three\n'), b'one two three\n')
assert r.returncode == 0 and 'one two three' in r.stdout, f'unwrapped: {r}'

# A wrapped ring: the oldest byte is at `start`.
r = run(6, b'three\none two ')
assert r.returncode == 0 and 'one two three' in r.stdout, f'wrapped: {r}'

r = run(0, b'', zone=False)
assert r.returncode != 0 and 'no console log' in r.stderr, f'empty: {r}'
print('PASS: extract-pstore')
