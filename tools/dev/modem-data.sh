#!/usr/bin/env bash
# Tests of mobile data, in the test image booted from RAM, with the modem
# registered (check-modem.sh sim net). They cost the owner's data: every byte is
# counted in work/modem-notes/data-used, nothing starts above 15 MB in total, and
# the phone itself cuts the connection at 5 MB per run. No default route: only
# the addresses under test can be reached. Shows no address and no name.
# Usage: modem-data.sh CHECK...
# Checks: name: find the name of the access point, on the phone: the network's
# number is looked up in the public list of this PC (mobile-broadband-provider-
# info) and stays in the phone's memory, as does the name; small: ping, big ping, a name, one small page; more: 100 big pings;
# cycle: COUNT (10) times on and off, with a ping each; crash: the modem crashes
# during pings, then data works again; nap: asleep for SECS (60) while a
# server repeats an answer that it gets no receipt for, which has to wake the
# phone, then pings; quiet: SECS (60) with nothing to do.
cd "$(dirname "$0")/../.."
. tools/dev/phone-lib.sh
. tools/dev/nap-lib.sh
used=work/modem-notes/data-used
limit=15000000
ccci=/sys/kernel/debug/mtk_ccci
fail=0
counting=0	# data is on, or may be

phone() { PHONE_TIMEOUT=${WAIT:-60} tools/dev/phone-sh.py "$1" | tr -d '\r'; }

bad() {
    echo "FAIL: $*" >&2
    fail=1
}

expect() { [ "$2" = "$3" ] || bad "$1: '$3', not '$2'"; }

# What the phone needs in each command: the addresses stay there.
vars='get() { sed -n "s/^$1=//p" /run/lagos-modem/data | grep -v : | head -1; }
    dev=$(get interface); [ -n "$dev" ] || { echo "no interface"; exit 1; }
    dns=$(get dns); [ -n "$dns" ] || { echo "no name server"; exit 1; }; web=$(get web)'

# An old connection's interface may still have the same routes.
# Its counter would write to the same file as the next one.
clean='for pid in $(cat /tmp/watch.pid 2>/dev/null); do kill $pid; done 2>/dev/null; rm -f /tmp/watch.pid
    for dev in $(cd /sys/class/net; ls -d wwan0*); do ip addr flush dev $dev; ip link set $dev down; done 2>/dev/null'

data_on() {
    local total out
    total=$(cat $used 2>/dev/null || echo 0)
    [ "$total" -lt $limit ] || die "$total bytes used already: not starting"
    counting=1
    # The watcher keeps the count, also when the interface goes with the modem.
    out=$(WAIT=200 phone "$clean
        rm -f /tmp/data.cut /tmp/data.bytes; echo 0 >/tmp/data.bytes
        ip route | grep -q '^default' && { echo 'a default route'; exit 1; }
        for i in all default wwan0; do echo 1 >/proc/sys/net/ipv6/conf/\$i/disable_ipv6; done
        head -1 /run/lagos-modem/apn 2>/dev/null | grep -q . || { echo 'no name: run the check name first'; exit 1; }
        head -1 /run/lagos-modem/apn | /tmp/lagos-modem-at data-on || exit 1
        ip=\$(sed -n 's/^ipv4=//p' /run/lagos-modem/data); [ -n \"\$ip\" ] || { echo 'no IPv4'; exit 1; }
        $vars
        echo 1 >/proc/sys/net/ipv6/conf/\$dev/disable_ipv6
        ip addr flush dev \$dev; ip addr add \$ip/32 dev \$dev && ip link set \$dev up || exit 1
        ip route add \$dns dev \$dev || exit 1
        cat >/tmp/watch.sh <<'END'
s=/sys/class/net/\$1/statistics
first=\$((\$(cat \$s/rx_bytes) + \$(cat \$s/tx_bytes)))
while now=\$((\$(cat \$s/rx_bytes) + \$(cat \$s/tx_bytes))) 2>/dev/null && [ -d \$s ]; do
    echo \$((now - first)) >/tmp/data.new && mv /tmp/data.new /tmp/data.bytes
    [ \$((now - first)) -lt 5000000 ] || { ip link set \$1 down; echo cut >/tmp/data.cut; }
    usleep 300000
done
END
        rm /tmp/data.bytes
        sh /tmp/watch.sh \$dev >/dev/null 2>&1 </dev/null & echo \$! >/tmp/watch.pid; sleep 1
        [ -s /tmp/data.bytes ] || { echo 'the watcher does not run'; ip link set \$dev down; echo 0 >/tmp/data.bytes; exit 1; }
        # Name servers may ignore pings: they go to a web server.
        for i in 1 2 3; do
            web=\$(nslookup -type=a example.com \$dns 2>/dev/null | sed '1,/^\$/d' | sed -n 's/^Address: *\([0-9.]*\)\$/\1/p' | head -1)
            [ -z \"\$web\" ] || break
        done
        [ -n \"\$web\" ] || { echo 'no answer for a name'; exit 1; }
        ip route add \$web dev \$dev; echo web=\$web >>/run/lagos-modem/data; echo is on")
    if ! grep -qx 'is on' <<<"$out"; then
        bad "data does not get on"
        grep -vE '[0-9]+\.[0-9]+\.[0-9]+|:.*:' <<<"$out"
        data_off
        return 1
    fi
    grep '^data on' <<<"$out"
}

# Prints what this run has used and adds it to the total.
data_off() {
    local run
    counting=0
    run=$(phone "sleep 1; cat /tmp/data.bytes; [ ! -e /tmp/data.cut ] || echo cut")
    [[ "$run" != *cut* ]] || bad "the watcher has cut the connection"
    run=$(head -1 <<<"$run")
    [[ "$run" =~ ^[0-9]+$ ]] || {
        bad "no count: adding 5 MB"
        run=5000000
    }
    echo $(($(cat $used 2>/dev/null || echo 0) + run)) >$used
    echo "used: $run bytes, $(cat $used) in total"
    bytes=$run
    run=$(phone "$clean
        rm -f /tmp/data.bytes
        [ ! -e /dev/wwan0at0 ] || /tmp/lagos-modem-at data-off")
    [ -z "$run" ] || [ "$run" = "data off" ] || bad "the connection does not go: $run"
}

# However this script ends, what it has used is counted.
trap '[ $counting = 0 ] || data_off' EXIT
trap 'exit 130' INT TERM HUP

# pings COUNT SIZE: how many came back
pings() {
    WAIT=$((60 + $1)) phone "$vars
        ping -c $1 -s $2 -W 5 -i ${EVERY:-0.3} \$web | sed -n 's/.* \([0-9]*\) packets received.*/received \1/p; s/^round-trip/round trip/p'"
}

# Every "network name" of the list goes to the phone, so that not even this PC
# learns which one is ours. Tries at most five names.
t_name() {
    local ip server out
    python3 -I - /usr/share/mobile-broadband-provider-info \
        >work/modem-build/names <<'END' || die "no list of access points"
import re, sys
import xml.etree.ElementTree as ET
found = []
# First the names that are for the registration, then those of the other list.
for apn in ET.parse(sys.argv[1] + "/apns-conf.xml").iter("apn"):
    kinds = (apn.get("type") or "default").split(",")
    rank = 0 if "ia" in kinds else 2 if "default" in kinds else None
    if rank is not None:
        found.append((rank, (apn.get("mcc") or "") + (apn.get("mnc") or ""), apn.get("apn") or ""))
for provider in ET.parse(sys.argv[1] + "/serviceproviders.xml").iter("provider"):
    for gsm in provider.iter("gsm"):
        for apn in gsm.iter("apn"):
            use = apn.find("usage")
            if use is None or use.get("type") == "internet":
                for net in gsm.iter("network-id"):
                    found.append((1, net.get("mcc") + net.get("mnc"), apn.get("value")))
for rank, net, name in sorted(found, key=lambda f: f[0]):
    if re.fullmatch(r"[0-9]{5,6}", net) and re.fullmatch(r"[A-Za-z0-9.-]{1,100}", name):
        print(net, name)
END
    ip=$(ip -4 addr | grep -oE '172\.16\.42\.[0-9]+' | grep -v '\.255$' | head -1)
    python3 -I -m http.server 8767 --bind "$ip" -d work/modem-build >/dev/null 2>&1 &
    server=$!
    sleep 1
    out=$(WAIT=900 phone "mkdir -p /run/lagos-modem; chmod 700 /run/lagos-modem; umask 077; cd /run/lagos-modem
        wget -q -O names http://$ip:8767/names || exit 1
        exec 3<>/dev/wwan0at0; (timeout 4 cat <&3 >net) & sleep 1
        printf 'AT+COPS=3,2\\r' >&3; sleep 1; printf 'AT+COPS?\\r' >&3; wait; exec 3>&-
        net=\$(sed -n 's/^+COPS: [0-9],2,\"\([0-9]*\)\".*/\1/p' net); rm net
        [ -n \"\$net\" ] || { echo 'the modem does not name its network'; exit 1; }
        sed -n \"s/^\$net //p\" names | awk '!seen[\$0]++' | head -5 >try; rm names
        echo \"\$(wc -l <try) names\"
        for i in 1 2 3 4 5; do
            sed -n \${i}p try >apn; [ -s apn ] || break
            # The name counts from the registration on.
            { /tmp/lagos-modem-at off; /tmp/lagos-modem-at apn <apn && /tmp/lagos-modem-at sim &&
                /tmp/lagos-modem-at net && /tmp/lagos-modem-at data-on <apn; } | sed \"s/^/\$i: /\"
            [ -e data ] && { echo found; break; }
        done
        rm -f try; [ -e data ] || rm -f apn; /tmp/lagos-modem-at data-off")
    kill $server
    rm -f work/modem-build/names
    grep -E '^([0-9] names|[0-9]: .*|found|the modem .*|data off)$' <<<"$out"
    grep -qx found <<<"$out" || bad "no name that works"
}

t_small() {
    local out
    data_on || return
    out=$(pings 5 56); echo "$out"
    grep -qE '^received [45]$' <<<"$out" || bad "small pings: $out"
    out=$(pings 5 1472); echo "$out"
    grep -qE '^received [45]$' <<<"$out" || bad "big pings: $out"
    out=$(phone "$vars
        wget -T 20 -q -O - --header 'Host: example.com' http://\$web/ | grep -c 'Example Domain'")
    [ "$(tail -1 <<<"$out")" -gt 0 ] 2>/dev/null && echo "page ok" || bad "no page"
    data_off
}

t_more() {
    local out
    data_on || return
    out=$(pings 100 1400); echo "$out"
    [ "$(sed -n 's/^received //p' <<<"$out")" -ge 97 ] 2>/dev/null || bad "of 100 big pings: $out"
    data_off
}

t_cycle() {
    local i out
    for i in $(seq ${COUNT:-10}); do
        data_on || return
        out=$(pings 2 56)
        grep -qE '^received [12]$' <<<"$out" || bad "round $i: $out"
        data_off
        [ $fail = 0 ] || return
    done
}

t_crash() {
    local before
    data_on || return
    before=$(phone 'dmesg | grep -c "modem has crashed"')
    phone "$vars
        (ping -c 40 -s 1000 -i 0.05 \$web >/dev/null 2>&1 &) ; usleep 500000; echo 1 >$ccci/crash; sleep 4" >/dev/null
    data_off
    expect "crash: lines about it" $((before + 1)) "$(phone 'dmesg | grep -c "modem has crashed"')"
    expect "crash: interface" gone "$(phone '[ -e /sys/class/net/wwan0 ] || echo gone')"
    expect "crash: buffers" 0 "$(phone "sed -n 's/^data buffers: //p' $ccci/status")"
    STAY=0 tools/dev/check-modem.sh sim net || bad "crash: not registered again"
    t_small
}

t_nap() {
    local out
    data_on || return
    phone "$vars
        rm -f /tmp/nc.in; mkfifo /tmp/nc.in
        nc \$web 80 </tmp/nc.in >/dev/null 2>&1 &
        exec 4>/tmp/nc.in; sleep 1
        printf 'GET / HTTP/1.1\\r\\nHost: example.com\\r\\n\\r\\n' >&4; ip route del \$web
        (sleep 300 >&4) & echo sent" | grep -qx sent || bad "nap: no connection"
    out=$(phone "grep modem-data /proc/interrupts | awk '{print \$2}'")
    NAP_AGAIN=1 nap "with data on" true ${SECS:-60}
    echo "naps (seconds, result):"
    phone 'cat /tmp/nap.log'
    out=$(($(phone "grep modem-data /proc/interrupts | awk '{print \$2}'") - out))
    echo "data interrupts meanwhile: $out"
    [ "$(phone 'grep -c " ok" /tmp/nap.log')" -ge 2 ] || bad "nap: no packet has woken the phone"
    phone "$vars
        killall nc; rm -f /tmp/nc.in; ip route add \$web dev \$dev" >/dev/null
    out=$(pings 5 56); echo "$out"
    grep -qE '^received [45]$' <<<"$out" || bad "nap: pings after it: $out"
    data_off
}

# Nothing runs, so nothing may be sent. What comes in is not ours to decide.
t_quiet() {
    local tx rx
    data_on || return
    phone "cat /sys/class/net/\$(sed -n 's/^interface=//p' /run/lagos-modem/data)/statistics/tx_packets" >/tmp/quiet.$$
    sleep ${SECS:-60}
    tx=$(phone "cat /sys/class/net/\$(sed -n 's/^interface=//p' /run/lagos-modem/data)/statistics/tx_packets")
    expect "quiet: packets sent" "$(cat /tmp/quiet.$$)" "$tx"
    rm -f /tmp/quiet.$$
    data_off
    [ "$bytes" -lt 20000 ] || bad "quiet: $bytes bytes"
}

[ $# -gt 0 ] || die "usage: modem-data.sh name|small|more|cycle|crash|quiet..."
phone 'echo up' | grep -qx up || die "no shell on the phone: run tools/dev/boot-linux.sh"
for check; do
    declare -F "t_$check" >/dev/null || die "no check '$check'"
    [ $fail = 0 ] && "t_$check"
done
n=$(phone "dmesg | grep -cE 'WARNING|BUG|Oops|Call trace|nobody cared'")
[ "$n" = 0 ] || bad "kernel warnings: ${n:-no answer}"
[ $fail = 0 ] && echo "PASS: mobile data"
exit $fail
