#!/usr/bin/env bash
# Assert, over SSH, that the installed Nura system is the one we built.
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/nura-ssh.sh
phone true || {
    echo "FAIL: no SSH login on the phone" >&2
    exit 1
}

fail=0

bad() {
    echo "FAIL: $*" >&2
    fail=1
}

release=$(phone 'uname -r')
[[ $release == 7.4* ]] || bad "kernel is '$release'"
phone 'grep -qiE "postmarketos|nura" /etc/os-release' || bad "not Nura"
phone 'grep -q pmos_root_uuid /proc/cmdline' || bad "not booted through our boot configuration"
size=$(phone "df -k / | awk 'NR==2 {print \$2}'")
[ "${size:-0}" -gt 10000000 ] || bad "root filesystem is ${size:-?} kB: not grown to fill userdata"
for package in linux-julieff-lagos device-motorola-lagos motorola-lagos-repo \
    motorola-lagos-modem motorola-lagos-modemmanager; do
    phone "apk info -e $package >/dev/null" || bad "package $package is missing"
done

# The chip's addresses are the phone's own, made at boot.
phone 'pgrep -x bluetoothd >/dev/null && [ "$(bluetoothctl list | wc -l)" = 1 ]' ||
    bad "no Bluetooth controller"
phone '[ "$(cat /sys/class/net/wlan0/addr_assign_type)" = 3 ]' ||
    bad "no Wi-Fi, or without its own address"
phone 'grep -q julieff.github.io /etc/apk/repositories.d/motorola-lagos.list' ||
    bad "our repository is not configured"

# The battery is read and the charger is set, within the limits we allow.
battery=/sys/class/power_supply/mt6358-battery charger=/sys/class/power_supply/sgm4154x-charger
value=$(phone "cat $battery/voltage_now 2>/dev/null")
[ "${value:-0}" -ge 3000000 ] || bad "no battery reading"
value=$(phone "cat $charger/constant_charge_voltage 2>/dev/null")
[ "${value:-0}" -gt 0 ] && [ "$value" -le 4400000 ] ||
    bad "charge voltage is '${value:-no charger}'"
value=$(phone "cat $charger/constant_charge_current 2>/dev/null")
[ "${value:-0}" -gt 0 ] && [ "$value" -le 480000 ] || bad "charge current is '${value:-no charger}'"
value=$(phone "cat $charger/input_current_limit 2>/dev/null")
[ "${value:-0}" -gt 0 ] && [ "$value" -le 500000 ] || bad "input limit is '${value:-no charger}'"

# Our own panel driver drives the screen, not the firmware's framebuffer.
value=$(phone 'cat /sys/class/drm/card*-DSI-1/status 2>/dev/null')
[ "$value" = connected ] || bad "no DSI screen"
value=$(phone 'cat /sys/class/backlight/*/max_brightness 2>/dev/null')
[ "$value" = 1555 ] || bad "backlight maximum is '${value:-missing}'"

# A watchdog nobody feeds would have reset the phone well before this.
uptime=$(phone 'cut -d. -f1 /proc/uptime')
[ "${uptime:-0}" -ge 300 ] || { sleep $((300 - ${uptime:-0})); }
uptime=$(phone 'cut -d. -f1 /proc/uptime')
[ "${uptime:-0}" -ge 300 ] || bad "the phone restarted within 5 minutes (up ${uptime:-?} s)"
state=$(phone 'systemctl is-system-running')
[ "$state" = running ] ||
    bad "system is $state: $(phone 'systemctl --failed --no-legend --plain' | awk '{print $1}' | tr '\n' ' ')"
[ $fail = 0 ] && echo "PASS: Nura $release, root $((size / 1024 / 1024)) GiB, up $uptime s"
exit $fail
