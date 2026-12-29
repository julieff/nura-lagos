#!/usr/bin/env bash
# Assert that the kernel starts the Wi-Fi/Bluetooth chip by itself, on the phone.
# Needs a running CONNSYS=mainline test image (tools/dev/boot-linux.sh).
# Usage: check-connsys-boot.sh [CHECK]...   (default: all of them)
# Checks: cycles|together|mute|firmware|unbind|suspend
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/connsys-lib.sh

t_cycles() {
    phone "echo wifi > $consys/func-on" >/dev/null || bad "func-on wifi failed"
    local chip_state
    chip_state=$(state)
    has "$chip_state" 'state: ready' "after func-on"
    has "$chip_state" 'version: 0x10020501' "after func-on"
    has "$chip_state" 'users: wifi$' "after func-on"
    phone "echo 1 > $consys/query" >/dev/null || bad "query after func-on"
    phone "echo wifi > $consys/func-off" >/dev/null || bad "func-off wifi failed"
    is_idle "after func-off"
    WAIT=100 phone "
        (
            i=0
            while [ \$i -lt 10 ]; do
                echo wifi >$consys/func-on && echo 1 >$consys/query && echo wifi >$consys/func-off || exit 1
                i=\$((i + 1))
            done
        )" >/dev/null ||
        bad "ten off/on cycles"
    is_idle "after ten cycles"
}

# t_together: both users at once: one start; the chip stays on for the last one
t_together() {
    local starts_before chip_state
    starts_before=$(starts "$(state)")
    phone "
        (
            echo bt >$consys/func-on &
            a=\$!
            echo wifi >$consys/func-on &
            b=\$!
            wait \$a && wait \$b
        )" >/dev/null ||
        bad "bt and wifi at once"
    chip_state=$(state)
    has "$chip_state" 'users: bt wifi$' "both on"
    [ "$(starts "$chip_state")" = $((starts_before + 1)) ] ||
        bad "both on: starts went from $starts_before to $(starts "$chip_state")"
    phone "echo bt > $consys/func-off && echo 1 > $consys/query" >/dev/null ||
        bad "query with one user left"
    has "$(state)" 'users: wifi$' "one left"
    phone "echo wifi > $consys/func-off" >/dev/null
    is_idle "after the last user"
}

# t_mute: the chip stops answering: before the start, and with a user
t_mute() {
    phone "echo Y > $consys/mute" >/dev/null
    WAIT=15 phone "echo wifi > $consys/func-on" >/dev/null 2>&1
    [ $? != 0 ] || bad "func-on worked without answers"
    has "$(phone 'cat /proc/uptime >/dev/null && echo alive')" alive "phone after a silent start"
    is_idle "after a silent start"
    phone "echo N > $consys/mute; echo wifi > $consys/func-on" >/dev/null ||
        bad "no recovery after a silent start"
    phone "echo Y > $consys/mute" >/dev/null
    WAIT=15 phone "echo 1 > $consys/query" >/dev/null 2>&1 && bad "query worked without answers"
    is_idle "after a silent query"
    phone "
        echo N >$consys/mute
        echo wifi >$consys/func-on && echo 1 >$consys/query" >/dev/null ||
        bad "no recovery after a silent query"
    off
}

t_suspend() {
    nap "with the chip off" "echo wifi > $consys/func-on && echo 1 > $consys/query"
    local starts_before
    starts_before=$(starts "$(state)")
    has "$(state)" 'users: wifi$' "func-on after a suspend"
    nap "with wifi on" "echo 1 > $consys/query"
    [ "$(starts "$(state)")" = "$starts_before" ] || bad "the chip was started again by a suspend"
    off
    is_idle "after suspend"
}

# Unbind while both functions are being switched on: nothing may stay on.
t_unbind() {
    local driver_dir tenth
    driver_dir=$(phone 'ls -d /sys/bus/serial/drivers/mtk-consys*/serial0-0')
    driver_dir=${driver_dir%/serial0-0}
    [ -n "$driver_dir" ] || {
        bad "the driver is not bound"
        return
    }
    phone "dmesg -c" >/dev/null
    for tenth in 1 3 5 7 9; do
        WAIT=20 phone "
            for f in bt wifi; do
                (while [ -e $consys/func-on ]; do
                    echo \$f >$consys/func-on
                done 2>/dev/null) &
            done
            sleep 1.$tenth
            echo serial0-0 >$driver_dir/unbind
            wait
            [ ! -e $consys ]" >/dev/null || bad "unbind $tenth"
        [ "$(users)" = "$idle" ] || {
            bad "supplies left on after unbind $tenth"
            return
        }
        phone "echo serial0-0 > $driver_dir/bind" >/dev/null || {
            bad "bind $tenth"
            return
        }
    done
    [ -z "$(phone 'dmesg | grep -E "WARNING|BUG|Oops" || true')" ] ||
        bad "kernel warnings during unbind"
    phone "echo wifi > $consys/func-on && echo 1 > $consys/query" >/dev/null ||
        bad "chip failed after unbind and bind"
    off
    settle
    is_idle "after unbind and bind"
}

# t_firmware: missing, then too short; an image and the patch
t_firmware() {
    local file how dir=/lib/firmware/mediatek/mt6768
    for file in soc1_0_ram_bt_1a_1_hdr.bin soc1_0_patch_mcu_1a_1_hdr.bin; do
        phone "cp $dir/$file /tmp/good.bin" >/dev/null || bad "cannot save $file"
        for how in "rm $dir/$file" "head -c 20 /tmp/good.bin > $dir/$file"; do
            phone "$how; dmesg -c > /dev/null; echo wifi > $consys/func-on" >/dev/null 2>&1 &&
                bad "func-on worked after: $how"
            has "$(phone dmesg)" "$file" "error message after: $how"
            is_idle "after: $how"
        done
        phone "
            cp /tmp/good.bin $dir/$file
            echo wifi >$consys/func-on && echo wifi >$consys/func-off" >/dev/null ||
            bad "no recovery with a good $file"
    done
}

for check in ${@:-cycles together mute firmware unbind suspend}; do
    t_$check
done
[ $fail = 0 ] && echo "PASS: connectivity chip"
exit $fail
