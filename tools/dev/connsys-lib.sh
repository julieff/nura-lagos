# Shared by the phone tests of the Wi-Fi/Bluetooth chip driver. Source it from
# the repository's root; the caller ends with "exit $fail".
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

# hci0 goes down first: with the chip taken from under it, it stays "up" but
# its next command gets no answer.
off() { p "echo N > $d/mute; bt-scan-test down; echo wifi > $d/func-off; echo bt > $d/func-off; true" >/dev/null 2>&1; }
starts() { sed -n 's/^starts: //p' <<<"$1"; }
# The Bluetooth driver starts the chip for a moment when it finds it.
settle() { p "i=0; while [ \$i -lt 15 ] && ! grep -q 'state: off' $d/state; do sleep 1; i=\$((i+1)); done" >/dev/null; }
# The Wi-Fi driver keeps the chip on while it is bound.
p 'w=/sys/bus/platform/drivers/mt6768-wmac; [ ! -e $w/18000000.wifi ] || echo 18000000.wifi > $w/unbind' >/dev/null
off
settle
has "$(state)" 'state: off' "before the test"
idle=$(users); [ "$(wc -l <<<"$idle")" = 3 ] || bad "cannot read the supplies: $idle"
is_idle() {
    has "$(state)" 'state: off' "$1"
    has "$(p 'cat /sys/kernel/debug/pm_genpd/conn/current_state')" '^off' "$1: power domain"
    [ "$(users)" = "$idle" ] || bad "$1: supplies left on: $(users | tr '\n' ';')"
}

# nap NAME CHECK [SECONDS]: suspend to idle (5 s), then run CHECK, all on the phone: USB goes away
# meanwhile, and once came back without passing data. Reconnect it then.
nap() {
    local secs=${3:-5} host; host=$(ip -4 -o route get 172.16.42.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')
    [ -n "$host" ] || { bad "no network to the phone"; return; }
    p "cat > /tmp/nap.sh <<'NAP'
sleep 1
echo s2idle > /sys/power/mem_sleep
t0=\$(cat /sys/class/rtc/rtc0/since_epoch)
echo 0 > /sys/class/rtc/rtc0/wakealarm; echo +$secs > /sys/class/rtc/rtc0/wakealarm
echo mem > /sys/power/state && r=ok || r=failed
slept=\$((\$(cat /sys/class/rtc/rtc0/since_epoch) - t0))
[ \$slept -ge $((secs - 1)) ] || r=\"woke after \$slept s\"
[ \"\$r\" != ok ] || { $2; } || r='chip failed'
usb=lost
for i in 1 2 3 4 5 6 7 8; do ping -c1 -W1 $host && { usb=up; break; }; sleep 1; done
echo \"\$r, usb \$usb\" > /tmp/nap
[ \$usb = up ] || { g=\$(ls -d /sys/kernel/config/usb_gadget/*); u=\$(cat \$g/UDC); echo > \$g/UDC; sleep 1; echo \$u > \$g/UDC; }
NAP
rm -f /tmp/nap; setsid sh /tmp/nap.sh > /dev/null 2>&1 < /dev/null &" >/dev/null || bad "cannot start a suspend"
    sleep $((secs + 3))
    local r i; for i in $(seq 12); do r=$(T=5 timeout 10 tools/dev/phone-sh.py 'cat /tmp/nap 2>/dev/null' 2>/dev/null) && [ -n "$r" ] && break; sleep 2; done
    [[ "$r" == ok,* ]] || bad "suspend $1: ${r:-no answer}"
    [[ "$r" != *lost* ]] || echo "WARNING: suspend $1: the USB network did not come back by itself" >&2
}
