#!/usr/bin/env bash
# Check the vibration motor, over SSH, on the installed Nura system.
# Someone must be logged in to Phosh: only the seat's user may open the motor.
# The motor buzzes for one second.
set -uo pipefail
cd "$(dirname "$0")/../.."
p() {
    ssh -i work/ssh/id_ed25519 -o BatchMode=yes -o ConnectTimeout=8 \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
        user@172.16.42.1 "$1"
}
die() { echo "FAIL: $*" >&2; exit 1; }
p true || die "no SSH login on the phone"

# Voltages the MT6358 vibr LDO can make: stock's 2.8 V long and 3.0 V short buzz.
v=$(p 'for f in min-microvolt max-microvolt; do od -An -tx1 /proc/device-tree/haptic/$f; done' | tr -d ' \n')
[ "$v" = 002ab980002dc6c0 ] || die "haptic node min/max is '$v', not 2800000/3000000"

ev=$(p 'for e in /sys/class/input/event*; do [ "$(cat $e/device/name)" = regulator-haptic ] && echo ${e##*/}; done')
[ -n "$ev" ] || die "no regulator-haptic input device"
# FF_RUMBLE is bit 80: bit 16 of the second word from the right.
ff=$(p "cat /sys/class/input/$ev/device/capabilities/ff")
read -r -a w <<< "$ff"
(( ${#w[@]} >= 2 && (0x${w[-2]} >> 16) & 1 )) || die "$ev cannot rumble: ff=$ff"
p "udevadm info /dev/input/$ev" | grep -q 'FEEDBACKD_TYPE=vibra' || die "feedbackd does not see $ev as a vibrator"

# Busybox test -w reads only the mode bits; the seat user's access is an ACL.
p "python3 -c 'import os, sys; sys.exit(not os.access(\"/dev/input/$ev\", os.W_OK))'" || die "cannot open /dev/input/$ev: log in to Phosh first"
p 'cat > /tmp/rumble.py' < tools/dev/rumble.py
reg='for r in /sys/class/regulator/*; do [ "$(cat $r/name)" = vibr ] && cat $r/state; done'
states=$(p "python3 /tmp/rumble.py /dev/input/$ev 1000 & sleep 0.5; $reg; wait; $reg" | tr '\n' ' ')
[ "$states" = "enabled disabled " ] || die "vibr regulator during/after the buzz: $states"
echo "PASS: $ev rumbles, vibr switched on and off again"
