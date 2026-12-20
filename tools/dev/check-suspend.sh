#!/usr/bin/env bash
# Check suspend, over SSH, on the installed Nura system, after the phone has
# been suspended at least once this boot (Phosh: top panel, power, Suspend).
# Suspending needs root or the active seat, so this script only reads.
set -uo pipefail
cd "$(dirname "$0")/../.."
p() {
    ssh -i work/ssh/id_ed25519 -o BatchMode=yes -o ConnectTimeout=8 \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
        user@172.16.42.1 "$1"
}
die() { echo "FAIL: $*" >&2; exit 1; }
p true || die "no SSH login on the phone"

# Deep suspend never wakes up: s2idle must be what "mem" means. This is the
# only guard against it: a hung suspend leaves nothing in the journal.
v=$(p 'cat /sys/power/mem_sleep')
[[ $v == *"[s2idle]"* ]] || die "mem_sleep is '$v', not s2idle"

read -r ok bad <<< "$(p 'cat /sys/power/suspend_stats/success /sys/power/suspend_stats/fail' | tr '\n' ' ')"
[ "${ok:-0}" -ge 1 ] || die "no suspend yet this boot: suspend the phone once, then run this again"
[ "$bad" = 0 ] || die "$bad suspends failed: $(p 'cat /sys/power/suspend_stats/last_failed_step /sys/power/suspend_stats/last_failed_dev' | tr '\n' ' ')"
log=$(p 'journalctl -b -k --no-pager -g "PM: suspend (entry|exit)"')
n_in=$(grep -c 'suspend entry (s2idle)' <<< "$log"); n_out=$(grep -c 'suspend exit' <<< "$log")
[ "$n_in" = "$n_out" ] || die "$n_in suspends entered, $n_out came back"
grep -q 'suspend entry (deep)' <<< "$log" && die "a deep suspend ran this boot"
echo "PASS: $ok suspends to idle this boot, all back"
