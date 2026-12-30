#!/usr/bin/env bash
# Test the modem in the installed Nura system, over SSH. Run it in a terminal of
# your own: it asks for the phone's password (for root) and, for all checks but
# "state", for the access point's name. Neither is shown or kept.
# Usage: check-nura-modem.sh CHECK...
# Checks: state; data: a page and 100 pings; cycle: 12 connections; crash: the
# modem crashes and data is back within 90 s; nap: 3 minutes asleep, then
# data comes back by itself; quiet: 5 minutes connected without anything sent.
# It costs mobile data: at most 5 MB in a run, counted in work/modem-notes.
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/nura-ssh.sh
used=work/modem-notes/data-used
[ $# -gt 0 ] || { sed -n '5,10s/^# //p' "$0" >&2; exit 1; }
for check; do
    [[ $check =~ ^(state|data|cycle|crash|nap|quiet)$ ]] || { echo "no check '$check'" >&2; exit 1; }
done
[ -t 0 ] || { echo "run this in a terminal of your own" >&2; exit 1; }
[ "$(cat $used 2>/dev/null || echo 0)" -lt 15000000 ] || { echo "FAIL: 15 MB used already" >&2; exit 1; }
phone 'command -v mmcli nmcli busctl nc >/dev/null' || { echo "FAIL: no SSH login, or tools missing" >&2; exit 1; }
phone 'cat >/tmp/nura-modem-phone.sh' <tools/dev/nura-modem-phone.sh || exit 1

ask=
[ "$*" = state ] || ask='printf "Access point name (not shown): "; stty -echo; read -r apn; stty echo; echo; printf %s "$apn" >/run/lagos-check/apn;'
ssh -t -i work/ssh/id_ed25519 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
    user@172.16.42.1 "sudo sh -c 'umask 077; systemctl -q is-active lagos-check && { echo a check runs already; exit 1; }
        rm -rf /run/lagos-check; mkdir -m 711 /run/lagos-check; cp /tmp/nura-modem-phone.sh /run/lagos-check/run
        $ask
        : >/run/lagos-check/log; chmod 644 /run/lagos-check/log
        systemd-run -q --collect --unit=lagos-check -p StandardOutput=append:/run/lagos-check/log \
            -p StandardError=null sh /run/lagos-check/run $*'" || { echo "FAIL: not started" >&2; exit 1; }

# The phone may sleep meanwhile, and USB with it.
end=$((SECONDS + 1500)) log=
while [ $SECONDS -lt $end ]; do
    new=$(phone 'cat /run/lagos-check/log' 2>/dev/null) && log=$new
    grep -qE '^(PASS|end)' <<<"$log" && break
    sleep 3
done
echo "$log"
if [ "$*" != state ]; then
    bytes=$(sed -n 's/^used \([0-9]*\) bytes$/\1/p' <<<"$log")
    [ -n "$bytes" ] || { echo "no count: adding 5 MB" >&2; bytes=5000000; }
    echo $(($(cat $used 2>/dev/null || echo 0) + bytes)) >$used
    echo "$(cat $used) bytes in total"
fi
grep -q '^PASS' <<<"$log"
