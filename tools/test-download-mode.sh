#!/usr/bin/env bash
# read-part.sh and flash-boot.sh against fake antumbra/adb/fastboot.
set -euo pipefail
tools=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
cat > "$t/antumbra" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$(dirname "$0")/calls"
case " $* " in
    *" reboot "*) exit 0 ;;
esac
case "$FAKE" in
    hang) exec sleep 60 ;;
    partial) printf xx > "${!#}"; exit 1 ;;
esac
case " $* " in
    *" upload "*) printf data > "${!#}"; echo "Upload complete!" ;;
    *" download "*) echo "Download complete!" ;;
esac
FAKE
printf '#!/bin/sh\nexit 1\n' > "$t/adb"
printf '#!/bin/sh\nexit 0\n' > "$t/fastboot"
chmod +x "$t"/antumbra "$t"/adb "$t"/fastboot
export PATH="$t:$PATH" ANTUMBRA="$t/antumbra" DL_TIMEOUT=3 DL_WORK="$t/work"
fail() { echo "FAIL: $*" >&2; exit 1; }

FAKE=ok "$tools/read-part.sh" expdb "$t/out.img" >/dev/null 2>&1 || fail "good read exited non-zero"
[ "$(cat "$t/out.img")" = data ] || fail "good read: wrong output"
echo old > "$t/keep.img"
for mode in hang partial; do
    ! FAKE=$mode "$tools/read-part.sh" expdb "$t/keep.img" >/dev/null 2>"$t/err" || fail "$mode read exited zero"
    [ "$(cat "$t/keep.img")" = old ] || fail "$mode read changed the output file"
    grep -q 'read failed' "$t/err" || fail "$mode read: no clear message"
done
echo img > "$t/boot.img"
FAKE=ok "$tools/flash-boot.sh" "$t/boot.img" >/dev/null 2>&1 || fail "good write exited non-zero"
! FAKE=hang "$tools/flash-boot.sh" "$t/boot.img" >/dev/null 2>"$t/err" || fail "hung write exited zero"
grep -q 'write failed' "$t/err" || fail "hung write: no clear message"
# userdata is only written when the image passes its check.
: > "$t/calls"
! FAKE=ok CHECK_IMAGE=false "$tools/flash-userdata.sh" "$t/boot.img" >/dev/null 2>&1 || fail "bad image: exit zero"
[ ! -s "$t/calls" ] || fail "bad image: the phone was touched"
FAKE=ok CHECK_IMAGE=true "$tools/flash-userdata.sh" "$t/boot.img" >/dev/null 2>&1 || fail "userdata write failed"
grep -q ' download .* userdata ' "$t/calls" || fail "userdata was not the partition written"
echo "PASS: download-mode tools"
