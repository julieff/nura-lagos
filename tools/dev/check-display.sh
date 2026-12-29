#!/usr/bin/env bash
# Check the screen on a phone running the RAM kernel (telnet shell).
# Usage: check-display.sh bias|panel|touch|cycle|pattern
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/phone-lib.sh
need_phone
backlight='/sys/class/backlight/*'

# Reads only: the bias chip's two output voltages and its control register.
bias() {
    local bus value out=
    bus=$(phone 'ls /sys/bus/platform/devices/11007000.i2c/ | grep "^i2c-"' | sed 's/i2c-//' | head -n 1)
    [ -n "$bus" ] || die "the bias chip's bus is not there"
    for register in 0x00 0x01 0x03; do
        value=$(phone "i2cget -y -f $bus 0x3e $register" | tail -n 1)
        [[ $value == 0x* ]] || die "no answer from 0x3e register $register on bus $bus: $value"
        out+=" $register=$value"
    done
    echo "bias chip on bus $bus:$out"
}

panel() {
    local connector value log
    connector=$(phone 'for d in /sys/class/drm/card*-DSI-*; do [ -d $d ] && echo $d; done' | head -n 1)
    [ -n "$connector" ] || die "no DSI connector"
    value=$(phone "cat $connector/status $connector/enabled; head -n 1 $connector/modes" | tr '\n' ' ')
    [[ $value == "connected enabled 720x1640"* ]] || die "connector: $value"
    # The GPU is a card too; only the display pipeline may drive the screen.
    value=$(phone '
        for c in /sys/class/drm/card[0-9]; do
            basename $(readlink $c/device/driver)
        done | grep -v panfrost | tr "\n" " "')
    [ "$value" = "mediatek-drm " ] ||
        die "display devices '$value', not mediatek-drm alone:" \
            "the firmware framebuffer was not replaced"
    log=$(phone 'dmesg')
    grep -iE '(dsi|csot|panel).*(timeout|fail|error|cannot)' <<<"$log" && die "errors from the display"
    # What the fitted CSOT panel answers.
    grep -qE 'panel ID 01 68 [0-9a-f]{2}' <<<"$log" ||
        die "panel ID: $(grep -o 'panel ID.*' <<<"$log" | tail -n 1)"
    value=$(phone "cat $backlight/max_brightness $backlight/brightness" | tr '\n' ' ')
    read -r max now _ <<<"$value"
    [ "$max" = 1555 ] && [ "${now:-0}" -ge 1 ] && [ "$now" -le 1555 ] ||
        die "backlight reads max/now '$value'"
    echo "PASS: DSI 720x1640, $(grep -o 'panel ID.*' <<<"$log" | tail -n 1), brightness $now/$max"
}

# The touch controller is bound and reports multitouch X and Y.
touch() {
    local device abs
    device=/sys/bus/spi/devices/spi2.0
    phone "[ -e $device/driver ] && readlink $device/driver" | grep -q novatek-nvt-ts-spi ||
        die "touch driver not bound to spi2.0"
    abs=$(phone "cat $device/input/input*/capabilities/abs" | tail -n 1)
    # ABS_MT_SLOT 0x2f, ABS_MT_POSITION_X 0x35, ABS_MT_POSITION_Y 0x36
    python3 -c '
import sys
bits = int(sys.argv[1], 16)
sys.exit(not all(bits >> bit & 1 for bit in (0x2F, 0x35, 0x36)))' "${abs// /}" ||
        die "touch input lacks multitouch X/Y: abs=$abs"
    phone 'dmesg' | grep -iE 'nvt-ts.*(fail|error|unsupported)' && die "errors from the touch driver"
    echo "PASS: touch bound on spi2.0, abs=$abs"
}

case ${1:-} in
    bias) bias ;;
    panel) panel ;;
    touch) touch ;;
    cycle)
        before=$(bias) || exit 1
        for brightness in 100 1555 484; do
            readback=$(phone "
                echo $brightness >\$(echo $backlight)/brightness
                cat $backlight/brightness" | tail -n 1)
            [ "$readback" = $brightness ] || die "brightness $brightness reads back '$readback'"
            sleep 2
        done
        for i in 1 2; do
            phone '
                echo 4 >/sys/class/graphics/fb0/blank
                sleep 2
                echo 0 >/sys/class/graphics/fb0/blank
                sleep 2' >/dev/null
        done
        panel || exit 1
        touch || exit 1
        after=$(bias) || exit 1
        [ "$before" = "$after" ] || die "the bias chip changed: $before -> $after"
        echo "PASS: brightness, off and on twice; $after"
        ;;
    pattern)
        # Red, green, blue and white bands, top to bottom (XRGB8888).
        phone '
            w=$(($(cat /sys/class/graphics/fb0/stride) / 4))
            for c in "\000\000\377\000" "\000\377\000\000" "\377\000\000\000" "\377\377\377\000"; do
                printf "$c" >/tmp/px
                i=0
                while [ $i -lt 10 ]; do
                    cat /tmp/px /tmp/px >/tmp/px2
                    mv /tmp/px2 /tmp/px
                    i=$((i + 1))
                done
                dd if=/tmp/px bs=$((w * 4)) count=1 2>/dev/null >/tmp/line
                j=0
                while [ $j -lt 410 ]; do
                    cat /tmp/line
                    j=$((j + 1))
                done
            done >/dev/fb0
            echo drawn'
        ;;
    *) die "usage: check-display.sh bias|panel|touch|cycle|pattern" ;;
esac
