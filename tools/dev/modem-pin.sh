#!/usr/bin/env bash
# Enter the PIN of the SIM in the phone (test image, file service running, SIM
# switched on). Run it in your own terminal: the PIN is not shown, and goes to
# the phone over the USB cable only. It is in no command line and in no file.
# One attempt, and none if fewer than 3 are left.
set -euo pipefail
cd "$(dirname "$0")/../.."
[ -t 0 ] || {
    echo "run this in a terminal" >&2
    exit 2
}
exec python3 -I tools/dev/modem-pin.py
