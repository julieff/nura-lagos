#!/bin/sh
# Keep the headphone jack working with PulseAudio.
#
# PulseAudio's module-switch-on-port-available moves the output to the
# headphones when they are plugged in. callaudiod (the call-audio router of the
# phone shell) unloads that module as soon as it finds a card with speaker and
# earpiece ports, and then nothing reacts to the jack. This loads the module
# again whenever it disappears, and picks the right profile once at start, as
# the module only reacts to changes.
card=alsa_card.platform-sound

jack() {
    amixer -c mt6768sound cget iface=CARD,name="$1" 2>/dev/null | tail -n 1 | grep -q 'values=on'
}

load_module() {
    pactl list short modules | grep -q module-switch-on-port-available ||
        pactl load-module module-switch-on-port-available >/dev/null
}

pick_profile() {
    want=
    if jack 'Headphone Jack'; then
        want='HiFi (Headphones, Mic)'
        jack 'Headset Mic Jack' && want='HiFi (Headphones, Headset)'
    fi
    cur=$(pactl list cards | sed -n 's/.*Active Profile: //p' | head -n 1)
    if [ -n "$want" ]; then
        [ "$cur" = "$want" ] || pactl set-card-profile $card "$want"
    else
        case $cur in
            *Headphones*) pactl set-card-profile $card 'HiFi (Mic, Speaker)' ;;
        esac
    fi
}

while :; do
    until pactl info >/dev/null 2>&1; do sleep 1; done
    sleep 3 # let callaudiod finish its own set-up first
    load_module
    pick_profile
    pactl subscribe | while read -r _ event _ kind _; do
        if [ "$event $kind" = "'remove' module" ]; then
            sleep 1
            load_module
        fi
    done
    sleep 2
done
