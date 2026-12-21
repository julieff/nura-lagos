#!/usr/bin/env bash
# RAM test: boot state must be a fresh boot of an image WITHOUT clk_ignore_unused.
# Claims clocks with clk_keep2 (env ONLY / SKIP = comma lists of clock names), then
# brings up WMT once and prints the result. Usage: [ONLY=..] [SKIP=..] clk-trial.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
H=$(ip -4 addr | grep -o "172.16.42.[0-9]*/24" | head -1 | cut -d/ -f1)
mkdir -p work/trial; cp tools/connsys/spm-probe/clk_keep2.ko work/trial/
sed -i 's/g7a014410750c/g1cdbc4f20212/' work/trial/clk_keep2.ko
(cd work/trial && python3 -m http.server 8765 --bind "$H" >/dev/null 2>&1 & echo $! > hs.pid)
trap 'kill $(cat work/trial/hs.pid) 2>/dev/null' EXIT
sleep 1
args=""; [ -n "${ONLY:-}" ] && args="$args only=$ONLY"; [ -n "${SKIP:-}" ] && args="$args skip=$SKIP"
tools/dev/phone-sh.py "busybox wget -q -T 20 -O /tmp/ck2.ko http://$H:8765/clk_keep2.ko; insmod /tmp/ck2.ko $args; dmesg | grep 'clk_keep:' | tail -2; cd /lib/modules; insmod btif_drv.ko; insmod wmt_drv.ko; wmtdetect hwinit; wmtdetect setid 0x6768; wmtdetect moduleinit 0x6768; (wmtlaunch -h -1 >/tmp/wl.log 2>&1 </dev/null &); echo launched" | tail -4
sleep 15
PHONE_TIMEOUT=10 tools/dev/phone-sh.py 'tail -2 /tmp/wl.log; dmesg | grep -c "wait for tx allowed timeout"; dmesg | grep -i "chip id\|consys version\|HW version" | tail -2' | cut -c1-200
