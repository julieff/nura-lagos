#!/usr/bin/env bash
# Text messages of the phone (test image, SIM on and registered), for its owner:
# run it in your own terminal. Numbers and texts go over the USB cable only, and
# are in no command line, file or log.
# Usage: modem-sms.sh count|read|delete|send
# send asks for number and text, shows them, and sends once after a "yes".
# delete removes the messages that read has shown, after a "yes"; new ones stay.
set -euo pipefail
cd "$(dirname "$0")/../.."
[ -t 0 ] && [ -t 1 ] || {
    echo "run this in a terminal" >&2
    exit 64
}
exec python3 -I tools/dev/modem-sms.py "$@"
