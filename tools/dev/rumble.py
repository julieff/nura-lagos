#!/usr/bin/env python3
"""Play one full-strength rumble on an input device with force feedback.

Usage: rumble.py /dev/input/eventN [milliseconds]   (runs on the phone)
"""

import fcntl
import os
import struct
import sys
import time

EV_FF, FF_RUMBLE = 0x15, 0x50
# _IOW('E', 0x80, struct ff_effect); struct ff_effect is 48 bytes on arm64.
EVIOCSFF = (1 << 30) | (48 << 16) | (ord("E") << 8) | 0x80

ms = int(sys.argv[2]) if len(sys.argv) > 2 else 1000
# type, id (-1: new), direction, trigger button/interval, replay length/delay,
# then the union: rumble strong/weak magnitude, zero padded.
effect = bytearray(
    struct.pack("<HhHHHHH2xHH", FF_RUMBLE, -1, 0, 0, 0, ms, 0, 0xFFFF, 0xFFFF).ljust(48, b"\0")
)
fd = os.open(sys.argv[1], os.O_RDWR)
fcntl.ioctl(fd, EVIOCSFF, effect)
effect_id = struct.unpack_from("<h", effect, 2)[0]
# struct input_event: timeval, type, code (the effect id), value (play once)
os.write(fd, struct.pack("<qqHHi", 0, 0, EV_FF, effect_id, 1))
time.sleep(ms / 1000 + 0.3)
os.close(fd)
