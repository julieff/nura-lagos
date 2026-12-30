#!/usr/bin/env bash
# What the modem costs on battery, in the test image booted from RAM, with the
# modem registered (check-modem.sh sim net). USB would charge the phone, so this
# only starts the measurement: pull the cable when it says so, and plug it in
# again after it has run (3 times SECS, 180, and two minutes).
# "result" prints what the phone has measured, from the battery's charge counter.
# The counter has steps of 217 uAh, so SECS=180 tells only differences above 5 mA.
# Usage: measure-modem-power.sh start|result
cd "$(dirname "$0")/../.."
. tools/dev/phone-lib.sh
phone() { PHONE_TIMEOUT=30 tools/dev/phone-sh.py "$1" | tr -d '\r'; }

case "${1:-}" in
start)
    [ "$(phone 'cat /sys/kernel/debug/mtk_ccci/power')" = ready ] || die "the modem is not on"
    phone "cat >/tmp/power.sh <<'END'
battery=/sys/class/power_supply/mt6358-battery
now() { cat /sys/class/rtc/rtc0/since_epoch; }
# phase NAME asleep|awake
phase() {
    sleep 20
    c0=\$(cat \$battery/charge_counter); t0=\$(now); naps=0
    while left=\$((${SECS:-180} - \$(now) + t0)); [ \$left -gt 2 ]; do
        if [ \$2 = asleep ]; then
            echo 0 >/sys/class/rtc/rtc0/wakealarm; echo +\$left >/sys/class/rtc/rtc0/wakealarm
            echo mem >/sys/power/state && naps=\$((naps + 1)) || sleep 1
        else
            sleep \$left
        fi
    done
    t=\$((\$(now) - t0)); c=\$((c0 - \$(cat \$battery/charge_counter)))
    echo \"\$1: \$((c * 3600 / t)) uA (+-\$((217 * 3600 / t))) over \$t s, \$naps naps, modem \$(cat /sys/kernel/debug/mtk_ccci/power), battery \$(cat \$battery/status)\" >>/tmp/power.log
}
echo waiting >/tmp/power.log
i=0
while [ \"\$(cat /sys/class/power_supply/sgm*/online)\" != 0 ]; do
    sleep 1; i=\$((i + 1)); [ \$i -lt 1800 ] || { echo 'the cable was never pulled' >>/tmp/power.log; exit; }
done
echo s2idle >/sys/power/mem_sleep
echo 4 >/sys/class/graphics/fb0/blank 2>/dev/null
for b in /sys/class/backlight/*; do echo 0 >\$b/brightness; done
phase 'registered, asleep' asleep
phase 'registered, awake' awake
/tmp/lagos-modem-at off >/dev/null 2>&1; echo 0 >/sys/kernel/debug/mtk_ccci/power; killall lagos-modem-files
phase 'modem off, asleep' asleep
echo done >>/tmp/power.log
END
setsid sh /tmp/power.sh >/dev/null 2>&1 </dev/null &" >/dev/null
    echo "Pull the cable now. Plug it in again in $(((3 * ${SECS:-180} + 120) / 60)) minutes."
    ;;
result) phone 'cat /tmp/power.log' ;;
*) die "usage: measure-modem-power.sh start|result" ;;
esac
