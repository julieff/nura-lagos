#!/bin/sh
# The RTC still holds Android's format after a switch from Android and reads
# as garbage, and with no network the clock can start before the image was
# made; PAM then refuses accounts whose password was "changed in the future".
# Never start earlier than the last write of /etc/shadow, and keep the RTC.
floor=$(stat -c %Y /etc/shadow) || exit 0
[ "$(date +%s)" -ge "$floor" ] && exit 0
date -u -s "@$floor" >/dev/null || exit 1
hwclock -w -u
echo "clock was before /etc/shadow, set to $(date -u)"
