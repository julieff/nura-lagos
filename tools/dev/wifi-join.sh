#!/usr/bin/env bash
# Give the test phone the name and password of a Wi-Fi network, for
# check-wifi.sh. Needed once after each start of a test image.
# Both go over the USB cable into the phone's memory, and nowhere else: not
# to this computer's disk, not into a command line, not into a log.
set -euo pipefail
cd "$(dirname "$0")/../.."

phone() { PHONE_TIMEOUT=20 timeout 30 tools/dev/phone-sh.py "$1"; }
read -rp "Name of the Wi-Fi network: " name
read -rsp "Password (is not shown): " pass
echo
[ -n "$name" ] || {
    echo "no name given" >&2
    exit 1
}

[ ${#pass} -ge 8 ] || {
    echo "a Wi-Fi password has at least 8 characters" >&2
    exit 1
}

phone '
    rm -f /tmp/wifi.conf
    (
        umask 077
        nc -l -p 5557 >/tmp/wifi.conf &
    )
    sleep 1
    true' >/dev/null
hex=$(printf %s "$name" | od -An -v -tx1 | tr -d ' \n')
timeout 10 nc -N 172.16.42.1 5557 <<END
network={
	ssid=$hex
	psk="$pass"
	key_mgmt=WPA-PSK WPA-PSK-SHA256
	ieee80211w=1
	scan_ssid=1
}
END
phone 'sleep 1; grep -c "^}" /tmp/wifi.conf' | grep -q '^1' || {
    echo "the phone did not get it, please try again" >&2
    exit 1
}

echo "The phone has it, in memory only."
