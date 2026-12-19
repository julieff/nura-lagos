#!/usr/bin/env bash
# Assert, on the running phone, that the first mainline boot is what we meant.
set -uo pipefail
cd "$(dirname "$0")/.."
p() { PHONE_TIMEOUT=15 tools/phone-sh.py "$1" 2>/dev/null; }
p true || { echo "FAIL: no shell on the phone" >&2; exit 1; }
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
r=$(p 'uname -r'); [[ $r == 7.4* ]] || bad "kernel is '$r'"
m=$(p "grep MemTotal /proc/meminfo" | grep -o '[0-9]*'); [ "${m:-0}" -gt 3500000 ] || bad "MemTotal ${m:-?} kB"
p 'test -b /dev/mmcblk0' || bad "no /dev/mmcblk0"
p 'grep -qw mmcblk0p52 /proc/partitions' || bad "partition 52 is not listed"
s=$(p 'cat /proc/device-tree/chosen/framebuffer*/stride | od -An -tx1' | tr -d ' \n')
[ "$s" = 00000b80 ] || bad "framebuffer stride is 0x$s, not 0xb80"
p 'test -e /sys/class/watchdog/watchdog0' || bad "no watchdog0"
for n in panic_on_oops softlockup_panic hung_task_panic; do
    [ "$(p "cat /proc/sys/kernel/$n")" = 1 ] || bad "kernel.$n is not 1"
done
# panic=N would reset in a way after which the bootloader saves no log; the
# watchdog's reset saves it, so a panicked kernel must wait for that.
[ "$(p 'cat /proc/sys/kernel/panic')" = 0 ] || bad "a panic restarts without waiting for the watchdog"
c=$(p 'cat /proc/cmdline')
[[ $c == *clk_ignore_unused* && ! " $c" == *" root="* ]] || bad "command line is '$c'"
[ $fail = 0 ] && echo "PASS: lagos Linux $r, $((m / 1024)) MiB, cmdline: $c"
exit $fail
