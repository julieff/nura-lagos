#!/usr/bin/env bash
# Assert that Bluetooth works through the kernel's own driver, on the phone.
# Needs a running CONNSYS=mainline test image (tools/dev/boot-linux.sh) and
# something that advertises nearby. Takes about 7 minutes, 3 of them asleep.
# Usage: check-bluetooth.sh [address|scan|cycles|loop|wifi|fail|mute|unbind|suspend]...   (default: all)
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/connsys-lib.sh
p 'dmesg > /tmp/dmesg.before; dmesg -c' >/dev/null	# only what happens from here on counts
addr=02:00:00:00:00:01
hci() { p "bt-scan-test $1 2>&1"; }
heard() { # name: a scan hears something
    local s; s=$(p 'bt-scan-test 6 2>&1')
    grep -qE '^[1-9][0-9]* advertising reports' <<<"$s" || bad "$1: heard nothing: $(tail -1 <<<"$s")"
}
setup() { # give the address, unless it is set
    T=40 p "lagos-btaddr $addr 2>&1" >/tmp/btaddr.$$ || bad "${1:-setup}: $(cat /tmp/btaddr.$$)"
    rm -f /tmp/btaddr.$$
}
# Report the kernel's warnings since the last call, then forget them.
no_warnings() { # name
    local w; w=$(p 'dmesg | grep -E "WARNING:|BUG:|Oops|Call trace"; echo "end of log"; dmesg -c > /dev/null')
    [ "$w" = "end of log" ] || bad "$1: kernel warnings: $(head -3 <<<"${w:-no answer}")"
}
overruns() { p "cat /proc/tty/driver/serial_8250" | sed -n 's/.*MediaTek BTIF .* oe:\([0-9]*\).*/\1/p'; }
driver() { p 'ls -d /sys/bus/serial/drivers/mtk-consys*/serial0-0' | sed 's,/serial0-0$,,'; }
rebind() { # driver dir: a fresh hci0, not yet configured
    T=40 p "echo serial0-0 > $1/unbind; [ ! -e /sys/class/bluetooth/hci0 ] && echo serial0-0 > $1/bind &&
        (i=0; while ! bt-scan-test state 2>/dev/null | grep -q raw; do sleep 1; i=\$((i+1)); [ \$i -lt 15 ] || exit 1; done)" >/dev/null
}

t_address() {
    local b s; b=$(driver); [ -n "$b" ] || { bad "the chip driver is not bound"; return; }
    p '[ -e /sys/class/bluetooth/hci0 ]' >/dev/null || { bad "address: the kernel has no hci0"; return; }
    rebind "$b" || { bad "address: no unconfigured hci0: $(hci state)"; return; }
    settle; is_idle "hci0 without an address"
    T=40 p "lagos-btaddr $addr 2>&1" >/dev/null || { bad "address: lagos-btaddr failed"; return; }
    s=$(hci state); [[ $s == up || $s == down ]] || bad "address: hci0 is '$s' afterwards"
    p "lagos-btaddr $addr" >/dev/null || bad "address: setting it twice fails"
    p "lagos-btaddr 02:00:00:00:00:02" >/dev/null 2>&1 && bad "address: another one was accepted silently"
}

t_scan() { hci up >/dev/null; heard scan; }

t_cycles() {
    local i s
    for i in 1 2 3 4 5 6 7 8 9 10; do
        s=$(hci down) && [ "$s" = down ] || { bad "cycle $i: down: $s"; return; }
        is_idle "cycle $i"
        s=$(hci up) && [ "$s" = up ] || { bad "cycle $i: up: $s"; return; }
    done
    heard "after ten cycles"
}

judge() { # name, output of bt-loop-test
    local rate; rate=$(sed -n 's/^mode loopback kbit\/s \([0-9]*\) .*/\1/p' <<<"$2")
    echo "$1: $(tail -1 <<<"$2")"
    has "$2" ' lost 0 damaged 0$' "$1"
    if [ -n "$rate" ]; then
        [ "$rate" -ge "${3:-1000}" ] || bad "$1: only $rate kbit/s"
    else
        echo "WARNING: $1: no loopback, so the speed is unknown: $(grep 'no loopback' <<<"$2")" >&2
    fi
}

t_loop() {
    local before out; before=$(overruns)
    out=$(p 'bt-loop-test 10 2>&1')
    judge loop "$out"
    [ "$(overruns)" = "$before" ] || bad "loop: overruns went from '$before' to '$(overruns)'"
    p 'grep -q "MediaTek BTIF" /proc/tty/driver/serial_8250' >/dev/null || bad "loop: cannot read the overruns"
    hci up >/dev/null; heard "after the loop"
}

t_wifi() { # the other radio goes on and off meanwhile
    local out
    out=$(T=60 p "bt-loop-test 20 > /tmp/loop 2>&1 & l=\$!; sleep 2; r=ok
        for i in 1 2 3 4 5; do echo wifi > $d/func-on && echo 1 > $d/query && echo wifi > $d/func-off || r=failed; sleep 1; done
        wait \$l; cat /tmp/loop; echo wifi \$r")
    has "$out" '^wifi ok$' "wifi during the loop"
    judge "with wifi" "$(grep -v '^wifi ' <<<"$out")" 500
}

t_fail() {
    hci up >/dev/null
    local n; n=$(starts "$(state)")
    p "echo 1 > $d/fail" >/dev/null || bad "fail: cannot make the chip fail"
    T=40 p "(i=0; while [ \$(sed -n 's/^starts: //p' $d/state) = $n ] || [ \"\$(bt-scan-test state)\" != up ]; do sleep 1; i=\$((i+1)); [ \$i -lt 20 ] || exit 1; done)" >/dev/null ||
        bad "fail: hci0 did not come back: $(hci state)"
    heard "after a failure"
}

t_mute() {
    local s; hci up >/dev/null
    p "echo Y > $d/mute" >/dev/null
    s=$(T=15 p 'bt-scan-test down 2>&1') && [ "$s" = down ] || bad "mute: down: ${s:-no answer in 15 s}"
    p "echo N > $d/mute" >/dev/null
    settle; is_idle "after a silent down"
    s=$(hci up); [ "$s" = up ] || bad "mute: up afterwards: $s"
    heard "after a silent chip"
}

t_unbind() {
    local b n; b=$(driver); [ -n "$b" ] || { bad "the chip driver is not bound"; return; }
    for n in 1 3 5 7 9; do
        # Data must be flowing until then: the port's count grows, and the test ends with 4, "hci0 is gone".
        T=40 p "tx() { sed -n 's/.*BTIF.* tx:\([0-9]*\).*/\1/p' /proc/tty/driver/serial_8250; }
            bt-loop-test 8 > /dev/null 2>&1 & l=\$!; sleep 1.$n; a=\$(tx); sleep 1; b=\$(tx); echo serial0-0 > $b/unbind; wait \$l; r=\$?
            [ \$r = 4 ] && [ \$((b - a)) -gt 100000 ] && [ ! -e /sys/class/bluetooth/hci0 ]" >/dev/null || bad "unbind $n: no data was flowing, or hci0 stayed"
        [ "$(users)" = "$idle" ] || { bad "supplies left on after unbind $n"; return; }
        p "echo serial0-0 > $b/bind" >/dev/null || { bad "bind $n"; return; }
        setup "after unbind $n"
    done
    hci up >/dev/null; heard "after unbind and bind"
}

t_suspend() {
    local n; hci up >/dev/null; n=$(starts "$(state)")
    nap "with hci0 up" "bt-scan-test state | grep -q up"
    heard "after 5 s asleep"
    nap "for 3 minutes" "bt-scan-test state | grep -q up" 180
    heard "after 3 minutes asleep"
    [ "$(starts "$(state)")" = "$n" ] || bad "the chip was started again by a suspend"
}

for t in ${@:-address scan cycles loop wifi fail mute unbind suspend}; do
    [ $t = address ] || setup "before $t"
    t_$t
    no_warnings "$t"
done
hci down >/dev/null
is_idle "at the end"
no_warnings "at the end"
[ $fail = 0 ] && echo "PASS: Bluetooth"
exit $fail
