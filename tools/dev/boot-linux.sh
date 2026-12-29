#!/usr/bin/env bash
# Run work/linux-boot.img from RAM. The phone must be in U-Boot's fastboot.
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
[ -f $bootimg ] || {
    echo "no $bootimg: run tools/dev/mkboot-linux.sh" >&2
    exit 1
}

[ -n "$(timeout 10 fastboot devices)" ] || {
    echo "no fastboot device" >&2
    exit 1
}

timeout 120 fastboot boot $bootimg

# Touching /tmp/stay stops /init from resetting a phone nobody reached.
for _ in $(seq 60); do
    PHONE_TIMEOUT=5 tools/dev/phone-sh.py 'touch /tmp/stay' 2>/dev/null && {
        echo "shell at 172.16.42.1"
        exit 0
    }
    sleep 2
done
echo "no shell; the phone resets itself within about 4 minutes" >&2
exit 1
