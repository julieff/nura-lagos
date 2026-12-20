#!/usr/bin/env bash
# Check the screen on a phone running the RAM kernel (telnet shell).
# Usage: check-display.sh bias|panel|touch|cycle|pattern
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"
bl='/sys/class/backlight/*'

# Reads only: the bias chip's two output voltages and its control register.
bias() {
    local n v out=
    n=$(p 'for d in /sys/bus/i2c/devices/i2c-*; do grep -qs i2c-bias $d/of_node/name && echo ${d##*-}; done' | head -n 1)
    [ -n "$n" ] || die "the bias chip's bus is not there"
    for r in 0x00 0x01 0x03; do
        v=$(p "i2cget -y -f $n 0x3e $r" | tail -n 1)
        [[ $v == 0x* ]] || die "no answer from 0x3e register $r on bus $n: $v"
        out+=" $r=$v"
    done
    echo "bias chip on bus $n:$out"
}

panel() {
    local c n v log
    c=$(p 'for d in /sys/class/drm/card*-DSI-*; do [ -d $d ] && echo $d; done' | head -n 1)
    [ -n "$c" ] || die "no DSI connector"
    v=$(p "cat $c/status $c/enabled; head -n 1 $c/modes" | tr '\n' ' ')
    [[ $v == "connected enabled 720x1640"* ]] || die "connector: $v"
    # The GPU is a card too; only the display pipeline may drive the screen.
    v=$(p 'for c in /sys/class/drm/card[0-9]; do basename $(readlink $c/device/driver); done | grep -v panfrost | tr "\n" " "')
    [ "$v" = "mediatek-drm " ] || die "display devices '$v', not mediatek-drm alone: the firmware framebuffer was not replaced"
    log=$(p 'dmesg')
    grep -iE '(dsi|csot|panel).*(timeout|fail|error|cannot)' <<< "$log" && die "errors from the display"
    # What the fitted CSOT panel answers.
    grep -qE 'panel ID 01 68 [0-9a-f]{2}' <<< "$log" ||
        die "panel ID: $(grep -o 'panel ID.*' <<< "$log" | tail -n 1)"
    v=$(p "cat $bl/max_brightness $bl/brightness" | tr '\n' ' ')
    read -r max now _ <<< "$v"
    [ "$max" = 1555 ] && [ "${now:-0}" -ge 1 ] && [ "$now" -le 1555 ] || die "backlight reads max/now '$v'"
    echo "PASS: DSI 720x1640, $(grep -o 'panel ID.*' <<< "$log" | tail -n 1), brightness $now/$max"
}

# The touch controller is bound and reports multitouch X and Y.
touch() {
    local d abs
    d=/sys/bus/spi/devices/spi2.0
    p "[ -e $d/driver ] && readlink $d/driver" | grep -q novatek-nvt-ts-spi || die "touch driver not bound to spi2.0"
    abs=$(p "cat $d/input/input*/capabilities/abs" | tail -n 1)
    # ABS_MT_SLOT 0x2f, ABS_MT_POSITION_X 0x35, ABS_MT_POSITION_Y 0x36
    python3 -c "import sys; a=int(sys.argv[1],16); sys.exit(not all(a>>b&1 for b in (0x2f,0x35,0x36)))" "${abs// /}" ||
        die "touch input lacks multitouch X/Y: abs=$abs"
    p 'dmesg' | grep -iE 'nvt-ts.*(fail|error|unsupported)' && die "errors from the touch driver"
    echo "PASS: touch bound on spi2.0, abs=$abs"
}

case ${1:-} in
bias) bias ;;
panel) panel ;;
touch) touch ;;
cycle)
    before=$(bias) || exit 1
    for v in 100 1555 484; do
        r=$(p "echo $v > \$(echo $bl)/brightness; cat $bl/brightness" | tail -n 1)
        [ "$r" = $v ] || die "brightness $v reads back '$r'"
        sleep 2
    done
    for i in 1 2; do
        p 'echo 4 > /sys/class/graphics/fb0/blank; sleep 2; echo 0 > /sys/class/graphics/fb0/blank; sleep 2' >/dev/null
    done
    panel || exit 1
    touch || exit 1
    after=$(bias) || exit 1
    [ "$before" = "$after" ] || die "the bias chip changed: $before -> $after"
    echo "PASS: brightness, off and on twice; $after"
    ;;
pattern)
    # Red, green, blue and white bands, top to bottom (XRGB8888).
    p 'w=$(($(cat /sys/class/graphics/fb0/stride) / 4)); for c in "\000\000\377\000" "\000\377\000\000" "\377\000\000\000" "\377\377\377\000"; do printf "$c" > /tmp/px; i=0; while [ $i -lt 10 ]; do cat /tmp/px /tmp/px > /tmp/px2; mv /tmp/px2 /tmp/px; i=$((i+1)); done; dd if=/tmp/px bs=$((w*4)) count=1 2>/dev/null > /tmp/line; j=0; while [ $j -lt 410 ]; do cat /tmp/line; j=$((j+1)); done; done > /dev/fb0; echo drawn'
    ;;
*) die "usage: check-display.sh bias|panel|touch|cycle|pattern" ;;
esac
