#!/usr/bin/env bash
# Check the headset jack detection of a phone running the RAM kernel (telnet
# shell), with ALSA tools from the installed Nura, mounted read-only.
# Waits up to 20 seconds for the jack to reach the state asked for, so plug or
# unplug after starting it.
# Usage: check-jack.sh empty|headphones|headset
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
want=${1:?usage: check-jack.sh empty|headphones|headset}
case $want in
    empty) hp=off mic=off ;;
    headphones) hp=on mic=off ;;
    headset) hp=on mic=on ;;
    *) die "unknown state: $want" ;;
esac
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"

p 'if ! grep -qs " /ro " /proc/mounts; then
   d=$(for b in /sys/class/block/mmcblk0p*; do grep -qs "^PARTNAME=userdata$" $b/uevent && echo ${b##*/}; done)
   losetup -r -P /dev/loop0 /dev/$d && sleep 1 && mkdir -p /ro &&
   mount -t ext4 -o ro,noload /dev/loop0p2 /ro && mount -t tmpfs tmpfs /ro/tmp &&
   for m in proc sys dev; do mount --bind /$m /ro/$m; done; fi' >/dev/null
p 'test -x /ro/usr/bin/amixer' || die "no amixer in the Nura root"
p 'ls /sys/bus/platform/drivers/mt6358-accdet/ | grep -q mt6358-accdet' ||
    die "the accdet driver did not bind: $(p 'dmesg | grep -i accdet | tail -n 5')"

state() {
    for j in "Headphone Jack" "Headset Mic Jack"; do
        p "chroot /ro amixer -c mt6768sound cget iface=CARD,name='$j' 2>&1 | grep -o ': values=[a-z0-9]*'" | tr -d ': ' |
            sed 's/values=//' || echo missing
    done | tr '\n' ' '
}
for i in $(seq 1 20); do
    s=$(state)
    [ "$s" = "$hp $mic " ] && { echo "PASS: headphone jack $hp, headset mic jack $mic"; exit 0; }
    sleep 1
done
echo "last state (headphone, mic): $s"
p 'dmesg | grep -i accdet | tail -n 8'
die "jack never reached: headphone $hp, mic $mic"
