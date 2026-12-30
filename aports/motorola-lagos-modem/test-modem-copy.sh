#!/bin/sh
# Test lagos-modem-copy with small invented images in place of partitions. All in
# a temporary directory, without root: stand-ins take the place of blockdev,
# mount (it unpacks the image) and umount.
set -u
cd "$(dirname "$0")" || exit 1
copy=$PWD/lagos-modem-copy
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
failed=0 checks=0
ok() { checks=$((checks + 1)); what=$1; shift; "$@" || { failed=$((failed + 1)); echo "FAIL: $what"; }; }
not() { ! "$@"; }

mkdir "$t/bin" "$t/dev" "$t/src"
cat >"$t/bin/blockdev" <<'S'
#!/bin/sh
echo "$*" >>"$T/setro"
S
cat >"$t/bin/mount" <<'S'
#!/bin/sh
[ ! -e "$T/no-mount" ] || exit 1
for last; do image=$dir; dir=$last; done
debugfs -R "rdump / $dir" "$image" 2>/dev/null
S
cat >"$t/bin/umount" <<'S'
#!/bin/sh
[ -d "$1" ] && rm -rf "${1:?}"/*
S
cat >"$t/bin/chown" <<'S'
#!/bin/sh
echo "$*" >>"$T/owner"
S
chmod +x "$t"/bin/*
n=0
image() { # PARTITION FILE...
    part=$1 n=$((n + 1)); shift
    mkdir "$t/src/$part"
    for f; do mkdir -p "$t/src/$part/$(dirname "$f")"; echo "$part $f" >"$t/src/$part/$f"; done
    # As Android leaves them: for its own users, some not even writable
    find "$t/src/$part" -type f -exec chmod 440 {} +
    find "$t/src/$part" -mindepth 1 -type d -exec chmod 771 {} +
    mkfs.ext4 -q -O ^has_journal -d "$t/src/$part" "$t/dev/vd$n" 1M
    mkdir -p "$t/sys/class/block/vd$n"
    printf 'DEVNAME=vd%s\nPARTNAME=%s\n' $n "$part" >"$t/sys/class/block/vd$n/uevent"
}
image nvdata md/NVRAM/a md_cmn/b
image protect1 md/c
image protect2 md/d
image nvcfg e
run() { T=$t SYSFS=$t/sys DEVFS=$t/dev PATH=$t/bin:$PATH sh "$copy" "$t/files" >"$t/out" 2>&1; }
sums() { (cd "$t/dev" && sha256sum *); }
clean() { [ ! -e "$t/files.new" ] && [ ! -e "$t/files.work" ]; }
before=$(sums)

ok "first copy" run
for f in Z/NVRAM/a V/b X/c Y/d S/e; do ok "$f is there" test -s "$t/files/$f"; done
ok "closed to others" test "$(stat -c %a "$t/files" "$t/files/Z" | sort -u)" = 700
# The service has no rights over the files of others.
ok "all files are root's" test "$(sort -u "$t/owner")" = "-R 0:0 $t/files.new"
ok "all can be written" test -z "$(find "$t/files" ! -perm -600)"
ok "nothing in it is open to others" test -z "$(find "$t/files" -perm /077)"
ok "read-only first" test "$(grep -c '^--setro' "$t/setro")" = 4
ok "no leftovers" clean

echo changed >"$t/files/Z/NVRAM/a"
rm "$t/setro"
ok "second start" run
ok "keeps what the modem wrote" test "$(cat "$t/files/Z/NVRAM/a")" = changed
ok "leaves the partitions alone" not test -e "$t/setro"

rm -rf "$t/files"; mkdir "$t/files.new" "$t/files.work"; echo half >"$t/files.new/x"
ok "after an interrupted copy" run
ok "nothing of it is left" not test -e "$t/files/x"
ok "no leftovers after it" clean

rm -rf "$t/files"; mkdir "$t/files"; echo mine >"$t/files/other"
ok "something else is refused" not run
ok "and left alone" test "$(cat "$t/files/other")" = mine

rm -rf "$t/files"; touch "$t/no-mount"
ok "a mount that fails" not run
ok "leaves nothing" not test -e "$t/files"
ok "no leftovers of it" clean
rm "$t/no-mount"
mv "$t/sys/class/block/vd3" "$t/vd3"
ok "a missing partition" not run
ok "leaves nothing either" not test -e "$t/files"
ok "no leftovers of that" clean

ok "partitions unchanged" test "$before" = "$(sums)"
echo "$checks checks, $failed failed"
[ $failed = 0 ]
