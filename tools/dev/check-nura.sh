#!/usr/bin/env bash
# Assert, over SSH, that the installed Nura system is the one we built.
set -uo pipefail
cd "$(dirname "$0")/../.."
p() {
    ssh -i work/ssh/id_ed25519 -o BatchMode=yes -o ConnectTimeout=8 \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
        user@172.16.42.1 "$1"
}
p true || { echo "FAIL: no SSH login on the phone" >&2; exit 1; }
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
r=$(p 'uname -r'); [[ $r == 7.4* ]] || bad "kernel is '$r'"
p 'grep -qiE "postmarketos|nura" /etc/os-release' || bad "not Nura"
p 'grep -q pmos_root_uuid /proc/cmdline' || bad "not booted through our boot configuration"
size=$(p "df -k / | awk 'NR==2 {print \$2}'"); [ "${size:-0}" -gt 10000000 ] || bad "root filesystem is ${size:-?} kB: not grown to fill userdata"
for n in linux-julieff-lagos device-motorola-lagos motorola-lagos-repo; do
    p "apk info -e $n >/dev/null" || bad "package $n is missing"
done
# The chip's addresses are the phone's own, made at boot.
p 'pgrep -x bluetoothd >/dev/null && [ "$(bluetoothctl list | wc -l)" = 1 ]' || bad "no Bluetooth controller"
p '[ "$(cat /sys/class/net/wlan0/addr_assign_type)" = 3 ]' || bad "no Wi-Fi, or without its own address"
p 'grep -q julieff.github.io /etc/apk/repositories.d/motorola-lagos.list' || bad "our repository is not configured"
# The battery is read and the charger is set, within the limits we allow.
b=/sys/class/power_supply/mt6358-battery c=/sys/class/power_supply/sgm4154x-charger
v=$(p "cat $b/voltage_now 2>/dev/null"); [ "${v:-0}" -ge 3000000 ] || bad "no battery reading"
v=$(p "cat $c/constant_charge_voltage 2>/dev/null"); [ "${v:-0}" -gt 0 ] && [ "$v" -le 4400000 ] || bad "charge voltage is '${v:-no charger}'"
v=$(p "cat $c/constant_charge_current 2>/dev/null"); [ "${v:-0}" -gt 0 ] && [ "$v" -le 480000 ] || bad "charge current is '${v:-no charger}'"
v=$(p "cat $c/input_current_limit 2>/dev/null"); [ "${v:-0}" -gt 0 ] && [ "$v" -le 500000 ] || bad "input limit is '${v:-no charger}'"
# Our own panel driver drives the screen, not the firmware's framebuffer.
v=$(p 'cat /sys/class/drm/card*-DSI-1/status 2>/dev/null'); [ "$v" = connected ] || bad "no DSI screen"
v=$(p 'cat /sys/class/backlight/*/max_brightness 2>/dev/null'); [ "$v" = 1555 ] || bad "backlight maximum is '${v:-missing}'"
# A watchdog nobody feeds would have reset the phone well before this.
up=$(p 'cut -d. -f1 /proc/uptime')
[ "${up:-0}" -ge 300 ] || { sleep $((300 - ${up:-0})); }
up=$(p 'cut -d. -f1 /proc/uptime'); [ "${up:-0}" -ge 300 ] || bad "the phone restarted within 5 minutes (up ${up:-?} s)"
state=$(p 'systemctl is-system-running')
[ "$state" = running ] || bad "system is $state: $(p 'systemctl --failed --no-legend --plain' | awk '{print $1}' | tr '\n' ' ')"
[ $fail = 0 ] && echo "PASS: Nura $r, root $((size / 1024 / 1024)) GiB, up $up s"
exit $fail
