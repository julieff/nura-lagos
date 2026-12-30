#!/usr/bin/env bash
# Phone test of the modem driver, in the test image booted from RAM, with the
# module loaded by push-module.sh. Prints no personal data.
# Usage: check-modem.sh [CHECK...]
# Checks: layout (the default); idle: loaded, and all off; climb: the start,
# one step more each time, without letting the modem run; timeout: a modem that
# does not answer; start: until its first message; cycle: COUNT (10) starts and
# stops; misuse: started twice, stopped twice, unloaded and put to sleep while
# it runs; sleep: the power domain stays off across a sleep.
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
    for clk in md_26m md_32k infra_ccif_ap infra_ccif_md; do
        n=$(phone "cat /sys/kernel/debug/clk/$clk/clk_enable_count")
        expect "$1: users of $clk" 0 "$n"
    done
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
    param hs1_timeout_ms 30000
    expect "timeout: stop" ok "$(power 0)"
    idle "after the timeout"
}

t_start() {
    expect start ok "$(power 1)"
    phone "cat $ccci/status"
    expect "start: state" handshake1 "$(state)"
    [ -n "$(status_of 'channel 15')" ] || bad "start: no message in the mailbox"
}

t_cycle() {
    local i ms min=999999 max=0 boot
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
    expect "misuse: start" ok "$(power 1)"
    expect "started twice" "Device or resource busy" "$(power 1)"
    expect "started twice: state" handshake1 "$(state)"
    r=$(phone 'echo +5 >/sys/class/rtc/rtc0/wakealarm; echo mem 2>/dev/null >/sys/power/state && echo slept || echo refused
        echo 0 >/sys/class/rtc/rtc0/wakealarm')
    expect "sleep while it runs" refused "$r"
    expect "after refused sleep: state" handshake1 "$(state)"
    phone 'cp /tmp/mtk_ccci.ko /tmp/again.ko && rmmod mtk_ccci' >/dev/null || bad "misuse: rmmod"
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

phone 'echo up' | grep -qx up || die "no shell on the phone: run tools/dev/boot-linux.sh"
phone 'mount | grep -q debugfs || mount -t debugfs none /sys/kernel/debug' >/dev/null
for check in ${@:-layout}; do
    declare -F "t_$check" >/dev/null || die "no check '$check'"
    "t_$check"
    no_warnings "$check"
done
[ $fail = 0 ] && echo "PASS: modem"
exit $fail
