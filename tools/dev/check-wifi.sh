#!/usr/bin/env bash
# Phone test of Wi-Fi on mainline's mt76 (kernel branch lagos-connsys-wifi), in
# the test image booted from RAM. Usage: check-wifi.sh [CHECK...]
# Prints counts only: no network names, no addresses.
# Not in the default set, as they need wifi-join.sh: join traffic rejoin badpass
cd "$(dirname "$0")/../.."
. tools/dev/connsys-lib.sh
w=/sys/bus/platform/drivers/mt6768-wmac
dt=18000000.wifi

no_warnings() {
    local n; n=$(p "dmesg | grep -cE 'WARNING|BUG|Oops|Call trace'") || true
    [ "${n:-x}" = 0 ] || bad "$1: kernel warnings: $(p "dmesg | grep -E 'WARNING|BUG|Oops' | head -3")"
    p 'dmesg -c > /dev/null' >/dev/null
}
# Bound, and the firmware has answered: setting wlan0 up waits for it.
bind_wifi() {
    T=40 p "[ -e $w/$dt ] || echo $dt > $w/bind; i=0
        until [ -e /sys/class/net/wlan0 ] || [ \$i = 10 ]; do sleep 1; i=\$((i+1)); done
        ip link set wlan0 up" >/dev/null 2>&1 || bad "$1: wlan0 does not come up"
}
reg() { # one of mt76's registers, by offset
    p "m=\$(echo /sys/kernel/debug/ieee80211/phy*/mt76); echo $1 > \$m/regidx && cat \$m/regval"
}

t_register() {
    local phy pages
    bind_wifi register
    phy=$(p 'iw phy')
    has "$phy" 'Band 1:' "register"; has "$phy" 'Band 2:' "register"
    has "$phy" 'VHT Capabilities' "register"
    ! grep -qE 'Supported Channel Width: 160|short GI \(160' <<<"$phy" || bad "register: claims 160 MHz, the chip does 80"
    has "$phy" 'Available Antennas: TX 0x1 RX 0x1' "register"
    has "$(p 'iw reg get')" 'country SK' "register"
    ! grep -q '(0.0 dBm)' <<<"$phy" || bad "register: channels with 0 dBm"
    echo "allowed channels: $(grep -c ' dBm)' <<<"$phy")"
    pages=$(reg 0x6100); [ -n "$pages" ] || { bad "register: no page count"; return; }
    echo "free pages: $(( (pages >> 16) & 0xfff )), shared by all queues: $((pages & 0xfff))"
    # The largest packet takes 24.
    [ $((pages & 0xfff)) -ge 24 ] || bad "register: the queues' fixed parts leave no shared pages"
}

t_unbind() {
    local n
    for n in 1 2 3 4 5; do
        bind_wifi "bind $n"
        p "echo $dt > $w/unbind" >/dev/null || bad "unbind $n"
        settle; is_idle "after unbind $n"
        [ $fail = 0 ] || return
    done
}

t_nofw() {
    local f=/lib/firmware/mediatek/mt6768/WIFI_RAM_CODE_soc1_0_1a_1.bin
    p "echo $dt > $w/unbind; mv $f $f.off; dmesg -c > /dev/null; echo $dt > $w/bind; sleep 2; ip link set wlan0 up 2>/dev/null; true" >/dev/null
    has "$(p 'dmesg | grep "mt6768-wmac.*irmware"')" 'No firmware' "without firmware"
    p "echo $dt > $w/unbind; mv $f.off $f" >/dev/null
    settle; is_idle "after no firmware"
    bind_wifi "with firmware again"
}

# Networks heard per band; which ones is not printed. Arguments go to iw's scan.
heard() {
    T=40 p "iw dev wlan0 scan $* 2>&1" | awk '/^BSS /{n++} $1=="freq:"{if ($2<3000) a++; else b++} /failed/{print > "/dev/stderr"} END{print a+0, b+0}'
}
t_scan() { # listening only
    local i a b; bind_wifi scan; most=0
    for i in 1 2 3; do
        read -r a b <<<"$(heard passive)"; echo "passive scan $i: $a networks at 2.4 GHz, $b at 5 GHz"
        [ $a -gt 0 ] || bad "scan $i: nothing at 2.4 GHz"
        [ $b -gt 0 ] || bad "scan $i: nothing at 5 GHz"
        [ $((a + b)) -le $most ] || most=$((a + b))
    done
}
t_probe() { # an active scan, which transmits
    local a b; t_scan
    read -r a b <<<"$(heard)"; echo "active scan: $a networks at 2.4 GHz, $b at 5 GHz"
    [ $((a + b)) -ge $((most - 2)) ] || bad "active scan: fewer networks than when listening ($most)"
}

# The power limits, as the firmware reports them in its own log: lines of
# "channel limit", one per value, in half dB.
limits() { # region
    T=30 p "m=\$(echo /sys/kernel/debug/ieee80211/phy*/mt76); echo 1 > \$m/fw_debug; dmesg -c > /dev/null
        iw reg set $1; sleep 2; echo 0 > \$m/fw_debug; dmesg -c" |
        sed -n 's/.*PwrLmt Ch=\([0-9]*\),Limit=\([-0-9,]*\),Fg.*/\1,\2/p' |
        awk -F, 'NF==10 {for (i = 2; i <= 10; i++) print $1, $i}'
}
allowed() { # "channel limit" from the kernel's list, in half dB
    p 'iw phy' | sed -n 's/.*MHz \[\([0-9]*\)\] (\([0-9]*\)\.[0-9]* dBm).*/\1 \2/p' | awk '{print $1, 2 * $2}'
}
t_power() { # nothing transmits before this has passed
    local r l a n; bind_wifi power
    p 'iw reg set 00; sleep 1' >/dev/null	# only a change makes the driver send them
    for r in US SK; do
        l=$(limits $r); a=$(allowed)
        n=$(cut -d' ' -f1 <<<"$l" | sort -u | wc -l)
        echo "$r: the firmware has limits for $n channels, the kernel allows $(wc -l <<<"$a")"
        # All that the driver sends, less 50, which only a 160 MHz channel uses.
        [ "$n" = 60 ] || bad "power $r: limits for $n of 60 channels"
        # each allowed channel: a limit, neither above the kernel's nor zero
        awk -v r=$r 'NR==FNR {max[$1] = $2; next}
            $1 in max {seen[$1] = 1; if ($2 > max[$1] && $2 > 0) {print "FAIL: power " r ": channel " $1 " " $2 " above " max[$1]; e = 1}
                if ($2 <= 0) {print "FAIL: power " r ": channel " $1 " has " $2; e = 1}}
            END {for (c in max) if (!(c in seen)) {print "FAIL: power " r ": no limit for channel " c; e = 1}; exit e}' \
            <(echo "$a") <(echo "$l") >&2 || fail=1
        eval "l_$r=\$(grep '^1 ' <<<\"\$l\" | sort -u)"
    done
    echo "channel 1, half dB: US ${l_US#1 }, SK ${l_SK#1 }"
    [ "$l_US" != "$l_SK" ] || bad "power: the limits do not follow the region"
    [ "$l_SK" = "1 40" ] || bad "power: channel 1 in SK is not 20 dBm: $l_SK"
}

# Joining needs the network's name and password on the phone: wifi-join.sh.
leave() { p 'killall wpa_supplicant udhcpc 2>/dev/null; sleep 1; ip addr flush dev wlan0; true' >/dev/null; }
# start_wpa BAND [sed script for the configuration]: BAND is 2, 5 or any
start_wpa() {
    local list= add=
    [ $1 != 2 ] || list=$(seq -s' ' 2412 5 2472)
    [ $1 != 5 ] || list="$(seq -s' ' 5180 20 5320) $(seq -s' ' 5500 20 5720) $(seq -s' ' 5745 20 5825)"
    [ -z "$list" ] || add="/^network/a scan_freq=$list\\nfreq_list=$list"
    p "umask 077; { echo ctrl_interface=/tmp/wpa; echo country=SK; sed -e '$add' -e '${2:-}' /tmp/wifi.conf; } > /tmp/wpa.conf
        (setsid wpa_supplicant -i wlan0 -c /tmp/wpa.conf > /tmp/wpa.log 2>&1 < /dev/null &); sleep 1; pidof wpa_supplicant" >/dev/null ||
        bad "wpa_supplicant does not start"
}
wpa() { p "wpa_cli -p /tmp/wpa -i wlan0 status" | sed -n "s/^$1=//p"; }
router() { p "ip route | sed -n 's/^default via \([0-9.]*\) dev wlan0.*/\1/p'"; }
phone_ip() { p "ip -4 addr show wlan0" | sed -n 's/.*inet \([0-9.]*\).*/\1/p'; }
# up BAND NAME SECONDS: connected, with an address, within that time
up() {
    local t0=$SECONDS
    start_wpa $1
    T=$(($3 + 10)) p "cat > /tmp/dhcp.sh <<'END'
#!/bin/sh
[ \$1 != bound ] || { ip addr flush dev wlan0; ip addr add \$ip/\$mask dev wlan0; ip route add default via \${router%% *} dev wlan0 metric 700; }
END
        chmod +x /tmp/dhcp.sh; i=0
        until wpa_cli -p /tmp/wpa -i wlan0 status 2>/dev/null | grep -q wpa_state=COMPLETED; do sleep 1; i=\$((i+1)); [ \$i -lt $3 ] || exit 1; done
        udhcpc -i wlan0 -s /tmp/dhcp.sh -n -q -t 8 -T 1 2>&1 >/dev/null" >/dev/null 2>&1
    if [ -z "$(phone_ip)" ]; then
        bad "$2: not connected after $((SECONDS - t0)) s, state: $(wpa wpa_state)"; return 1
    fi
    echo "$2: connected in about $((SECONDS - t0)) s, $(wpa freq) MHz, $(wpa key_mgmt)"
}
# here CHECK: every run of this script starts with the driver unbound
here() {
    p '[ -s /tmp/wifi.conf ]' >/dev/null || { bad "no network given: run tools/dev/wifi-join.sh"; exit 1; }
    p '[ -e /sys/class/net/wlan0 ]' >/dev/null || bind_wifi $1
}
t_join() {
    local b; here join
    for b in 2 5; do leave; up $b "join at $b GHz" 20; done
}
t_traffic() { # with this computer, over the local network; checksums must agree
    local ip r sum f; here traffic; [ -n "$(phone_ip)" ] || up ${BAND:-5} "join for traffic" 20; ip=$(phone_ip); r=$(router); f=$(mktemp); 
    [ -n "$ip" ] || { bad "traffic: not connected"; return; }
    r=$(T=40 p "ping -c 100 -i 0.1 -W 1 -q $r" | sed -n 's/.* \([0-9]*\) packets received.*/\1/p')
    echo "router: ${r:-0} of 100 pings answered"
    [ "${r:-0}" -ge 98 ] || bad "traffic: only ${r:-0} of 100 pings"
    head -c ${MB:-40}000000 /dev/urandom > $f; sum=$(sha256sum < $f | cut -c1-64)
    p '(nc -l -p 5600 > /tmp/data &); sleep 1; true' >/dev/null
    speed "download" timeout 60 nc -N $ip 5600 < $f
    [ "$(p 'sleep 1; sha256sum < /tmp/data' | cut -c1-64)" = "$sum" ] || bad "traffic: download damaged or cut short"
    p '(nc -l -p 5601 < /tmp/data &); sleep 1; true' >/dev/null
    speed "upload" timeout 60 nc -d $ip 5601 > $f
    [ "$(sha256sum < $f | cut -c1-64)" = "$sum" ] || bad "traffic: upload damaged or cut short"
    rm -f $f; p 'rm -f /tmp/data' >/dev/null
}
speed() { # name, command
    local n=$1 a; shift; a=$(date +%s%N); "$@"
    echo "$n: $(( ${MB:-40} * 8000 / (($(date +%s%N) - a) / 1000000 + 1) )) Mbit/s" >&2
}
t_rejoin() {
    local i; here rejoin
    for i in 1 2 3 4 5; do leave; up any "rejoin $i" 15 || return; done
}
t_badpass() {
    here badpass; leave; start_wpa any 's/^[[:space:]]*psk=.*/psk="not-the-password"/'
    p 'grep -q not-the-password /tmp/wpa.conf' >/dev/null || bad "wrong password: not set, the check proves nothing"
    T=40 p 'i=0; until grep -q WRONG_KEY /tmp/wpa.log; do sleep 1; i=$((i+1)); [ $i -lt 30 ] || exit 1; done' >/dev/null ||
        bad "wrong password: no failure reported within 30 s"
    [ "$(wpa wpa_state)" != COMPLETED ] || bad "wrong password: connected"
    leave; up any "after a wrong password" 20
}

for t in ${@:-register unbind nofw power probe}; do
    t_$t
    no_warnings "$t"
done
[ $fail = 0 ] && echo "PASS: Wi-Fi"
exit $fail
