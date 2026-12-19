#!/usr/bin/env bash
# publish-repo.sh against a temporary repository and a throwaway key.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }

for k in ours theirs; do
    openssl genrsa -out "$t/$k.rsa" 2048 2>/dev/null
    openssl rsa -in "$t/$k.rsa" -pubout -out "$t/$k.rsa.pub" 2>/dev/null
done

# An index as abuild signs it: a gzip stream holding the signature, then the
# signed gzip stream.
index() { # directory, key (or "none")
    local w=$t/idx; rm -rf "$w"; mkdir -p "$w" "$1"
    printf 'P:hello\nV:1-r0\n\n' > "$w/APKINDEX"
    tar -C "$w" -czf "$w/body" APKINDEX
    if [ "$2" = none ]; then cp "$w/body" "$1/APKINDEX.tar.gz"; return; fi
    openssl dgst -sha1 -sign "$t/$2.rsa" -out "$w/.SIGN.RSA.nura-lagos.rsa.pub" "$w/body"
    tar -C "$w" -cf - .SIGN.RSA.nura-lagos.rsa.pub | head -c 1024 | gzip -n > "$w/sig"
    cat "$w/sig" "$w/body" > "$1/APKINDEX.tar.gz"
}
packages() { # name, key: a packages directory in $t/<name>
    index "$t/$1/edge/aarch64" "$2"
    echo apk > "$t/$1/edge/aarch64/hello-1-r0.apk"
}
publish() { # name
    PUB=$t/ours.rsa.pub "$here/publish-repo.sh" "$t/$1" "$t/remote.git" >"$t/log" 2>&1
}
git init -q --bare "$t/remote.git"
tip() { git -C "$t/remote.git" rev-parse -q --verify gh-pages || echo none; }

refused() { # name, message expected
    local before; before=$(tip)
    if publish "$1"; then bad "$1 should be refused"; fi
    grep -q "$2" "$t/log" || bad "$1: no '$2' in: $(cat "$t/log")"
    [ "$(tip)" = "$before" ] || bad "$1: the remote changed"
}

packages unsigned none; refused unsigned "not signed by our key"
packages foreign theirs; refused foreign "not signed by our key"
packages tampered ours
printf 'x' | gzip -n >> "$t/tampered/edge/aarch64/APKINDEX.tar.gz"
refused tampered "not signed by our key"
packages big ours; truncate -s 101M "$t/big/edge/aarch64/big-1-r0.apk"
refused big "over 100 MB"
packages private ours; cp "$t/ours.rsa" "$t/private/edge/aarch64/"
refused private "private key"
packages hidden ours; cp "$t/ours.rsa" "$t/hidden/edge/aarch64/notes.txt"
refused hidden "private key"

kernel_apk() { # file, image_size in MiB: an apk holding /boot/vmlinuz
    local w=$t/kpkg; rm -rf "$w"; mkdir -p "$w/boot"
    python3 -c 'import gzip,struct,sys
h=bytearray(64); struct.pack_into("<Q",h,16,int(sys.argv[2])<<20)
open(sys.argv[1],"wb").write(gzip.compress(bytes(h)+bytes(64)))' "$w/boot/vmlinuz" "$2"
    echo 'pkgname = linux-x' > "$w/.PKGINFO"
    # An apk is several gzip streams back to back.
    { tar -C "$w" -cf - .PKGINFO | head -c 1024 | gzip -n; tar -C "$w" -czf - boot; } > "$1"
}
packages hugekernel ours; kernel_apk "$t/hugekernel/edge/aarch64/linux-x-1-r0.apk" 70
refused hugekernel "64 MiB"
packages nokernel ours; echo junk | gzip -n > "$t/nokernel/edge/aarch64/linux-x-1-r0.apk"
refused nokernel "64 MiB"

packages good ours; kernel_apk "$t/good/edge/aarch64/linux-x-1-r0.apk" 44
publish good || bad "good packages refused: $(cat "$t/log")"
publish good || bad "publishing twice failed: $(cat "$t/log")"
g() { git -C "$t/remote.git" "$@"; }
[ "$(g rev-list --count gh-pages)" = 1 ] || bad "gh-pages keeps old binaries in history"
g cat-file -e gh-pages:edge/aarch64/APKINDEX.tar.gz || bad "no index under edge/aarch64"
g cat-file -e gh-pages:.nojekyll || bad "no .nojekyll"
who=$(g log -1 --format='%ae %ce' gh-pages)
[ "$who" = "julieff@users.noreply.github.com julieff@users.noreply.github.com" ] ||
    bad "commit identity is $who"

[ $fail = 0 ] && echo "PASS: publish-repo"
exit $fail
