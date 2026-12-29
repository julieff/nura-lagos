#!/usr/bin/env bash
# Check the headset jack detection of a phone running the RAM kernel (telnet
# shell), with ALSA tools from the installed Nura, mounted read-only.
# Waits up to 20 seconds for the jack to reach the state asked for, so plug or
# unplug after starting it.
# Usage: check-jack.sh empty|headphones|headset
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/phone-lib.sh
want=${1:?usage: check-jack.sh empty|headphones|headset}
case $want in
    empty) hp=off mic=off ;;
    headphones) hp=on mic=off ;;
    headset) hp=on mic=on ;;
    *) die "unknown state: $want" ;;
esac
need_phone

mount_nura_root
phone 'test -x /ro/usr/bin/amixer' || die "no amixer in the Nura root"
phone 'ls /sys/bus/platform/drivers/mt6358-accdet/ | grep -q mt6358-accdet' ||
    die "the accdet driver did not bind: $(phone 'dmesg | grep -i accdet | tail -n 5')"

state() {
    for jack in "Headphone Jack" "Headset Mic Jack"; do
        phone "
            chroot /ro amixer -c mt6768sound cget iface=CARD,name='$jack' 2>&1 |
                grep -o ': values=[a-z0-9]*'" | tr -d ': ' |
            sed 's/values=//' || echo missing
    done | tr '\n' ' '
}

for i in $(seq 1 20); do
    now=$(state)
    [ "$now" = "$hp $mic " ] && {
        echo "PASS: headphone jack $hp, headset mic jack $mic"
        exit 0
    }
    sleep 1
done
echo "last state (headphone, mic): $now"
phone 'dmesg | grep -i accdet | tail -n 8'
die "jack never reached: headphone $hp, mic $mic"
