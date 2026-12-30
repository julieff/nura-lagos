# Shared by the phone tests that put the phone to sleep. Source it from the
# repository's root; the caller defines phone() and bad().

# nap NAME CHECK [SECONDS]: suspend to idle (5 s), then run CHECK, all on the
# phone: USB goes away meanwhile, and once came back without passing data.
# Reconnect it then.
nap() {
    local secs=${3:-5} host
    host=$(ip -4 -o route get 172.16.42.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')
    [ -n "$host" ] || {
        bad "no network to the phone"
        return
    }
    phone "cat > /tmp/nap.sh <<'NAP'
sleep 1
echo s2idle > /sys/power/mem_sleep
t0=\$(cat /sys/class/rtc/rtc0/since_epoch)
echo 0 > /sys/class/rtc/rtc0/wakealarm
echo +$secs > /sys/class/rtc/rtc0/wakealarm
echo mem > /sys/power/state && r=ok || r=failed
slept=\$((\$(cat /sys/class/rtc/rtc0/since_epoch) - t0))
[ \$slept -ge $((secs - 1)) ] || r=\"woke after \$slept s\"
[ \"\$r\" != ok ] || { $2; } || r='chip failed'
usb=lost
for i in 1 2 3 4 5 6 7 8; do
    ping -c1 -W1 $host && { usb=up; break; }
    sleep 1
done
echo \"\$r, usb \$usb\" > /tmp/nap
[ \$usb = up ] || {
    gadget=\$(ls -d /sys/kernel/config/usb_gadget/*)
    udc=\$(cat \$gadget/UDC)
    echo > \$gadget/UDC
    sleep 1
    echo \$udc > \$gadget/UDC
}
NAP
rm -f /tmp/nap
setsid sh /tmp/nap.sh > /dev/null 2>&1 < /dev/null &" >/dev/null || bad "cannot start a suspend"
    sleep $((secs + 3))
    local r i
    for i in $(seq 12); do
        r=$(WAIT=5 timeout 10 tools/dev/phone-sh.py 'cat /tmp/nap 2>/dev/null' 2>/dev/null) &&
            [ -n "$r" ] && break
        sleep 2
    done
    [[ "$r" == ok,* ]] || bad "suspend $1: ${r:-no answer}"
    [[ "$r" != *lost* ]] || echo "WARNING: suspend $1: the USB network did not come back by itself" >&2
}
