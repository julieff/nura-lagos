#!/usr/bin/env bash
# Phone test of Wi-Fi on mainline's mt76, in the test image booted from RAM.
# Prints counts only: no network names, no addresses.
# Usage: check-wifi.sh [CHECK...]
# Checks: register unbind nofw power probe (these are the default), scan, and,
# after wifi-join.sh: join traffic rejoin badpass scanping ps suspend fail stall
# stallload giveup dead mute unbindbusy failunbind
cd "$(dirname "$0")/../.."
. tools/dev/connsys-lib.sh
wmac=/sys/bus/platform/drivers/mt6768-wmac
wifi_dev=18000000.wifi
# A test for the phone: connected?
wpa_done="wpa_cli -p /tmp/wpa -i wlan0 status 2>/dev/null | grep -q wpa_state=COMPLETED"

no_warnings() {
    local n
    n=$(phone "dmesg | grep -cE 'WARNING|BUG|Oops|Call trace'") || true
    [ "${n:-x}" = 0 ] ||
        bad "$1: kernel warnings: $(phone "dmesg | grep -E 'WARNING|BUG|Oops' | head -3")"
    phone 'dmesg -c > /dev/null' >/dev/null
}

# Bound, and the firmware has answered: setting wlan0 up waits for it.
bind_wifi() {
    WAIT=40 phone "
        [ -e $wmac/$wifi_dev ] || echo $wifi_dev >$wmac/bind
        i=0
        until [ -e /sys/class/net/wlan0 ] || [ \$i = 10 ]; do
            sleep 1
            i=\$((i + 1))
        done
        ip link set wlan0 up" >/dev/null 2>&1 || bad "$1: wlan0 does not come up"
}

# reg: one of mt76's registers, by offset
reg() {
    phone "m=\$(echo /sys/kernel/debug/ieee80211/phy*/mt76); echo $1 > \$m/regidx && cat \$m/regval"
}

t_register() {
    local phy pages
    bind_wifi register
    phy=$(phone 'iw phy')
    has "$phy" 'Band 1:' "register"
    has "$phy" 'Band 2:' "register"
    has "$phy" 'VHT Capabilities' "register"
    ! grep -qE 'Supported Channel Width: 160|short GI \(160' <<<"$phy" ||
        bad "register: claims 160 MHz, the chip does 80"
    has "$phy" 'Available Antennas: TX 0x1 RX 0x1' "register"
    has "$(phone 'iw reg get')" 'country SK' "register"
    ! grep -q '(0.0 dBm)' <<<"$phy" || bad "register: channels with 0 dBm"
    echo "allowed channels: $(grep -c ' dBm)' <<<"$phy")"
    pages=$(reg 0x6100)
    [ -n "$pages" ] || {
        bad "register: no page count"
        return
    }
    echo "free pages: $(((pages >> 16) & 0xfff)), shared by all queues: $((pages & 0xfff))"
    # The largest packet takes 24.
    [ $((pages & 0xfff)) -ge 24 ] || bad "register: the queues' fixed parts leave no shared pages"
}

t_unbind() {
    local n
    for n in 1 2 3 4 5; do
        bind_wifi "bind $n"
        phone "echo $wifi_dev > $wmac/unbind" >/dev/null || bad "unbind $n"
        settle
        is_idle "after unbind $n"
        [ $fail = 0 ] || return
    done
}

t_nofw() {
    local firmware=/lib/firmware/mediatek/mt6768/WIFI_RAM_CODE_soc1_0_1a_1.bin
    phone "
        echo $wifi_dev >$wmac/unbind
        mv $firmware $firmware.off
        dmesg -c >/dev/null
        echo $wifi_dev >$wmac/bind
        sleep 2
        ip link set wlan0 up 2>/dev/null
        true" >/dev/null
    has "$(phone 'dmesg | grep "mt6768-wmac.*irmware"')" 'No firmware' "without firmware"
    phone "echo $wifi_dev > $wmac/unbind; mv $firmware.off $firmware" >/dev/null
    settle
    is_idle "after no firmware"
    bind_wifi "with firmware again"
}

# Networks heard per band; which ones is not printed. Arguments go to iw's scan.
heard() {
    WAIT=40 phone "iw dev wlan0 scan $* 2>&1" | awk '
        $1 == "freq:" { if ($2 < 3000) at_2ghz++; else at_5ghz++ }
        /failed/ { print > "/dev/stderr" }
        END { print at_2ghz + 0, at_5ghz + 0 }'
}

# t_scan: listening only
t_scan() {
    local i at_2ghz at_5ghz
    bind_wifi scan
    most=0
    for i in 1 2 3; do
        read -r at_2ghz at_5ghz <<<"$(heard passive)"
        echo "passive scan $i: $at_2ghz networks at 2.4 GHz, $at_5ghz at 5 GHz"
        [ $at_2ghz -gt 0 ] || bad "scan $i: nothing at 2.4 GHz"
        [ $at_5ghz -gt 0 ] || bad "scan $i: nothing at 5 GHz"
        [ $((at_2ghz + at_5ghz)) -le $most ] || most=$((at_2ghz + at_5ghz))
    done
}

# t_probe: an active scan, which transmits
t_probe() {
    local at_2ghz at_5ghz
    t_scan
    read -r at_2ghz at_5ghz <<<"$(heard)"
    echo "active scan: $at_2ghz networks at 2.4 GHz, $at_5ghz at 5 GHz"
    [ $((at_2ghz + at_5ghz)) -ge $((most - 2)) ] ||
        bad "active scan: fewer networks than when listening ($most)"
}

# The power limits, as the firmware reports them in its own log: lines of
# "channel limit", one per value, in half dB.
# Printing them can take long: wait until they came and no more do.
# Usage: limits REGION
limits() {
    WAIT=30 phone "
        m=\$(echo /sys/kernel/debug/ieee80211/phy*/mt76)
        echo 1 >\$m/fw_debug
        dmesg -c >/dev/null
        iw reg set $1
        sleep 2
        o=
        i=0
        while [ \$i -lt 20 ]; do
            n=\$(dmesg | grep -c PwrLmt)
            [ \$n = 0 ] || [ \$n != \"\$o\" ] || break
            o=\$n
            i=\$((i + 1))
            sleep 1
        done
        echo 0 >\$m/fw_debug
        dmesg -c" |
        sed -n 's/.*PwrLmt Ch=\([0-9]*\),Limit=\([-0-9,]*\),Fg.*/\1,\2/p' |
        awk -F, 'NF==10 {for (i = 2; i <= 10; i++) print $1, $i}'
}

# allowed: "channel limit" from the kernel's list, in half dB
allowed() {
    phone 'iw phy' | sed -n 's/.*MHz \[\([0-9]*\)\] (\([0-9]*\)\.[0-9]* dBm).*/\1 \2/p' |
        awk '{print $1, 2 * $2}'
}

# t_power: nothing transmits before this has passed
t_power() {
    local r l a n
    leave
    bind_wifi power                           # a router's own region would mix in
    phone 'iw reg set 00; sleep 1' >/dev/null # only a change makes the driver send them
    for r in US SK; do
        l=$(limits $r)
        a=$(allowed)
        n=$(cut -d' ' -f1 <<<"$l" | sort -u | wc -l)
        echo "$r: the firmware has limits for $n channels, the kernel allows $(wc -l <<<"$a")"
        # All that the driver sends, less 50, which only a 160 MHz channel uses.
        [ "$n" = 60 ] || bad "power $r: limits for $n of 60 channels"
        # each allowed channel: a limit, neither above the kernel's nor zero
        awk -v r=$r '
            function wrong(what) {
                print "FAIL: power " r ": " what
                failed = 1
            }
            NR == FNR { max[$1] = $2; next }
            $1 in max {
                seen[$1] = 1
                if ($2 > max[$1] && $2 > 0) wrong("channel " $1 " " $2 " above " max[$1])
                if ($2 <= 0) wrong("channel " $1 " has " $2)
            }
            END {
                for (c in max) if (!(c in seen)) wrong("no limit for channel " c)
                exit failed
            }' <(echo "$a") <(echo "$l") >&2 || fail=1
        eval "l_$r=\$(grep '^1 ' <<<\"\$l\" | sort -u)"
    done
    echo "channel 1, half dB: US ${l_US#1 }, SK ${l_SK#1 }"
    [ "$l_US" != "$l_SK" ] || bad "power: the limits do not follow the region"
    [ "$l_SK" = "1 40" ] || bad "power: channel 1 in SK is not 20 dBm: $l_SK"
}

# Joining needs the network's name and password on the phone: wifi-join.sh.
leave() {
    phone '
        killall wpa_supplicant udhcpc 2>/dev/null
        sleep 1
        ip addr flush dev wlan0
        true' >/dev/null
}

# start_wpa BAND [sed script for the configuration]: BAND is 2, 5 or any
start_wpa() {
    local list= add=
    [ $1 != 2 ] || list=$(seq -s' ' 2412 5 2472)
    [ $1 != 5 ] || list="$(seq -s' ' 5180 20 5320) $(seq -s' ' 5500 20 5720) $(seq -s' ' 5745 20 5825)"
    [ -z "$list" ] || add="/^network/a scan_freq=$list\\nfreq_list=$list"
    phone "
        umask 077
        {
            echo ctrl_interface=/tmp/wpa
            echo country=SK
            sed -e '$add' -e '${2:-}' /tmp/wifi.conf
        } >/tmp/wpa.conf
        (setsid wpa_supplicant -i wlan0 -c /tmp/wpa.conf >/tmp/wpa.log 2>&1 </dev/null &)
        sleep 1
        pidof wpa_supplicant" >/dev/null ||
        bad "wpa_supplicant does not start"
}

wpa() {
    phone "wpa_cli -p /tmp/wpa -i wlan0 status" | sed -n "s/^$1=//p"
}

router() {
    phone "ip route | sed -n 's/^default via \([0-9.]*\) dev wlan0.*/\1/p'"
}

phone_ip() {
    phone "ip -4 addr show wlan0" | sed -n 's/.*inet \([0-9.]*\).*/\1/p'
}

# up BAND NAME SECONDS: connected, with an address, within that time
up() {
    local t0=$SECONDS
    start_wpa $1
    WAIT=$(($3 + 10)) phone "
        cat >/tmp/dhcp.sh <<'END'
#!/bin/sh
[ \$1 = bound ] || exit 0
ip addr flush dev wlan0
ip addr add \$ip/\$mask dev wlan0
ip route add default via \${router%% *} dev wlan0 metric 700
END
        chmod +x /tmp/dhcp.sh
        i=0
        until $wpa_done; do
            sleep 1
            i=\$((i + 1))
            [ \$i -lt $3 ] || exit 1
        done
        udhcpc -i wlan0 -s /tmp/dhcp.sh -n -q -t 8 -T 1 2>&1 >/dev/null" >/dev/null 2>&1
    if [ -z "$(phone_ip)" ]; then
        bad "$2: not connected after $((SECONDS - t0)) s, state: $(wpa wpa_state)"
        return 1
    fi
    echo "$2: connected in about $((SECONDS - t0)) s, $(wpa freq) MHz, $(wpa key_mgmt)"
}

# here CHECK: every run of this script starts with the driver unbound
here() {
    phone '[ -s /tmp/wifi.conf ]' >/dev/null || {
        bad "no network given: run tools/dev/wifi-join.sh"
        exit 1
    }
    phone '[ -e /sys/class/net/wlan0 ]' >/dev/null || bind_wifi $1
}

t_join() {
    local band
    here join
    for band in 2 5; do
        leave
        up $band "join at $band GHz" 20
    done
}

# t_traffic: with this computer, over the local network; checksums must agree
t_traffic() {
    local ip r sum f
    here traffic
    [ -n "$(phone_ip)" ] || up ${BAND:-5} "join for traffic" 20
    ip=$(phone_ip)
    r=$(router)
    f=$(mktemp)
    [ -n "$ip" ] || {
        bad "traffic: not connected"
        return
    }
    r=$(WAIT=40 phone "ping -c 100 -i 0.1 -W 1 -q $r" | sed -n 's/.* \([0-9]*\) packets received.*/\1/p')
    echo "router: ${r:-0} of 100 pings answered"
    [ "${r:-0}" -ge 98 ] || bad "traffic: only ${r:-0} of 100 pings"
    head -c ${MB:-40}000000 /dev/urandom >$f
    sum=$(sha256sum <$f | cut -c1-64)
    phone '(nc -l -p 5600 > /tmp/data &); sleep 1; true' >/dev/null
    speed "download" timeout 60 nc -N $ip 5600 <$f
    [ "$(WAIT=40 phone '
        i=0
        while pidof nc >/dev/null && [ $i -lt 30 ]; do
            sleep 1
            i=$((i + 1))
        done
        sha256sum </tmp/data' | cut -c1-64)" = "$sum" ] ||
        bad "traffic: download damaged or cut short"
    phone '(nc -l -p 5601 < /tmp/data &); sleep 1; true' >/dev/null
    speed "upload" timeout 60 nc -d $ip 5601 >$f
    [ "$(sha256sum <$f | cut -c1-64)" = "$sum" ] || bad "traffic: upload damaged or cut short"
    rm -f $f
    phone 'rm -f /tmp/data' >/dev/null
}

# speed: name, command
speed() {
    local n=$1 a
    shift
    a=$(date +%s%N)
    "$@"
    echo "$n: $((${MB:-40} * 8000 / (($(date +%s%N) - a) / 1000000 + 1))) Mbit/s" >&2
}

# t_scanping: scanning must not disturb a connection
t_scanping() {
    local r n lost
    here scanping
    [ -n "$(phone_ip)" ] || up ${BAND:-5} "join for scanping" 20
    r=$(router)
    n=$(WAIT=60 phone "
        ping -c 100 -i 0.1 -W 1 -q $r >/tmp/ping &
        sleep 1
        a=\$(cut -d. -f1 /proc/uptime)
        iw dev wlan0 scan | grep -c '^BSS'
        echo \$((\$(cut -d. -f1 /proc/uptime) - a))
        wait")
    lost=$(phone "
        sed -n 's/.* \([0-9]*\) packets received.*/\1/p; s/^round.*= //p' /tmp/ping" | tr '\n' ' ')
    echo "scan while connected: networks and seconds: $(echo $n), pings answered and times: $lost"
    [ "${lost%% *}" -ge 95 ] || bad "scanping: more than 5 of 100 pings lost"
    [ "${n%%[!0-9]*}" -gt 1 ] || bad "scanping: no other networks"
    [ "$(wpa wpa_state)" = COMPLETED ] || bad "scanping: the connection is gone"
}

# t_ps: power save: on, and the chip sleeps between packets
t_ps() {
    local b
    here ps
    [ -n "$(phone_ip)" ] || up ${BAND:-5} "join for ps" 20
    phone 'iw dev wlan0 set power_save on' >/dev/null
    [ "$(phone 'iw dev wlan0 get power_save' | sed -n 's/^Power save: //p')" = on ] ||
        bad "ps: not on"
    echo "pings with power save: $(WAIT=80 phone "
        ping -c 100 -i 0.3 -W 1 -q $(router) >/tmp/ping
        sed -n 's/.* \([0-9]*\) packets received.*/\1 of 100 answered/p; s/^round.*= /, /p' /tmp/ping" | tr -d '\n')"
    [ "$(phone "sed -n 's/.* \\([0-9]*\\) packets received.*/\\1/p' /tmp/ping")" -ge 98 ] ||
        bad "ps: more than 2 of 100 pings lost"
    # the firmware must notice that the router holds packets for the sleeping phone
    b=$(ping -c 20 -i 1 -W 2 -q "$(phone_ip)" |
        sed -n 's/.* \([0-9]*\) received.*/\1/p; s/^rtt.*= //p' | tr '\n' ' ')
    echo "20 pings from this computer, answered and times: $b"
    [ "${b%% *}" -ge 19 ] || bad "ps: more than 1 of 20 pings to the phone lost"
    # idle: the firmware has the chip nearly all the time
    b=$(phone "
        f=\$(echo /sys/kernel/debug/ieee80211/phy*/mt76/runtime_pm_stats)
        a=\$(sed -n 's/^doze time: *//p' \$f)
        w=\$(sed -n 's/^awake time: *//p' \$f)
        sleep 10
        echo \$((\$(sed -n 's/^doze time: *//p' \$f) - a)) \$((\$(sed -n 's/^awake time: *//p' \$f) - w))")
    echo "10 s idle, asleep and awake: $b"
    [ "${b% *}" -gt $((${b#* } * 4)) ] || bad "ps: asleep less than 80 % of the time"
    [ "$(phone 'dmesg | grep -c "driver own failed"')" = 0 ] ||
        bad "ps: the chip was not handed back"
}

t_rejoin() {
    local i
    here rejoin
    for i in 1 2 3 4 5; do
        leave
        up any "rejoin $i" 15 || return
    done
}

t_badpass() {
    here badpass
    leave
    start_wpa any 's/^[[:space:]]*psk=.*/psk="not-the-password"/'
    phone 'grep -q not-the-password /tmp/wpa.conf' >/dev/null ||
        bad "wrong password: not set, the check proves nothing"
    WAIT=40 phone '
        i=0
        until grep -q WRONG_KEY /tmp/wpa.log; do
            sleep 1
            i=$((i + 1))
            [ $i -lt 30 ] || exit 1
        done' >/dev/null ||
        bad "wrong password: no failure reported within 30 s"
    [ "$(wpa wpa_state)" != COMPLETED ] || bad "wrong password: connected"
    leave
    up any "after a wrong password" 20
}

# chip: the chip's firmware was neither started again nor lost
chip() {
    [ "$(starts "$(state)")" = "$1" ] || bad "$2: the chip was started again"
    phone 'bt-scan-test 6 2>&1' | grep -qE '^[1-9][0-9]* advertising reports' ||
        bad "$2: Bluetooth hears nothing"
}

# t_suspend: SLEEP: seconds
t_suspend() {
    local starts_before seconds
    here suspend
    WAIT=40 phone 'lagos-btaddr 02:00:00:00:00:01; bt-scan-test up' >/dev/null 2>&1
    [ -n "$(phone_ip)" ] || up any "join before sleep" 20
    starts_before=$(starts "$(state)")
    chip "$starts_before" "before sleep"
    for seconds in ${SLEEP:-5 180}; do
        # awake for up to 20 s until it is connected again
        nap "for $seconds s, connected" "
            (
                i=0
                until $wpa_done && ping -c 1 -W 1 $(router) >/dev/null; do
                    i=\$((i + 1))
                    [ \$i -lt 20 ] || exit 1
                    sleep 1
                done
            )" $seconds
        chip "$starts_before" "after $seconds s asleep"
    done
    leave
    start_wpa any
    nap "while it connects" "
        (
            i=0
            until $wpa_done; do
                i=\$((i + 1))
                [ \$i -lt 20 ] || exit 1
                sleep 1
            done
        )" 5
    chip "$starts_before" "after sleep while connecting"
}

# A download goes on in the background until the phone's end closes.
load() {
    phone '(nc -l -p 5602 > /dev/null &); sleep 1; true' >/dev/null
    (timeout ${1:-20} nc -w 3 $(phone_ip) 5602 </dev/zero >/dev/null 2>&1 &)
    sleep 2
}

loaded() {
    [ "$(phone "
        a=\$(cat /sys/class/net/wlan0/statistics/rx_bytes)
        sleep 1
        b=\$(cat /sys/class/net/wlan0/statistics/rx_bytes)
        [ \$((b - a)) -gt ${LOADMIN:-1000000} ] && echo yes")" = yes ] ||
        bad "$1: no data was flowing"
}

bt_up() {
    WAIT=40 phone 'lagos-btaddr 02:00:00:00:00:01; bt-scan-test up' >/dev/null 2>&1
}

# back NAME START: the chip was started again and the connection works, within 30 s
back() {
    local check
    check=$(WAIT=75 phone "
        (
            now() {
                cut -d. -f1 /proc/uptime
            }
            a=\$(now)
            until [ \$(sed -n 's/^starts: //p' $consys/state) -gt $2 ] &&
                $wpa_done && ping -c 1 -W 1 $r >/dev/null; do
                [ \$((\$(now) - a)) -lt 30 ] || {
                    echo no
                    exit 0
                }
                sleep 1
            done
            echo \$((\$(now) - a))
        )")
    [ "${check:-no}" != no ] || {
        bad "$1: not connected again after 30 s"
        return 1
    }
    echo "$1: connected again after about $check s"
}

# t_fail: the chip stops answering during a download; NOBT=1: without Bluetooth
t_fail() {
    local starts_before i r
    here fail
    [ -n "${NOBT:-}" ] || bt_up
    [ -n "$(phone_ip)" ] || up ${BAND:-any} "join before failing" 20
    r=$(router)
    for i in 1 2; do
        load
        loaded "fail $i"
        starts_before=$(starts "$(state)")
        phone "echo 1 > $consys/fail" >/dev/null || bad "fail $i: cannot make the chip fail"
        back "fail $i" "$starts_before" || return
        [ -n "${NOBT:-}" ] || chip "$(starts "$(state)")" "fail $i"
    done
}

# A command for the phone: stop the DMA engine, by clearing two bits of its register.
engine_off="
    m=\$(echo /sys/kernel/debug/ieee80211/phy*/mt76)
    echo 0x4208 >\$m/regidx
    v=\$(cat \$m/regval)
    printf '0x%x' \$((v & ~5)) >\$m/regval"

# t_stall: the firmware gets nothing more: the DMA engine is off
t_stall() {
    local starts_before when r
    here stall
    [ -n "$(phone_ip)" ] || up ${BAND:-any} "join before the stall" 20
    r=$(router)
    for when in busy idle; do
        starts_before=$(starts "$(state)")
        [ $when = idle ] || phone "(ping -i 0.2 -c 100 $r >/dev/null 2>&1 &)" >/dev/null
        phone "$engine_off" >/dev/null || bad "stall $when: cannot stop the engine"
        back "stall while $when" "$starts_before" || return
        sleep 8 # the pings are over
    done
}

# t_giveup: three failures in a minute: Wi-Fi stays off, Bluetooth works, and a
# new start of the driver helps
t_giveup() {
    local i result
    here giveup
    bt_up
    for i in 1 2 3; do
        phone "echo 1 > $consys/fail; sleep 6" >/dev/null
    done
    phone 'dmesg | grep -q "Wi-Fi stays off"' || bad "giveup: the driver goes on"
    result=$(WAIT=15 phone '
        ip link set wlan0 down
        ip link set wlan0 up && echo up || echo refused' 2>&1 | tail -1)
    [ "$result" = refused ] || bad "giveup: wlan0 up: ${result:-no answer in 15 s}"
    chip "$(starts "$(state)")" "giveup"
    phone "echo $wifi_dev > $wmac/unbind" >/dev/null
    bind_wifi "after giving up"
    up any "join after giving up" 20
}

# t_dead: the chip fails and cannot be started again
t_dead() {
    local i
    here dead
    [ -n "$(phone_ip)" ] || up any "join before the end" 20
    phone "echo Y > $consys/mute; echo 1 > $consys/fail" >/dev/null
    WAIT=75 phone "
        (
            i=0
            until dmesg | grep -q 'Wi-Fi stays off'; do
                i=\$((i + 1))
                [ \$i -lt 60 ] || exit 1
                sleep 1
            done
        )" >/dev/null ||
        bad "dead: the driver does not give up"
    phone "dmesg | grep -c 'restart failed'; ip link show wlan0 | grep -c UP" | tr '\n' ' '
    echo "failed restarts, interfaces up"
    phone "echo N > $consys/mute; echo $wifi_dev > $wmac/unbind" >/dev/null
    settle
    is_idle "after a dead chip"
    bind_wifi "the chip is back"
    leave
    up any "join when it is back" 20
}

# t_stallload: as stall, under a steady load
t_stallload() {
    local starts_before r
    here stallload
    [ -n "$(phone_ip)" ] || up ${BAND:-any} "join before the stall" 20
    r=$(router)
    starts_before=$(starts "$(state)")
    phone "(ping -i 0.02 -c 1500 $r >/dev/null 2>&1 &); sleep 1; $engine_off" >/dev/null ||
        bad "stallload: cannot stop the engine"
    back "stall under load" "$starts_before" || return
    sleep 15 # the pings are over
}

# t_failunbind: unbound while the driver restarts the chip
t_failunbind() {
    local i
    off
    for i in 0 0.3 1 2 3; do
        leave
        [ -n "$(phone_ip)" ] || {
            here failunbind
            up any "join, $i s" 20
        }
        WAIT=40 phone "
            echo 1 >$consys/fail
            sleep $i
            echo $wifi_dev >$wmac/unbind
            sleep 1" >/dev/null ||
            bad "failunbind $i: no answer"
        settle
        is_idle "unbound $i s after a failure"
        bind_wifi "failunbind $i"
        [ $fail = 0 ] || return
    done
    leave
    up any "join afterwards" 20
}

# t_mute: a silent chip
t_mute() {
    local result
    here mute
    bt_up
    phone "echo Y > $consys/mute" >/dev/null
    result=$(WAIT=15 phone 'ip link set wlan0 down && echo down') && [ "$result" = down ] ||
        bad "mute: down: ${result:-no answer in 15 s}"
    phone "echo N > $consys/mute; ip link set wlan0 up" >/dev/null ||
        bad "mute: wlan0 does not come up"
    leave
    up any "join after a silent chip" 20
}

# t_unbindbusy: unbound during a transfer, and during a scan
t_unbindbusy() {
    local n
    here unbindbusy
    for n in 1 2 3 4 5 scan; do
        leave
        up any "join $n" 20
        if [ $n = scan ]; then
            phone '(iw dev wlan0 scan >/dev/null 2>&1 &); sleep 1; true' >/dev/null
        else
            load 8
            loaded "unbindbusy $n"
        fi
        WAIT=20 phone "echo $wifi_dev > $wmac/unbind" >/dev/null || bad "unbindbusy $n: no answer"
        settle
        is_idle "unbound, $n"
        bind_wifi "bind $n"
        [ $fail = 0 ] || return
    done
    leave
    up any "join afterwards" 20
}

leave # a wpa_supplicant left by an earlier run would keep the radio
for check in ${@:-register unbind nofw power probe}; do
    t_$check
    no_warnings "$check"
done
[ $fail = 0 ] && echo "PASS: Wi-Fi"
exit $fail
