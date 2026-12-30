#!/usr/bin/env bash
# Phone test of the modem driver, in the test image booted from RAM, with the
# module loaded by push-module.sh. Prints no personal data.
# Usage: check-modem.sh [CHECK...]
# Checks: layout (the default); idle: loaded, and all off; climb: the start,
# one step more each time, without letting the modem run; timeout: a modem that
# does not answer; start: until its first message; cycle: COUNT (10) starts and
# stops; misuse: started twice, stopped twice, unloaded and put to sleep while
# it runs; sleep: the power domain stays off across a sleep; answer: what the
# modem sends once its first message is answered; files: the device for them;
# ready: until the modem has started completely, with its files; crash: the
# modem crashes and starts again, three times; at: AT gets OK; nosim: without a
# SIM; sim: SIM and radio on; net: in the home network, and stays there;
# net-idle: the network interface comes and goes with the modem, COUNT (10)
# times, and no buffer stays behind; nap: asleep for SECS (60) with the modem on
# and registered, then still registered, and who woke the phone meanwhile.
cd "$(dirname "$0")/../.."
. tools/dev/phone-lib.sh
. tools/dev/nap-lib.sh
ccci=/sys/kernel/debug/mtk_ccci
fail=0

# The shell ends its lines with a carriage return.
phone() { PHONE_TIMEOUT=${WAIT:-60} tools/dev/phone-sh.py "$1" | tr -d '\r'; }

bad() {
    echo "FAIL: $*" >&2
    fail=1
}

# The power domain, as the kernel sees it: "off-0" and the like count as off.
md1_is_off() {
    local state
    state=$(phone "sed -n 's/^md1  *\([a-z]*\).*/\1/p' /sys/kernel/debug/pm_genpd/pm_genpd_summary")
    [ "$state" = off ] || bad "$1: the modem's power domain is '${state:-unknown}', not off"
}

no_warnings() {
    local n
    n=$(phone "dmesg | grep -cE 'WARNING|BUG|Oops|Call trace'") || true
    [ "${n:-x}" = 0 ] || bad "$1: kernel warnings: ${n:-no answer}"
}

# What the bootloader left in memory, with the modem off.
t_layout() {
    local out line
    out=$(phone "cat $ccci/layout")
    [ -n "$out" ] || {
        bad "layout: no answer; is the module loaded?"
        return
    }
    echo "$out"
    for line in 'area tags: 0x000000009fff0000+0x10000' \
        'area image: 0x00000000a2000000+0x10000000' \
        'area nc: 0x0000000072000000+0x1070000' \
        'area c: 0x0000000070000000+0x1620000' \
        'nc modem address: 0x40000000' \
        'tag count: 20'; do
        grep -qxF "$line" <<<"$out" || bad "layout: no line '$line'"
    done
    grep -qE '^hdr_count: [1-9]' <<<"$out" || bad "layout: no image counted"
    grep -q '^build_ver: .*MOLY\.LR12A\.R3\.MP\.V367\.4\.P25' <<<"$out" ||
        bad "layout: not the modem firmware that the phone has"
    md1_is_off layout
}

# power VALUE: "ok" or what the driver says is wrong. A start takes up to 30 s.
power() {
    phone "echo $1 2>&1 >$ccci/power && echo ok" 2>&1 |
        sed -n 's/^ok$/ok/p; s/.*write error: *//p; s/.*: \(Device or resource busy\)$/\1/p' | head -1
}

state() { phone "cat $ccci/power"; }

expect() { # what, wanted, got
    [ "$2" = "$3" ] || bad "$1: '$3', not '$2'"
}

param() { phone "echo $2 >/sys/module/mtk_ccci/parameters/$1" >/dev/null; }

status_of() { phone "cat $ccci/status" | sed -n "s/^$1: //p"; }

# Nothing of the modem is on.
idle() {
    local clk n
    expect "$1: state" off "$(state)"
    md1_is_off "$1"
    for clk in md_26m md_32k infra_ccif_ap infra_ccif_md infra_ccif1_ap infra_ccif1_md \
        infra_ccif2_ap infra_ccif2_md infra_cldmabclk; do
        n=$(phone "cat /sys/kernel/debug/clk/$clk/clk_enable_count")
        expect "$1: users of $clk" 0 "$n"
    done
    n=$(phone "grep -E 'modem-(vmodem|vcore) ' /sys/kernel/debug/regulator/regulator_summary" |
        awk '{print $2}' | xargs)
    expect "$1: users of its supplies" "0 0" "$n"
    expect "$1: buffers for data" 0 "$(status_of 'data buffers')"
    expect "$1: interface" gone "$(phone '[ -e /sys/class/net/wwan0 ] || echo gone')"
}

t_idle() {
    idle loaded
    expect "a stop when off" ok "$(power 0)"
    idle "after a stop when off"
}

t_climb() {
    local step
    for step in ${STEPS:-1 2 3 4 5}; do
        echo "up to step $step"
        param last_step $step
        expect "step $step" ok "$(power 1)"
        expect "step $step: state" partial "$(state)"
        expect "step $step: last step" $step "$(status_of 'last step')"
        expect "step $step: stop" ok "$(power 0)"
        idle "after step $step"
        no_warnings "step $step"
        [ $fail = 0 ] || break
    done
    param last_step 6
}

t_timeout() {
    param last_step 6
    param hs1_timeout_ms 1
    [ "$(power 1)" != ok ] || bad "timeout: a start within 1 ms"
    expect "timeout: state" failed "$(state)"
    md1_is_off timeout
    param hs1_timeout_ms 5000
    expect "timeout: stop" ok "$(power 0)"
    idle "after the timeout"
}

# The modem answers our answer: it asks for its files. Nobody replies yet.
t_answer() {
    param last_step 7
    expect "answer: start" ok "$(power 1)"
    sleep ${SECS:-8}
    phone "cat $ccci/status" | grep -vE '^(features|boot status|start time)'
    expect "answer: damaged queues" 0x0 "$(status_of 'damaged queues')"
    [ -n "$(status_of 'messages on 14')" ] || bad "answer: the modem asks for no files"
    expect "answer: stop" ok "$(power 0)"
    idle "after the answer"
}

# The file device: the modem runs as long as it is open.
t_files() {
    local r i dev=/dev/mtk_ccci_files
    [ "$(phone "[ -c $dev ] && echo yes")" = yes ] || {
        bad "files: no device $dev"
        return
    }
    for i in $(seq ${COUNT:-10}); do
        r=$(phone "exec 3<>$dev || exit; dd bs=4096 count=1 <&3 2>/dev/null >/tmp/request
            cat $ccci/power; sh -c 'exec 4<>$dev' 2>/dev/null && echo twice
            rmmod mtk_ccci 2>/dev/null && echo gone
            wc -c </tmp/request; exec 3>&-; cat $ccci/power" | tr '\n' ' ')
        [[ "$r" =~ ^handshake1\ [1-9][0-9]*\ off\ $ ]] || bad "files, round $i: '$r'"
        [ $fail = 0 ] || break
    done
    idle "after the last close"
    # A program that is killed closes the device, too.
    phone "sh -c 'exec 3<>$dev; echo \$\$ >/tmp/holder; exec sleep 60' >/dev/null 2>&1 &
        sleep 1; cat $ccci/power; kill -9 \$(cat /tmp/holder); sleep 1; cat $ccci/power" >/tmp/files.$$
    expect "files: with a program that is killed" "handshake1 off" "$(xargs </tmp/files.$$)"
    rm -f /tmp/files.$$
    # Reading ends when the modem is stopped another way.
    r=$(phone "(sleep 1; echo 0 >$ccci/power) & exec 3<>$dev; timeout 10 cat <&3 >/dev/null; echo \$?")
    expect "files: a reader when the modem stops" 0 "$r"
    idle "after files"
}

# With its files (push-modem.sh) the modem starts completely. They are a copy in
# the phone's memory; the partitions have to be the same before and after.
t_ready() {
    local sums i=0
    sums='for n in nvdata nvcfg protect1 protect2 nvram; do
        for u in /sys/class/block/*/uevent; do
            grep -qx "PARTNAME=$n" $u && u=${u%/uevent} && sha256sum /dev/${u##*/}
        done; done'
    [ "$(phone '[ -x /tmp/lagos-modem-files ] && echo yes')" = yes ] || {
        bad "ready: no file service: run tools/dev/push-modem.sh"
        return
    }
    phone "$sums" | grep -E '^[0-9a-f]{64} ' >/tmp/sums.$$
    expect "ready: partitions" 5 "$(wc -l </tmp/sums.$$)"
    [ "$(phone '[ -d /tmp/modem ] || /tmp/lagos-modem-copy /tmp/modem; [ -d /tmp/modem/Z ] && echo copied')" = copied ] ||
        bad "ready: the copy"
    phone "setsid /tmp/lagos-modem-files /tmp/modem >/tmp/modem.log 2>&1 </dev/null &" >/dev/null
    while [ "$(state)" != ready ] && [ $i -lt ${SECS:-60} ]; do
        [ "$(phone 'pidof lagos-modem-files >/dev/null && echo runs')" = runs ] || break
        sleep 1
        i=$((i + 1))
    done
    expect "ready: state" ready "$(state)"
    expect "ready: unknown operations" 0 "$(phone 'grep -cE "unknown|no sense|buffer|bytes" /tmp/modem.log')"
    sleep ${STAY:-15}
    expect "ready: state after ${STAY:-15} s" ready "$(state)"
    expect "ready: watchdog" 0 "$(status_of watchdog)"
    phone 'killall lagos-modem-files; sleep 1' >/dev/null
    idle "after the file service"
    cmp -s <(phone "$sums" | grep -E '^[0-9a-f]{64} ') /tmp/sums.$$ || bad "ready: a PARTITION HAS CHANGED"
    rm -f /tmp/sums.$$
}

# The file service in the background, until the modem is ready
serve() {
    local i=0
    phone "[ -d /tmp/modem ] || /tmp/lagos-modem-copy /tmp/modem
        setsid /tmp/lagos-modem-files /tmp/modem >/tmp/modem.log 2>&1 </dev/null &" >/dev/null
    while [ "$(state)" != ready ] && [ $i -lt ${SECS:-20} ]; do
        sleep 1
        i=$((i + 1))
    done
    expect "$1: state" ready "$(state)"
}

# The modem crashes (1) or a queue is damaged (2): everything goes off,
# everybody hears of it, and it starts again.
t_crash() {
    local i=0 how before
    for how in 1 2 1; do
        i=$((i + 1))
        serve "crash $i"
        before=$(phone 'dmesg | grep -c "modem has crashed"')
        phone "rm -f /tmp/at.end; (timeout 15 cat /dev/wwan0at0 >/dev/null; echo \$? >/tmp/at.end) >/dev/null 2>&1 &" >/dev/null
        sleep 1
        phone "echo $how >$ccci/crash" >/dev/null
        sleep 4
        expect "crash $i: lines about it" $((before + 1)) "$(phone 'dmesg | grep -c "modem has crashed"')"
        expect "crash $i: the file service" gone "$(phone 'pidof lagos-modem-files >/dev/null || echo gone')"
        expect "crash $i: the AT port" gone "$(phone '[ -e /dev/wwan0at0 ] || echo gone')"
        # 124: it had to be stopped. No number: it still waits.
        [[ "$(phone 'cat /tmp/at.end')" =~ ^(0|1)$ ]] || bad "crash $i: the AT reader was not told"
        idle "after crash $i"
        [ $fail = 0 ] || break
    done
    phone "dmesg | grep 'modem has crashed' | tail -1 | cut -c1-120"
}

# AT gets OK, ten times.
t_at() {
    local n
    serve at
    n=$(phone "exec 3<>/dev/wwan0at0 || exit; (timeout 12 cat <&3 >/tmp/at.out) & sleep 1
        for i in 1 2 3 4 5 6 7 8 9 10; do printf 'AT\r' >&3; usleep 500000; done; sleep 1
        grep -c '^OK' /tmp/at.out")
    expect "at: answers" 10 "$n"
    expect "at: state" ready "$(state)"
    phone 'killall lagos-modem-files; sleep 1' >/dev/null
    expect "at: the port without the modem" gone "$(phone '[ -e /dev/wwan0at0 ] || echo gone')"
    idle "after at"
}

# What lagos-modem-at says, and its exit code as the last line. It shows states
# only, nothing personal.
at_program() { WAIT=200 phone "/tmp/lagos-modem-at $1 2>&1; echo code \$?"; }

code_of() { sed -n 's/^code //p' <<<"$1"; }

# The modem with nothing in the SIM slots
t_nosim() {
    local out
    [ "$(state)" = ready ] || serve nosim
    out=$(at_program sim)
    echo "$out"
    expect "nosim: code" 3 "$(code_of "$out")"
    sleep ${STAY:-40}
    expect "nosim: state ${STAY:-40} s later" ready "$(state)"
    expect "nosim: unknown file operations" 0 "$(phone 'grep -cE "unknown|no sense" /tmp/modem.log')"
    out=$(at_program off)
    expect "nosim: switched off" 0 "$(code_of "$out")"
    phone 'killall lagos-modem-files; sleep 1' >/dev/null
    idle "after nosim"
}

# With a SIM: 0, or 4 if it needs its PIN (tools/dev/modem-pin.sh). The modem
# keeps running for net.
t_sim() {
    local out code
    [ "$(state)" = ready ] || serve sim
    # The name of the access point, if modem-data.sh has found it: some
    # networks refuse LTE without it.
    phone '[ ! -s /run/lagos-modem/apn ] || /tmp/lagos-modem-at apn </run/lagos-modem/apn'
    out=$(at_program sim)
    echo "$out"
    code=$(code_of "$out")
    [ "$code" = 0 ] || [ "$code" = 4 ] || bad "sim: code '$code'"
    expect "sim: state" ready "$(state)"
}

# In the home network, and still there STAY (600) seconds later
t_net() {
    local out i
    out=$(at_program net)
    echo "$out"
    expect "net: code" 0 "$(code_of "$out")"
    for i in $(seq $((${STAY:-600} / 60))); do
        [ $fail = 0 ] || break
        sleep 55
        out=$(at_program net)
        expect "net: code after $i min" 0 "$(code_of "$out")"
        expect "net: state after $i min" ready "$(state)"
    done
    expect "net: unknown file operations" 0 "$(phone 'grep -cE "unknown|no sense" /tmp/modem.log')"
}

# wwan0 without a connection: there while the modem is ready, also when it is up
t_net-idle() {
    local i free0 free1
    for i in $(seq ${COUNT:-10}); do
        serve "net-idle $i"
        expect "net-idle $i: MTU" 1500 "$(phone 'cat /sys/class/net/wwan0/mtu')"
        [ "$(status_of 'data buffers')" -gt 0 ] 2>/dev/null || bad "net-idle $i: no buffers"
        expect "net-idle $i: data errors" 0 "$(status_of 'data errors')"
        # Every second time it is up when the modem goes. No address, no traffic.
        [ $((i % 2)) = 1 ] || phone 'echo 1 >/proc/sys/net/ipv6/conf/wwan0/disable_ipv6; ip link set wwan0 up' >/dev/null
        expect "net-idle $i: packets sent" 0 "$(phone 'cat /sys/class/net/wwan0/statistics/tx_packets')"
        phone 'killall lagos-modem-files; sleep 1' >/dev/null
        idle "net-idle $i"
        free1=$(phone "awk '/^MemFree/{print \$2}' /proc/meminfo")
        [ $i != 2 ] || free0=$free1
        [ $fail = 0 ] || break
    done
    # 2 MB of buffers each time would be seen.
    [ -z "$free0" ] || [ $((free0 - free1)) -lt 6000 ] || bad "net-idle: $((free0 - free1)) kB less memory"
    [ -z "$(phone 'dmesg | grep page_pool')" ] || bad "net-idle: the kernel misses buffers"
}

t_start() {
    param last_step 6
    expect start ok "$(power 1)"
    phone "cat $ccci/status"
    expect "start: state" handshake1 "$(state)"
    [ -n "$(status_of 'channel 15')" ] || bad "start: no message in the mailbox"
}

t_cycle() {
    local i ms min=999999 max=0 boot
    param last_step 6
    boot=$(phone 'cat /proc/sys/kernel/random/boot_id')
    expect "cycle: stop before" ok "$(power 0)"
    for i in $(seq ${COUNT:-10}); do
        expect "start $i" ok "$(power 1)"
        expect "start $i: state" handshake1 "$(state)"
        expect "start $i: watchdog" 0 "$(status_of watchdog)"
        ms=$(status_of 'start time')
        ms=${ms% ms}
        [ "${ms:-x}" -lt $min ] 2>/dev/null && min=$ms
        [ "${ms:-x}" -gt $max ] 2>/dev/null && max=$ms
        expect "stop $i" ok "$(power 0)"
        idle "after stop $i"
        [ $fail = 0 ] || break
    done
    [ -n "$boot" ] && [ "$boot" = "$(phone 'cat /proc/sys/kernel/random/boot_id')" ] ||
        bad "cycle: the phone has restarted"
    echo "$i starts, $min to $max ms"
}

t_misuse() {
    local r
    param last_step 6
    expect "misuse: start" ok "$(power 1)"
    expect "started twice" "Device or resource busy" "$(power 1)"
    expect "started twice: state" handshake1 "$(state)"
    r=$(phone 'echo +5 >/sys/class/rtc/rtc0/wakealarm; echo mem 2>/dev/null >/sys/power/state && echo slept || echo refused
        echo 0 >/sys/class/rtc/rtc0/wakealarm')
    expect "sleep while it runs" refused "$r"
    expect "after refused sleep: state" handshake1 "$(state)"
    expect "misuse: rmmod" gone "$(phone 'cp /tmp/mtk_ccci.ko /tmp/again.ko && rmmod mtk_ccci && echo gone')"
    md1_is_off "unloaded while it ran"
    phone 'insmod /tmp/again.ko' >/dev/null
    idle "loaded again"
    expect "stopped twice" ok "$(power 0)"
    expect "stopped twice" ok "$(power 0)"
    t_sleep
}

# A sleep must not switch the modem's power domain on, not even briefly:
# its clocks are off then, and nothing keeps it from the host's side.
t_sleep() {
    local before after
    idle "before sleep"
    before=$(phone 'cat /sys/kernel/debug/pm_genpd/md1/active_time')
    nap "with the modem off" true
    idle "after sleep"
    after=$(phone 'cat /sys/kernel/debug/pm_genpd/md1/active_time')
    [ -n "$before" ] || bad "sleep: no active time of the power domain"
    expect "sleep: the power domain's active time" "$before" "$after"
}

counts() {
    phone "awk '/ccif|modem|rtc/{print \$NF, \$2}' /proc/interrupts; sed -n 's/^messages on \([0-9]*\): /channel_\1 /p; s/^data received: /packets /p' $ccci/status"
}

# The modem goes on while the phone sleeps, and may wake it.
t_nap() {
    local out code before
    [ "$(state)" = ready ] || serve nap
    out=$(at_program net)
    code=$(code_of "$out")
    expect "nap: registered before" 0 "$code"
    before=$(phone "dmesg | grep -c 'the modem has crashed'")
    counts >/tmp/nap-before.$$
    NAP_AGAIN=1 nap "with the modem on" true ${SECS:-60}
    echo "naps (number, seconds, result, cause):"
    phone "sort /tmp/nap.log | uniq -c"
    echo "interrupts and messages meanwhile:"
    counts | awk 'NR == FNR {a[$1] = $2; next} $2 != a[$1] {printf "  %s %d\n", $1, $2 - a[$1]}' /tmp/nap-before.$$ -
    rm -f /tmp/nap-before.$$
    expect "nap: state" ready "$(state)"
    expect "nap: crashes" "$before" "$(phone "dmesg | grep -c 'the modem has crashed'")"
    out=$(at_program net)
    echo "$out"
    expect "nap: registered after" 0 "$(code_of "$out")"
}

phone 'echo up' | grep -qx up || die "no shell on the phone: run tools/dev/boot-linux.sh"
phone 'mount | grep -q debugfs || mount -t debugfs none /sys/kernel/debug' >/dev/null
for check in ${@:-layout}; do
    declare -F "t_$check" >/dev/null || die "no check '$check'"
    "t_$check"
    no_warnings "$check"
done
[ $fail = 0 ] && echo "PASS: modem"
exit $fail
