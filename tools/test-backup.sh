#!/usr/bin/env bash
# backup.sh against a fake adb: an interrupted run must neither pass
# verification nor damage an earlier good backup. No phone is touched.
set -euo pipefail
tools=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
cat > "$t/adb" <<'FAKE'
#!/usr/bin/env bash
last=${!#}
data() { head -c 100 /dev/zero | tr '\0' "${FILL:-x}"; }
case "$last" in
    *by-name/userdata*) printf 'aaa /dev/a 100\nbbb /dev/b 100\n' ;;
    *sha256sum*) case "$last" in *count=34*) head -c 17408 /dev/zero | sha256sum ;; *) data | sha256sum ;; esac ;;
    *count=34*) head -c 17408 /dev/zero ;;
    *"cat /dev/b"*) if [ -n "${UNPLUG:-}" ]; then data | head -c 10; exit 1; fi; data ;;
    *) data ;;
esac
FAKE
chmod +x "$t/adb"
export PATH="$t:$PATH"
fail() { echo "FAIL: $*" >&2; exit 1; }

"$tools/backup.sh" "$t/backup" >/dev/null 2>&1 || fail "good run exited non-zero"
"$tools/verify-backup.sh" "$t/backup" >/dev/null 2>&1 || fail "good backup does not verify"
cp -r "$t/backup" "$t/good"

! FILL=y UNPLUG=1 "$tools/backup.sh" "$t/backup" >/dev/null 2>&1 || fail "interrupted run exited zero"
diff -r "$t/good" "$t/backup" >/dev/null || fail "interrupted run damaged the good backup"

! UNPLUG=1 "$tools/backup.sh" "$t/first" >/dev/null 2>&1 || fail "interrupted first run exited zero"
for d in "$t"/first*; do
    ! "$tools/verify-backup.sh" "$d" >/dev/null 2>&1 || fail "incomplete backup verifies: $d"
done

FILL=z "$tools/backup.sh" "$t/backup" >/dev/null 2>&1 || fail "second good run exited non-zero"
"$tools/verify-backup.sh" "$t/backup" >/dev/null 2>&1 || fail "second backup does not verify"
kept=("$t"/backup.2*)
[ -d "${kept[0]}" ] && diff -r "$t/good" "${kept[0]}" >/dev/null || fail "earlier backup was not kept"
echo "PASS: backup safety"
