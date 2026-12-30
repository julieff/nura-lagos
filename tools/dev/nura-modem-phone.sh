#!/bin/sh
# The part of check-nura-modem.sh that runs on the phone, as root and on its
# own, so that sleep and a lost USB network do not end it. Prints states,
# counts and results, never a name, a number or an address.
# Usage: nura-modem-phone.sh CHECK... (the access point's name in $dir/apn)
dir=/run/lagos-check
con=lagos-check
limit=5000000	# bytes per run
port=wwan0at0
fail=0
watcher=

bad() { echo "FAIL: $*"; fail=1; }
mm() { mmcli -m any --output-keyvalue 2>/dev/null | sed -n "s/^$1 *: *//p"; }

# until SECONDS COMMAND...
until_ok() {
    end=$(($(date +%s) + $1)); shift
    until "$@"; do [ "$(date +%s)" -lt $end ] || return 1; sleep 1; done
}
home() { [ "$(mm modem.3gpp.registration-state)" = home ]; }

t_state() {
    systemctl -q is-active lagos-modem || bad "the file service does not run"
    systemctl -q is-active ModemManager || bad "ModemManager does not run"
    exe=$(readlink "/proc/$(systemctl show -P MainPID ModemManager)/exe")
    [ "$exe" = /usr/lib/motorola-lagos-modemmanager/ModemManager ] || bad "ModemManager is '${exe:-not running}'"
    [ "$(stat -c %a:%U /var/lib/lagos-modem/files)" = 700:root ] || bad "others can read the modem's files"
    n=$(mmcli -L 2>/dev/null | grep -c /Modem/)
    [ "$n" = 1 ] || { bad "$n modems"; return; }
    echo "state $(mm modem.generic.state), lock $(mm modem.generic.unlock-required), network $(mm modem.3gpp.registration-state), by $(mm 'modem.generic.access-technologies.value\[1\]')"
    case $(mm modem.generic.sim) in */SIM/*) ;; *) bad "no SIM" ;; esac
    until_ok 60 home || bad "not registered at home"
    busctl introspect org.freedesktop.ModemManager1 "$(mm modem.dbus-path)" 2>/dev/null |
        grep -q '^org.freedesktop.ModemManager1.Modem.Voice ' && bad "calls are offered, but have no sound"
    busctl introspect org.freedesktop.ModemManager1 "$(mm modem.dbus-path)" 2>/dev/null |
        grep -q '^org.freedesktop.ModemManager1.Modem.Messaging ' || bad "no SMS"
    n=$(dmesg | grep -cE 'WARNING|BUG|Oops|Call trace|nobody cared')
    [ "$n" = 0 ] || bad "$n kernel warnings"
}

# Everything received and sent since the start, over all interfaces it had
watch() {
    total=0 last=0 old=
    while :; do
        i=$(cat $dir/if 2>/dev/null)
        now=$(($(cat "/sys/class/net/$i/statistics/rx_bytes") + $(cat "/sys/class/net/$i/statistics/tx_bytes"))) 2>/dev/null || now=0
        # A new interface, or the counter of one made again, starts at 0.
        [ "$i" = "$old" ] && [ "$now" -ge "$last" ] || last=0
        total=$((total + now - last)) last=$now old=$i
        echo $total >$dir/bytes.new && mv $dir/bytes.new $dir/bytes
        [ $total -lt $limit ] || { nmcli -w 20 connection down $con; echo cut >$dir/cut; exit; } >/dev/null 2>&1
        sleep 0.3
    done
}

data_on() {
    ip route | grep -q '^default.* dev wwan' && { bad "a default route over the modem"; return 1; }
    [ ! -e $dir/cut ] || { bad "the watcher has cut the connection"; return 1; }
    nmcli -w 100 connection up $con >/dev/null 2>&1 || { bad "no connection"; return 1; }
    data_routes
}

# After every start of the connection: its interface, and routes for the test
data_routes() {
    bearer=$(mmcli -m any --output-keyvalue | sed -n 's/^modem.generic.bearers.value.*: *//p' | tail -1)
    keys=$(mmcli -b "$bearer" --output-keyvalue)
    if=$(echo "$keys" | sed -n 's/^bearer.status.interface *: *//p')
    dns=$(echo "$keys" | sed -n 's/^bearer.ipv4-config.dns.value.1. *: *//p')
    echo "$if" >$dir/if
    [ -n "$watcher" ] || { watch & watcher=$!; }
    [ -e "/sys/class/net/$if" ] && [ -n "$dns" ] || { bad "no interface or no name server"; return 1; }
    ip route | grep -q '^default.* dev wwan' && { bad "a default route over the modem"; data_off; return 1; }
    ip route replace "$dns" dev "$if"
    [ -n "$web" ] || for i in 1 2 3; do
        web=$(nslookup -type=a example.com "$dns" 2>/dev/null | sed '1,/^$/d' |
            sed -n 's/^Address\( [0-9]*\)\?: *\([0-9.]*\)$/\2/p' | head -1)
        [ -z "$web" ] || break
    done
    [ -n "$web" ] || { bad "no answer for a name"; data_off; return 1; }
    ip route replace "$web" dev "$if"
}

data_off() {
    nmcli -w 30 connection down $con >/dev/null 2>&1 || bad "the connection does not go"
}

# pings COUNT SIZE LEAST
pings() {
    n=$(ping -c "$1" -s "$2" -W 5 -i 0.3 "$web" | sed -n 's/.* \([0-9]*\) \(packets \)\?received.*/\1/p')
    echo "pings of $2 bytes: ${n:-0} of $1"
    [ "${n:-0}" -ge "$3" ] || bad "pings: ${n:-0} of $1"
}

t_data() {
    data_on || return
    wget -T 20 -q -O - --header 'Host: example.com' "http://$web/" | grep -q 'Example Domain' || bad "no page"
    pings 100 1400 97
    data_off
}

t_cycle() {
    for round in 1 2 3 4 5 6 7 8 9 10 11 12; do
        data_on || return
        pings 2 56 1
        data_off
        [ $fail = 0 ] || { echo "in round $round"; return; }
    done
    echo "12 connections"
}

other_modem() { p=$(mm modem.dbus-path); [ -n "$p" ] && [ "$p" != "$before" ]; }
t_crash() {
    before=$(mm modem.dbus-path)
    data_on || return
    began=$(date +%s)
    echo 1 >/sys/kernel/debug/mtk_ccci/crash
    until_ok 90 other_modem || { bad "no new modem after the crash"; return; }
    until_ok 90 home || { bad "not registered again"; return; }
    data_on || return
    pings 5 56 4
    echo "data again after $(($(date +%s) - began)) s"
    [ $(($(date +%s) - began)) -le 90 ] || bad "that is more than 90 s"
    data_off
}

# A server repeats an answer that it gets no receipt for: that has to wake us.
# The numbers of the phone and the SIM must not be in the journal. (The access
# point's name may: it is public, and Nura's MMS program writes it there.)
private() {
    {
        mm modem.3gpp.imei
        mmcli -i "$(mm modem.generic.sim)" --output-keyvalue 2>/dev/null |
            sed -n 's/^sim\.properties\.\(imsi\|iccid\) *: *//p'
    } | grep -E '^[0-9A-Fa-f]{14,}$' >$dir/numbers
    n=$(wc -l <$dir/numbers)
    [ "$n" = 3 ] || bad "only $n of 3 private numbers known, cannot search for them"
    [ "$n" = 0 ] || [ "$(journalctl -b --no-pager | grep -cFf $dir/numbers)" = 0 ] ||
        bad "a private number is in the journal"
    rm -f $dir/numbers
}

connected() { [ "$(nmcli -g GENERAL.STATE connection show $con 2>/dev/null)" = activated ]; }

# NetworkManager ends mobile data before the phone sleeps, with any modem, and
# starts it again afterwards if it may connect by itself.
t_nap() {
    data_on || return
    nmcli connection modify --temporary $con connection.autoconnect yes || { bad "cannot allow it to connect"; return; }
    naps=$(cat /sys/power/suspend_stats/success)
    rtc=/sys/class/rtc/rtc0
    began=$(cat $rtc/since_epoch) tries=0
    while left=$((began + 180 - $(cat $rtc/since_epoch))) && [ $left -gt 5 ] && [ $tries -lt 60 ]; do
        tries=$((tries + 1))
        echo 0 >$rtc/wakealarm
        echo +$left >$rtc/wakealarm
        systemctl suspend -i
        sleep 3
    done
    echo 0 >$rtc/wakealarm
    naps=$(($(cat /sys/power/suspend_stats/success) - naps))
    echo "slept $naps times in $(($(cat $rtc/since_epoch) - began)) s"
    [ $naps -ge 1 ] || bad "the phone did not sleep"
    woke=$(date +%s)
    until_ok 60 home || bad "not registered after it"
    if until_ok 60 connected; then
        echo "data again after $(($(date +%s) - woke)) s"
        data_routes && pings 5 56 4
    else
        bad "data does not come back"
    fi
    nmcli connection modify --temporary $con connection.autoconnect no
    connected && data_off
}

t_quiet() {
    data_on || return
    sleep 5
    sent=$(cat "/sys/class/net/$if/statistics/tx_packets")
    sleep 300
    sent=$(($(cat "/sys/class/net/$if/statistics/tx_packets") - sent))
    echo "sent in 5 minutes: $sent packets"
    [ $sent = 0 ] || bad "something uses mobile data"
    data_off
}

rm -f $dir/bytes $dir/cut $dir/if $dir/numbers
if [ -s $dir/apn ]; then
    # Not saved, never by itself, no default route, not abroad
    nmcli connection add save no type gsm con-name $con ifname '*' gsm.apn "$(cat $dir/apn)" \
        gsm.home-only yes connection.autoconnect no ipv4.never-default yes \
        ipv4.ignore-auto-dns yes ipv6.method disabled >/dev/null || bad "cannot make a connection"
fi
for check; do [ $fail = 1 ] || { echo "== $check"; "t_$check"; }; done
if [ -s $dir/apn ]; then
    sleep 1
    [ -z "$watcher" ] || kill $watcher 2>/dev/null
    nmcli connection delete $con >/dev/null 2>&1
    [ ! -e $dir/cut ] || bad "the watcher has cut the connection"
    rm -f $dir/apn
    echo "used $(cat $dir/bytes 2>/dev/null || echo 0) bytes"
fi
private
[ $fail = 0 ] && echo "PASS: modem in Nura" || echo "end: failed"
