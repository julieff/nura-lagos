# Shared by the phone tests of the Wi-Fi/Bluetooth chip driver. Source it from
# the repository's root; the caller ends with "exit $fail".
consys=/sys/kernel/debug/mtk-consys
fail=0

bad() {
    echo "FAIL: $*" >&2
    fail=1
}

# Every probe must answer: silence or a lost connection is a failure.
phone() { PHONE_TIMEOUT=${WAIT:-30} tools/dev/phone-sh.py "$1"; }

state() { phone "cat $consys/state"; }

has() {
    grep -q -- "$2" <<<"$1" || bad "$3: no '$2' in: $(tr '\n' ';' <<<"$1")"
}

users() {
    phone '
        for r in vcn18 vcn28 vcn33; do
            for f in /sys/class/regulator/*; do
                [ "$(cat $f/name)" = $r ] && echo $r $(cat $f/num_users) $(cat $f/state)
            done
        done
        true'
}

phone "
    grep -q debugfs /proc/mounts || mount -t debugfs d /sys/kernel/debug
    [ -d $consys ]" >/dev/null || {
    echo "FAIL: no $consys on the phone" >&2
    exit 1
}
[ -n "${ALLOW_MODULE:-}" ] || [ -z "$(phone 'cat /proc/modules')" ] || bad "modules are loaded"

# hci0 goes down first: with the chip taken from under it, it stays "up" but
# its next command gets no answer.
off() {
    phone "
        echo N >$consys/mute
        bt-scan-test down
        echo wifi >$consys/func-off
        echo bt >$consys/func-off
        true" >/dev/null 2>&1
}

starts() { sed -n 's/^starts: //p' <<<"$1"; }

# The Bluetooth driver starts the chip for a moment when it finds it.
settle() {
    phone "
        i=0
        while [ \$i -lt 15 ] && ! grep -q 'state: off' $consys/state; do
            sleep 1
            i=\$((i + 1))
        done" >/dev/null
}

# The Wi-Fi driver keeps the chip on while it is bound.
phone '
    w=/sys/bus/platform/drivers/mt6768-wmac
    [ ! -e $w/18000000.wifi ] || echo 18000000.wifi >$w/unbind' >/dev/null
off
settle
has "$(state)" 'state: off' "before the test"
idle=$(users)
[ "$(wc -l <<<"$idle")" = 3 ] || bad "cannot read the supplies: $idle"

is_idle() {
    has "$(state)" 'state: off' "$1"
    has "$(phone 'cat /sys/kernel/debug/pm_genpd/conn/current_state')" '^off' "$1: power domain"
    [ "$(users)" = "$idle" ] || bad "$1: supplies left on: $(users | tr '\n' ';')"
}

. tools/dev/nap-lib.sh
