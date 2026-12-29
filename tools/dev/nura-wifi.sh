#!/usr/bin/env bash
# Wi-Fi in Nura on the test kernel (mkboot-nura.sh): send the driver to the
# phone, load it, read the power limits back from the firmware, set the usual
# address, and only then let NetworkManager have wlan0. If a limit is wrong
# the driver goes out again. Nothing is installed: a restart forgets it all.
# Asks for the phone's password (sudo). Prints counts and yes/no only.
set -euo pipefail
cd "$(dirname "$0")/../.."
modules=work/build-nura/drivers/net/wireless/mediatek/mt76
ssh_cmd=(ssh -i work/ssh/id_ed25519 -o ConnectTimeout=5
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp $modules/{mt76,mt76-connac-lib}.ko "$tmp"
cp $modules/mt7615/{mt7615-common,mt7615-mmio-common,mt6768-wmac}.ko "$tmp"
cp work/iw-build/iw.aarch64 "$tmp/iw"
cp work/connsys/test-bin/lagos-btaddr "$tmp"
cat >"$tmp/start" <<'END'
#!/bin/sh
# on the phone, as root
cd "$(dirname "$0")" || exit 1

unload() {
    rmmod mt6768-wmac mt7615-mmio-common mt7615-common mt76-connac-lib mt76 2>/dev/null
}

die() {
    echo "FAIL: $*"
    unload
    exit 1
}

warned() {
    echo "kernel warnings $1: $(cat /sys/kernel/warn_count)"
    journalctl -k -b -o cat 2>/dev/null | grep -E '^(WARNING|BUG):' | cut -c1-150
}

# Until the limits are checked, NetworkManager leaves wlan0 alone.
rule=/run/udev/rules.d/99-lagos-wifi-test.rules
warned before
mkdir -p /run/udev/rules.d
echo 'SUBSYSTEM=="net", KERNEL=="wlan0", ENV{NM_UNMANAGED}="1"' > $rule
udevadm control --reload
unload
[ -d /sys/kernel/debug/ieee80211 ] || mount -t debugfs d /sys/kernel/debug 2>/dev/null
for m in mt76 mt76-connac-lib mt7615-common mt7615-mmio-common mt6768-wmac; do
    insmod ./$m.ko || die "cannot load $m"
done
i=0
until [ -e /sys/class/net/wlan0 ] || [ $i = 15 ]; do
    sleep 1
    i=$((i + 1))
done
[ -e /sys/class/net/wlan0 ] || die "no wlan0"
udevadm settle

# The usual address.
if [ -r /etc/lagos-wifi-mac ]; then
    mac=$(cat /etc/lagos-wifi-mac)
else
    mac=02$(printf 'lagos-wifi-%s' "$(cat /etc/machine-id)" | sha256sum |
        cut -c1-10 | sed 's/../:&/g')
fi
ip link set wlan0 down
ip link set wlan0 address "$mac" || die "cannot set the address"
ip link set wlan0 up || die "wlan0 does not come up"

# The limits, from the firmware's own log: wait until they came and no more do.
fw=$(echo /sys/kernel/debug/ieee80211/phy*/mt76/fw_debug)
./iw reg set 00
sleep 2
echo 1 > "$fw"
from=$(cut -d' ' -f1 /proc/uptime)
./iw reg set SK
i=0 n=0 l=x
while [ $n != "$l" ] || [ $n = 0 ]; do
    [ $i = 20 ] && break
    l=$n
    sleep 1
    i=$((i + 1))
    dmesg | tr -d '[]' | awk -v f="$from" '$1 >= f {p = 1} p' > log
    n=$(grep -c PwrLmt log)
done
echo 0 > "$fw"
sed -n 's/.*PwrLmt Ch=\([0-9]*\),Limit=\([-0-9,]*\),Fg.*/\1,\2/p' log |
    awk -F, 'NF == 10 {for (i = 2; i <= 10; i++) print $1, $i}' > got
./iw phy | sed -n 's/.*MHz \[\([0-9]*\)\] (\([0-9]*\)\.[0-9]* dBm).*/\1 \2/p' |
    awk '{print $1, 2 * $2}' > allowed
./iw reg get | grep -q '^country SK' || die "the region is not SK"
echo "limits for $(cut -d' ' -f1 got | sort -u | wc -l) channels, $(wc -l < allowed) allowed"
[ "$(cut -d' ' -f1 got | sort -u | wc -l)" = 60 ] || die "not all limits came back"
awk '
    NR == FNR { max[$1] = $2; next }
    $1 in max {
        seen[$1] = 1
        if ($2 > max[$1] || $2 <= 0) failed = 1
    }
    END {
        for (c in max) if (!(c in seen)) failed = 1
        exit failed
    }' allowed got || die "a limit is wrong"
[ "$(grep '^1 ' got | sort -u)" = "1 40" ] || die "channel 1 is not at 20 dBm"
echo "limits: right"

# Now NetworkManager may have it.
rm $rule
udevadm control --reload
udevadm trigger --action=change /sys/class/net/wlan0
udevadm settle
command -v nmcli > /dev/null && nmcli device set wlan0 managed yes
i=0
until nmcli -t -f DEVICE,STATE device | grep -qx wlan0:connected || [ $i = 40 ]; do
    sleep 1
    i=$((i + 1))
done
if [ $i = 40 ]; then
    echo "NOT connected after 40 s"
else
    echo "connected by itself after $i s"
fi
if [ "$(cat /sys/class/net/wlan0/address)" = "$mac" ]; then
    echo "address: the usual one"
else
    echo "FAIL: another address"
fi
warned after
END
chmod 755 "$tmp/start"
tar -C "$tmp" -cf - . | "${ssh_cmd[@]}" user@172.16.42.1 '
    umask 022
    rm -rf /tmp/lagos-wifi
    mkdir /tmp/lagos-wifi && tar -C /tmp/lagos-wifi -xf -'
"${ssh_cmd[@]}" -t user@172.16.42.1 'sudo sh /tmp/lagos-wifi/start'
