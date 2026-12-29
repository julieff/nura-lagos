#!/usr/bin/env bash
# Assert that Bluetooth works through the kernel's own driver, on the phone.
# Needs a running CONNSYS=mainline test image (tools/dev/boot-linux.sh) and
# something that advertises nearby. Takes about 7 minutes, 3 of them asleep.
# Usage: check-bluetooth.sh [CHECK]...   (default: all of them)
# Checks: address|scan|cycles|loop|wifi|fail|mute|unbind|suspend
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/connsys-lib.sh
phone 'dmesg > /tmp/dmesg.before; dmesg -c' >/dev/null # only what happens from here on counts
addr=02:00:00:00:00:01

hci() { phone "bt-scan-test $1 2>&1"; }

# heard: name: a scan hears something
heard() {
    local result
    result=$(phone 'bt-scan-test 6 2>&1')
    grep -qE '^[1-9][0-9]* advertising reports' <<<"$result" ||
        bad "$1: heard nothing: $(tail -1 <<<"$result")"
}

# setup: give the address, unless it is set
setup() {
    WAIT=40 phone "lagos-btaddr $addr 2>&1" >/tmp/btaddr.$$ ||
        bad "${1:-setup}: $(cat /tmp/btaddr.$$)"
    rm -f /tmp/btaddr.$$
}

# Report the kernel's warnings since the last call, then forget them.
# no_warnings: name
no_warnings() {
    local warnings
    warnings=$(phone '
        dmesg | grep -E "WARNING:|BUG:|Oops|Call trace"
        echo "end of log"
        dmesg -c >/dev/null')
    [ "$warnings" = "end of log" ] ||
        bad "$1: kernel warnings: $(head -3 <<<"${warnings:-no answer}")"
}

overruns() {
    phone "cat /proc/tty/driver/serial_8250" | sed -n 's/.*MediaTek BTIF .* oe:\([0-9]*\).*/\1/p'
}

driver() {
    phone 'ls -d /sys/bus/serial/drivers/mtk-consys*/serial0-0' | sed 's,/serial0-0$,,'
}

# rebind: driver dir: a fresh hci0, not yet configured
rebind() {
    WAIT=40 phone "
        echo serial0-0 >$1/unbind
        [ ! -e /sys/class/bluetooth/hci0 ] && echo serial0-0 >$1/bind &&
            (
                i=0
                while ! bt-scan-test state 2>/dev/null | grep -q raw; do
                    sleep 1
                    i=\$((i + 1))
                    [ \$i -lt 15 ] || exit 1
                done
            )" >/dev/null
}

t_address() {
    local driver_dir hci_state
    driver_dir=$(driver)
    [ -n "$driver_dir" ] || {
        bad "the chip driver is not bound"
        return
    }
    phone '[ -e /sys/class/bluetooth/hci0 ]' >/dev/null || {
        bad "address: the kernel has no hci0"
        return
    }
    rebind "$driver_dir" || {
        bad "address: no unconfigured hci0: $(hci state)"
        return
    }
    settle
    is_idle "hci0 without an address"
    WAIT=40 phone "lagos-btaddr $addr 2>&1" >/dev/null || {
        bad "address: lagos-btaddr failed"
        return
    }
    hci_state=$(hci state)
    [[ $hci_state == up || $hci_state == down ]] || bad "address: hci0 is '$hci_state' afterwards"
    phone "lagos-btaddr $addr" >/dev/null || bad "address: setting it twice fails"
    phone "lagos-btaddr 02:00:00:00:00:02" >/dev/null 2>&1 &&
        bad "address: another one was accepted silently"
}

t_scan() {
    hci up >/dev/null
    heard scan
}

t_cycles() {
    local i result
    for i in 1 2 3 4 5 6 7 8 9 10; do
        result=$(hci down) && [ "$result" = down ] || {
            bad "cycle $i: down: $result"
            return
        }
        is_idle "cycle $i"
        result=$(hci up) && [ "$result" = up ] || {
            bad "cycle $i: up: $result"
            return
        }
    done
    heard "after ten cycles"
}

# judge: name, output of bt-loop-test
judge() {
    local rate
    rate=$(sed -n 's/^mode loopback kbit\/s \([0-9]*\) .*/\1/p' <<<"$2")
    echo "$1: $(tail -1 <<<"$2")"
    has "$2" ' lost 0 damaged 0$' "$1"
    if [ -n "$rate" ]; then
        [ "$rate" -ge "${3:-1000}" ] || bad "$1: only $rate kbit/s"
    else
        echo "WARNING: $1: no loopback, so the speed is unknown: $(grep 'no loopback' <<<"$2")" >&2
    fi
}

t_loop() {
    local before out
    before=$(overruns)
    out=$(phone 'bt-loop-test 10 2>&1')
    judge loop "$out"
    [ "$(overruns)" = "$before" ] || bad "loop: overruns went from '$before' to '$(overruns)'"
    phone 'grep -q "MediaTek BTIF" /proc/tty/driver/serial_8250' >/dev/null ||
        bad "loop: cannot read the overruns"
    hci up >/dev/null
    heard "after the loop"
}

# t_wifi: the other radio goes on and off meanwhile
t_wifi() {
    local out
    out=$(WAIT=60 phone "
        bt-loop-test 20 >/tmp/loop 2>&1 &
        l=\$!
        sleep 2
        r=ok
        for i in 1 2 3 4 5; do
            echo wifi >$consys/func-on && echo 1 >$consys/query && echo wifi >$consys/func-off || r=failed
            sleep 1
        done
        wait \$l
        cat /tmp/loop
        echo wifi \$r")
    has "$out" '^wifi ok$' "wifi during the loop"
    judge "with wifi" "$(grep -v '^wifi ' <<<"$out")" 500
}

t_fail() {
    hci up >/dev/null
    local starts_before
    starts_before=$(starts "$(state)")
    phone "echo 1 > $consys/fail" >/dev/null || bad "fail: cannot make the chip fail"
    WAIT=40 phone "
        (
            i=0
            while [ \$(sed -n 's/^starts: //p' $consys/state) = $starts_before ] ||
                [ \"\$(bt-scan-test state)\" != up ]; do
                sleep 1
                i=\$((i + 1))
                [ \$i -lt 20 ] || exit 1
            done
        )" >/dev/null ||
        bad "fail: hci0 did not come back: $(hci state)"
    heard "after a failure"
}

t_mute() {
    local result
    hci up >/dev/null
    phone "echo Y > $consys/mute" >/dev/null
    result=$(WAIT=15 phone 'bt-scan-test down 2>&1') && [ "$result" = down ] ||
        bad "mute: down: ${result:-no answer in 15 s}"
    phone "echo N > $consys/mute" >/dev/null
    settle
    is_idle "after a silent down"
    result=$(hci up)
    [ "$result" = up ] || bad "mute: up afterwards: $result"
    heard "after a silent chip"
}

t_unbind() {
    local driver_dir tenth
    driver_dir=$(driver)
    [ -n "$driver_dir" ] || {
        bad "the chip driver is not bound"
        return
    }
    for tenth in 1 3 5 7 9; do
        # Data must be flowing until then: the port's count grows, and the test
        # ends with 4, "hci0 is gone".
        WAIT=40 phone "
            tx() {
                sed -n 's/.*BTIF.* tx:\([0-9]*\).*/\1/p' /proc/tty/driver/serial_8250
            }
            bt-loop-test 8 >/dev/null 2>&1 &
            l=\$!
            sleep 1.$tenth
            a=\$(tx)
            sleep 1
            b=\$(tx)
            echo serial0-0 >$driver_dir/unbind
            wait \$l
            r=\$?
            [ \$r = 4 ] && [ \$((b - a)) -gt 100000 ] && [ ! -e /sys/class/bluetooth/hci0 ]" >/dev/null ||
            bad "unbind $tenth: no data was flowing, or hci0 stayed"
        [ "$(users)" = "$idle" ] || {
            bad "supplies left on after unbind $tenth"
            return
        }
        phone "echo serial0-0 > $driver_dir/bind" >/dev/null || {
            bad "bind $tenth"
            return
        }
        setup "after unbind $tenth"
    done
    hci up >/dev/null
    heard "after unbind and bind"
}

t_suspend() {
    local starts_before
    hci up >/dev/null
    starts_before=$(starts "$(state)")
    nap "with hci0 up" "bt-scan-test state | grep -q up"
    heard "after 5 s asleep"
    nap "for 3 minutes" "bt-scan-test state | grep -q up" 180
    heard "after 3 minutes asleep"
    [ "$(starts "$(state)")" = "$starts_before" ] || bad "the chip was started again by a suspend"
}

for check in ${@:-address scan cycles loop wifi fail mute unbind suspend}; do
    [ $check = address ] || setup "before $check"
    t_$check
    no_warnings "$check"
done
hci down >/dev/null
is_idle "at the end"
no_warnings "at the end"
[ $fail = 0 ] && echo "PASS: Bluetooth"
exit $fail
