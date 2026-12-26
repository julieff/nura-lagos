#!/usr/bin/env bash
# Assert that the kernel starts the Wi-Fi/Bluetooth chip by itself, on the phone.
# Needs a running CONNSYS=mainline test image (tools/dev/boot-linux.sh).
# Usage: check-connsys-boot.sh [cycles|together|mute|firmware|unbind|suspend]...   (default: all)
set -uo pipefail
cd "$(dirname "$0")/../.."
d=/sys/kernel/debug/mtk-consys
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
# Every probe must answer: silence or a lost connection is a failure.
p() { PHONE_TIMEOUT=${T:-30} tools/dev/phone-sh.py "$1"; }
state() { p "cat $d/state"; }
has() { grep -q -- "$2" <<<"$1" || bad "$3: no '$2' in: $(tr '\n' ';' <<<"$1")"; }
users() { p 'for r in vcn18 vcn28 vcn33; do for f in /sys/class/regulator/*; do [ "$(cat $f/name)" = $r ] && echo $r $(cat $f/num_users) $(cat $f/state); done; done; true'; }

p "grep -q debugfs /proc/mounts || mount -t debugfs d /sys/kernel/debug; [ -d $d ]" >/dev/null ||
    { echo "FAIL: no $d on the phone" >&2; exit 1; }
[ -n "${ALLOW_MODULE:-}" ] || [ -z "$(p 'cat /proc/modules')" ] || bad "modules are loaded"

off() { p "echo wifi > $d/func-off; echo bt > $d/func-off; echo N > $d/mute; true" >/dev/null 2>&1; }
starts() { sed -n 's/^starts: //p' <<<"$1"; }
off
has "$(state)" 'state: off' "before the test"
idle=$(users); [ "$(wc -l <<<"$idle")" = 3 ] || bad "cannot read the supplies: $idle"
is_idle() {
    has "$(state)" 'state: off' "$1"
    [ "$(users)" = "$idle" ] || bad "$1: supplies left on: $(users | tr '\n' ';')"
}

t_cycles() {
    p "echo wifi > $d/func-on" >/dev/null || bad "func-on wifi failed"
    local s; s=$(state)
    has "$s" 'state: ready' "after func-on"
    has "$s" 'version: 0x10020501' "after func-on"
    has "$s" 'users: wifi$' "after func-on"
    p "echo 1 > $d/query" >/dev/null || bad "query after func-on"
    p "echo wifi > $d/func-off" >/dev/null || bad "func-off wifi failed"
    is_idle "after func-off"
    T=100 p "(i=0; while [ \$i -lt 10 ]; do echo wifi > $d/func-on && echo 1 > $d/query && echo wifi > $d/func-off || exit 1; i=\$((i+1)); done)" >/dev/null ||
        bad "ten off/on cycles"
    is_idle "after ten cycles"
}

t_together() { # both users at once: one start; the chip stays on for the last one
    local n s; n=$(starts "$(state)")
    p "(echo bt > $d/func-on & a=\$!; echo wifi > $d/func-on & b=\$!; wait \$a && wait \$b)" >/dev/null || bad "bt and wifi at once"
    s=$(state)
    has "$s" 'users: bt wifi$' "both on"
    [ "$(starts "$s")" = $((n + 1)) ] || bad "both on: starts went from $n to $(starts "$s")"
    p "echo bt > $d/func-off && echo 1 > $d/query" >/dev/null || bad "query with one user left"
    has "$(state)" 'users: wifi$' "one left"
    p "echo wifi > $d/func-off" >/dev/null
    is_idle "after the last user"
}

t_mute() { # the chip stops answering: before the start, and with a user
    p "echo Y > $d/mute" >/dev/null
    T=15 p "echo wifi > $d/func-on" >/dev/null 2>&1; [ $? != 0 ] || bad "func-on worked without answers"
    has "$(p 'cat /proc/uptime >/dev/null && echo alive')" alive "phone after a silent start"
    is_idle "after a silent start"
    p "echo N > $d/mute; echo wifi > $d/func-on" >/dev/null || bad "no recovery after a silent start"
    p "echo Y > $d/mute" >/dev/null
    T=15 p "echo 1 > $d/query" >/dev/null 2>&1 && bad "query worked without answers"
    is_idle "after a silent query"
    p "echo N > $d/mute; echo wifi > $d/func-on && echo 1 > $d/query" >/dev/null || bad "no recovery after a silent query"
    off
}

# Suspend to idle for 5 s, then run $2, all on the phone: USB goes away
# meanwhile, and once came back without passing data. Reconnect it then.
nap() {
    local host; host=$(ip -4 -o route get 172.16.42.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')
    [ -n "$host" ] || { bad "no network to the phone"; return; }
    p "cat > /tmp/nap.sh <<'NAP'
sleep 1
echo s2idle > /sys/power/mem_sleep
t0=\$(cat /sys/class/rtc/rtc0/since_epoch)
echo 0 > /sys/class/rtc/rtc0/wakealarm; echo +5 > /sys/class/rtc/rtc0/wakealarm
echo mem > /sys/power/state && r=ok || r=failed
slept=\$((\$(cat /sys/class/rtc/rtc0/since_epoch) - t0))
[ \$slept -ge 4 ] || r=\"woke after \$slept s\"
[ \"\$r\" != ok ] || { $2; } || r='chip failed'
usb=lost
for i in 1 2 3 4 5 6 7 8; do ping -c1 -W1 $host && { usb=up; break; }; sleep 1; done
echo \"\$r, usb \$usb\" > /tmp/nap
[ \$usb = up ] || { g=\$(ls -d /sys/kernel/config/usb_gadget/*); u=\$(cat \$g/UDC); echo > \$g/UDC; sleep 1; echo \$u > \$g/UDC; }
NAP
rm -f /tmp/nap; setsid sh /tmp/nap.sh > /dev/null 2>&1 < /dev/null &" >/dev/null || bad "cannot start a suspend"
    sleep 8
    local r i; for i in $(seq 12); do r=$(T=5 timeout 10 tools/dev/phone-sh.py 'cat /tmp/nap 2>/dev/null' 2>/dev/null) && [ -n "$r" ] && break; sleep 2; done
    [[ "$r" == ok,* ]] || bad "suspend $1: ${r:-no answer}"
    [[ "$r" != *lost* ]] || echo "WARNING: suspend $1: the USB network did not come back by itself" >&2
}
t_suspend() {
    nap "with the chip off" "echo wifi > $d/func-on && echo 1 > $d/query"
    local n; n=$(starts "$(state)")
    has "$(state)" 'users: wifi$' "func-on after a suspend"
    nap "with wifi on" "echo 1 > $d/query"
    [ "$(starts "$(state)")" = "$n" ] || bad "the chip was started again by a suspend"
    off
    is_idle "after suspend"
}

# Unbind while both functions are being switched on: nothing may stay on.
t_unbind() {
    local b n; b=$(p 'ls -d /sys/bus/serial/drivers/mtk-consys*/serial0-0'); b=${b%/serial0-0}
    [ -n "$b" ] || { bad "the driver is not bound"; return; }
    p "dmesg -c" >/dev/null
    for n in 1 3 5 7 9; do
        T=20 p "for f in bt wifi; do (while [ -e $d/func-on ]; do echo \$f > $d/func-on; done 2>/dev/null) & done
            sleep 1.$n; echo serial0-0 > $b/unbind; wait; [ ! -e $d ]" >/dev/null || bad "unbind $n"
        [ "$(users)" = "$idle" ] || { bad "supplies left on after unbind $n"; return; }
        p "echo serial0-0 > $b/bind" >/dev/null || { bad "bind $n"; return; }
    done
    [ -z "$(p 'dmesg | grep -E "WARNING|BUG|Oops" || true')" ] || bad "kernel warnings during unbind"
    p "echo wifi > $d/func-on && echo 1 > $d/query" >/dev/null || bad "chip failed after unbind and bind"
    off
    is_idle "after unbind and bind"
}

t_firmware() { # missing, then too short; an image and the patch
    local f how b=/lib/firmware/mediatek/mt6768
    for f in soc1_0_ram_bt_1a_1_hdr.bin soc1_0_patch_mcu_1a_1_hdr.bin; do
        p "cp $b/$f /tmp/good.bin" >/dev/null || bad "cannot save $f"
        for how in "rm $b/$f" "head -c 20 /tmp/good.bin > $b/$f"; do
            p "$how; dmesg -c > /dev/null; echo wifi > $d/func-on" >/dev/null 2>&1 && bad "func-on worked after: $how"
            has "$(p dmesg)" "$f" "error message after: $how"
            is_idle "after: $how"
        done
        p "cp /tmp/good.bin $b/$f; echo wifi > $d/func-on && echo wifi > $d/func-off" >/dev/null || bad "no recovery with a good $f"
    done
}

for t in ${@:-cycles together mute firmware unbind suspend}; do t_$t; done
[ $fail = 0 ] && echo "PASS: connectivity chip"
exit $fail
